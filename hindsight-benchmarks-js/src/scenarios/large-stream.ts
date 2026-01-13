/**
 * Large stream reading benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.LargeStream:
 * - Read stream with 1,000 events
 * - Read stream with 5,000 events
 * - Read stream with 10,000 events
 *
 * Setup: Pre-populates large streams before benchmarking reads.
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  ANY,
  START,
  FORWARDS,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "large-stream";
const BATCH_SIZE = 100;

interface LargeStreamEnv {
  stream1K: string;
  stream5K: string;
  stream10K: string;
}

/** Insert events in batches */
async function insertBatched(
  client: EventStoreDBClient,
  streamName: string,
  totalEvents: number
): Promise<void> {
  for (let batch = 0; batch < totalEvents / BATCH_SIZE; batch++) {
    const events = Array.from({ length: BATCH_SIZE }, (_, i) => {
      const eventIndex = batch * BATCH_SIZE + i + 1;
      return jsonEvent({ type: "user_created", data: makeUserEvent(eventIndex) });
    });
    await client.appendToStream(streamName, events, {
      expectedRevision: batch === 0 ? NO_STREAM : ANY,
    });
  }
}

/** Setup: pre-populate large streams */
async function setupLargeStreamEnv(
  client: EventStoreDBClient
): Promise<LargeStreamEnv> {
  console.log("  Setting up large stream environment...");

  const stream1K = `bench-large-1k-${uuid()}`;
  const stream5K = `bench-large-5k-${uuid()}`;
  const stream10K = `bench-large-10k-${uuid()}`;

  console.log("    Inserting 1,000 events...");
  await insertBatched(client, stream1K, 1000);

  console.log("    Inserting 5,000 events...");
  await insertBatched(client, stream5K, 5000);

  console.log("    Inserting 10,000 events...");
  await insertBatched(client, stream10K, 10000);

  console.log("  Large stream environment ready.");
  return { stream1K, stream5K, stream10K };
}

/** Read all events from a stream */
async function readStream(
  client: EventStoreDBClient,
  streamName: string,
  expectedCount: number
): Promise<void> {
  let count = 0;
  const events = client.readStream(streamName, {
    fromRevision: START,
    direction: FORWARDS,
    maxCount: expectedCount + 10,
  });

  for await (const _event of events) {
    count++;
    if (count >= expectedCount) break;
  }
}

/** Run large stream benchmarks */
export async function runLargeStreamBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  // Setup environment
  const env = await setupLargeStreamEnv(client);

  const bench = new Bench({
    time: 10000, // Longer time for larger streams
    warmupIterations: 2,
  });

  bench.add("read stream (1,000 events)", async () => {
    await readStream(client, env.stream1K, 1000);
  });

  bench.add("read stream (5,000 events)", async () => {
    await readStream(client, env.stream5K, 5000);
  });

  bench.add("read stream (10,000 events)", async () => {
    await readStream(client, env.stream10K, 10000);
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
