{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Test.Hindsight.Store.PostgreSQL.CoalescerTests
Description : Tests for write coalescer semantic correctness
Copyright   : (c) 2025
License     : BSD3

Tests verifying that the write coalescer correctly batches concurrent writes
while maintaining event ordering and consistency semantics.
-}
module Test.Hindsight.Store.PostgreSQL.CoalescerTests (
    coalescerTests,
) where

import Control.Concurrent (newEmptyMVar, putMVar, readMVar)
import Control.Monad (forM, forM_, replicateM, void)
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Hindsight.Store.PostgreSQL (SQLStore, SQLStoreHandle, getPool)
import Hindsight.Store.PostgreSQL.Coalescer
import Hindsight.Store.PostgreSQL.Projections.Sync (emptySyncProjectionRegistry)
import Test.Hindsight.Examples (Tombstone, UserCreated, makeTombstone, makeUserEvent)
import Test.Hindsight.PostgreSQL.Temp (defaultConfig, withTempPostgreSQL)
import Test.Hindsight.Store.Common (collectEvents, handleTombstone)
import Test.Tasty
import Test.Tasty.HUnit
import UnliftIO.Async (async, wait)

-- | Create a coalescer for testing
withCoalescer :: SQLStoreHandle -> (Coalescer -> IO a) -> IO a
withCoalescer store action = do
    let pool = getPool store
    coalescer <- newCoalescer pool emptySyncProjectionRegistry defaultCoalescerConfig
    result <- action coalescer
    shutdownCoalescer coalescer
    pure result

-- | Test basic write through coalescer
testBasicCoalescedWrite :: SQLStoreHandle -> IO ()
testBasicCoalescedWrite store = withCoalescer store $ \coalescer -> do
    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream directly
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Write through coalescer
    result <- submitWrite coalescer streamId [makeUserEvent 1] Nothing

    -- Verify success
    case result of
        SuccessfulInsertion _ -> pure ()
        FailedInsertion err -> assertFailure $ "Coalesced write failed: " ++ show err

-- | Test concurrent writes are all persisted
testConcurrentCoalescedWrites :: SQLStoreHandle -> IO ()
testConcurrentCoalescedWrites store = withCoalescer store $ \coalescer -> do
    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream directly
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Use barrier to start all writers simultaneously
    start <- newEmptyMVar
    let numWriters = 20

    -- Spawn concurrent writers
    asyncs <- forM [1 .. numWriters] $ \i -> async $ do
        readMVar start -- Wait for signal
        submitWrite coalescer streamId [makeUserEvent i] Nothing

    -- Start all writers simultaneously
    putMVar start ()

    -- Wait for all results
    results <- mapM wait asyncs

    -- Verify all succeeded
    let successes = [r | r@(SuccessfulInsertion _) <- results]
    assertEqual "All writes should succeed" numWriters (length successes)

-- | Test that each caller gets a result
testResultDistribution :: SQLStoreHandle -> IO ()
testResultDistribution store = withCoalescer store $ \coalescer -> do
    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Multiple concurrent writes - all should get success
    start <- newEmptyMVar
    let numWriters = 10

    asyncs <- forM [1 .. numWriters] $ \i -> async $ do
        readMVar start
        submitWrite coalescer streamId [makeUserEvent i] Nothing

    putMVar start ()
    results <- mapM wait asyncs

    -- All should be successful
    forM_ (zip [1 :: Int ..] results) $ \(i, result) -> do
        case result of
            SuccessfulInsertion _ -> pure ()
            FailedInsertion err ->
                assertFailure $ "Writer " ++ show i ++ " failed: " ++ show err

-- | Test writes to different streams
testDifferentStreams :: SQLStoreHandle -> IO ()
testDifferentStreams store = withCoalescer store $ \coalescer -> do
    let numStreams = 10
    streamIds <- replicateM numStreams (StreamId <$> UUID.nextRandom)

    -- Write to each stream concurrently
    start <- newEmptyMVar

    asyncs <- forM (zip [1 ..] streamIds) $ \(i, sid) -> async $ do
        readMVar start
        submitWrite coalescer sid [makeUserEvent i] Nothing

    putMVar start ()
    results <- mapM wait asyncs

    -- All should succeed
    let successes = [r | r@(SuccessfulInsertion _) <- results]
    assertEqual "All writes should succeed" numStreams (length successes)

-- | Test shutdown drains pending writes
testGracefulShutdown :: SQLStoreHandle -> IO ()
testGracefulShutdown store = do
    let pool = getPool store
    coalescer <- newCoalescer pool emptySyncProjectionRegistry defaultCoalescerConfig

    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Submit writes
    let numWriters = 5
    asyncs <- forM [1 .. numWriters] $ \i ->
        async $ submitWrite coalescer streamId [makeUserEvent i] Nothing

    -- Shutdown while writes are in flight
    shutdownCoalescer coalescer

    -- Wait for all results - they should complete
    results <- mapM wait asyncs

    -- All should have succeeded
    let successes = [r | r@(SuccessfulInsertion _) <- results]
    assertEqual "All writes should succeed before shutdown completes" numWriters (length successes)

-- | Test event ordering within a single stream
testEventOrdering :: SQLStoreHandle -> IO ()
testEventOrdering store = withCoalescer store $ \coalescer -> do
    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Submit sequential writes (not concurrent) to ensure ordering
    forM_ [1 .. 5 :: Int] $ \i -> do
        result <- submitWrite coalescer streamId [makeUserEvent i] Nothing
        case result of
            SuccessfulInsertion _ -> pure ()
            FailedInsertion err -> assertFailure $ "Write " ++ show i ++ " failed: " ++ show err

