#!/usr/bin/env python3
"""Builds Hindsight's opening book: assets/book/book.sqlite.

Two sources:

1. Named lines (always): lichess-org/chess-openings TSV files (CC0), by
   default assets/openings/named_lines.tsv. Every position along a named line
   is in book; a line's final position carries its ECO code and name.
2. Frequency data (optional): games from the Lichess open database (CC0,
   https://database.lichess.org). Only games where both players are rated at
   least --min-elo count. Each position reached in the first --max-plies
   plies gets a game count; positions seen fewer than --min-games times are
   dropped. The app treats a position as in book when its count reaches
   config `book.minGames` (50) or it lies on a named line.

Positions are keyed by EPD (the first four FEN fields, en passant square only
when a capture is legal), the same key review_core's epdOf() produces.

Usage:
    pip install chess zstandard
    python3 tool/build_book.py                                   # named lines only
    python3 tool/build_book.py --pgn lichess_db_standard_rated_2025-01.pgn.zst \
        --min-elo 2200 --max-plies 30 --max-games 2000000

Schema:
    positions(epd TEXT PRIMARY KEY, games INTEGER, named INTEGER)
    openings(epd TEXT PRIMARY KEY, eco TEXT, name TEXT, pgn TEXT)
    moves(epd TEXT, uci TEXT, san TEXT, games INTEGER, PRIMARY KEY (epd, uci))
    meta(key TEXT PRIMARY KEY, value TEXT)
"""
import argparse
import collections
import io
import os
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


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tsv", nargs="*", default=[os.path.join(root, "assets/openings/named_lines.tsv")])
    ap.add_argument("--pgn", nargs="*", default=[])
    ap.add_argument("--min-elo", type=int, default=2200)
    ap.add_argument("--max-plies", type=int, default=30)
    ap.add_argument("--min-games", type=int, default=5, help="drop rarer positions from the file")
    ap.add_argument("--max-games", type=int, default=0, help="stop after this many qualifying games (0 = all)")
    ap.add_argument("--out", default=os.path.join(root, "assets/book/book.sqlite"))
    args = ap.parse_args()

    named = set()
    openings = {}
    moves = collections.defaultdict(dict)  # epd -> uci -> [san, games]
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
                    moves[e].setdefault(std_uci(board, move), [board.san(move), 0])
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
                    entry = moves[e].setdefault(std_uci(board, move), [board.san(move), 0])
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

    if os.path.exists(args.out):
        os.remove(args.out)
    db = sqlite3.connect(args.out)
    db.executescript(
        """
        CREATE TABLE positions(epd TEXT PRIMARY KEY, games INTEGER NOT NULL, named INTEGER NOT NULL) WITHOUT ROWID;
        CREATE TABLE openings(epd TEXT PRIMARY KEY, eco TEXT NOT NULL, name TEXT NOT NULL, pgn TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE moves(epd TEXT NOT NULL, uci TEXT NOT NULL, san TEXT NOT NULL, games INTEGER NOT NULL,
                           PRIMARY KEY (epd, uci)) WITHOUT ROWID;
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
        """
    )
    keep = {e for e, c in counts.items() if c >= args.min_games} | named
    db.executemany("INSERT INTO positions VALUES (?,?,?)", ((e, counts.get(e, 0), int(e in named)) for e in keep))
    db.executemany("INSERT INTO openings VALUES (?,?,?,?)", ((e, *v) for e, v in openings.items()))
    db.executemany(
        "INSERT INTO moves VALUES (?,?,?,?)",
        ((e, u, sg[0], sg[1]) for e, m in moves.items() if e in keep for u, sg in m.items()
         if sg[1] >= args.min_games or e in named),
    )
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
