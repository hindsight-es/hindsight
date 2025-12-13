{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Filtering
Description : Server-side event type filtering benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for server-side event type filtering.
Compares reading with selective filtering vs reading all event types.
-}
module Benchmark.Hindsight.Scenarios.Filtering (
    filteringBenchmarks,
    FilteringEnv (..),
    prepareFilteringEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (forM_, void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (Tombstone, makeUserEvent, makeTombstone)

-- | Environment for filtering benchmarks with mixed event type stream.
data FilteringEnv backend = FilteringEnv
    { storeHandle :: BackendHandle backend
    , mixedStream :: StreamId
    -- ^ Stream with 1000 events: 100 user_created + 900 tombstone
    }

instance NFData (FilteringEnv backend) where
    rnf _ = ()

-- | Prepare the filtering benchmark environment.
-- Creates a stream with mixed event types: 10% user_created, 90% tombstone
prepareFilteringEnv ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    IO (FilteringEnv backend)
prepareFilteringEnv store = do
    streamId <- StreamId <$> UUID.nextRandom

    -- Insert mixed events in batches
    -- Pattern: 1 user_created followed by 9 tombstones, repeated 100 times
    let batchSize = 10

    forM_ [0 .. 99] $ \batchNum -> do
        let userEvent = makeUserEvent (batchNum + 1)
            tombstones = replicate 9 makeTombstone
            events = userEvent : tombstones
            expectation = if batchNum == 0 then NoStream else Any

        void $
            insertEvents @backend store Nothing $
                multiEvent streamId expectation events

    pure $
        FilteringEnv
            { storeHandle = store
            , mixedStream = streamId
            }

-- | Filtering benchmark scenarios.
filteringBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    FilteringEnv backend ->
    [Benchmark]
filteringBenchmarks ~env =
    [ bench "read all 1000 events (match both types)" $
        whnfIO $
            readAllEventTypes @backend env.storeHandle env.mixedStream 1000
    , bench "read 100 user_created (filter, skip 900 tombstones)" $
        whnfIO $
            readFilteredEvents @backend env.storeHandle env.mixedStream 100
    ]

-- | Read all events by matching both event types.
-- This forces all events to be transferred and deserialized.
readAllEventTypes ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readAllEventTypes store streamId expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        userHandler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        tombstoneHandler :: EventEnvelope Tombstone backend -> IO SubscriptionResult
        tombstoneHandler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        -- Match both event types - all 1000 events transferred
        matcher =
            match "user_created" userHandler
                :? match "tombstone" tombstoneHandler
                :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel

-- | Read only user_created events, filtering out tombstones server-side.
-- Server-side filtering should skip transferring the 900 tombstone events.
readFilteredEvents ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readFilteredEvents store streamId expectedCount = do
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

        -- Only match user_created - server filters out tombstones
        matcher = match "user_created" handler :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel
