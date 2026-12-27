# See the puzzles you solved and missed

**Size** L · **You need** Rust, Flutter

## Today

The coach remembers every puzzle you tried: when, how long it took, and whether you solved it. You can't see any of it. "What was that nice one yesterday?" has no answer.

## What to build

- From *Progress › Training*, a list of your puzzles, newest first: a small board, the theme, its rating, solved or missed, and the time.
- Filters for missed ones and for a theme.
- A tap opens the puzzle to try again, without any effect on your rating.

## Where to look

Paths start in `hindsight/`.

- `rust/coach_core/src/store.rs`: the table `puzzle_attempt` and `attempts_since`, `AttemptRow`.
- `rust/coach_core/src/pack.rs`: `find(pid)` gets a puzzle from the library by its id.
- `rust/coach_api/src/api/coach.rs`: the bridge. Nothing in it returns attempts today.
- `lib/ui/progress/progress_screen.dart`, and `ListDrills` in `lib/ui/train/drill_screen.dart` for playing one again.

## Watch out for

- A player may have thousands of attempts. Fetch a page at a time, "older than this one", and never the whole table.
- The library can be removed or replaced, so `find` may return nothing. The row then shows its date and result, without a board.
- Trying again must not be recorded as a rated attempt. Check what `record` does with it before you choose how to do it.
- [Regenerate the bindings](https://github.com/Shreyvats01/chess/blob/main/hindsight/docs/building.md#changing-the-rust-api) after changing the API.

## Done when

- Rust tests cover the pages, both filters, and a puzzle that is no longer in the library.
- A Rust test shows that trying again leaves every rating as it was.
- A widget test covers the list, a filter and the empty state.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
