{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Read
Description : Event reading (catch-up subscription) benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for reading events via catch-up subscriptions.
Tests throughput of consuming events from the beginning of streams.
-}
module Benchmark.Hindsight.Scenarios.Read (
    readBenchmarks,
    ReadEnv (..),
    prepareReadEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (forM_, replicateM, void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Environment for read benchmarks with pre-populated data.
data ReadEnv backend = ReadEnv
    { storeHandle :: BackendHandle backend
    , stream10Events :: StreamId
    -- ^ Stream with 10 events
    , stream100Events :: StreamId
    -- ^ Stream with 100 events
    , multipleStreams :: [StreamId]
    -- ^ 10 streams with 10 events each
    }

instance NFData (ReadEnv backend) where
    rnf _ = ()

-- | Prepare the read benchmark environment by pre-populating events.
-- This runs ONCE before all read benchmarks.
prepareReadEnv ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    IO (ReadEnv backend)
prepareReadEnv store = do
    -- Create stream with 10 events
    stream10 <- StreamId <$> UUID.nextRandom
    void $
        insertEvents @backend store Nothing $
            multiEvent stream10 NoStream (map makeUserEvent [1 .. 10])

    -- Create stream with 100 events
    stream100 <- StreamId <$> UUID.nextRandom
    void $
        insertEvents @backend store Nothing $
            multiEvent stream100 NoStream (map makeUserEvent [1 .. 100])

    -- Create 10 streams with 10 events each
    multiStreams <- replicateM 10 (StreamId <$> UUID.nextRandom)
    forM_ (zip [1 ..] multiStreams) $ \(i, sid) -> do
        let baseIdx = i * 10
        void $
            insertEvents @backend store Nothing $
                multiEvent sid NoStream (map makeUserEvent [baseIdx .. baseIdx + 9])

    pure $
        ReadEnv
            { storeHandle = store
            , stream10Events = stream10
            , stream100Events = stream100
            , multipleStreams = multiStreams
            }

-- | Read benchmark scenarios using catch-up subscriptions.
readBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    ReadEnv backend ->
    [Benchmark]
readBenchmarks ~readEnv =
    [ bench "read stream (10 events)" $
        whnfIO $
            readAllEvents @backend readEnv.storeHandle readEnv.stream10Events 10
    , bench "read stream (100 events)" $
        whnfIO $
            readAllEvents @backend readEnv.storeHandle readEnv.stream100Events 100
    , bench "read all streams (100 events total)" $
        whnfIO $
            readAllStreams @backend readEnv.storeHandle 100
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

-- | Read events from all streams (global subscription).
readAllStreams ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    Int ->
    IO ()
readAllStreams store expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = AllStreams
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
