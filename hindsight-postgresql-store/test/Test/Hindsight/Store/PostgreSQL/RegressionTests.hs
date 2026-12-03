{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RequiredTypeArguments #-}
{-# LANGUAGE TypeApplications #-}

{- | Small reproductions of PostgreSQL-store bugs, one test per bug.

Each test states the behaviour a user is entitled to; it failed before the
corresponding fix.
-}
module Test.Hindsight.Store.PostgreSQL.RegressionTests (tests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Monad (void)
import Data.ByteString (ByteString)
import Data.Functor.Contravariant ((>$<))
import Data.Int (Int32, Int64)
import Data.Map.Strict qualified as Map
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8)
import Data.UUID.V4 qualified as UUID
import Hasql.Connection qualified as Connection
import Hasql.Connection.Setting qualified as ConnectionSetting
import Hasql.Connection.Setting.Connection qualified as ConnectionSettingConnection
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (Statement (..))
import Hasql.Transaction qualified as Transaction
import Hindsight.Projection (ProjectionId (..))
import Hindsight.Projection.Matching (ProjectionHandlers (..))
import Hindsight.Store
import Hindsight.Store.PostgreSQL (SQLStore, SQLStoreHandle, getConnectionString, getPool, newSQLStoreWithProjections)
import Hindsight.Store.PostgreSQL.Events.Subscription (allStreamsSqlFiltered)
import Hindsight.Store.PostgreSQL.Projections.Sync (emptySyncProjectionRegistry, registerSyncProjection)
import System.Timeout (timeout)
import Test.Hindsight.Examples (UserCreated, makeUserEvent)
import Test.Hindsight.PostgreSQL.Temp (defaultConfig, withTempPostgreSQL)
import Test.Tasty
import Test.Tasty.HUnit

tests :: TestTree
tests =
    testGroup
        "Regression Tests"
        [ testCase "A condemned sync projection never reports a successful insertion" $
            withTempPostgreSQL defaultConfig testCondemnedProjection
        , testCase "Subscription delivers an event held back by an unrelated transaction" $
            withTempPostgreSQL defaultConfig testHeldBackEventIsDelivered
        , testCase "Subscription survives the loss of the notification connection" $
            withTempPostgreSQL defaultConfig testNotifierReconnects
        , testCase "Resuming from a cursor seeks the index instead of filtering every row" $
            withTempPostgreSQL defaultConfig testResumeUsesIndex
        ]

insertOne :: SQLStoreHandle -> Int -> IO (InsertionResult SQLStore)
insertOne store n = do
    streamId <- StreamId <$> UUID.nextRandom
    insertEvents store Nothing $
        Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent n]))

insertOneOrFail :: SQLStoreHandle -> Int -> IO ()
insertOneOrFail store n =
    insertOne store n >>= \case
        FailedInsertion err -> assertFailure $ "Failed to insert: " ++ show err
        SuccessfulInsertion _ -> pure ()

countEvents :: SQLStoreHandle -> IO Int64
countEvents store =
    Pool.use (getPool store) (Session.statement () stmt) >>= \case
        Left err -> assertFailure $ "Failed to count events: " ++ show err
        Right n -> pure n
  where
    stmt = Statement "SELECT COUNT(*) FROM events" mempty (D.singleRow (D.column (D.nonNullable D.int8))) True

{- | A handler can roll the transaction back with 'Transaction.condemn'. The
insertion must then be reported as failed: reporting success for events that
were never stored loses data silently.
-}
testCondemnedProjection :: SQLStoreHandle -> IO ()
testCondemnedProjection store = do
    let handlers = (Proxy @UserCreated, \_ -> Transaction.condemn) :-> ProjectionEnd
        registry = registerSyncProjection (ProjectionId "condemning") handlers emptySyncProjectionRegistry
    storeWithProjections <- newSQLStoreWithProjections (getConnectionString store) registry

    result <- insertOne storeWithProjections 1
    stored <- countEvents storeWithProjections
    case result of
        SuccessfulInsertion _ -> assertEqual "Reported success, so the event must be stored" 1 stored
        FailedInsertion _ -> assertEqual "Reported failure, so nothing must be stored" 0 stored

