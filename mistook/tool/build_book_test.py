#!/usr/bin/env python3
"""python3 tool/build_book_test.py: the results by rating of build_book.py."""
import contextlib
import io
import os
import sqlite3
import sys
import tempfile
import unittest

import chess

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_book


def game(moves, result, white=1500, black=1500, event="Rated Blitz game", extra=""):
    return (f'[Event "{event}"]\n[Result "{result}"]\n[WhiteElo "{white}"]\n[BlackElo "{black}"]\n{extra}\n'
            f"{moves} {result}\n\n")


def at(*sans):
    board = chess.Board()
    for san in sans:
        board.push_san(san)
    return build_book.epd(board)


class ResultsTest(unittest.TestCase):
    def build(self, pgn, *args):
        with tempfile.TemporaryDirectory() as d:
            path, out = os.path.join(d, "games.pgn"), os.path.join(d, "book.sqlite")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(pgn)
            argv, sys.argv = sys.argv, ["build_book.py", "--results", path, "--out", out, *args]
            try:
                with contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(build_book.main(), 0)
            finally:
                sys.argv = argv
            db = sqlite3.connect(out)
            rows = {(e, band): (g, w, d) for e, band, g, w, d in db.execute("SELECT * FROM results")}
            db.close()
            return rows

    def test_counts_by_band(self):
        rows = self.build(
            game("1. e4 { [%eval 0.3] [%clk 0:05:00] } 1... c5?! { [%clk 0:05:00] } 2. Nf3", "1-0")
            + game("1. e4 c5 2. Nf3 d6", "1/2-1/2")
            + game("1. e4 c5", "0-1", white=1100, black=900)
            # Left out: two bands, bullet, not finished, from a position, no rating.
            + game("1. e4 c5", "1-0", white=1500, black=1700)
            + game("1. e4 c5", "1-0", event="Rated Bullet game")
            + game("1. e4 c5", "*")
            + game("1. e4 c5", "1-0", extra='[FEN "x"]\n')
            + game("1. e4 c5", "1-0", white="?"),
            "--min-results", "1",
        )
        self.assertEqual(rows[(at(), 1200)], (2, 1, 1))
        self.assertEqual(rows[(at("e4", "c5"), 1200)], (2, 1, 1))
        self.assertEqual(rows[(at("e4", "c5", "Nf3"), 1200)], (2, 1, 1))
        self.assertEqual(rows[(at("e4", "c5", "Nf3", "d6"), 1200)], (1, 0, 1))
        self.assertEqual(rows[(at("e4", "c5"), 0)], (1, 0, 0))
        self.assertEqual({band for _, band in rows}, {0, 1200})

    def test_one_move_past_the_lines(self):
        # 1.e4 e5 2.Ke2 has a name; 2...a6 has none and still counts, and
        # what follows it does not.
        self.assertIn((at("e4", "e5", "Ke2", "a6"), 1200),
                      rows := self.build(game("1. e4 e5 2. Ke2 a6 3. a3", "0-1"), "--min-results", "1"))
        self.assertNotIn((at("e4", "e5", "Ke2", "a6", "a3"), 1200), rows)

    def test_rare_positions_are_dropped(self):
        rows = self.build(game("1. e4 c5", "1-0") * 3 + game("1. d4 d5", "1-0"), "--min-results", "3")
        self.assertIn((at("e4"), 1200), rows)
        self.assertNotIn((at("d4"), 1200), rows)


if __name__ == "__main__":
    unittest.main()
