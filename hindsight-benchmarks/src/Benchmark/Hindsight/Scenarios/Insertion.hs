{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Insertion
Description : Event insertion benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for event insertion operations across all backends.
Tests single events, batch inserts, and multi-stream atomic operations.
-}
module Benchmark.Hindsight.Scenarios.Insertion (
    insertionBenchmarks,
) where

import Benchmark.Hindsight.Runner
import Control.Monad (replicateM)
import Data.Map.Strict qualified as Map
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Insertion benchmark scenarios.
-- All benchmarks use fresh stream IDs to avoid version conflicts.
insertionBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkEnv backend ->
    [Benchmark]
insertionBenchmarks ~(BenchmarkEnv store) =
    [ bench "single event, new stream" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            insertEvents @backend store Nothing $
                singleEvent streamId NoStream (makeUserEvent 1)
    , bench "single event, append (Any)" $
        whnfIO $ do
            -- Create stream first, then append
            streamId <- StreamId <$> UUID.nextRandom
            _ <-
                insertEvents @backend store Nothing $
                    singleEvent streamId NoStream (makeUserEvent 0)
            insertEvents @backend store Nothing $
                singleEvent streamId Any (makeUserEvent 1)
    , bench "10 events, single stream" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            let events = map makeUserEvent [1 .. 10]
            insertEvents @backend store Nothing $
                multiEvent streamId NoStream events
    , bench "100 events, single stream" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            let events = map makeUserEvent [1 .. 100]
            insertEvents @backend store Nothing $
                multiEvent streamId NoStream events
    , bench "10 streams, 1 event each (atomic)" $
        whnfIO $ do
            streamIds <- replicateM 10 (StreamId <$> UUID.nextRandom)
            let writes =
                    Map.fromList
                        [ (sid, StreamWrite NoStream [makeUserEvent i])
                        | (i, sid) <- zip [1 ..] streamIds
                        ]
            insertEvents @backend store Nothing $ Transaction writes
    , bench "10 streams, 10 events each (atomic)" $
        whnfIO $ do
            streamIds <- replicateM 10 (StreamId <$> UUID.nextRandom)
            let events = map makeUserEvent [1 .. 10]
                writes =
                    Map.fromList
                        [ (sid, StreamWrite NoStream events)
                        | sid <- streamIds
                        ]
            insertEvents @backend store Nothing $ Transaction writes
    ]
