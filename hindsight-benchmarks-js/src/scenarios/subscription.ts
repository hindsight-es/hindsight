/**
 * Live event subscription benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Subscription:
 * - Live event latency (single event)
 * - Live event latency (10 events)
 * - Live event throughput (100 events)
 *
 * Measures time from subscription start through event insertion to handler completion.
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  ANY,
  START,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "subscription";

/** Small delay to ensure subscription is active */
function delay(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Measure live event delivery latency.
 * Starts a subscription, inserts events, waits for all to be received.
 */
async function measureLiveLatency(
  client: EventStoreDBClient,
  eventCount: number
): Promise<void> {
  const streamName = `bench-sub-${uuid()}`;

  let receivedCount = 0;
  let resolvePromise!: () => void;
  const donePromise = new Promise<void>((resolve) => {
    resolvePromise = resolve;
  });

  // Start subscription first
  const subscription = client.subscribeToStream(streamName, {
    fromRevision: START,
  });

  // Process events in background
  (async () => {
    for await (const _event of subscription) {
      receivedCount++;
      if (receivedCount >= eventCount) {
        resolvePromise();
        break;
      }
    }
  })();

  // Small delay to ensure subscription is active
  await delay(1);

  // Insert events sequentially
  for (let i = 1; i <= eventCount; i++) {
    await client.appendToStream(
      streamName,
      [jsonEvent({ type: "user_created", data: makeUserEvent(i) })],
      { expectedRevision: i === 1 ? NO_STREAM : ANY }
    );
  }

  // Wait for all events to be received
  await donePromise;

  // Unsubscribe
  await subscription.unsubscribe();
}

/** Run subscription benchmarks */
export async function runSubscriptionBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 3,
  });

  // Live event latency (single event)
  bench.add("live event latency (single event)", async () => {
    await measureLiveLatency(client, 1);
  });

  // Live event latency (10 events)
  bench.add("live event latency (10 events)", async () => {
    await measureLiveLatency(client, 10);
  });

  // Live event throughput (100 events)
  bench.add("live event throughput (100 events)", async () => {
    await measureLiveLatency(client, 100);
  });

  await bench.run();

  // Convert results to Criterion format
  const results: CriterionRow[] = [];
  for (const task of bench.tasks) {
    if (task.result) {
      results.push(taskToCriterionRow(GROUP_NAME, task.name, task));
    }
  }

  return results;
}
