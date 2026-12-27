#!/usr/bin/env python3
"""Builds Hindsight's opening book: assets/book/book.sqlite.

Three sources:

1. Named lines (always): lichess-org/chess-openings TSV files (CC0), by
   default assets/openings/named_lines.tsv. Every position along a named line
   is in book; a line's final position carries its ECO code and name.
2. Frequency data (optional): games from the Lichess open database (CC0,
   https://database.lichess.org). Only games where both players are rated at
   least --min-elo count. Each position reached in the first --max-plies
   plies gets a game count; positions seen fewer than --min-games times are
   dropped. The app treats a position as in book when its count reaches
   config `book.minGames` (50) or it lies on a named line.
3. Results (optional): games from the same database with --results. For each
   rating band, how games went from the positions of the named lines, of the
   openings to learn (assets/openings/systems.json), and one move away from
   them. Both players have to be in the band, and bullet games are left out.
   A game counts until it leaves those lines, so one that comes back to them
   by another order of moves is missed. This decides nothing about Book: it
   is what the app shows as "how players of your level do" and uses to rank
   the openings it suggests. The app ignores positions with under 400 games.

Positions are keyed by EPD (the first four FEN fields, en passant square only
when a capture is legal), the same key review_core's epdOf() produces.

Usage:
    pip install chess zstandard
    python3 tool/build_book.py                                   # named lines only
    python3 tool/build_book.py --pgn lichess_db_standard_rated_2025-01.pgn.zst \
        --min-elo 2200 --max-plies 30 --max-games 2000000
    python3 tool/build_book.py --results lichess_db_standard_rated_2026-*.pgn.zst
A recent month is about 30 GB. The first part of a file works too:
    curl -r 0-400000000 -O https://database.lichess.org/standard/<file>

Schema:
    positions(epd TEXT PRIMARY KEY, games INTEGER, named INTEGER)
    openings(epd TEXT PRIMARY KEY, eco TEXT, name TEXT, pgn TEXT)
    moves(epd TEXT, uci TEXT, san TEXT, games INTEGER, lines INTEGER, PRIMARY KEY (epd, uci)):
            lines counts the named lines that go on with the move
    results(epd TEXT, band INTEGER, games INTEGER, white INTEGER, draws INTEGER,
            PRIMARY KEY (epd, band)): only with --results. White's wins, and
            draws; a band is named by the rating it begins at.
    meta(key TEXT PRIMARY KEY, value TEXT)
"""
import argparse
import bisect
import collections
import io
import json
import multiprocessing
import os
import re
import sqlite3
import sys
import time

import chess
import chess.pgn


def epd(board: chess.Board) -> str:
    return board.epd(en_passant="legal")


def std_uci(board: chess.Board, move: chess.Move) -> str:
    return move.uci()  # python-chess already writes castling as e1g1


def open_pgn(path: str):
    if path.endswith(".zst"):
        import zstandard  # type: ignore

        fh = open(path, "rb")
        reader = zstandard.ZstdDecompressor().stream_reader(fh)
        return io.TextIOWrapper(reader, encoding="utf-8", errors="replace")
    return open(path, encoding="utf-8", errors="replace")


# The rating bands of the results. The same as resultBands in
# lib/data/book_repository.dart.
BANDS = [0, 1200, 1600, 2000]

_SKIP = re.compile(r"\{[^}]*\}|\d+\.+|[!?+#]+")


