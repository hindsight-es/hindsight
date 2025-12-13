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
import Benchmark.Hindsight.Scenarios.CoalescerContention (CoalescerEnv (..))
import Benchmark.Hindsight.Scenarios.CoalescerContention qualified as Coalescer
import Criterion.Types (Config (..))
import Hindsight.Store (EventStore, StoreConstraints)
import Hindsight.Store.KurrentDB (KurrentStore)
import Hindsight.Store.Memory (MemoryStore)
import Hindsight.Store.PostgreSQL (SQLStore)
import Hindsight.Store.PostgreSQL.Coalescer (shutdownCoalescer)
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
            , -- Coalescer contention benchmarks (PostgreSQL only)
              -- Compares performance with and without write coalescing
              bgroup
                "coalescer-contention"
                [ envWithCleanup (setupCoalescerEnvWith pgRunner) (cleanupCoalescerEnvWith pgRunner) $
                    \ ~coalescerEnv -> bgroup "PostgreSQL" $ coalescerContentionBenchmarks coalescerEnv
                ]
            , -- Large stream replay benchmarks
              bgroup
                "large-stream"
                [ envWithCleanup (setupLargeStreamEnv pgRunner) (cleanupEnv pgRunner . largeStreamEnvToBase) $
                    \ ~env -> bgroup "PostgreSQL" $ largeStreamBenchmarks @SQLStore env
                , envWithCleanup (setupLargeStreamEnv kdbRunner) (cleanupEnv kdbRunner . largeStreamEnvToBase) $
                    \ ~env -> bgroup "KurrentDB" $ largeStreamBenchmarks @KurrentStore env
                , envWithCleanup (setupLargeStreamEnv memRunner) (cleanupEnv memRunner . largeStreamEnvToBase) $
                    \ ~env -> bgroup "Memory" $ largeStreamBenchmarks @MemoryStore env
                ]
            , -- Resume (FromPosition) benchmarks
              bgroup
                "resume"
                [ envWithCleanup (setupResumeEnv pgRunner) (cleanupEnv pgRunner . resumeEnvToBase) $
                    \ ~env -> bgroup "PostgreSQL" $ resumeBenchmarks @SQLStore env
                , envWithCleanup (setupResumeEnv kdbRunner) (cleanupEnv kdbRunner . resumeEnvToBase) $
                    \ ~env -> bgroup "KurrentDB" $ resumeBenchmarks @KurrentStore env
                , envWithCleanup (setupResumeEnv memRunner) (cleanupEnv memRunner . resumeEnvToBase) $
                    \ ~env -> bgroup "Memory" $ resumeBenchmarks @MemoryStore env
                ]
            , -- Payload size benchmarks
              bgroup
                "payload-size"
                [ envWithCleanup (setupPayloadSizeEnv pgRunner) (cleanupEnv pgRunner . payloadSizeEnvToBase) $
                    \ ~env -> bgroup "PostgreSQL" $ payloadSizeBenchmarks @SQLStore env
                , envWithCleanup (setupPayloadSizeEnv kdbRunner) (cleanupEnv kdbRunner . payloadSizeEnvToBase) $
                    \ ~env -> bgroup "KurrentDB" $ payloadSizeBenchmarks @KurrentStore env
                , envWithCleanup (setupPayloadSizeEnv memRunner) (cleanupEnv memRunner . payloadSizeEnvToBase) $
                    \ ~env -> bgroup "Memory" $ payloadSizeBenchmarks @MemoryStore env
                ]
            , -- Server-side filtering benchmarks
              bgroup
                "filtering"
                [ envWithCleanup (setupFilteringEnv pgRunner) (cleanupEnv pgRunner . filteringEnvToBase) $
                    \ ~env -> bgroup "PostgreSQL" $ filteringBenchmarks @SQLStore env
                , envWithCleanup (setupFilteringEnv kdbRunner) (cleanupEnv kdbRunner . filteringEnvToBase) $
                    \ ~env -> bgroup "KurrentDB" $ filteringBenchmarks @KurrentStore env
                , envWithCleanup (setupFilteringEnv memRunner) (cleanupEnv memRunner . filteringEnvToBase) $
                    \ ~env -> bgroup "Memory" $ filteringBenchmarks @MemoryStore env
                ]
            , -- Subscription scaling benchmarks (PostgreSQL vs KurrentDB only)
              -- Tests how subscription performance scales with concurrent subscribers
              -- Memory store excluded - STM-based subscriptions not meaningful for comparison
              bgroup
                "subscription-scaling"
                [ envWithCleanup (setupEnv pgRunner) (cleanupEnv pgRunner) $
                    \ ~env -> bgroup "PostgreSQL" $ subscriptionScalingBenchmarks @SQLStore env
                , envWithCleanup (setupEnv kdbRunner) (cleanupEnv kdbRunner) $
                    \ ~env -> bgroup "KurrentDB" $ subscriptionScalingBenchmarks @KurrentStore env
                ]
            ]