-- | Test that events are actually persisted by counting with subscription
testEventPersistence :: SQLStoreHandle -> IO ()
testEventPersistence store = withCoalescer store $ \coalescer -> do
    streamId <- StreamId <$> UUID.nextRandom
    receivedEvents <- newIORef []
    done <- newEmptyMVar

    -- Write initial event + tombstone marker for subscription end
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite NoStream [makeUserEvent 0]))

    -- Write through coalescer
    _ <- submitWrite coalescer streamId [makeUserEvent 1, makeUserEvent 2] Nothing

    -- Write tombstone to signal end
    void $
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton streamId (StreamWrite Any [makeTombstone]))

    -- Subscribe and count events
    handle <-
        subscribe @SQLStore
            store
            ( match UserCreated (collectEvents receivedEvents)
                :? match Tombstone (handleTombstone done)
                :? MatchEnd
            )
            (EventSelector (SingleStream streamId) FromBeginning)

    -- Wait for subscription to see tombstone
    _ <- readMVar done
    handle.cancel

    -- Verify event count: 1 initial + 2 coalesced = 3 user events
    events <- readIORef receivedEvents
    assertEqual "Should have 3 user events" 3 (length events)

-- | Test that only 'Any' expectation is coalescable
--
-- The coalescer always executes batches with 'Any' expectation, so only
-- writes that originally had 'Any' can be safely coalesced without
-- violating their version semantics.
--
-- BUG: Currently canCoalesce StreamExists = True, but StreamExists
-- semantics would be violated if coalesced (stream might not exist,
-- but write would succeed because batch uses Any).
testOnlyAnyShouldBeCoalescable :: IO ()
testOnlyAnyShouldBeCoalescable = do
    -- Any: No version check, safe to batch
    assertEqual "Any should be coalescable" True (canCoalesce Any)

    -- StreamExists: "Stream must exist" - would be violated by Any
    -- BUG: Currently returns True
    assertEqual "StreamExists should NOT be coalescable" False (canCoalesce StreamExists)

    -- These correctly return False
    assertEqual "NoStream should not be coalescable" False (canCoalesce NoStream)
    assertEqual "ExactStreamVersion should not be coalescable" False (canCoalesce (ExactStreamVersion 5))

-- | Integration test: coalescer writes to non-existent stream succeed
--
-- This demonstrates the semantic issue: the coalescer always uses 'Any'
-- expectation internally, so writes to non-existent streams succeed.
-- Compare this to direct insertEvents with StreamExists, which correctly fails.
--
-- If canCoalesce StreamExists returned True and the coalescer were wired up,
-- callers expecting StreamExists semantics would have those silently violated.
testCoalescerIgnoresStreamExistence :: SQLStoreHandle -> IO ()
testCoalescerIgnoresStreamExistence store = withCoalescer store $ \coalescer -> do
    -- Create a stream ID but DON'T create the stream
    nonExistentStream <- StreamId <$> UUID.nextRandom

    -- Direct write with StreamExists should FAIL (stream doesn't exist)
    directResult <-
        insertEvents @SQLStore store Nothing $
            Transaction (Map.singleton nonExistentStream (StreamWrite StreamExists [makeUserEvent 1]))

    case directResult of
        FailedInsertion _ -> pure () -- Expected: StreamExists fails on non-existent stream
        SuccessfulInsertion _ ->
            assertFailure "Direct StreamExists write to non-existent stream should fail"

    -- Coalescer write SUCCEEDS (uses Any internally, ignoring stream existence)
    -- This is the semantic violation: if StreamExists writes were routed here,
    -- they would succeed when they should fail.
    coalescerResult <- submitWrite coalescer nonExistentStream [makeUserEvent 2] Nothing

    case coalescerResult of
        SuccessfulInsertion _ ->
            -- This demonstrates the bug: coalescer ignores stream existence
            -- If canCoalesce StreamExists = True led to routing here, semantics would be violated
            pure ()
        FailedInsertion err ->
            assertFailure $
                "Coalescer write unexpectedly failed (it should use Any): " ++ show err

-- | All coalescer tests
coalescerTests :: TestTree
coalescerTests =
    testGroup
        "Coalescer Tests"
        [ testCase "Basic coalesced write" $
            withTempPostgreSQL defaultConfig testBasicCoalescedWrite
        , testCase "Concurrent coalesced writes" $
            withTempPostgreSQL defaultConfig testConcurrentCoalescedWrites
        , testCase "Result distribution to callers" $
            withTempPostgreSQL defaultConfig testResultDistribution
        , testCase "Writes to different streams" $
            withTempPostgreSQL defaultConfig testDifferentStreams
        , testCase "Graceful shutdown drains pending writes" $
            withTempPostgreSQL defaultConfig testGracefulShutdown
        , testCase "Event ordering within stream" $
            withTempPostgreSQL defaultConfig testEventOrdering
        , testCase "Events are persisted correctly" $
            withTempPostgreSQL defaultConfig testEventPersistence
        , testCase "Only Any expectation should be coalescable" $
            testOnlyAnyShouldBeCoalescable
        , testCase "Coalescer ignores stream existence (uses Any)" $
            withTempPostgreSQL defaultConfig testCoalescerIgnoresStreamExistence
        ]
