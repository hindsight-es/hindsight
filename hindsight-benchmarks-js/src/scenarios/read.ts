/**
 * Event reading (catch-up subscription) benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Read:
 * - Read stream with 10 events
 * - Read stream with 100 events
 * - Read all streams (100 events total)
 *
 * Setup: Pre-populates streams before benchmarking reads.
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  START,
  FORWARDS,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "read";

interface ReadEnv {
  stream10Events: string;
  stream100Events: string;
  multipleStreams: string[];
}

/** Setup: pre-populate streams with events */
async function setupReadEnv(client: EventStoreDBClient): Promise<ReadEnv> {
  console.log("  Setting up read environment...");

  // Create stream with 10 events
  const stream10Events = `bench-read-10-${uuid()}`;
  const events10 = Array.from({ length: 10 }, (_, i) =>
    jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })
  );
  await client.appendToStream(stream10Events, events10, {
    expectedRevision: NO_STREAM,
  });

  // Create stream with 100 events
  const stream100Events = `bench-read-100-${uuid()}`;
  const events100 = Array.from({ length: 100 }, (_, i) =>
    jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })
  );
  await client.appendToStream(stream100Events, events100, {
    expectedRevision: NO_STREAM,
  });

  // Create 10 streams with 10 events each
  const multipleStreams: string[] = [];
  for (let streamIdx = 0; streamIdx < 10; streamIdx++) {
    const streamName = `bench-read-multi-${streamIdx}-${uuid()}`;
    multipleStreams.push(streamName);
    const baseIdx = streamIdx * 10;
    const events = Array.from({ length: 10 }, (_, i) =>
      jsonEvent({
        type: "user_created",
        data: makeUserEvent(baseIdx + i + 1),
      })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  }

  console.log("  Read environment ready.");
  return { stream10Events, stream100Events, multipleStreams };
}

/** Read all events from a stream, consuming the async iterator */
async function readAllEvents(
  client: EventStoreDBClient,
  streamName: string,
  expectedCount: number
): Promise<void> {
  let count = 0;
  const events = client.readStream(streamName, {
    fromRevision: START,
    direction: FORWARDS,
    maxCount: expectedCount + 10, // Buffer to ensure we get all
  });

  for await (const _event of events) {
    count++;
    if (count >= expectedCount) break;
  }
}

/** Read events from $all stream */
async function readAllStreams(
  client: EventStoreDBClient,
  expectedCount: number
): Promise<void> {
  let count = 0;
  const events = client.readAll({
    fromPosition: START,
    direction: FORWARDS,
    maxCount: expectedCount + 100, // Extra buffer for system events
  });

  for await (const resolvedEvent of events) {
    // Skip system events (start with $)
    if (resolvedEvent.event?.streamId.startsWith("$")) continue;
    count++;
    if (count >= expectedCount) break;
  }
}

/** Run read benchmarks */
export async function runReadBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  // Setup environment
  const env = await setupReadEnv(client);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 5,
  });

  // Read stream (10 events)
  bench.add("read stream (10 events)", async () => {
    await readAllEvents(client, env.stream10Events, 10);
  });

  // Read stream (100 events)
  bench.add("read stream (100 events)", async () => {
    await readAllEvents(client, env.stream100Events, 100);
  });

  // Read all streams (100 events total)
  // Note: This reads from $all which includes events from all streams
  bench.add("read all streams (100 events total)", async () => {
    await readAllStreams(client, 100);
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
