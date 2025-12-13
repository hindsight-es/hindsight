{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Subscription
Description : Live event subscription benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for live event subscription latency.
Measures the time from event insertion to handler invocation.
-}
module Benchmark.Hindsight.Scenarios.Subscription (
    subscriptionBenchmarks,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar
import Control.Monad (forM_, void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Subscription benchmark scenarios.
-- Tests live event notification latency.
subscriptionBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkEnv backend ->
    [Benchmark]
subscriptionBenchmarks ~(BenchmarkEnv store) =
    [ bench "live event latency (single event)" $
        whnfIO $
            measureLiveLatency @backend store 1
    , bench "live event latency (10 events)" $
        whnfIO $
            measureLiveLatency @backend store 10
    , bench "live event throughput (100 events)" $
        whnfIO $
            measureLiveLatency @backend store 100
    ]

-- | Measure live event delivery latency.
-- Starts a subscription, inserts events, waits for all to be received.
measureLiveLatency ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    Int ->
    IO ()
measureLiveLatency store eventCount = do
    streamId <- StreamId <$> UUID.nextRandom
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        handler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= eventCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        matcher = match "user_created" handler :? MatchEnd

    -- Start subscription first
    subHandle <- subscribe @backend store matcher selector

    -- Small delay to ensure subscription is active
    threadDelay 1000

    -- Insert events
    forM_ [1 .. eventCount] $ \i ->
        void $
            insertEvents @backend store Nothing $
                singleEvent streamId (if i == 1 then NoStream else Any) (makeUserEvent i)

    -- Wait for all events to be received
    takeMVar done
    subHandle.cancel
