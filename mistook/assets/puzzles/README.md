# Puzzle pack

`core.sqlite` goes here. It is built by `tool/fetch_puzzles.sh` from the
[Lichess puzzle database](https://database.lichess.org/#puzzles) (CC0) and is
not committed: CI builds it before building the app.

Without it the app still runs. Settings › Puzzle library downloads the full
database and imports it on the device.

To build it locally (needs Rust and `curl`):

```sh
tool/fetch_puzzles.sh
# or, from an export you already downloaded:
PUZZLE_CSV=~/Downloads/lichess_db_puzzle.csv.zst tool/fetch_puzzles.sh
```
