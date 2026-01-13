# KurrentDB NodeJS Benchmarks

NodeJS benchmarks for comparing KurrentDB performance with the official `@eventstore/db-client` against our Haskell bindings.

## Purpose

These benchmarks run identical scenarios to `hindsight-benchmarks` (Haskell) to reveal whether performance gaps are due to:

1. **Our Haskell bindings** - optimization opportunity
2. **Docker overhead** - deployment consideration
3. **KurrentDB itself** - architectural difference vs PostgreSQL

## Prerequisites

- Node.js 18+
- KurrentDB running (via Docker or native)

```bash
# Start KurrentDB (x86_64)
docker run -d --name kurrentdb \
  -p 2113:2113 \
  -e EVENTSTORE_INSECURE=true \
  eventstore/eventstore:latest

# For Apple Silicon (ARM64), use the experimental ARM64 image:
docker run -d --name kurrentdb \
  -p 2113:2113 \
  -e KURRENTDB_INSECURE=true \
  kurrentplatform/kurrentdb:25.1.0-experimental-arm64-8.0-jammy
```

**Note**: The standard `eventstore/eventstore` image is x86_64 only and will fail on ARM64 Macs due to emulation issues with mutex locks.

## Installation

```bash
cd hindsight-benchmarks-js
npm install
```

## Running Benchmarks

```bash
# Run all benchmarks
npm run bench

# Run specific scenario
npm run bench -- --scenario insertion
npm run bench -- --scenario read

# Custom output file
npm run bench -- --csv my-results.csv

# Custom KurrentDB URL
KURRENTDB_URL="esdb://myhost:2113?tls=false" npm run bench
```

## Available Scenarios

| Scenario | Description |
|----------|-------------|
| `insertion` | Single/batch event writes, multi-stream operations |
| `read` | Catch-up subscription reads (10, 100 events) |
| `contention` | Concurrent writers, optimistic concurrency |
| `subscription` | Live event delivery latency |
| `large-stream` | Reading 1K, 5K, 10K event streams |
| `resume` | Resuming from cursor positions |
| `payload-size` | Impact of event payload size (50B, 1KB, 10KB) |
| `filtering` | Event type filtering (client-side*) |

*\*Note: KurrentDB only supports server-side filtering on `$all` subscriptions, not single streams.*

## Output

Results are written in Criterion-compatible CSV format:

```csv
Name,Mean,MeanLB,MeanUB,Stddev,StddevLB,StddevUB
insertion/KurrentDB-JS/single event, new stream,0.00115,...
```

This integrates with the existing `scripts/format-benchmarks.py` for combined reports.

## Comparing with Haskell Benchmarks

```bash
# 1. Run Haskell benchmarks
cd hindsight-benchmarks
cabal run hindsight-benchmarks

# 2. Run NodeJS benchmarks (same KurrentDB instance!)
cd ../hindsight-benchmarks-js
npm run bench

# 3. Merge and format
cd ..
python scripts/format-benchmarks.py \
  hindsight-benchmarks/benchmark-results.csv \
  hindsight-benchmarks-js/benchmark-results.csv \
  --output-dir results/
```

## Known Limitations

1. **Filtering**: Single-stream filtering is client-side only (KurrentDB protocol limitation)
2. **Multi-stream atomic writes**: EventStoreDB doesn't support true atomic multi-stream transactions like PostgreSQL; we use concurrent writes instead
3. **NodeJS client performance**: The official NodeJS client is known to be 3-4x slower than Rust/Go clients for bulk reads
