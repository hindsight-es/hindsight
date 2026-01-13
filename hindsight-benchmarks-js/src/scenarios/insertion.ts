/**
 * Event insertion benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Insertion:
 * - Single event, new stream (NoStream expectation)
 * - Single event, append (Any expectation)
 * - Batch inserts to single stream
 * - Multi-stream atomic operations
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  ANY,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent, type ScenarioEnv } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "insertion";

/** Create benchmark group */
export async function runInsertionBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 5,
  });

  // Single event, new stream
  bench.add("single event, new stream", async () => {
    const streamName = `bench-insert-${uuid()}`;
    const event = jsonEvent({
      type: "user_created",
      data: makeUserEvent(1),
    });
    await client.appendToStream(streamName, [event], {
      expectedRevision: NO_STREAM,
    });
  });

  // Single event, append (Any) - create stream first, then append
  bench.add("single event, append (Any)", async () => {
    const streamName = `bench-insert-${uuid()}`;
    // Create stream
    const createEvent = jsonEvent({
      type: "user_created",
      data: makeUserEvent(0),
    });
    await client.appendToStream(streamName, [createEvent], {
      expectedRevision: NO_STREAM,
    });
    // Append
    const appendEvent = jsonEvent({
      type: "user_created",
      data: makeUserEvent(1),
    });
    await client.appendToStream(streamName, [appendEvent], {
      expectedRevision: ANY,
    });
  });

  // 10 events, single stream
  bench.add("10 events, single stream", async () => {
    const streamName = `bench-insert-${uuid()}`;
    const events = Array.from({ length: 10 }, (_, i) =>
      jsonEvent({
        type: "user_created",
        data: makeUserEvent(i + 1),
      })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  });

  // 100 events, single stream
  bench.add("100 events, single stream", async () => {
    const streamName = `bench-insert-${uuid()}`;
    const events = Array.from({ length: 100 }, (_, i) =>
      jsonEvent({
        type: "user_created",
        data: makeUserEvent(i + 1),
      })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  });

  // 10 streams, 1 event each (atomic)
  // Note: EventStoreDB doesn't have native multi-stream atomic writes
  // We simulate by appending to each stream (not truly atomic like PostgreSQL)
  bench.add("10 streams, 1 event each (atomic)", async () => {
    const streams = Array.from({ length: 10 }, () => `bench-insert-${uuid()}`);
    await Promise.all(
      streams.map((streamName, i) => {
        const event = jsonEvent({
          type: "user_created",
          data: makeUserEvent(i + 1),
        });
        return client.appendToStream(streamName, [event], {
          expectedRevision: NO_STREAM,
        });
      })
    );
  });

  // 10 streams, 10 events each (atomic)
  bench.add("10 streams, 10 events each (atomic)", async () => {
    const streams = Array.from({ length: 10 }, () => `bench-insert-${uuid()}`);
    const eventsPerStream = Array.from({ length: 10 }, (_, i) =>
      jsonEvent({
        type: "user_created",
        data: makeUserEvent(i + 1),
      })
    );
    await Promise.all(
      streams.map((streamName) =>
        client.appendToStream(streamName, eventsPerStream, {
          expectedRevision: NO_STREAM,
        })
      )
    );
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
