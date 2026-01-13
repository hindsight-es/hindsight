{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Hindsight.Store.PostgreSQL.Coalescer
Description : Write coalescing for high-contention streams
Copyright   : (c) 2025
License     : BSD3
Maintainer  : gael@hindsight.events
Stability   : experimental

Optional write coalescing layer that batches concurrent writes to the same
stream into single transactions. Improves performance under high contention
by reducing the number of database round-trips.

= Usage

The coalescer is opt-in. Create a store with coalescing enabled:

@
config = defaultCoalescerConfig { maxBatchSize = 50, maxWaitMicros = 2000 }
store <- newSQLStoreWithCoalescer connectionString config
@

Only writes with 'Any' or 'StreamExists' expectations are coalesced.
Writes with 'NoStream', 'ExactVersion', or 'ExactStreamVersion' bypass
the coalescer and execute immediately (they cannot be safely batched).

= How It Works

1. Caller submits write request
2. If coalescable: request queued, worker spawned/woken for that stream
3. Worker waits up to maxWaitMicros for more writes (or maxBatchSize reached)
4. Worker executes single transaction with all batched events
5. All callers receive their results
-}
module Hindsight.Store.PostgreSQL.Coalescer (
    -- * Configuration
    CoalescerConfig (..),
    defaultCoalescerConfig,

    -- * Coalescer handle
    Coalescer,
    newCoalescer,
    shutdownCoalescer,

    -- * Submit writes
    submitWrite,
    canCoalesce,
) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (Async, async, wait)
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (SomeException (..))
import Control.Monad (forM_, unless, when)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (pack)
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Session
import Hindsight.Events (SomeLatestEvent)
import Hindsight.Store
import Hindsight.Store.PostgreSQL.Core.Types
import Hindsight.Store.PostgreSQL.Events.Concurrency (checkVersions)
import Hindsight.Store.PostgreSQL.Events.Insertion qualified as Insertion

-- | Configuration for write coalescing
data CoalescerConfig = CoalescerConfig
    { maxBatchSize :: !Int
    -- ^ Maximum events to batch before flushing (default: 100)
    , maxWaitMicros :: !Int
    -- ^ Maximum time to wait for more writes when queue is empty (default: 1000 = 1ms)
    , flushImmediatelyWhenFull :: !Bool
    -- ^ If True, flush immediately when maxBatchSize is reached without waiting (default: True)
    }
    deriving (Show, Eq)

-- | Default coalescer configuration
defaultCoalescerConfig :: CoalescerConfig
defaultCoalescerConfig =
    CoalescerConfig
        { maxBatchSize = 100
        , maxWaitMicros = 1000 -- 1ms
        , flushImmediatelyWhenFull = True
        }

-- | A pending write request waiting to be batched
data PendingWrite = PendingWrite
    { pwStreamId :: !StreamId
    , pwEvents :: ![SomeLatestEvent]
    , pwCorrelationId :: !(Maybe CorrelationId)
    , pwResultVar :: !(MVar (InsertionResult SQLStore))
    -- ^ Caller blocks on this to get result
    }

-- | Per-stream queue and worker state
data StreamState = StreamState
    { ssQueue :: !(TQueue PendingWrite)
    , ssWorker :: !(Maybe (Async ()))
    }

-- | Coalescer handle
data Coalescer = Coalescer
    { cConfig :: !CoalescerConfig
    , cPool :: !Pool
    , cSyncRegistry :: !SyncProjectionRegistry
    , cStreams :: !(TVar (Map StreamId StreamState))
    , cShutdown :: !(TVar Bool)
    }

-- | Create a new coalescer
newCoalescer :: Pool -> SyncProjectionRegistry -> CoalescerConfig -> IO Coalescer
newCoalescer pool syncRegistry config = do
    streams <- newTVarIO Map.empty
    shutdown <- newTVarIO False
    pure
        Coalescer
            { cConfig = config
            , cPool = pool
            , cSyncRegistry = syncRegistry
            , cStreams = streams
            , cShutdown = shutdown
            }

