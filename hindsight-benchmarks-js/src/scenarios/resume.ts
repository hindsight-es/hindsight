/**
 * Resume from cursor position benchmarks.
 *
 * Mirrors Haskell's Benchmark.Hindsight.Scenarios.Resume:
 * - Read last 5,000 events (FromPosition 5K)
 * - Read last 1,000 events (FromPosition 9K)
 * - Read last 100 events (FromPosition 9.9K)
 *
 * Setup: Pre-populates 10K events and captures cursor positions.
 */

import {
  type EventStoreDBClient,
  jsonEvent,
  NO_STREAM,
  ANY,
  FORWARDS,
} from "@eventstore/db-client";
import { Bench } from "tinybench";
import { v4 as uuid } from "uuid";
import { makeUserEvent } from "../types.js";
import { taskToCriterionRow } from "../csv-output.js";
import type { CriterionRow } from "../types.js";

const GROUP_NAME = "resume";
const BATCH_SIZE = 100;
const TOTAL_EVENTS = 10000;

interface ResumeEnv {
  streamName: string;
  // EventStoreDB uses revision numbers (0-indexed)
  revisionAt5K: bigint;
  revisionAt9K: bigint;
  revisionAt9900: bigint;
}

/** Setup: pre-populate stream and capture cursor positions */
async function setupResumeEnv(client: EventStoreDBClient): Promise<ResumeEnv> {
  console.log("  Setting up resume environment (10K events)...");

  const streamName = `bench-resume-${uuid()}`;

  // Insert events in batches
  for (let batch = 0; batch < TOTAL_EVENTS / BATCH_SIZE; batch++) {
    const events = Array.from({ length: BATCH_SIZE }, (_, i) => {
      const eventIndex = batch * BATCH_SIZE + i + 1;
      return jsonEvent({ type: "user_created", data: makeUserEvent(eventIndex) });
    });
    await client.appendToStream(streamName, events, {
      expectedRevision: batch === 0 ? NO_STREAM : ANY,
    });

    if ((batch + 1) % 20 === 0) {
      console.log(`    Inserted ${(batch + 1) * BATCH_SIZE} events...`);
    }
  }

  console.log("  Resume environment ready.");

  // Revision numbers are 0-indexed, so:
  // After 5K events, the last revision is 4999, next read starts from 5000
  // After 9K events, the last revision is 8999, next read starts from 9000
  // After 9.9K events, the last revision is 9899, next read starts from 9900
  return {
    streamName,
    revisionAt5K: BigInt(5000),   // Read from event 5001 onwards (5000 remaining)
    revisionAt9K: BigInt(9000),   // Read from event 9001 onwards (1000 remaining)
    revisionAt9900: BigInt(9900), // Read from event 9901 onwards (100 remaining)
  };
}

/** Read events starting from a specific revision */
async function readFromPosition(
  client: EventStoreDBClient,
  streamName: string,
  fromRevision: bigint,
  expectedCount: number
): Promise<void> {
  let count = 0;
  const events = client.readStream(streamName, {
    fromRevision,
    direction: FORWARDS,
    maxCount: expectedCount + 10,
  });

  for await (const _event of events) {
    count++;
    if (count >= expectedCount) break;
  }
}

/** Run resume benchmarks */
export async function runResumeBenchmarks(
  client: EventStoreDBClient
): Promise<CriterionRow[]> {
  console.log(`\n--- ${GROUP_NAME} benchmarks ---\n`);

  // Setup environment
  const env = await setupResumeEnv(client);

  const bench = new Bench({
    time: 10000,
    warmupIterations: 2,
  });

  bench.add("read last 5,000 events (FromPosition 5K)", async () => {
    await readFromPosition(client, env.streamName, env.revisionAt5K, 5000);
  });

  bench.add("read last 1,000 events (FromPosition 9K)", async () => {
    await readFromPosition(client, env.streamName, env.revisionAt9K, 1000);
  });

  bench.add("read last 100 events (FromPosition 9.9K)", async () => {
    await readFromPosition(client, env.streamName, env.revisionAt9900, 100);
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
