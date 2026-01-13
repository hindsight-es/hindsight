#!/usr/bin/env python3
"""Format Criterion benchmark results into a self-contained HTML report."""

import argparse
import base64
import io
import subprocess
import tempfile
from pathlib import Path

import matplotlib.pyplot as plt
import pandas as pd

# CSS for clean report styling
REPORT_CSS = """
body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    max-width: 1200px;
    margin: 0 auto;
    padding: 2rem;
    background: #fafafa;
    color: #333;
    line-height: 1.6;
}
h1 {
    color: #2c3e50;
    border-bottom: 3px solid #3498db;
    padding-bottom: 0.5rem;
}
h2 {
    color: #34495e;
    border-bottom: 2px solid #bdc3c7;
    padding-bottom: 0.3rem;
    margin-top: 2.5rem;
}
.description {
    background: #f8f9fa;
    border-left: 4px solid #3498db;
    padding: 1rem;
    margin: 1rem 0;
    font-size: 0.95rem;
}
table {
    border-collapse: collapse;
    width: 100%;
    margin: 1rem 0;
    background: white;
    box-shadow: 0 1px 3px rgba(0,0,0,0.1);
}
th, td {
    border: 1px solid #ddd;
    padding: 0.75rem;
    text-align: left;
}
th {
    background: #3498db;
    color: white;
    font-weight: 600;
}
tr:nth-child(even) { background: #f8f9fa; }
tr:hover { background: #e8f4fc; }
img {
    max-width: 100%;
    margin: 1.5rem 0;
    border-radius: 4px;
    box-shadow: 0 2px 8px rgba(0,0,0,0.1);
}
.diagram {
    background: white;
    padding: 1rem;
    border-radius: 4px;
    margin: 1rem 0;
    text-align: center;
}
"""

