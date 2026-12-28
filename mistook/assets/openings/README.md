# Opening names

`named_lines.tsv` concatenates `a.tsv` … `e.tsv` from
[lichess-org/chess-openings](https://github.com/lichess-org/chess-openings)
(commit 48a8c0e, 2026-11-20), released under CC0 1.0 (see `COPYING.txt`).
Columns: `eco`, `name`, `pgn`.

The app treats every position along a named line as in book. To add
frequency data from the Lichess database (positions reached in at least
`book.minGames` games between 2200+ players), build `book.sqlite` with
`tool/build_book.py`; see the top-level README.
