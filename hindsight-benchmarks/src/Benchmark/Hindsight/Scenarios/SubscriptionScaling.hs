{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.SubscriptionScaling
Description : Subscription scaling benchmarks comparing backends
Copyright   : (c) 2025
License     : BSD3

Benchmarks for measuring how subscription performance scales with
concurrent subscribers. Compares PostgreSQL (LISTEN/NOTIFY + TChan broadcast)
vs KurrentDB (dedicated gRPC connections per subscriber) architectures.

Tests both same-stream fan-out (all subscribers watching one stream) and
all-streams global feed patterns at 10, 50, and 100 subscriber scale points.
-}
module Benchmark.Hindsight.Scenarios.SubscriptionScaling (
    -- * Benchmarks
    subscriptionScalingBenchmarks,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (forConcurrently_)
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (forM, forM_, replicateM, void, when)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

--------------------------------------------------------------------------------
-- Configuration
--------------------------------------------------------------------------------

-- | Number of events to send per benchmark iteration.
-- 50 events provides enough data for meaningful statistics without
-- excessively long benchmark runs.
eventsPerIteration :: Int
eventsPerIteration = 50

--------------------------------------------------------------------------------
-- Core Types
--------------------------------------------------------------------------------

-- | State tracked per subscriber for synchronization and metrics.
data SubscriberState = SubscriberState
    { ssReceivedCount :: !(IORef Int)
    -- ^ Count of events received
    , ssReadySignal :: !(MVar ())
    -- ^ Signaled when subscription is active
    , ssDoneSignal :: !(MVar ())
    -- ^ Signaled when all expected events received
    }

instance NFData SubscriberState where
    rnf _ = ()

--------------------------------------------------------------------------------
-- Benchmarks
--------------------------------------------------------------------------------

-- | Subscription scaling benchmark scenarios.
-- Tests how subscription performance degrades (or scales) with concurrent subscribers.
subscriptionScalingBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkEnv backend ->
    [Benchmark]
subscriptionScalingBenchmarks ~(BenchmarkEnv store) =
    [ bgroup
        "same-stream"
        [ bench "10 subscribers (50 events)" $
            whnfIO $
                measureSameStreamScaling @backend store 10 eventsPerIteration
        , bench "50 subscribers (50 events)" $
            whnfIO $
                measureSameStreamScaling @backend store 50 eventsPerIteration
        , bench "100 subscribers (50 events)" $
            whnfIO $
                measureSameStreamScaling @backend store 100 eventsPerIteration
        ]
    , bgroup
        "all-streams"
        [ bench "10 subscribers (50 events)" $
            whnfIO $
                measureAllStreamsScaling @backend store 10 eventsPerIteration
        , bench "50 subscribers (50 events)" $
            whnfIO $
                measureAllStreamsScaling @backend store 50 eventsPerIteration
        , bench "100 subscribers (50 events)" $
            whnfIO $
                measureAllStreamsScaling @backend store 100 eventsPerIteration
        ]
    ]

--------------------------------------------------------------------------------
-- Same-Stream Scaling (Fan-out)
--------------------------------------------------------------------------------

-- | Measure scaling with N subscribers all watching the same stream.
-- This tests the notification broadcast efficiency:
-- - PostgreSQL: TChan broadcast + N independent DB polls
-- - KurrentDB: N independent gRPC streams from server
measureSameStreamScaling ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    Int ->
    Int ->
    IO ()
measureSameStreamScaling store subscriberCount eventCount = do
    -- Create fresh stream for this iteration
    streamId <- StreamId <$> UUID.nextRandom

    -- Initialize stream with seed event (required for subscription to attach)
    void $
        insertEvents @backend store Nothing $
            singleEvent streamId NoStream (makeUserEvent 0)

    -- Create subscriber states
    subscriberStates <- replicateM subscriberCount mkSubscriberState

    -- Spawn all subscribers
    subHandles <- forM subscriberStates $ \state ->
        spawnSameStreamSubscriber @backend store streamId state eventCount

    -- Wait for ALL subscribers to signal ready
    forM_ subscriberStates $ \state ->
        takeMVar state.ssReadySignal

    -- Small delay to ensure subscriptions are fully active
    threadDelay 5000 -- 5ms

    -- Insert events
    forM_ [1 .. eventCount] $ \i ->
        void $
            insertEvents @backend store Nothing $
                singleEvent streamId Any (makeUserEvent i)

    -- Wait for ALL subscribers to complete
    forM_ subscriberStates $ \state ->
        takeMVar state.ssDoneSignal

    -- Cancel all subscriptions
    forM_ subHandles $ \h -> h.cancel

-- | Spawn a subscriber watching a single stream.
spawnSameStreamSubscriber ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    SubscriberState ->
    Int ->
    IO SubscriptionHandle
spawnSameStreamSubscriber store streamId state expectedCount = do
    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        -- +1 to account for seed event created during stream initialization
        totalExpected = expectedCount + 1

        handler _ = do
            n <- atomicModifyIORef' state.ssReceivedCount (\x -> (x + 1, x + 1))
            when (n >= totalExpected) $
                void $
                    tryPutMVar state.ssDoneSignal ()
            if n >= totalExpected
                then pure Stop
                else pure Continue

        matcher = match "user_created" handler :? MatchEnd

    -- Subscribe and signal ready
    subHandle <- subscribe @backend store matcher selector
    putMVar state.ssReadySignal ()

    pure subHandle

--------------------------------------------------------------------------------
-- All-Streams Scaling (Global Feed)
--------------------------------------------------------------------------------

-- | Measure scaling with N subscribers all watching the global event feed.
-- Events are inserted into different streams to simulate realistic workload.
measureAllStreamsScaling ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    Int ->
    Int ->
    IO ()
measureAllStreamsScaling store subscriberCount eventCount = do
    -- Create subscriber states
    subscriberStates <- replicateM subscriberCount mkSubscriberState

    -- Spawn all subscribers watching AllStreams
    subHandles <- forM subscriberStates $ \state ->
        spawnAllStreamsSubscriber @backend store state eventCount

    -- Wait for ALL subscribers to signal ready
    forM_ subscriberStates $ \state ->
        takeMVar state.ssReadySignal

    -- Small delay to ensure subscriptions are fully active
    threadDelay 5000 -- 5ms

    -- Insert events into different streams (simulates realistic workload)
    -- Use 10 different streams to spread the load
    streamIds <- replicateM 10 (StreamId <$> UUID.nextRandom)

    forConcurrently_ (zip [1 .. eventCount] (cycle streamIds)) $ \(i, streamId) ->
        void $
            insertEvents @backend store Nothing $
                singleEvent streamId Any (makeUserEvent i)

    -- Wait for ALL subscribers to complete
    forM_ subscriberStates $ \state ->
        takeMVar state.ssDoneSignal

    -- Cancel all subscriptions
    forM_ subHandles $ \h -> h.cancel

-- | Spawn a subscriber watching the global event feed.
spawnAllStreamsSubscriber ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    SubscriberState ->
    Int ->
    IO SubscriptionHandle
spawnAllStreamsSubscriber store state expectedCount = do
    let selector =
            EventSelector
                { streamId = AllStreams
                , startupPosition = FromBeginning
                }

        handler _ = do
            n <- atomicModifyIORef' state.ssReceivedCount (\x -> (x + 1, x + 1))
            when (n >= expectedCount) $
                void $
                    tryPutMVar state.ssDoneSignal ()
            if n >= expectedCount
                then pure Stop
                else pure Continue

        matcher = match "user_created" handler :? MatchEnd

    -- Subscribe and signal ready
    subHandle <- subscribe @backend store matcher selector
    putMVar state.ssReadySignal ()

    pure subHandle

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

-- | Create a fresh subscriber state.
mkSubscriberState :: IO SubscriberState
mkSubscriberState =
    SubscriberState
        <$> newIORef 0
        <*> newEmptyMVar
        <*> newEmptyMVar
