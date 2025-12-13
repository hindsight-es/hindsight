{-# LANGUAGE TypeApplications #-}

{- |
Module      : Main
Description : Criterion benchmarks for Hindsight event stores
Copyright   : (c) 2025
License     : BSD3

Main entry point for benchmarking PostgreSQL, KurrentDB, and Memory backends.
Run with: cabal bench hindsight-bench
-}
module Main where

import Benchmark.Hindsight.Runner
import Benchmark.Hindsight.Scenarios
import Criterion.Types (Config (..))
import Hindsight.Store (EventStore, StoreConstraints)
import Hindsight.Store.KurrentDB (KurrentStore)
import Hindsight.Store.Memory (MemoryStore)
import Hindsight.Store.PostgreSQL (SQLStore)
import Test.KurrentDB.Tmp (PoolConfig (..), defaultPoolConfig, withPool)

main :: IO ()
main = do
    -- Use smaller pool for benchmarks (we only need 1-2 instances at a time)
    let poolConfig = defaultPoolConfig{poolSize = 2}

    withPool poolConfig $ \kurrentPool -> do
        -- Create runners
        pgRunner <- postgresRunner
        kdbRunner <- kurrentRunner kurrentPool
        memRunner <- memoryRunner

        -- Run benchmarks
        defaultMainWith benchConfig $
            -- Insertion benchmarks
            [ bgroup
                "insertion"
                [ envWithCleanup (setupEnv pgRunner) (cleanupEnv pgRunner) $
                    \ ~env -> bgroup "PostgreSQL" $ insertionBenchmarks @SQLStore env
                , envWithCleanup (setupEnv kdbRunner) (cleanupEnv kdbRunner) $
                    \ ~env -> bgroup "KurrentDB" $ insertionBenchmarks @KurrentStore env
                , envWithCleanup (setupEnv memRunner) (cleanupEnv memRunner) $
                    \ ~env -> bgroup "Memory" $ insertionBenchmarks @MemoryStore env
                ]
            , -- Read benchmarks (catch-up subscriptions)
              bgroup
                "read"
                [ envWithCleanup (setupReadEnv pgRunner) (cleanupEnv pgRunner . readEnvToBase) $
                    \ ~env -> bgroup "PostgreSQL" $ readBenchmarks @SQLStore env
                , envWithCleanup (setupReadEnv kdbRunner) (cleanupEnv kdbRunner . readEnvToBase) $
                    \ ~env -> bgroup "KurrentDB" $ readBenchmarks @KurrentStore env
                , envWithCleanup (setupReadEnv memRunner) (cleanupEnv memRunner . readEnvToBase) $
                    \ ~env -> bgroup "Memory" $ readBenchmarks @MemoryStore env
                ]
            , -- Contention benchmarks
              bgroup
                "contention"
                [ envWithCleanup (setupEnv pgRunner) (cleanupEnv pgRunner) $
                    \ ~env -> bgroup "PostgreSQL" $ contentionBenchmarks @SQLStore env
                , envWithCleanup (setupEnv kdbRunner) (cleanupEnv kdbRunner) $
                    \ ~env -> bgroup "KurrentDB" $ contentionBenchmarks @KurrentStore env
                , envWithCleanup (setupEnv memRunner) (cleanupEnv memRunner) $
                    \ ~env -> bgroup "Memory" $ contentionBenchmarks @MemoryStore env
                ]
            , -- Subscription benchmarks (live event latency)
              -- Note: Memory store may not have meaningful subscription semantics
              bgroup
                "subscription"
                [ envWithCleanup (setupEnv pgRunner) (cleanupEnv pgRunner) $
                    \ ~env -> bgroup "PostgreSQL" $ subscriptionBenchmarks @SQLStore env
                , envWithCleanup (setupEnv kdbRunner) (cleanupEnv kdbRunner) $
                    \ ~env -> bgroup "KurrentDB" $ subscriptionBenchmarks @KurrentStore env
                , envWithCleanup (setupEnv memRunner) (cleanupEnv memRunner) $
                    \ ~env -> bgroup "Memory" $ subscriptionBenchmarks @MemoryStore env
                ]
            ]

-- | Benchmark configuration
benchConfig :: Config
benchConfig =
    defaultConfig
        { reportFile = Just "benchmark-report.html"
        , csvFile = Just "benchmark-results.csv"
        }

-- | Setup read benchmark environment (with pre-populated data)
setupReadEnv ::
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkRunner backend ->
    IO (ReadEnv backend)
setupReadEnv runner = do
    baseEnv <- setupEnv runner
    prepareReadEnv baseEnv.handle

-- | Convert ReadEnv back to BenchmarkEnv for cleanup
readEnvToBase :: ReadEnv backend -> BenchmarkEnv backend
readEnvToBase readEnv = BenchmarkEnv{handle = readEnv.storeHandle}
