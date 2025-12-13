{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RankNTypes #-}

{- |
Module      : Benchmark.Hindsight.Runner
Description : Benchmark runner infrastructure for event store backends
Copyright   : (c) 2025
License     : BSD3

Core infrastructure for running criterion benchmarks against different
event store backends. Uses criterion's 'envWithCleanup' to exclude setup
time from measurements.
-}
module Benchmark.Hindsight.Runner (
    -- * Core Types
    BenchmarkRunner (..),
    BenchmarkEnv (..),

    -- * Backend Runners
    postgresRunner,
    kurrentRunner,
    memoryRunner,

    -- * Re-exports
    module Criterion.Main,
) where

import Control.DeepSeq (NFData (..))
import Criterion.Main
import Data.IORef
import Database.Postgres.Temp qualified as Temp
import Hasql.Pool qualified as Pool
import Hindsight.Store (BackendHandle)
import Hindsight.Store.KurrentDB (KurrentConfig (..), KurrentStore, newKurrentStore, shutdownKurrentStore)
import Hindsight.Store.Memory (MemoryStore, newMemoryStore)
import Hindsight.Store.PostgreSQL (SQLStore, createSQLSchema, getPool, newSQLStore, shutdownSQLStore)
import Test.KurrentDB.Tmp (Instance (..), KurrentDBConfig (..), Pool, acquireInstance, releaseInstance)

-- | Environment that is set up before benchmark iterations.
-- The handle is kept alive across all iterations, excluding setup time.
data BenchmarkEnv backend = BenchmarkEnv
    { handle :: BackendHandle backend
    }

-- | NFData instance required by criterion's env function.
-- We use a trivial instance since we don't need to force the handle to NF
-- (it's an opaque resource handle).
instance NFData (BenchmarkEnv backend) where
    rnf _ = ()

-- | Runner that provides setup/cleanup for a backend.
-- Used with criterion's 'envWithCleanup' to exclude setup time.
data BenchmarkRunner backend = BenchmarkRunner
    { setupEnv :: IO (BenchmarkEnv backend)
    -- ^ Create benchmark environment (database started, store initialized).
    -- This is called ONCE before all benchmark iterations.
    , cleanupEnv :: BenchmarkEnv backend -> IO ()
    -- ^ Clean up benchmark environment.
    -- Called after all iterations complete.
    }

--------------------------------------------------------------------------------
-- PostgreSQL Runner
--------------------------------------------------------------------------------

-- | Create a PostgreSQL benchmark runner.
-- Uses tmp-postgres to start a temporary database, excluded from measurements.
postgresRunner :: IO (BenchmarkRunner SQLStore)
postgresRunner = do
    -- IORef to hold the database handle across setup/cleanup
    dbRef <- newIORef Nothing
    storeRef <- newIORef Nothing

    pure $
        BenchmarkRunner
            { setupEnv = do
                -- Configure temp database with minimal logging
                let config =
                        Temp.defaultConfig
                            <> mempty
                                { Temp.postgresConfigFile =
                                    [ ("log_min_messages", "FATAL")
                                    , ("log_min_error_statement", "FATAL")
                                    , ("client_min_messages", "ERROR")
                                    ]
                                }

                -- Start the temporary database (non-bracket style)
                result <- Temp.startConfig config
                case result of
                    Left err -> error $ "Failed to start temp PostgreSQL: " ++ show err
                    Right db -> do
                        writeIORef dbRef (Just db)

                        let connStr = Temp.toConnectionString db
                        store <- newSQLStore connStr

                        -- Initialize schema
                        Pool.use (getPool store) createSQLSchema >>= \case
                            Left err -> error $ "Failed to initialize schema: " ++ show err
                            Right () -> pure ()

                        writeIORef storeRef (Just store)
                        pure $ BenchmarkEnv{handle = store}
            , cleanupEnv = \_ -> do
                -- Clean up store
                readIORef storeRef >>= \case
                    Just store -> do
                        shutdownSQLStore store
                        Pool.release (getPool store)
                    Nothing -> pure ()

                -- Stop database
                readIORef dbRef >>= \case
                    Just db -> Temp.stop db
                    Nothing -> pure ()
            }

--------------------------------------------------------------------------------
-- KurrentDB Runner
--------------------------------------------------------------------------------

-- | Create a KurrentDB benchmark runner using a pool.
-- Acquires an instance from the pool, excluded from measurements.
kurrentRunner :: Pool -> IO (BenchmarkRunner KurrentStore)
kurrentRunner pool = do
    instanceRef <- newIORef Nothing
    storeRef <- newIORef Nothing

    pure $
        BenchmarkRunner
            { setupEnv = do
                -- Acquire instance from pool (fast - reuses containers)
                inst <- acquireInstance pool
                writeIORef instanceRef (Just inst)

                let tmpConfig = inst.config
                    storeConfig =
                        KurrentConfig
                            { host = tmpConfig.host
                            , port = tmpConfig.port
                            , secure = False
                            }
                store <- newKurrentStore storeConfig
                writeIORef storeRef (Just store)

                pure $ BenchmarkEnv{handle = store}
            , cleanupEnv = \_ -> do
                -- Clean up store
                readIORef storeRef >>= \case
                    Just store -> shutdownKurrentStore store
                    Nothing -> pure ()

                -- Release instance back to pool (triggers async restart)
                readIORef instanceRef >>= \case
                    Just inst -> releaseInstance pool inst
                    Nothing -> pure ()
            }

--------------------------------------------------------------------------------
-- Memory Runner
--------------------------------------------------------------------------------

-- | Create a Memory store benchmark runner.
-- Trivial setup - just creates in-memory store.
memoryRunner :: IO (BenchmarkRunner MemoryStore)
memoryRunner =
    pure $
        BenchmarkRunner
            { setupEnv = do
                store <- newMemoryStore
                pure $ BenchmarkEnv{handle = store}
            , cleanupEnv = \_ -> pure () -- No cleanup needed
            }