class Results:
    """How games went from the positions in [known], and one move away."""

    def __init__(self, known):
        self.known = known
        self.start = epd(chess.Board())
        self.after = {}  # (epd, SAN without + and #) -> epd, or None
        # (epd, band) -> [games, White's wins, draws]
        self.table = collections.defaultdict(lambda: [0, 0, 0])
        self.games = 0

    def _next(self, at, san):
        key = (at, san)
        if key not in self.after:
            board = chess.Board(at + " 0 1")
            try:
                board.push_san(san)
                self.after[key] = epd(board)
            except ValueError:
                self.after[key] = None
        return self.after[key]

    def add(self, band, result, movetext):
        """Counts one game. The moves are only read as far as they matter."""
        at, white, draw = self.start, result == "1-0", result == "1/2-1/2"
        seen = {at}
        for san in _SKIP.sub(" ", movetext).split():
            if at not in self.known:
                break
            at = self._next(at, san)
            if at is None:  # the result at the end
                break
            seen.add(at)
        for e in seen:
            row = self.table[(e, band)]
            row[0] += 1
            row[1] += white
            row[2] += draw
        self.games += 1

    def read(self, path, max_games=0):
        """Reads a Lichess PGN: headers, an empty line, all moves on one line."""
        headers = {}
        with open_pgn(path) as fh:
            for line in fh:
                if line.startswith("["):
                    key, _, rest = line[1:].partition(" ")
                    headers[key] = rest[1:rest.rfind('"')]
                    continue
                if not line.strip() or not line.endswith("\n"):  # cut off in a partial file
                    continue
                h, headers = headers, {}
                band = self._band(h)
                if band is not None:
                    self.add(band, h["Result"], line)
                    if max_games and self.games >= max_games:
                        return

    @staticmethod
    def _band(h):
        if h.get("Result") not in ("1-0", "0-1", "1/2-1/2") or h.get("Variant", "Standard") != "Standard" or "FEN" in h:
            return None
        if "bullet" in h.get("Event", "").lower():
            return None
        try:
            bands = {BANDS[bisect.bisect_right(BANDS, int(h[k])) - 1] for k in ("WhiteElo", "BlackElo")}
        except (KeyError, ValueError):
            return None
        return bands.pop() if len(bands) == 1 else None


def _results_of(job):
    path, known, max_games = job
    results = Results(known)
    results.read(path, max_games)
    return dict(results.table), results.games