# Benchmark group descriptions and mermaid diagrams
BENCHMARK_INFO = {
    "insertion": {
        "description": """Tests event write performance across backends. Measures single event inserts,
batch inserts to a single stream, and atomic multi-stream transactions.""",
        "mermaid": """
sequenceDiagram
    participant C as Client
    participant S as Event Store
    participant DB as Database
    C->>S: insertEvents(stream, events)
    S->>DB: BEGIN TRANSACTION
    S->>DB: INSERT events
    S->>DB: UPDATE stream metadata
    S->>DB: COMMIT
    DB-->>S: cursor
    S-->>C: SuccessfulInsertion
"""
    },
    "read": {
        "description": """Tests catch-up subscription throughput - reading historical events from
the beginning of a stream. Simulates aggregate rehydration scenarios.""",
        "mermaid": """
sequenceDiagram
    participant C as Client
    participant S as Event Store
    participant DB as Database
    C->>S: subscribe(FromBeginning)
    loop For each batch
        S->>DB: SELECT events WHERE cursor > last
        DB-->>S: event batch
        S-->>C: events
        C->>C: process events
    end
    C->>S: cancel subscription
"""
    },
    "contention": {
        "description": """Tests concurrent write performance. Multiple writers attempt to append
events simultaneously - either to the same stream (high contention) or different streams (low contention).
Also tests optimistic concurrency with ExactVersion expectations.""",
        "mermaid": """
sequenceDiagram
    participant W1 as Writer 1
    participant W2 as Writer 2
    participant Wn as Writer N
    participant S as Event Store
    par Concurrent writes
        W1->>S: insert(stream, Any)
        W2->>S: insert(stream, Any)
        Wn->>S: insert(stream, Any)
    end
    Note over S: Row-level locking<br/>serializes writes
    S-->>W1: success
    S-->>W2: success
    S-->>Wn: success
"""
    },
    "subscription": {
        "description": """Tests live event delivery latency. Measures time from event insertion
to handler invocation for an active subscriber waiting for new events.""",
        "mermaid": """
sequenceDiagram
    participant Sub as Subscriber
    participant S as Event Store
    participant Pub as Publisher
    Sub->>S: subscribe(stream)
    Note over Sub,S: Waiting for events...
    Pub->>S: insertEvents
    S->>S: NOTIFY channel
    S-->>Sub: new events
    Note over Sub: Latency measured<br/>insert → handler
"""
    },
    "coalescer-contention": {
        "description": """PostgreSQL-specific benchmark comparing write performance with and without
the write coalescer. The coalescer batches concurrent writes to the same stream into single transactions,
reducing contention overhead.""",
        "mermaid": """
sequenceDiagram
    participant W1 as Writer 1
    participant W2 as Writer 2
    participant C as Coalescer
    participant DB as PostgreSQL
    rect rgb(240, 248, 255)
        Note over W1,DB: Without Coalescer
        par Individual transactions
            W1->>DB: BEGIN; INSERT; COMMIT
            W2->>DB: BEGIN; INSERT; COMMIT
        end
    end
    rect rgb(240, 255, 240)
        Note over W1,DB: With Coalescer
        W1->>C: submitWrite
        W2->>C: submitWrite
        C->>C: batch writes
        C->>DB: BEGIN; INSERT all; COMMIT
        C-->>W1: done
        C-->>W2: done
    end
"""
    },
    "large-stream": {
        "description": """Tests read performance on large streams (1K, 5K, 10K events).
Simulates replaying an aggregate's entire history - critical for projection rebuilds.""",
        "mermaid": None  # Simple scenario, no diagram needed
    },
    "resume": {
        "description": """Tests resuming reads from a saved cursor position. Measures projection
checkpoint restart efficiency - how fast can we continue from where we left off?""",
        "mermaid": """
sequenceDiagram
    participant P as Projection
    participant S as Event Store
    participant DB as Projection DB
    Note over P: Previous run saved cursor at position 9000
    P->>DB: load checkpoint (cursor=9000)
    P->>S: subscribe(FromPosition 9000)
    S-->>P: events 9001-10000
    Note over P: Only 1000 events<br/>instead of 10000
"""
    },
    "payload-size": {
        "description": """Tests impact of event payload size on read/write performance.
Compares small (~50B), medium (~1KB), and large (~10KB) event payloads.""",
        "mermaid": None
    },
    "filtering": {
        "description": """Tests server-side event type filtering. A stream with 1000 events
(100 user_created + 900 tombstone) is read two ways: matching all types vs filtering to just user_created.
Server-side filtering avoids transferring unwanted events.""",
        "mermaid": """
sequenceDiagram
    participant C as Client
    participant S as Event Store
    participant DB as Database
    rect rgb(255, 240, 240)
        Note over C,DB: Without filtering (match all)
        C->>S: subscribe(match all types)
        S->>DB: SELECT * (1000 rows)
        DB-->>S: 1000 events
        S-->>C: 1000 events transferred
    end
    rect rgb(240, 255, 240)
        Note over C,DB: With filtering
        C->>S: subscribe(match user_created only)
        S->>DB: SELECT WHERE type='user_created' (100 rows)
        DB-->>S: 100 events
        S-->>C: 100 events transferred
    end
"""
    },
}


def format_time(seconds: float) -> str:
    """Convert seconds to human-readable units."""
    if seconds < 1e-6:
        return f"{seconds * 1e9:.1f} ns"
    elif seconds < 1e-3:
        return f"{seconds * 1e6:.1f} μs"
    elif seconds < 1:
        return f"{seconds * 1e3:.2f} ms"
    return f"{seconds:.2f} s"


def parse_csv(csv_path: Path) -> pd.DataFrame:
    """Parse Criterion CSV, handling repeated header rows."""
    df = pd.read_csv(csv_path)
    df = df[df["Name"] != "Name"].copy()
    df["Mean"] = pd.to_numeric(df["Mean"])

    parts = df["Name"].str.split("/", n=2, expand=True)
    df["Group"] = parts[0]
    df["Backend"] = parts[1]
    df["Benchmark"] = parts[2]
    df = df.dropna(subset=["Group", "Backend", "Benchmark"])

    return df