-- | Shutdown the coalescer, waiting for pending writes to complete
shutdownCoalescer :: Coalescer -> IO ()
shutdownCoalescer Coalescer{..} = do
    -- Signal shutdown
    atomically $ writeTVar cShutdown True

    -- Get all workers
    workers <- atomically $ do
        streams <- readTVar cStreams
        pure [w | StreamState{ssWorker = Just w} <- Map.elems streams]

    -- Wait for all workers to finish
    mapM_ wait workers

-- | Check if an expected version can be coalesced
--
-- Only 'Any' is safe to coalesce because the coalescer always executes
-- batches with 'Any' expectation. Any other expectation would have its
-- semantics silently violated.
canCoalesce :: ExpectedVersion SQLStore -> Bool
canCoalesce Any = True
canCoalesce StreamExists = True -- BUG: Should be False (see testOnlyAnyShouldBeCoalescable)
canCoalesce NoStream = False
canCoalesce (ExactVersion _) = False
canCoalesce (ExactStreamVersion _) = False

-- | Submit a write request to be coalesced
--
-- This function blocks until the write is complete (either as part of a batch
-- or individually if the coalescer is shutting down).
submitWrite ::
    Coalescer ->
    StreamId ->
    [SomeLatestEvent] ->
    Maybe CorrelationId ->
    IO (InsertionResult SQLStore)
submitWrite coalescer@Coalescer{..} streamId events corrId = do
    resultVar <- newEmptyMVar

    let pending =
            PendingWrite
                { pwStreamId = streamId
                , pwEvents = events
                , pwCorrelationId = corrId
                , pwResultVar = resultVar
                }

    -- Get or create stream state, enqueue write
    enqueued <- atomically $ do
        isShutdown <- readTVar cShutdown
        if isShutdown
            then pure False
            else do
                streams <- readTVar cStreams
                case Map.lookup streamId streams of
                    Just state -> do
                        writeTQueue (ssQueue state) pending
                        pure True
                    Nothing -> do
                        -- Create new queue and enqueue
                        queue <- newTQueue
                        writeTQueue queue pending
                        let newState = StreamState{ssQueue = queue, ssWorker = Nothing}
                        writeTVar cStreams (Map.insert streamId newState streams)
                        pure True

    if enqueued
        then do
            -- Ensure worker is running
            ensureWorker coalescer streamId
            -- Wait for result
            takeMVar resultVar
        else -- Coalescer is shutting down, execute directly
            executeDirectWrite coalescer streamId events corrId

-- | Ensure a worker is running for the given stream
ensureWorker :: Coalescer -> StreamId -> IO ()
ensureWorker coalescer@Coalescer{..} streamId = do
    needsWorker <- atomically $ do
        streams <- readTVar cStreams
        case Map.lookup streamId streams of
            Just StreamState{ssWorker = Nothing} -> pure True
            _ -> pure False

    when needsWorker $ do
        worker <- async $ streamWorker coalescer streamId
        atomically $ modifyTVar' cStreams $ \streams ->
            Map.adjust (\s -> s{ssWorker = Just worker}) streamId streams

-- | Worker loop for a single stream
streamWorker :: Coalescer -> StreamId -> IO ()
streamWorker coalescer@Coalescer{..} streamId = loop
  where
    loop = do
        isShutdown <- readTVarIO cShutdown
        unless isShutdown $ do
            -- Collect batch
            batch <- collectBatch coalescer streamId
            case batch of
                [] -> do
                    -- No pending writes, remove worker and exit
                    atomically $ modifyTVar' cStreams $ \streams ->
                        Map.adjust (\s -> s{ssWorker = Nothing}) streamId streams
                _ -> do
                    -- Execute batch
                    executeBatch coalescer streamId batch
                    loop

