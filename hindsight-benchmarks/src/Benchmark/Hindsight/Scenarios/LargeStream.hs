{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.LargeStream
Description : Large stream replay benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for reading events from large streams.
Tests aggregate rehydration performance at realistic scale.
-}
module Benchmark.Hindsight.Scenarios.LargeStream (
    largeStreamBenchmarks,
    LargeStreamEnv (..),
    prepareLargeStreamEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Environment for large stream benchmarks with pre-populated data.
data LargeStreamEnv backend = LargeStreamEnv
    { storeHandle :: BackendHandle backend
    , stream1K :: StreamId
    -- ^ Stream with 1,000 events
    , stream5K :: StreamId
    -- ^ Stream with 5,000 events
    , stream10K :: StreamId
    -- ^ Stream with 10,000 events
    }

instance NFData (LargeStreamEnv backend) where
    rnf _ = ()

-- | Prepare the large stream benchmark environment by pre-populating events.
-- This runs ONCE before all large stream benchmarks.
prepareLargeStreamEnv ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    IO (LargeStreamEnv backend)
prepareLargeStreamEnv store = do
    -- Create stream with 1,000 events (in batches of 100)
    stream1K' <- StreamId <$> UUID.nextRandom
    populateStream @backend store stream1K' 1000

    -- Create stream with 5,000 events
    stream5K' <- StreamId <$> UUID.nextRandom
    populateStream @backend store stream5K' 5000

    -- Create stream with 10,000 events
    stream10K' <- StreamId <$> UUID.nextRandom
    populateStream @backend store stream10K' 10000

    pure $
        LargeStreamEnv
            { storeHandle = store
            , stream1K = stream1K'
            , stream5K = stream5K'
            , stream10K = stream10K'
            }

-- | Populate a stream with N events in batches to avoid huge transactions.
populateStream ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
populateStream store streamId totalEvents = do
    let batchSize = 100
        batches = totalEvents `div` batchSize
        remainder = totalEvents `mod` batchSize

    -- First batch creates the stream
    void $
        insertEvents @backend store Nothing $
            multiEvent streamId NoStream (map makeUserEvent [1 .. batchSize])

    -- Subsequent batches append
    let insertBatch startIdx = do
            let events = map makeUserEvent [startIdx .. startIdx + batchSize - 1]
            void $
                insertEvents @backend store Nothing $
                    multiEvent streamId Any events

    mapM_ (\i -> insertBatch (i * batchSize + 1)) [1 .. batches - 1]

    -- Handle remainder if any
    if remainder > 0
        then do
            let startIdx = batches * batchSize + 1
                events = map makeUserEvent [startIdx .. startIdx + remainder - 1]
            void $
                insertEvents @backend store Nothing $
                    multiEvent streamId Any events
        else pure ()

-- | Large stream read benchmark scenarios.
largeStreamBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    LargeStreamEnv backend ->
    [Benchmark]
largeStreamBenchmarks ~env =
    [ bench "read stream (1,000 events)" $
        whnfIO $
            readAllEvents @backend env.storeHandle env.stream1K 1000
    , bench "read stream (5,000 events)" $
        whnfIO $
            readAllEvents @backend env.storeHandle env.stream5K 5000
    , bench "read stream (10,000 events)" $
        whnfIO $
            readAllEvents @backend env.storeHandle env.stream10K 10000
    ]

-- | Read all events from a single stream using catch-up subscription.
readAllEvents ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readAllEvents store streamId expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        handler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        matcher = match "user_created" handler :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel
