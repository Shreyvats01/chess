# "Stop or go?": a drill for when to think

**Size** L · **You need** Rust, SQLite, Flutter

## Today

*Train › Blunder check* asks "Is it safe?" and "Which of these two?". The third question was left out: is this a moment to stop and think, or can you play on? Using time in the wrong places costs many games, and nothing trains it.

## What to build

- A position from your games for three seconds, then two buttons: "Think" and "Play on".
- "Think" is right when only one move holds and the others lose a lot. "Play on" is right when several moves are about equal.
- The answer shows the best moves and what each is worth.

## Where to look

Paths start in `hindsight/`.

- `docs/coach-upgrade-plan.md`: search for "Stop or go?" for the idea and for why it was left out. The size of the gap between the best and second-best move is only kept for key moments, not for every move.
- `rust/coach_core/src/store.rs`: `MIGRATIONS`, and the `move_fact` table, which needs the gap.
- `lib/coach/game_digest.dart`: `moveFactsOf` builds what is stored. The engine's lines, from which the gap follows, are in the `GameAnalysis`; `packages/review_core/lib/src/training.dart` works it out for `onlyMoveGap`.
- `rust/coach_core/src/coach/checks.rs` and `lib/ui/train/checks_screen.dart` for the two questions that exist.

## Watch out for

- Existing games have no gap. The column is empty for them, and the drill only uses rows that have it. Don't write 0, which would read as "all moves are equal".
- Moves between the two limits are never asked about, like in the other drills. Put both limits in named constants.
- A forced recapture has a large gap and needs no thought. Leave those out.
- Until there are enough positions, don't show the drill, and say what is missing.
- After changing the API in `rust/coach_api`, [regenerate the bindings](https://github.com/Shreyvats01/chess/blob/main/hindsight/docs/building.md#changing-the-rust-api).
- It earns XP like the other checks. It moves no skill rating.

## Done when

- A migration test opens a database of the version before, with games in it.
- Rust tests cover the choice of positions, and a widget test one round.
- Good as three pull requests: storing the gap, choosing the questions, the screen.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
