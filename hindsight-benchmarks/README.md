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

## Requirements

- PostgreSQL (via tmp-postgres - spawned automatically)
- KurrentDB (via tmp-kurrentdb - spawned automatically)
