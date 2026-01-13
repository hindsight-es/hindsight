/**
 * Event type filtering benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Filtering:
 * - Read all 1000 events (match both types)
 * - Read 100 user_created (filter, skip 900 tombstones)
 *
 * IMPORTANT: KurrentDB only supports server-side filtering on $all subscriptions,
 * NOT on single-stream subscriptions. This benchmark uses a single stream,
 * so filtering happens client-side. Both Haskell and NodeJS implementations
 * will show similar "no improvement" behavior - this is a protocol limitation.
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

const GROUP_NAME = "filtering";

interface FilteringEnv {
  mixedStream: string;
}

/** Tombstone event type */
interface TombstoneEvent {
  tombstoneId: number;
  deletedAt: string;
  [key: string]: unknown;
}

/** Create a tombstone event */
function makeTombstone(index: number): TombstoneEvent {
  return {
    tombstoneId: index,
    deletedAt: new Date().toISOString(),
  };
}

/** Setup: pre-populate stream with mixed event types */
async function setupFilteringEnv(
  client: EventStoreDBClient
): Promise<FilteringEnv> {
  console.log("  Setting up filtering environment...");

  const mixedStream = `bench-filter-${uuid()}`;

  // Insert 1000 events: 100 user_created + 900 tombstones
  // Pattern: 100 batches of (1 user_created + 9 tombstones)
  for (let batch = 0; batch < 100; batch++) {
    const events = [
      jsonEvent({
        type: "user_created",
        data: makeUserEvent(batch + 1),
      }),
      ...Array.from({ length: 9 }, (_, i) =>
        jsonEvent({
          type: "tombstone",
          data: makeTombstone(batch * 9 + i + 1),
        })
      ),
    ];

    await client.appendToStream(mixedStream, events, {
      expectedRevision: batch === 0 ? NO_STREAM : ANY,
    });
  }

  console.log("  Filtering environment ready (1000 events: 100 user_created + 900 tombstone).");
  return { mixedStream };
}

/** Read all events from stream */
async function readAllEvents(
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

/** Read only events of a specific type (client-side filtering) */
async function readFilteredEvents(
  client: EventStoreDBClient,
  streamName: string,
  eventType: string,
  expectedCount: number
): Promise<void> {
  let count = 0;
  const events = client.readStream(streamName, {
    fromRevision: START,
    direction: FORWARDS,
    maxCount: 1100, // Read all to filter client-side
  });

  for await (const resolvedEvent of events) {
    if (resolvedEvent.event?.type === eventType) {
      count++;
      if (count >= expectedCount) break;
    }
  }
}

/** Run filtering benchmarks */
export async function runFilteringBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  // Setup environment
  const env = await setupFilteringEnv(client);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 3,
  });

  // Read all events (both types)
  bench.add("read all 1000 events (match both types)", async () => {
    await readAllEvents(client, env.mixedStream, 1000);
  });

  // Read only user_created events (filter out tombstones)
  // Note: This is client-side filtering since KurrentDB doesn't support
  // server-side filtering on single-stream subscriptions
  bench.add("read 100 user_created (filter, skip 900 tombstones)", async () => {
    await readFilteredEvents(client, env.mixedStream, "user_created", 100);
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