_mermaid_warned = False

def render_mermaid(mermaid_code: str) -> str | None:
    """Render mermaid diagram to base64 PNG using mmdc."""
    global _mermaid_warned
    try:
        with tempfile.NamedTemporaryFile(mode="w", suffix=".mmd", delete=False) as mmd_file:
            mmd_file.write(mermaid_code)
            mmd_path = mmd_file.name

        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as png_file:
            png_path = png_file.name

        result = subprocess.run(
            ["mmdc", "-i", mmd_path, "-o", png_path, "-b", "transparent"],
            capture_output=True,
            timeout=30,
        )

        if result.returncode == 0 and Path(png_path).exists():
            png_data = Path(png_path).read_bytes()
            if len(png_data) > 0:
                b64 = base64.b64encode(png_data).decode()
                return f"data:image/png;base64,{b64}"

        if not _mermaid_warned:
            print("Warning: mermaid-cli (mmdc) failed - diagrams will be skipped")
            print("  (requires chromium; install with: npm install -g @mermaid-js/mermaid-cli)")
            _mermaid_warned = True
    except FileNotFoundError:
        if not _mermaid_warned:
            print("Note: mermaid-cli not found - diagrams will be skipped")
            _mermaid_warned = True
    except subprocess.TimeoutExpired:
        if not _mermaid_warned:
            print("Warning: mermaid rendering timed out - diagrams will be skipped")
            _mermaid_warned = True
    return None


def generate_chart_base64(gdf: pd.DataFrame, group: str) -> str:
    """Generate a bar chart and return as base64 data URI."""
    backends = ["PostgreSQL", "KurrentDB", "KurrentDB-JS", "Memory"]
    colors = ["#2ecc71", "#3498db", "#e67e22", "#9b59b6"]
    benchmarks = gdf["Benchmark"].unique()

    data = {}
    for _, row in gdf.iterrows():
        data[(row["Benchmark"], row["Backend"])] = row["Mean"] * 1000

    fig, ax = plt.subplots(figsize=(max(10, len(benchmarks) * 1.8), 6))
    x = range(len(benchmarks))
    width = 0.2  # Narrower bars to fit 4 backends

    for i, backend in enumerate(backends):
        values = [data.get((b, backend), 0) for b in benchmarks]
        if any(v > 0 for v in values):
            ax.bar([xi + i * width for xi in x], values, width, label=backend, color=colors[i])

    ax.set_ylabel("Time (ms)")
    ax.set_xticks([xi + width * 1.5 for xi in x])  # Center labels
    ax.set_xticklabels(benchmarks, rotation=45, ha="right")
    ax.legend()
    ax.set_title(f"{group}")
    plt.tight_layout()

    buf = io.BytesIO()
    plt.savefig(buf, format="png", dpi=150)
    plt.close()
    buf.seek(0)

    b64 = base64.b64encode(buf.read()).decode()
    return f"data:image/png;base64,{b64}"


def generate_markdown_with_charts(df: pd.DataFrame) -> str:
    """Generate markdown with descriptions, diagrams, and embedded charts."""
    lines = []  # No title - pandoc adds it from metadata
    backends = ["PostgreSQL", "KurrentDB", "KurrentDB-JS", "Memory"]

    for group, gdf in df.groupby("Group", sort=False):
        lines.append(f"\n## {group}\n")

        # Add description if available
        info = BENCHMARK_INFO.get(group, {})
        if desc := info.get("description"):
            lines.append(f'<div class="description">\n\n{desc}\n\n</div>\n')

        # Add mermaid diagram if available
        if mermaid := info.get("mermaid"):
            if diagram_uri := render_mermaid(mermaid):
                lines.append(f'\n<div class="diagram">\n\n![]({diagram_uri})\n\n</div>\n')

        # Add results table
        lines.append("| Benchmark | " + " | ".join(backends) + " |")
        lines.append("|" + "---|" * (len(backends) + 1))

        for bench, bdf in gdf.groupby("Benchmark", sort=False):
            times = {row["Backend"]: format_time(row["Mean"]) for _, row in bdf.iterrows()}
            row_vals = [times.get(b, "-") for b in backends]
            lines.append(f"| {bench} | " + " | ".join(row_vals) + " |")

        # Add bar chart
        chart_uri = generate_chart_base64(gdf, group)
        lines.append(f"\n![]({chart_uri})\n")

    return "\n".join(lines)


