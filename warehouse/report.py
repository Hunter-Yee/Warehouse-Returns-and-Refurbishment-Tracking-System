#!/usr/bin/env python3
"""Simulated Power BI pull: run the reporting queries against the REPORTING database.

  python3 warehouse/report.py               run every query in sql/powerbi_queries.sql
  python3 warehouse/report.py PB-01 PB-04   run selected queries
  python3 warehouse/report.py --list        list the available queries
  python3 warehouse/report.py --csv out/    also export each result to CSV (what a BI
                                            dataset refresh would import)

Opens reporting.duckdb READ ONLY: the BI layer never touches the ODS or the warehouse.
"""
from __future__ import annotations

import argparse
import csv
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import SQL_DIR, load_settings, print_table  # noqa: E402


def load_queries() -> list[tuple[str, str, str]]:
    text = (SQL_DIR / "powerbi_queries.sql").read_text()
    parts = re.split(r"^-- name:\s*", text, flags=re.M)[1:]
    out = []
    for part in parts:
        header, _, body = part.partition("\n")
        qid, _, title = header.partition("|")
        out.append((qid.strip(), title.strip(), body.strip().rstrip(";")))
    return out


def main() -> None:
    import duckdb

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("ids", nargs="*", help="query ids, e.g. PB-01 (default: all)")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--csv", type=Path, help="directory to export CSV results into")
    ap.add_argument("--max-rows", type=int, default=60)
    a = ap.parse_args()

    queries = load_queries()
    if a.list:
        for qid, title, _ in queries:
            print(f"{qid}  {title}")
        return
    wanted = {i.upper() for i in a.ids}
    unknown = wanted - {q[0] for q in queries}
    if unknown:
        sys.exit(f"Unknown query id(s): {', '.join(sorted(unknown))}. Use --list.")

    s = load_settings()
    if not s.rpt_path.exists():
        sys.exit(f"No reporting database at {s.rpt_path}: run `python3 warehouse/etl.py run` first")
    con = duckdb.connect(str(s.rpt_path), read_only=True)
    if a.csv:
        a.csv.mkdir(parents=True, exist_ok=True)
    for qid, title, sql in queries:
        if wanted and qid not in wanted:
            continue
        t0 = time.perf_counter()
        cur = con.execute(sql)
        cols = [d[0] for d in cur.description]
        rows = cur.fetchall()
        ms = (time.perf_counter() - t0) * 1000
        print(f"\n=== {qid}  {title}   ({len(rows)} rows, {ms:.1f} ms)")
        print_table(cols, rows, a.max_rows)
        if a.csv:
            with open(a.csv / f"{qid}.csv", "w", newline="") as f:
                w = csv.writer(f)
                w.writerow(cols)
                w.writerows(rows)
    con.close()


if __name__ == "__main__":
    main()
