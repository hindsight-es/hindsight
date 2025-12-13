{- |
Module      : Benchmark.Hindsight.Scenarios
Description : Re-exports all benchmark scenarios
Copyright   : (c) 2025
License     : BSD3

Convenience module that re-exports all benchmark scenario modules.
-}
module Benchmark.Hindsight.Scenarios (
    -- * Insertion Benchmarks
    module Benchmark.Hindsight.Scenarios.Insertion,

    -- * Read Benchmarks
    module Benchmark.Hindsight.Scenarios.Read,

    -- * Contention Benchmarks
    module Benchmark.Hindsight.Scenarios.Contention,

    -- * Coalescer Contention Benchmarks
    module Benchmark.Hindsight.Scenarios.CoalescerContention,

    -- * Subscription Benchmarks
    module Benchmark.Hindsight.Scenarios.Subscription,
) where

import Benchmark.Hindsight.Scenarios.CoalescerContention
import Benchmark.Hindsight.Scenarios.Contention
import Benchmark.Hindsight.Scenarios.Insertion
import Benchmark.Hindsight.Scenarios.Read
import Benchmark.Hindsight.Scenarios.Subscription
