# Hindsight Benchmarks

Criterion-based benchmarks comparing PostgreSQL, KurrentDB, and Memory backends.

## Running Benchmarks

```bash
# Run all benchmarks (generates HTML report + CSV)
cabal bench hindsight-bench

# Run specific benchmark group
cabal bench hindsight-bench -- --match prefix insertion
cabal bench hindsight-bench -- --match prefix contention
cabal bench hindsight-bench -- --match prefix coalescer-contention
```

## Output

Results are written to `hindsight-benchmarks/`:
- `benchmark-report.html` - Interactive HTML report
- `benchmark-results.csv` - Raw data for analysis

## Benchmark Groups

| Group | Description |
|-------|-------------|
| `insertion` | Single and batch event writes |
| `read` | Catch-up subscription throughput |
| `contention` | Concurrent writes to same stream |
| `subscription` | Live event latency |
| `coalescer-contention` | Write coalescer vs direct (PostgreSQL only) |
| `large-stream` | Replaying streams with 10k+ events |
| `resume` | FromPosition subscription performance |
| `payload-size` | Impact of event payload size |
| `filtering` | Server-side event type filtering |
| `subscription-scaling` | Concurrent subscriber scaling |

## Formatting Results

Generate readable markdown tables and bar charts from CSV:

```bash
python scripts/format-benchmarks.py hindsight-benchmarks/benchmark-results.csv
```

Outputs (in current directory):
- `benchmark-report.html` - Standalone HTML report (via pandoc)
- `benchmark-report.md` - Markdown tables with human-readable time units
- `benchmark-{group}.png` - Bar charts comparing backends per group

Use `--output-dir` to specify a different output location.

## Requirements

- PostgreSQL (via tmp-postgres - spawned automatically)
- KurrentDB (via tmp-kurrentdb - spawned automatically)
- Python 3 with `pandas` and `matplotlib` (for formatting script)

**Apple Silicon (ARM64)**: The KurrentDB benchmarks require the ARM64 KurrentDB image:
```bash
docker pull kurrentplatform/kurrentdb:25.1.0-experimental-arm64-8.0-jammy
```
The standard `eventstore/eventstore` image is x86_64 only.

## NodeJS Comparison Benchmarks

For comparing our Haskell KurrentDB bindings against the official NodeJS client:

```bash
cd ../hindsight-benchmarks-js
npm install
npm run bench
```

See `hindsight-benchmarks-js/README.md` for details.