def generate_markdown_simple(df: pd.DataFrame) -> str:
    """Generate simple markdown tables (no embedded images)."""
    lines = ["# Benchmark Results\n"]
    backends = ["PostgreSQL", "KurrentDB", "KurrentDB-JS", "Memory"]

    for group, gdf in df.groupby("Group", sort=False):
        lines.append(f"\n## {group}\n")

        info = BENCHMARK_INFO.get(group, {})
        if desc := info.get("description"):
            lines.append(f"> {desc}\n")

        lines.append("| Benchmark | " + " | ".join(backends) + " |")
        lines.append("|" + "---|" * (len(backends) + 1))

        for bench, bdf in gdf.groupby("Benchmark", sort=False):
            times = {row["Backend"]: format_time(row["Mean"]) for _, row in bdf.iterrows()}
            row_vals = [times.get(b, "-") for b in backends]
            lines.append(f"| {bench} | " + " | ".join(row_vals) + " |")

    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description="Format Criterion benchmark results")
    parser.add_argument(
        "csv_paths", type=Path, nargs="+", help="Path(s) to benchmark CSV file(s)"
    )
    parser.add_argument(
        "--output-dir", type=Path, default=Path("."), help="Output directory"
    )
    args = parser.parse_args()

    # Validate all CSV files exist
    for csv_path in args.csv_paths:
        if not csv_path.exists():
            print(f"Error: {csv_path} not found")
            return 1

    args.output_dir.mkdir(parents=True, exist_ok=True)

    # Parse and merge all CSV files
    dfs = []
    for csv_path in args.csv_paths:
        print(f"Parsing {csv_path}...")
        df = parse_csv(csv_path)
        print(f"  Found {len(df)} benchmark results")
        dfs.append(df)

    df = pd.concat(dfs, ignore_index=True)
    print(f"Total: {len(df)} benchmark results in {df['Group'].nunique()} groups")

    # Generate markdown with embedded charts
    print("Generating report with embedded charts and diagrams...")
    md_content = generate_markdown_with_charts(df)

    # Save simple markdown
    md_simple_path = args.output_dir / "benchmark-report.md"
    md_simple = generate_markdown_simple(df)
    md_simple_path.write_text(md_simple)
    print(f"Generated {md_simple_path}")

    # Convert to HTML with custom CSS
    html_path = args.output_dir / "benchmark-report.html"
    with tempfile.NamedTemporaryFile(mode="w", suffix=".css", delete=False) as css_file:
        css_file.write(REPORT_CSS)
        css_path = css_file.name

    with tempfile.NamedTemporaryFile(mode="w", suffix=".md", delete=False) as md_file:
        md_file.write(md_content)
        md_path = md_file.name

    try:
        subprocess.run(
            [
                "pandoc", md_path,
                "-o", str(html_path),
                "--standalone",
                "--css", css_path,
                "--self-contained",
                "--metadata", "title=Benchmark Results",
            ],
            check=True,
            capture_output=True,
        )
        print(f"Generated {html_path}")
    except FileNotFoundError:
        print("Warning: pandoc not found, skipping HTML generation")
    except subprocess.CalledProcessError as e:
        print(f"Warning: pandoc failed: {e.stderr.decode()}")

    return 0


if __name__ == "__main__":
    exit(main())
