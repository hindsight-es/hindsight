{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE NoStrict #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Benchmark.Hindsight.Scenarios.PayloadSize
Description : Event payload size benchmarks
Copyright   : (c) 2025
License     : BSD3

Benchmarks for event insertion and reading with varying payload sizes.
Tests serialization and network transfer costs.
-}
module Benchmark.Hindsight.Scenarios.PayloadSize (
    payloadSizeBenchmarks,
    PayloadSizeEnv (..),
    preparePayloadSizeEnv,
) where

import Benchmark.Hindsight.Runner
import Control.Concurrent.MVar
import Control.DeepSeq (NFData (..))
import Control.Monad (void)
import Data.IORef
import Data.UUID.V4 qualified as UUID
import Hindsight.Store
import Test.Hindsight.Examples (
    LargePayload,
    MediumPayload,
    SmallPayload,
    makeLargePayload,
    makeMediumPayload,
    makeSmallPayload,
 )

-- | Environment for payload size benchmarks with pre-populated streams.
data PayloadSizeEnv backend = PayloadSizeEnv
    { storeHandle :: BackendHandle backend
    , smallStream :: StreamId
    -- ^ Stream with 100 small events
    , mediumStream :: StreamId
    -- ^ Stream with 100 medium events
    , largeStream :: StreamId
    -- ^ Stream with 100 large events
    }

instance NFData (PayloadSizeEnv backend) where
    rnf _ = ()

-- | Prepare the payload size benchmark environment.
preparePayloadSizeEnv ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    IO (PayloadSizeEnv backend)
preparePayloadSizeEnv store = do
    -- Create stream with 100 small events
    smallStream' <- StreamId <$> UUID.nextRandom
    void $
        insertEvents @backend store Nothing $
            multiEvent smallStream' NoStream (map makeSmallPayload [1 .. 100])

    -- Create stream with 100 medium events
    mediumStream' <- StreamId <$> UUID.nextRandom
    void $
        insertEvents @backend store Nothing $
            multiEvent mediumStream' NoStream (map makeMediumPayload [1 .. 100])

    -- Create stream with 100 large events
    largeStream' <- StreamId <$> UUID.nextRandom
    void $
        insertEvents @backend store Nothing $
            multiEvent largeStream' NoStream (map makeLargePayload [1 .. 100])

    pure $
        PayloadSizeEnv
            { storeHandle = store
            , smallStream = smallStream'
            , mediumStream = mediumStream'
            , largeStream = largeStream'
            }

-- | Payload size benchmark scenarios.
payloadSizeBenchmarks ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    PayloadSizeEnv backend ->
    [Benchmark]
payloadSizeBenchmarks ~env =
    [ bgroup
        "insertion"
        [ bench "100 small events (~50B each)" $
            whnfIO $ do
                streamId <- StreamId <$> UUID.nextRandom
                insertEvents @backend env.storeHandle Nothing $
                    multiEvent streamId NoStream (map makeSmallPayload [1 .. 100])
        , bench "100 medium events (~1KB each)" $
            whnfIO $ do
                streamId <- StreamId <$> UUID.nextRandom
                insertEvents @backend env.storeHandle Nothing $
                    multiEvent streamId NoStream (map makeMediumPayload [1 .. 100])
        , bench "100 large events (~10KB each)" $
            whnfIO $ do
                streamId <- StreamId <$> UUID.nextRandom
                insertEvents @backend env.storeHandle Nothing $
                    multiEvent streamId NoStream (map makeLargePayload [1 .. 100])
        ]
    , bgroup
        "read"
        [ bench "100 small events (~50B each)" $
            whnfIO $
                readSmallEvents @backend env.storeHandle env.smallStream 100
        , bench "100 medium events (~1KB each)" $
            whnfIO $
                readMediumEvents @backend env.storeHandle env.mediumStream 100
        , bench "100 large events (~10KB each)" $
            whnfIO $
                readLargeEvents @backend env.storeHandle env.largeStream 100
        ]
    ]

-- | Read small payload events from a stream.
readSmallEvents ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readSmallEvents store streamId expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        handler :: EventEnvelope SmallPayload backend -> IO SubscriptionResult
        handler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        matcher = match "small_payload" handler :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel

-- | Read medium payload events from a stream.
readMediumEvents ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readMediumEvents store streamId expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        handler :: EventEnvelope MediumPayload backend -> IO SubscriptionResult
        handler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        matcher = match "medium_payload" handler :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel

-- | Read large payload events from a stream.
readLargeEvents ::
    forall backend.
    (EventStore backend, StoreConstraints backend IO) =>
    BackendHandle backend ->
    StreamId ->
    Int ->
    IO ()
readLargeEvents store streamId expectedCount = do
    counter <- newIORef (0 :: Int)
    done <- newEmptyMVar

    let selector =
            EventSelector
                { streamId = SingleStream streamId
                , startupPosition = FromBeginning
                }

        handler :: EventEnvelope LargePayload backend -> IO SubscriptionResult
        handler _ = do
            n <- atomicModifyIORef' counter (\x -> (x + 1, x + 1))
            if n >= expectedCount
                then do
                    putMVar done ()
                    pure Stop
                else pure Continue

        matcher = match "large_payload" handler :? MatchEnd

    subHandle <- subscribe @backend store matcher selector
    takeMVar done
    subHandle.cancel
