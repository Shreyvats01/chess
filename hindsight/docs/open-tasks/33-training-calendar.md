# A calendar of your training days

**Size** M · **You need** Rust, Flutter

## Today

The coach stores every day you trained: minutes, puzzles, and rest days from your plan. The app shows a streak, one number that a single missed day resets. What you did over the last months can't be seen.

## What to build

- On *Progress*, a calendar of the last weeks with a mark for each day you trained, stronger for a longer session. Going back goes month by month.
- A tap on a day says what it was: "Tuesday, 14 October: 18 minutes, 22 puzzles, 17 solved."

## Where to look

Paths start in `hindsight/`.

- `rust/coach_core/src/store.rs`: `daily_range(from, to)` returns the rows, and `DailyRow` says what is in one, rest days included.
- `rust/coach_core/src/coach/views.rs` for how views are put together, and `rust/coach_api/src/api/coach.rs` for the bridge. The call that is missing is about ten lines.
- `lib/ui/progress/progress_screen.dart` for the place, `lib/design` for the colours.

## Watch out for

- **Calm** is one of the project's rules. A day without training is an empty square: no red, no cross, no "you missed". A rest day in a plan is a rest day.
- The switch that hides quests, badges and streaks doesn't hide this. It is a record, not a reward.
- Days are the player's local days, counted as in `Clock::local_day`. Use `dateOf` in `lib/ui/plan/plan_text.dart`, and check the change to summer time.
- Weeks start on Monday in some places and on Sunday in others. `MaterialLocalizations` knows.
- The strength of a mark can't be the only sign. The spoken label gives the minutes.

## Done when

- A Rust test covers an empty range, a rest day and the order.
- Widget tests cover an empty month and a tap on a day, and screenshots show it in light and dark.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
