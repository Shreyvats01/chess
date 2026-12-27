# More ways to play Puzzle Rush

**Size** M · **You need** Flutter

## Today

Puzzle Rush is three minutes and three mistakes, and that is it. When it ends you see a number. The puzzles you missed are gone, though they are the ones worth looking at.

## What to build

- Three modes: three minutes, five minutes, and "No clock" (until the third mistake). Each has its own best.
- At the end, the puzzles you missed as a list. A tap opens one to try again, without a clock.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/train/rush.dart`: `rushTime` and `rushLives` are constants, `RushClock` counts down, `RunSummary` is the last page.
- `lib/ui/train/drill_screen.dart`: `RushDrills` is the source. `ListDrills` plays a fixed list, which is what trying them again needs.
- `rust/coach_core/src/coach/finds.rs` reads the profile value `rush_best` for your records.

## Watch out for

- `rush_best` stays the best of three minutes. Players have one already. The new modes get their own keys.
- Records and badges should go on meaning three minutes. Look for every use of `rush_best` and of the mode `"rush"`.
- Trying a missed puzzle again is not a new attempt at your level. It must not change the rating.
- Without a clock there is nothing to count down. `RushStatus` has to do without it, and nothing should tick in the background.

## Done when

- `test/rush_clock_test.dart` covers the other lengths, and a widget test plays a run without a clock to the third mistake and opens a missed puzzle.
- The old best is still there after the update.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
