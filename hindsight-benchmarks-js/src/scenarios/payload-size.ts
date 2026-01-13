/**
 * Payload size impact benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.PayloadSize:
 * - Insertion and read with small payloads (~50B)
 * - Insertion and read with medium payloads (~1KB)
 * - Insertion and read with large payloads (~10KB)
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
import { makeSmallPayload, makeMediumPayload, makeLargePayload } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "payload-size";

interface PayloadSizeEnv {
  smallStream: string;
  mediumStream: string;
  largeStream: string;
}

/** Setup: pre-populate streams with different payload sizes */
async function setupPayloadSizeEnv(
  client: EventStoreDBClient
): Promise<PayloadSizeEnv> {
  console.log("  Setting up payload size environment...");

  // Small payloads (~50B)
  const smallStream = `bench-payload-small-${uuid()}`;
  const smallEvents = Array.from({ length: 100 }, (_, i) =>
    jsonEvent({ type: "small_event", data: makeSmallPayload(i + 1) })
  );
  await client.appendToStream(smallStream, smallEvents, {
    expectedRevision: NO_STREAM,
  });

  // Medium payloads (~1KB)
  const mediumStream = `bench-payload-medium-${uuid()}`;
  const mediumEvents = Array.from({ length: 100 }, (_, i) =>
    jsonEvent({ type: "medium_event", data: makeMediumPayload(i + 1) })
  );
  await client.appendToStream(mediumStream, mediumEvents, {
    expectedRevision: NO_STREAM,
  });

  // Large payloads (~10KB)
  const largeStream = `bench-payload-large-${uuid()}`;
  const largeEvents = Array.from({ length: 100 }, (_, i) =>
    jsonEvent({ type: "large_event", data: makeLargePayload(i + 1) })
  );
  await client.appendToStream(largeStream, largeEvents, {
    expectedRevision: NO_STREAM,
  });

  console.log("  Payload size environment ready.");
  return { smallStream, mediumStream, largeStream };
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

/** Run payload size benchmarks */
export async function runPayloadSizeBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  // Setup for read benchmarks
  const env = await setupPayloadSizeEnv(client);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 3,
  });

  // Insertion benchmarks
  bench.add("insertion/100 small events (~50B each)", async () => {
    const streamName = `bench-payload-insert-small-${uuid()}`;
    const events = Array.from({ length: 100 }, (_, i) =>
      jsonEvent({ type: "small_event", data: makeSmallPayload(i + 1) })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  });

  bench.add("insertion/100 medium events (~1KB each)", async () => {
    const streamName = `bench-payload-insert-medium-${uuid()}`;
    const events = Array.from({ length: 100 }, (_, i) =>
      jsonEvent({ type: "medium_event", data: makeMediumPayload(i + 1) })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  });

  bench.add("insertion/100 large events (~10KB each)", async () => {
    const streamName = `bench-payload-insert-large-${uuid()}`;
    const events = Array.from({ length: 100 }, (_, i) =>
      jsonEvent({ type: "large_event", data: makeLargePayload(i + 1) })
    );
    await client.appendToStream(streamName, events, {
      expectedRevision: NO_STREAM,
    });
  });

  // Read benchmarks
  bench.add("read/100 small events (~50B each)", async () => {
    await readStream(client, env.smallStream, 100);
  });

  bench.add("read/100 medium events (~1KB each)", async () => {
    await readStream(client, env.mediumStream, 100);
  });

  bench.add("read/100 large events (~10KB each)", async () => {
    await readStream(client, env.largeStream, 100);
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
