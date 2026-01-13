/**
 * Shared types for benchmark scenarios.
 */

import type { EventStoreDBClient } from "@eventstore/db-client";

/** Benchmark result from tinybench */
export interface BenchmarkResult {
  name: string;
  mean: number; // seconds
  stddev: number;
  min: number;
  max: number;
  iterations: number;
}

/** Criterion-compatible CSV row */
export interface CriterionRow {
  Name: string;
  Mean: number;
  MeanLB: number;
  MeanUB: number;
  Stddev: number;
  StddevLB: number;
  StddevUB: number;
}

/** Scenario group definition */
export interface ScenarioGroup {
  name: string;
  setup?: (client: EventStoreDBClient) => Promise<ScenarioEnv>;
  teardown?: (env: ScenarioEnv) => Promise<void>;
  benchmarks: ScenarioBenchmark[];
}

/** Individual benchmark within a scenario */
export interface ScenarioBenchmark {
  name: string;
  fn: (client: EventStoreDBClient, env: ScenarioEnv) => Promise<void>;
}

/** Environment passed to benchmarks after setup */
export interface ScenarioEnv {
  [key: string]: unknown;
}

/** Test event matching Haskell's UserCreated */
export interface UserCreatedEvent {
  userId: number;
  email: string;
  name: string;
  [key: string]: unknown; // Index signature for JSONType compatibility
}

/** Create a test event matching Haskell's makeUserEvent */
export function makeUserEvent(index: number): UserCreatedEvent {
  return {
    userId: index,
    email: `user${index}@example.com`,
    name: `User ${index}`,
  };
}

/** Payload type compatible with JSONType */
export interface PayloadEvent {
  id: number;
  data: string;
  [key: string]: unknown;
}

/** Create a small payload (~50 bytes) */
export function makeSmallPayload(index: number): PayloadEvent {
  return {
    id: index,
    data: "x".repeat(30),
  };
}

/** Create a medium payload (~1KB) */
export function makeMediumPayload(index: number): PayloadEvent {
  return {
    id: index,
    data: "x".repeat(1000),
  };
}

/** Create a large payload (~10KB) */
export function makeLargePayload(index: number): PayloadEvent {
  return {
    id: index,
    data: "x".repeat(10000),
  };
}

/** Backend name for CSV output */
export const BACKEND_NAME = "KurrentDB-JS";