{- | Events become visible to subscribers only once every older transaction has
finished. When the transaction holding them back is not an event insertion, its
end sends no notification: the subscriber must still deliver the event without
waiting for the next insertion.
-}
testHeldBackEventIsDelivered :: SQLStoreHandle -> IO ()
testHeldBackEventIsDelivered store = do
    -- An unrelated transaction that owns a transaction id and stays open
    blocker <- acquireConnection (getConnectionString store)
    runOrFail blocker "BEGIN; SELECT pg_current_xact_id();"

    received <- newEmptyMVar
    sub <-
        subscribe
            store
            (match UserCreated (\_ -> putMVar received () >> pure Stop) :? MatchEnd)
            (EventSelector AllStreams FromBeginning)

    insertOneOrFail store 1
    -- Let the subscriber see the insertion's notification while still held back
    threadDelay 500_000

    runOrFail blocker "COMMIT;"
    Connection.release blocker

    delivered <- timeout 5_000_000 (takeMVar received)
    sub.cancel
    assertEqual "Event should be delivered once the blocking transaction ends" (Just ()) delivered

{- | Subscribers are woken by a single LISTEN connection. If the server drops
it, the store must reconnect: events inserted afterwards still have to reach
subscribers.
-}
testNotifierReconnects :: SQLStoreHandle -> IO ()
testNotifierReconnects store = do
    received <- newEmptyMVar
    sub <-
        subscribe
            store
            (match UserCreated (\_ -> putMVar received () >> pure Continue) :? MatchEnd)
            (EventSelector AllStreams FromBeginning)

    insertOneOrFail store 1
    first <- timeout 5_000_000 (takeMVar received)
    assertEqual "First event should be delivered" (Just ()) first

    -- Kill the listening backend, as a server restart or a network drop would
    killed <- Pool.use (getPool store) (Session.statement () killListeners)
    case killed of
        Left err -> assertFailure $ "Failed to terminate listener: " ++ show err
        Right n -> assertBool "Expected a listening connection to terminate" (n > 0)
    threadDelay 2_000_000

    insertOneOrFail store 2
    second <- timeout 5_000_000 (takeMVar received)
    sub.cancel
    assertEqual "Event inserted after the connection loss should be delivered" (Just ()) second
  where
    killListeners :: Statement () Int64
    killListeners =
        Statement
            "SELECT COUNT(pg_terminate_backend(pid)) FROM pg_stat_activity \
            \WHERE query ILIKE 'LISTEN%' AND pid <> pg_backend_pid()"
            mempty
            (D.singleRow (D.column (D.nonNullable D.int8)))
            True

{- | Fetching the batch after a cursor must seek to it in the global-order
index. A cursor condition evaluated as a per-row filter makes every fetch scan
all earlier events, so catching up costs quadratic time.
-}
testResumeUsesIndex :: SQLStoreHandle -> IO ()
testResumeUsesIndex store = do
    mapM_ (insertOneOrFail store) [1 .. 20]
    plan <-
        Pool.use (getPool store) $ do
            -- Plan shape, not cost: the table is tiny, so rule out the sequential scan
            Session.sql "SET enable_seqscan = off; SET enable_sort = off;"
            Session.statement (5, 0, 1000, ["user_created"]) explain
    case plan of
        Left err -> assertFailure $ "Failed to explain: " ++ show err
        Right planLines -> do
            let filters = [l | l <- planLines, "Filter:" `T.isInfixOf` l, "transaction_xid8" `T.isInfixOf` l]
            assertBool
                ("Cursor position is applied as a row filter:\n" <> T.unpack (T.unlines planLines))
                (null filters)
  where
    explain :: Statement (Int64, Int32, Int32, [Text]) [Text]
    explain =
        Statement
            ("EXPLAIN " <> allStreamsSqlFiltered)
            ( ((\(a, _, _, _) -> a) >$< E.param (E.nonNullable E.int8))
                <> ((\(_, b, _, _) -> b) >$< E.param (E.nonNullable E.int4))
                <> ((\(_, _, c, _) -> c) >$< E.param (E.nonNullable E.int4))
                <> ((\(_, _, _, d) -> d) >$< E.param (E.nonNullable (E.foldableArray (E.nonNullable E.text))))
            )
            (D.rowList (D.column (D.nonNullable D.text)))
            False

acquireConnection :: ByteString -> IO Connection.Connection
acquireConnection connStr =
    Connection.acquire [ConnectionSetting.connection (ConnectionSettingConnection.string (decodeUtf8 connStr))] >>= \case
        Left err -> assertFailure $ "Failed to connect: " ++ show err
        Right conn -> pure conn

runOrFail :: Connection.Connection -> ByteString -> IO ()
runOrFail conn sql =
    Session.run (Session.sql sql) conn >>= \case
        Left err -> assertFailure $ "Statement failed: " ++ show err
        Right () -> void (pure ())
