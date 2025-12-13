{-# LANGUAGE NoStrict #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.CoalescerContention
Description : Contention benchmarks with write coalescing
Copyright   : (c) 2025
License     : BSD3

Benchmarks comparing PostgreSQL event store performance with and without
write coalescing under high contention scenarios.
-}
module Benchmark.Hindsight.Scenarios.CoalescerContention (
    coalescerContentionBenchmarks,
    CoalescerEnv (..),
    setupCoalescerEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.Async (mapConcurrently)
import Control.DeepSeq (NFData (..))
import Control.Monad (void)
import Data.UUID.V4 qualified as UUID
import Hasql.Pool (Pool)
import Hindsight.Store
import Hindsight.Store.PostgreSQL (SQLStore, getPool)
import Hindsight.Store.PostgreSQL.Coalescer
import Hindsight.Store.PostgreSQL.Projections.Sync (emptySyncProjectionRegistry)
import Test.Hindsight.Examples (makeUserEvent)

-- | Environment for coalescer benchmarks
data CoalescerEnv = CoalescerEnv
    { ceStore :: !(BackendHandle SQLStore)
    , ceCoalescer :: !Coalescer
    , cePool :: !Pool
    }

instance NFData CoalescerEnv where
    rnf _ = ()

-- | Set up coalescer environment from a base PostgreSQL environment
setupCoalescerEnv :: BenchmarkEnv SQLStore -> IO CoalescerEnv
setupCoalescerEnv (BenchmarkEnv store) = do
    let pool = getPool store
    coalescer <- newCoalescer pool emptySyncProjectionRegistry defaultCoalescerConfig
    pure
        CoalescerEnv
            { ceStore = store
            , ceCoalescer = coalescer
            , cePool = pool
            }

-- | Clean up coalescer environment
cleanupCoalescerEnv :: CoalescerEnv -> IO ()
cleanupCoalescerEnv CoalescerEnv{ceCoalescer} =
    shutdownCoalescer ceCoalescer

-- | Coalescer contention benchmarks
-- Compares direct insertEvents (no coalescing) vs coalesced writes
coalescerContentionBenchmarks :: CoalescerEnv -> [Benchmark]
coalescerContentionBenchmarks ~env =
    [ bgroup
        "same stream (Any)"
        [ bench "10 writers - no coalescing" $
            whnfIO $
                benchmarkDirectWrites env 10
        , bench "10 writers - with coalescing" $
            whnfIO $
                benchmarkCoalescedWrites env 10
        , bench "50 writers - no coalescing" $
            whnfIO $
                benchmarkDirectWrites env 50
        , bench "50 writers - with coalescing" $
            whnfIO $
                benchmarkCoalescedWrites env 50
        ]
    , bgroup
        "different streams"
        [ bench "50 writers - no coalescing" $
            whnfIO $
                benchmarkDirectWritesDifferentStreams env 50
        , bench "50 writers - with coalescing" $
            whnfIO $
                benchmarkCoalescedWritesDifferentStreams env 50
        ]
    ]

-- | Benchmark direct writes (no coalescing) to same stream
benchmarkDirectWrites :: CoalescerEnv -> Int -> IO ()
benchmarkDirectWrites CoalescerEnv{ceStore} numWriters = do
    streamId <- StreamId <$> UUID.nextRandom
    -- Initialize stream
    void $
        insertEvents @SQLStore ceStore Nothing $
            singleEvent streamId NoStream (makeUserEvent 0)
    -- Concurrent writers
    void $
        mapConcurrently
            ( \i ->
                insertEvents @SQLStore ceStore Nothing $
                    singleEvent streamId Any (makeUserEvent i)
            )
            [1 .. numWriters]

-- | Benchmark coalesced writes to same stream
benchmarkCoalescedWrites :: CoalescerEnv -> Int -> IO ()
benchmarkCoalescedWrites CoalescerEnv{ceStore, ceCoalescer} numWriters = do
    streamId <- StreamId <$> UUID.nextRandom
    -- Initialize stream (direct, not coalesced)
    void $
        insertEvents @SQLStore ceStore Nothing $
            singleEvent streamId NoStream (makeUserEvent 0)
    -- Concurrent writers through coalescer
    void $
        mapConcurrently
            ( \i ->
                submitWrite
                    ceCoalescer
                    streamId
                    [makeUserEvent i]
                    Nothing
            )
            [1 .. numWriters]

-- | Benchmark direct writes to different streams
benchmarkDirectWritesDifferentStreams :: CoalescerEnv -> Int -> IO ()
benchmarkDirectWritesDifferentStreams CoalescerEnv{ceStore} numWriters = do
    streamIds <- mapM (const $ StreamId <$> UUID.nextRandom) [1 .. numWriters]
    void $
        mapConcurrently
            ( \(i, sid) ->
                insertEvents @SQLStore ceStore Nothing $
                    singleEvent sid NoStream (makeUserEvent i)
            )
            (zip [1 ..] streamIds)

-- | Benchmark coalesced writes to different streams
benchmarkCoalescedWritesDifferentStreams :: CoalescerEnv -> Int -> IO ()
benchmarkCoalescedWritesDifferentStreams CoalescerEnv{ceCoalescer} numWriters = do
    streamIds <- mapM (const $ StreamId <$> UUID.nextRandom) [1 .. numWriters]
    void $
        mapConcurrently
            ( \(i, sid) ->
                submitWrite
                    ceCoalescer
                    sid
                    [makeUserEvent i]
                    Nothing
            )
            (zip [1 ..] streamIds)
