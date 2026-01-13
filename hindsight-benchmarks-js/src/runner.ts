/**
 * Main benchmark runner.
 *
 * Orchestrates all benchmark scenarios and outputs Criterion-compatible CSV.
 *
 * Usage:
 *   npm run bench                          # Run all benchmarks
 *   npm run bench -- --scenario insertion  # Run specific scenario
 *   npm run bench -- --csv results.csv     # Output to specific file
 */

import { createClient, getConnectionString } from "./client.js";
import { writeCriterionCsv, printSummary } from "./csv-output.js";
import type { CriterionRow } from "./types.js";

// Scenario imports
import { runInsertionBenchmarks } from "./scenarios/insertion.js";
import { runReadBenchmarks } from "./scenarios/read.js";
import { runContentionBenchmarks } from "./scenarios/contention.js";
import { runSubscriptionBenchmarks } from "./scenarios/subscription.js";
import { runLargeStreamBenchmarks } from "./scenarios/large-stream.js";
import { runResumeBenchmarks } from "./scenarios/resume.js";
import { runPayloadSizeBenchmarks } from "./scenarios/payload-size.js";
import { runFilteringBenchmarks } from "./scenarios/filtering.js";

type ScenarioRunner = (
  client: ReturnType<typeof createClient>
) => Promise<CriterionRow[]>;

const SCENARIOS: Record<string, ScenarioRunner> = {
  insertion: runInsertionBenchmarks,
  read: runReadBenchmarks,
  contention: runContentionBenchmarks,
  subscription: runSubscriptionBenchmarks,
  "large-stream": runLargeStreamBenchmarks,
  resume: runResumeBenchmarks,
  "payload-size": runPayloadSizeBenchmarks,
  filtering: runFilteringBenchmarks,
};

interface CliArgs {
  scenario?: string;
  csvPath: string;
}

function parseArgs(): CliArgs {
  const args = process.argv.slice(2);
  let scenario: string | undefined;
  let csvPath = "benchmark-results.csv";

  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--scenario" && args[i + 1]) {
      scenario = args[++i];
    } else if (args[i] === "--csv" && args[i + 1]) {
      csvPath = args[++i];
    } else if (args[i] === "--help" || args[i] === "-h") {
      console.log(`
KurrentDB NodeJS Benchmarks

Usage:
  npm run bench                          Run all benchmarks
  npm run bench -- --scenario insertion  Run specific scenario
  npm run bench -- --csv results.csv     Output to specific file

Available scenarios:
  ${Object.keys(SCENARIOS).join(", ")}

Environment:
  KURRENTDB_URL  Connection string (default: esdb://localhost:2113?tls=false)
`);
      process.exit(0);
    }
  }

  return { scenario, csvPath };
}

async function main() {
  const args = parseArgs();
  const connectionString = getConnectionString();

  console.log("=".repeat(60));
  console.log("KurrentDB NodeJS Benchmarks");
  console.log("=".repeat(60));
  console.log(`Connection: ${connectionString}`);
  console.log(`Output: ${args.csvPath}`);
  if (args.scenario) {
    console.log(`Scenario: ${args.scenario}`);
  }
  console.log("=".repeat(60));

  const client = createClient(connectionString);

  try {
    const allResults: CriterionRow[] = [];

    if (args.scenario) {
      // Run single scenario
      const runner = SCENARIOS[args.scenario];
      if (!runner) {
        console.error(`Unknown scenario: ${args.scenario}`);
        console.error(`Available: ${Object.keys(SCENARIOS).join(", ")}`);
        process.exit(1);
      }
      const results = await runner(client);
      allResults.push(...results);
    } else {
      // Run all scenarios
      for (const [name, runner] of Object.entries(SCENARIOS)) {
        console.log(`\nRunning ${name}...`);
        try {
          const results = await runner(client);
          allResults.push(...results);
        } catch (error) {
          console.error(`Error in ${name}:`, error);
        }
      }
    }

    // Write results
    writeCriterionCsv(allResults, args.csvPath);
    printSummary(allResults);

    console.log("\n" + "=".repeat(60));
    console.log("Benchmarks complete!");
    console.log("=".repeat(60));
  } finally {
    // Close client connection
    await client.dispose();
  }
}

main().catch((error) => {
  console.error("Fatal error:", error);
  process.exit(1);
});
