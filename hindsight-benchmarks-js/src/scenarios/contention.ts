/**
 * High-contention event insertion benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Contention:
 * - Concurrent writers to same stream (high contention)
 * - Concurrent writers to different streams (low contention)
 * - Optimistic conflict with ExactVersion
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  ANY,
  WrongExpectedVersionError,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "contention";

/** Run contention benchmarks */
export async function runContentionBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  const bench = new Bench({
    time: 5000,
    warmupIterations: 3,
  });

  // 10 concurrent writers, same stream (Any)
  bench.add("10 concurrent writers, same stream (Any)", async () => {
    const streamName = `bench-contention-${uuid()}`;

    // Initialize stream
    await client.appendToStream(
      streamName,
      [jsonEvent({ type: "user_created", data: makeUserEvent(0) })],
      { expectedRevision: NO_STREAM }
    );

    // Concurrent writers with Any expectation
    await Promise.all(
      Array.from({ length: 10 }, (_, i) =>
        client.appendToStream(
          streamName,
          [jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })],
          { expectedRevision: ANY }
        )
      )
    );
  });

  // 50 concurrent writers, same stream (Any)
  bench.add("50 concurrent writers, same stream (Any)", async () => {
    const streamName = `bench-contention-${uuid()}`;

    // Initialize stream
    await client.appendToStream(
      streamName,
      [jsonEvent({ type: "user_created", data: makeUserEvent(0) })],
      { expectedRevision: NO_STREAM }
    );

    // Concurrent writers with Any expectation
    await Promise.all(
      Array.from({ length: 50 }, (_, i) =>
        client.appendToStream(
          streamName,
          [jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })],
          { expectedRevision: ANY }
        )
      )
    );
  });

  // 10 concurrent writers, different streams
  bench.add("10 concurrent writers, different streams", async () => {
    await Promise.all(
      Array.from({ length: 10 }, (_, i) => {
        const streamName = `bench-contention-${uuid()}`;
        return client.appendToStream(
          streamName,
          [jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })],
          { expectedRevision: NO_STREAM }
        );
      })
    );
  });

  // 50 concurrent writers, different streams
  bench.add("50 concurrent writers, different streams", async () => {
    await Promise.all(
      Array.from({ length: 50 }, (_, i) => {
        const streamName = `bench-contention-${uuid()}`;
        return client.appendToStream(
          streamName,
          [jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })],
          { expectedRevision: NO_STREAM }
        );
      })
    );
  });

  // Optimistic conflict (10 writers, ExactVersion)
  // All writers try same expected version - 1 succeeds, 9 fail
  bench.add("optimistic conflict (10 writers, ExactVersion)", async () => {
    const streamName = `bench-contention-${uuid()}`;

    // Initialize stream and get the resulting revision
    const result = await client.appendToStream(
      streamName,
      [jsonEvent({ type: "user_created", data: makeUserEvent(0) })],
      { expectedRevision: NO_STREAM }
    );

    const expectedRevision = result.nextExpectedRevision;

    // All writers try same ExactVersion - 1 succeeds, 9 fail with WrongExpectedVersion
    await Promise.allSettled(
      Array.from({ length: 10 }, (_, i) =>
        client.appendToStream(
          streamName,
          [jsonEvent({ type: "user_created", data: makeUserEvent(i + 1) })],
          { expectedRevision }
        )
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
