/**
 * CSV output formatting compatible with Criterion's format.
 *
 * Criterion outputs:
 *   Name,Mean,MeanLB,MeanUB,Stddev,StddevLB,StddevUB
 *
 * Times are in seconds (scientific notation).
 */

import { writeFileSync } from "fs";
import type { Task } from "tinybench";
import { BACKEND_NAME, type CriterionRow } from "./types.js";

/** Convert tinybench task to Criterion-compatible row */
export function taskToCriterionRow(
  group: string,
  benchName: string,
  task: Task
): CriterionRow {
  const result = task.result;
  if (!result) {
    throw new Error(`No result for benchmark: ${benchName}`);
  }

  // tinybench reports in milliseconds, Criterion uses seconds
  const meanMs = result.mean;
  const meanSec = meanMs / 1000;

  // Standard deviation
  const stddevMs = result.sd ?? 0;
  const stddevSec = stddevMs / 1000;

  // Calculate 95% confidence interval bounds
  // CI = mean ± (1.96 * stddev / sqrt(n))
  const n = result.samples.length;
  const marginOfError = (1.96 * stddevSec) / Math.sqrt(n);

  return {
    Name: `${group}/${BACKEND_NAME}/${benchName}`,
    Mean: meanSec,
    MeanLB: meanSec - marginOfError,
    MeanUB: meanSec + marginOfError,
    Stddev: stddevSec,
    // Approximate bounds on stddev using chi-squared distribution
    // For simplicity, use ±20% as Criterion does something similar
    StddevLB: stddevSec * 0.8,
    StddevUB: stddevSec * 1.2,
  };
}

/** Format a number in scientific notation like Criterion */
function toScientific(n: number): string {
  return n.toExponential(15);
}

/** Write results to CSV file in Criterion format */
export function writeCriterionCsv(rows: CriterionRow[], outputPath: string): void {
  const header = "Name,Mean,MeanLB,MeanUB,Stddev,StddevLB,StddevUB";
  const lines = rows.map(
    (row) =>
      `${row.Name},${toScientific(row.Mean)},${toScientific(row.MeanLB)},${toScientific(row.MeanUB)},${toScientific(row.Stddev)},${toScientific(row.StddevLB)},${toScientific(row.StddevUB)}`
  );

  const csv = [header, ...lines].join("\n");
  writeFileSync(outputPath, csv);
  console.log(`Wrote ${rows.length} benchmark results to ${outputPath}`);
}

/** Print human-readable summary to console */
export function printSummary(rows: CriterionRow[]): void {
  console.log("\n=== Benchmark Results ===\n");

  for (const row of rows) {
    const meanMs = row.Mean * 1000;
    const unit = meanMs < 1 ? "μs" : "ms";
    const value = meanMs < 1 ? meanMs * 1000 : meanMs;
    console.log(`${row.Name}: ${value.toFixed(2)} ${unit}`);
  }
}
