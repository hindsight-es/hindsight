{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Contention
Description : High-contention event insertion benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for concurrent event insertion scenarios.
Tests optimistic concurrency under high contention.
-}
module Benchmark.Hindsight.Scenarios.Contention (
    contentionBenchmarks,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.Async (mapConcurrently)
import Control.Monad (replicateM, void)
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Contention benchmark scenarios.
-- Tests concurrent writers with different version expectations.
contentionBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkEnv backend ->
    [Benchmark]
contentionBenchmarks ~(BenchmarkEnv store) =
    [ bench "10 concurrent writers, same stream (Any)" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            -- Initialize stream
            void $
                insertEvents @backend store Nothing $
                    singleEvent streamId NoStream (makeUserEvent 0)
            -- Concurrent writers with Any expectation
            void $
                mapConcurrently
                    ( \i ->
                        insertEvents @backend store Nothing $
                            singleEvent streamId Any (makeUserEvent i)
                    )
                    [1 .. 10]
    , bench "50 concurrent writers, same stream (Any)" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            void $
                insertEvents @backend store Nothing $
                    singleEvent streamId NoStream (makeUserEvent 0)
            void $
                mapConcurrently
                    ( \i ->
                        insertEvents @backend store Nothing $
                            singleEvent streamId Any (makeUserEvent i)
                    )
                    [1 .. 50]
    , bench "10 concurrent writers, different streams" $
        whnfIO $ do
            streamIds <- replicateM 10 (StreamId <$> UUID.nextRandom)
            void $
                mapConcurrently
                    ( \(i, sid) ->
                        insertEvents @backend store Nothing $
                            singleEvent sid NoStream (makeUserEvent i)
                    )
                    (zip [1 ..] streamIds)
    , bench "50 concurrent writers, different streams" $
        whnfIO $ do
            streamIds <- replicateM 50 (StreamId <$> UUID.nextRandom)
            void $
                mapConcurrently
                    ( \(i, sid) ->
                        insertEvents @backend store Nothing $
                            singleEvent sid NoStream (makeUserEvent i)
                    )
                    (zip [1 ..] streamIds)
    , bench "optimistic conflict (10 writers, ExactVersion)" $
        whnfIO $ do
            streamId <- StreamId <$> UUID.nextRandom
            -- Initialize and capture cursor
            result <-
                insertEvents @backend store Nothing $
                    singleEvent streamId NoStream (makeUserEvent 0)
            case result of
                SuccessfulInsertion success -> do
                    let cursor = success.finalCursor
                    -- All writers try same ExactVersion - 1 succeeds, 9 fail
                    void $
                        mapConcurrently
                            ( \i ->
                                insertEvents @backend store Nothing $
                                    singleEvent streamId (ExactVersion cursor) (makeUserEvent i)
                            )
                            [1 .. 10]
                FailedInsertion _ ->
                    pure () -- Benchmark will still measure this path
    ]