def read_results(paths, known, max_games=0):
    """The results of all [paths], each read by a process of its own."""
    table, games = collections.defaultdict(lambda: [0, 0, 0]), 0
    with multiprocessing.Pool(min(len(paths), os.cpu_count() or 1)) as pool:
        for part, n in pool.imap_unordered(_results_of, [(p, known, max_games) for p in paths]):
            games += n
            for key, row in part.items():
                total = table[key]
                for i in range(3):
                    total[i] += row[i]
    return table, games


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tsv", nargs="*", default=[os.path.join(root, "assets/openings/named_lines.tsv")])
    ap.add_argument("--pgn", nargs="*", default=[])
    ap.add_argument("--min-elo", type=int, default=2200)
    ap.add_argument("--max-plies", type=int, default=30)
    ap.add_argument("--min-games", type=int, default=5, help="drop rarer positions from the file")
    ap.add_argument("--max-games", type=int, default=0, help="stop after this many qualifying games, with --results in each file (0 = all)")
    ap.add_argument("--results", nargs="*", default=[], help="games to take results by rating from")
    ap.add_argument("--min-results", type=int, default=400, help="drop positions with fewer results in a band")
    ap.add_argument("--systems", default=os.path.join(root, "assets/openings/systems.json"))
    ap.add_argument("--out", default=os.path.join(root, "assets/book/book.sqlite"))
    args = ap.parse_args()

    named = set()
    openings = {}
    moves = collections.defaultdict(dict)  # epd -> uci -> [san, games, named lines]
    for path in args.tsv:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3 or parts[0] == "eco":
                    continue
                eco, name, pgn = parts[:3]
                board = chess.Board()
                named.add(epd(board))
                game = chess.pgn.read_game(io.StringIO(pgn))
                for move in game.mainline_moves():
                    e = epd(board)
                    moves[e].setdefault(std_uci(board, move), [board.san(move), 0, 0])[2] += 1
                    board.push(move)
                    named.add(epd(board))
                openings.setdefault(epd(board), (eco, name, pgn))
    print(f"named lines: {len(openings)} openings, {len(named)} positions", file=sys.stderr)

    counts = collections.Counter()
    kept_games = 0
    started = time.time()
    for path in args.pgn:
        with open_pgn(path) as fh:
            while True:
                game = chess.pgn.read_game(fh)
                if game is None:
                    break
                headers = game.headers
                try:
                    we, be = int(headers.get("WhiteElo", "0")), int(headers.get("BlackElo", "0"))
                except ValueError:
                    continue
                if we < args.min_elo or be < args.min_elo or headers.get("Variant", "Standard") != "Standard":
                    continue
                board = game.board()
                seen = set()
                for ply, move in enumerate(game.mainline_moves()):
                    if ply >= args.max_plies:
                        break
                    e = epd(board)
                    entry = moves[e].setdefault(std_uci(board, move), [board.san(move), 0, 0])
                    entry[1] += 1
                    board.push(move)
                    after = epd(board)
                    if after not in seen:
                        counts[after] += 1
                        seen.add(after)
                kept_games += 1
                if kept_games % 100000 == 0:
                    print(f"{kept_games} games, {len(counts)} positions, {time.time() - started:.0f}s", file=sys.stderr)
                if args.max_games and kept_games >= args.max_games:
                    break
    if kept_games:
        counts[epd(chess.Board())] = kept_games
    print(f"frequency games: {kept_games}", file=sys.stderr)

    results = None
    if args.results:
        known = set(named)
        with open(args.systems, encoding="utf-8") as fh:
            for system in json.load(fh)["systems"]:
                for line in system["lines"]:
                    board = chess.Board()
                    for san in line.split():
                        board.push_san(san)
                        known.add(epd(board))
        results, result_games = read_results(args.results, known, args.max_games)
        print(f"results from {result_games} games, {time.time() - started:.0f}s", file=sys.stderr)

    if os.path.exists(args.out):
        os.remove(args.out)
    db = sqlite3.connect(args.out)
    db.executescript(
        """
        CREATE TABLE positions(epd TEXT PRIMARY KEY, games INTEGER NOT NULL, named INTEGER NOT NULL) WITHOUT ROWID;
        CREATE TABLE openings(epd TEXT PRIMARY KEY, eco TEXT NOT NULL, name TEXT NOT NULL, pgn TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE moves(epd TEXT NOT NULL, uci TEXT NOT NULL, san TEXT NOT NULL, games INTEGER NOT NULL,
                           lines INTEGER NOT NULL, PRIMARY KEY (epd, uci)) WITHOUT ROWID;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        """
    )
    keep = {e for e, c in counts.items() if c >= args.min_games} | named
    db.executemany("INSERT INTO positions VALUES (?,?,?)", ((e, counts.get(e, 0), int(e in named)) for e in keep))
    db.executemany("INSERT INTO openings VALUES (?,?,?,?)", ((e, *v) for e, v in openings.items()))
    db.executemany(
        "INSERT INTO moves VALUES (?,?,?,?,?)",
        ((e, u, *sg) for e, m in moves.items() if e in keep for u, sg in m.items()
         if sg[1] >= args.min_games or e in named),
    )
    if results:
        db.execute(
            "CREATE TABLE results(epd TEXT NOT NULL, band INTEGER NOT NULL, games INTEGER NOT NULL, white INTEGER NOT NULL,"
            " draws INTEGER NOT NULL, PRIMARY KEY (epd, band)) WITHOUT ROWID"
        )
        rows = [(e, band, *r) for (e, band), r in results.items() if r[0] >= args.min_results]
        db.executemany("INSERT INTO results VALUES (?,?,?,?,?)", rows)
        db.execute("INSERT INTO meta VALUES ('resultGames', ?)", (str(result_games),))
        print(f"results: {len(rows)} positions by band", file=sys.stderr)
    db.executemany("INSERT INTO meta VALUES (?,?)", [
        ("version", time.strftime("%Y%m%d%H%M%S")),
        ("frequencyGames", str(kept_games)),
        ("minElo", str(args.min_elo)),
    ])
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"wrote {args.out} ({os.path.getsize(args.out) // 1024} KB, {len(keep)} positions)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