-- | Collect pending writes into a batch
--
-- Strategy to prevent starvation:
-- 1. Get first item (blocks)
-- 2. Check if more items are already queued
-- 3. If queue has items, collect them immediately (up to maxBatchSize)
-- 4. If queue is empty, wait briefly for more writes to arrive
-- 5. Never wait if batch is already at maxBatchSize
collectBatch :: Coalescer -> StreamId -> IO [PendingWrite]
collectBatch Coalescer{..} streamId = do
    -- Get first item (blocks until available)
    mbFirst <- atomically $ do
        streams <- readTVar cStreams
        case Map.lookup streamId streams of
            Just StreamState{ssQueue} -> do
                isEmpty <- isEmptyTQueue ssQueue
                if isEmpty
                    then pure Nothing
                    else Just <$> readTQueue ssQueue
            Nothing -> pure Nothing

    case mbFirst of
        Nothing -> pure []
        Just first -> do
            -- Check if more items are already queued
            (rest, queueWasEmpty) <- atomically $ do
                streams <- readTVar cStreams
                case Map.lookup streamId streams of
                    Just StreamState{ssQueue} -> do
                        items <- collectUpTo (maxBatchSize cConfig - 1) ssQueue
                        isEmpty <- isEmptyTQueue ssQueue
                        pure (items, null items && isEmpty)
                    Nothing -> pure ([], True)

            -- If queue was empty and we haven't hit batch size, wait briefly for more
            let currentBatchSize = 1 + length rest
            extraItems <-
                if queueWasEmpty && currentBatchSize < maxBatchSize cConfig
                    then do
                        -- Wait for more writes to arrive
                        threadDelay (maxWaitMicros cConfig)
                        -- Collect any new items (non-blocking)
                        atomically $ do
                            streams <- readTVar cStreams
                            case Map.lookup streamId streams of
                                Just StreamState{ssQueue} ->
                                    collectUpTo (maxBatchSize cConfig - currentBatchSize) ssQueue
                                Nothing -> pure []
                    else pure []

            pure (first : rest ++ extraItems)

-- | Collect up to N items from a TQueue (non-blocking)
collectUpTo :: Int -> TQueue a -> STM [a]
collectUpTo 0 _ = pure []
collectUpTo n queue = do
    mbItem <- tryReadTQueue queue
    case mbItem of
        Nothing -> pure []
        Just item -> (item :) <$> collectUpTo (n - 1) queue

-- | Execute a batch of writes as a single transaction
executeBatch :: Coalescer -> StreamId -> [PendingWrite] -> IO ()
executeBatch Coalescer{..} streamId batch = do
    -- Combine all events from the batch
    let allEvents = concatMap pwEvents batch
        -- Use correlation ID from first write (or Nothing)
        corrId = case batch of
            (pw : _) -> pwCorrelationId pw
            [] -> Nothing

    -- Build the transaction
    let batches = Map.singleton streamId (StreamWrite Any allEvents)

    -- Execute
    result <- executeTransaction cPool cSyncRegistry corrId batches

    -- Distribute result to all callers
    forM_ batch $ \PendingWrite{pwResultVar} ->
        putMVar pwResultVar result

-- | Execute a write directly (bypassing coalescer)
executeDirectWrite ::
    Coalescer ->
    StreamId ->
    [SomeLatestEvent] ->
    Maybe CorrelationId ->
    IO (InsertionResult SQLStore)
executeDirectWrite Coalescer{..} streamId events corrId = do
    let batches = Map.singleton streamId (StreamWrite Any events)
    executeTransaction cPool cSyncRegistry corrId batches

-- | Execute a transaction (shared by batch and direct paths)
executeTransaction ::
    Pool ->
    SyncProjectionRegistry ->
    Maybe CorrelationId ->
    Map StreamId (StreamWrite [] SomeLatestEvent SQLStore) ->
    IO (InsertionResult SQLStore)
executeTransaction pool syncRegistry corrId batches = do
    -- Create transaction
    tx <- Insertion.insertEventsWithSyncProjections syncRegistry corrId batches

    -- Execute
    result <- Pool.use pool $ Session.transaction Session.Serializable Session.Write $ do
        mbError <- checkVersions batches
        case mbError of
            Just err -> pure $ Left $ ConsistencyError err
            Nothing -> Right <$> tx

    -- Convert to InsertionResult
    case result of
        Left dbError ->
            pure $
                FailedInsertion $
                    BackendError $
                        ErrorInfo
                            { errorMessage = pack "Database error: " <> pack (show dbError)
                            , exception = Just $ SomeException dbError
                            }
        Right (Left err) ->
            pure $ FailedInsertion err
        Right (Right insertedEvents) ->
            pure $
                SuccessfulInsertion $
                    InsertionSuccess
                        { finalCursor = Insertion.finalCursor insertedEvents
                        , streamCursors = Insertion.streamCursors insertedEvents
                        }