-- | Setup coalescer environment from PostgreSQL runner
setupCoalescerEnvWith :: BenchmarkRunner SQLStore -> IO CoalescerEnv
setupCoalescerEnvWith runner = do
    baseEnv <- setupEnv runner
    Coalescer.setupCoalescerEnv baseEnv

-- | Cleanup coalescer environment (shuts down coalescer AND underlying store)
cleanupCoalescerEnvWith :: BenchmarkRunner SQLStore -> CoalescerEnv -> IO ()
cleanupCoalescerEnvWith runner coalescerEnv = do
    -- First shutdown coalescer
    shutdownCoalescer coalescerEnv.ceCoalescer
    -- Then cleanup the underlying PostgreSQL store
    cleanupEnv runner $ BenchmarkEnv{handle = coalescerEnv.ceStore}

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

-- | Setup large stream benchmark environment
setupLargeStreamEnv ::
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkRunner backend ->
    IO (LargeStreamEnv backend)
setupLargeStreamEnv runner = do
    baseEnv <- setupEnv runner
    prepareLargeStreamEnv baseEnv.handle

-- | Convert LargeStreamEnv back to BenchmarkEnv for cleanup
largeStreamEnvToBase :: LargeStreamEnv backend -> BenchmarkEnv backend
largeStreamEnvToBase env = BenchmarkEnv{handle = env.storeHandle}

-- | Setup resume benchmark environment
setupResumeEnv ::
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkRunner backend ->
    IO (ResumeEnv backend)
setupResumeEnv runner = do
    baseEnv <- setupEnv runner
    prepareResumeEnv baseEnv.handle

-- | Convert ResumeEnv back to BenchmarkEnv for cleanup
resumeEnvToBase :: ResumeEnv backend -> BenchmarkEnv backend
resumeEnvToBase env = BenchmarkEnv{handle = env.storeHandle}

-- | Setup payload size benchmark environment
setupPayloadSizeEnv ::
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkRunner backend ->
    IO (PayloadSizeEnv backend)
setupPayloadSizeEnv runner = do
    baseEnv <- setupEnv runner
    preparePayloadSizeEnv baseEnv.handle

-- | Convert PayloadSizeEnv back to BenchmarkEnv for cleanup
payloadSizeEnvToBase :: PayloadSizeEnv backend -> BenchmarkEnv backend
payloadSizeEnvToBase env = BenchmarkEnv{handle = env.storeHandle}

-- | Setup filtering benchmark environment
setupFilteringEnv ::
    (EventStore backend, StoreConstraints backend IO) =>
    BenchmarkRunner backend ->
    IO (FilteringEnv backend)
setupFilteringEnv runner = do
    baseEnv <- setupEnv runner
    prepareFilteringEnv baseEnv.handle

-- | Convert FilteringEnv back to BenchmarkEnv for cleanup
filteringEnvToBase :: FilteringEnv backend -> BenchmarkEnv backend
filteringEnvToBase env = BenchmarkEnv{handle = env.storeHandle}
