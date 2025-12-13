{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.Resume
Description : FromPosition resume benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for resuming reads from a specific cursor position.
Tests projection checkpoint restart efficiency.
-}
module Benchmark.Hindsight.Scenarios.Resume (
    resumeBenchmarks,
    ResumeEnv (..),
    prepareResumeEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (makeUserEvent)

-- | Environment for resume benchmarks with pre-populated data and captured cursors.
data ResumeEnv backend = ResumeEnv
    { storeHandle :: BackendHandle backend
    , largeStream :: StreamId
    -- ^ Stream with 10,000 events
    , cursorAt5K :: Cursor backend
    -- ^ Position after event 5000
    , cursorAt9K :: Cursor backend
    -- ^ Position after event 9000
    , cursorAt9900 :: Cursor backend
    -- ^ Position after event 9900
    }

instance NFData (ResumeEnv backend) where
    rnf _ = ()

-- | Prepare the resume benchmark environment.
-- Populates a large stream and captures cursor positions at specific points.
prepareResumeEnv ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    IO (ResumeEnv backend)
prepareResumeEnv store = do
    streamId <- StreamId <$> UUID.nextRandom

    -- Insert events in batches and capture cursors at checkpoints
    let batchSize = 100

    -- Insert first 5000 events
    cursor5K <- insertBatches @backend store streamId 0 5000 batchSize

    -- Insert next 4000 events (5001-9000)
    cursor9K <- insertBatches @backend store streamId 5000 4000 batchSize

    -- Insert next 900 events (9001-9900)
    cursor9900 <- insertBatches @backend store streamId 9000 900 batchSize

    -- Insert final 100 events (9901-10000)
    void $ insertBatches @backend store streamId 9900 100 batchSize

    pure $
        ResumeEnv
            { storeHandle = store
            , largeStream = streamId
            , cursorAt5K = cursor5K
            , cursorAt9K = cursor9K
            , cursorAt9900 = cursor9900
            }

-- | Insert batches of events and return the final cursor.
insertBatches ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    -- | Start offset (for event numbering)
    Int ->
    -- | Total events to insert
    Int ->
    -- | Batch size
    IO (Cursor backend)
insertBatches store streamId startOffset totalEvents batchSize = do
    let batches = totalEvents `div` batchSize
        remainder = totalEvents `mod` batchSize
        expectation = if startOffset == 0 then NoStream else Any

    -- Insert full batches
    lastCursor <- newIORef (error "No events inserted")

    let insertBatch batchNum = do
            let batchStart = startOffset + batchNum * batchSize + 1
                events = map makeUserEvent [batchStart .. batchStart + batchSize - 1]
                exp' = if batchNum == 0 && startOffset == 0 then expectation else Any
            result <-
                insertEvents @backend store Nothing $
                    multiEvent streamId exp' events
            case result of
                SuccessfulInsertion success -> writeIORef lastCursor success.finalCursor
                FailedInsertion _ -> error "Insert failed during benchmark setup"

    mapM_ insertBatch [0 .. batches - 1]

    -- Handle remainder
    if remainder > 0
        then do
            let remStart = startOffset + batches * batchSize + 1
                events = map makeUserEvent [remStart .. remStart + remainder - 1]
            result <-
                insertEvents @backend store Nothing $
                    multiEvent streamId Any events
            case result of
                SuccessfulInsertion success -> pure success.finalCursor
                FailedInsertion _ -> error "Insert failed during benchmark setup"
        else readIORef lastCursor

-- | Resume benchmark scenarios.
resumeBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    ResumeEnv backend ->
    [Benchmark]
resumeBenchmarks ~env =
    [ bench "read last 5,000 events (FromPosition 5K)" $
        whnfIO $
            readFromPosition @backend env.storeHandle env.largeStream env.cursorAt5K 5000
    , bench "read last 1,000 events (FromPosition 9K)" $
        whnfIO $
            readFromPosition @backend env.storeHandle env.largeStream env.cursorAt9K 1000
    , bench "read last 100 events (FromPosition 9.9K)" $
        whnfIO $
            readFromPosition @backend env.storeHandle env.largeStream env.cursorAt9900 100
    ]

-- | Read events from a specific position in a stream.
readFromPosition ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Cursor backend ->
    Int ->
    IO ()
readFromPosition store streamId cursor expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromPosition cursor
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
