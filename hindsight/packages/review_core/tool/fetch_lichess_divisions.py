#!/usr/bin/env python3
"""Records Lichess's phase division for games, for the Divider acceptance test.

Lichess computes `division` (middlegame and endgame start plies) with
Divider.scala; Hindsight ports it in lib/src/divider.dart. This script fetches
games from the Lichess API with `division=true` and writes
test/fixtures/lichess_divisions.jsonl, one game per line:

    {"id": "...", "pgn": "...", "division": {"middle": 23, "end": 61}}

Usage (needs network access to lichess.org):

    python3 tool/fetch_lichess_divisions.py --user <lichess-username> --max 60

Only analysed or finished standard games are kept; at least 50 are needed.
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.request

API = "https://lichess.org/api/games/user/{user}?max={max}&pgnInJson=true&division=true&variant=standard"


def fetch(user: str, max_games: int):
    req = urllib.request.Request(
        API.format(user=user, max=max_games),
        headers={"Accept": "application/x-ndjson", "User-Agent": "Hindsight-divider-test"},
    )
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                for raw in resp:
                    line = raw.decode("utf-8").strip()
                    if line:
                        yield json.loads(line)
            return
        except urllib.error.HTTPError as e:
            if e.code == 429:
                # Lichess asks clients to wait a full minute after a 429.
                time.sleep(60 * (attempt + 1))
                continue
            raise


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--user", required=True)
    ap.add_argument("--max", type=int, default=60)
    ap.add_argument("--out", default="test/fixtures/lichess_divisions.jsonl")
    args = ap.parse_args()
    kept = 0
    with open(args.out, "w", encoding="utf-8") as out:
        for g in fetch(args.user, args.max):
            if g.get("variant") != "standard" or "pgn" not in g:
                continue
            division = g.get("division") or {}
            out.write(json.dumps({
                "id": g["id"],
                "pgn": g["pgn"],
                "division": {"middle": division.get("middle"), "end": division.get("end")},
            }) + "\n")
            kept += 1
    print(f"wrote {kept} games to {args.out}", file=sys.stderr)
    return 0 if kept >= 50 else 1


if __name__ == "__main__":
    sys.exit(main())
