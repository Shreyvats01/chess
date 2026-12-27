# Show how long you thought about each move

**Size** M · **You need** Flutter, custom painting

## Today

Games from Lichess, Chess.com and the bot carry the clock after every move, and the review shows it beside the names. It never shows how long a move took. Many mistakes come from moving too fast, or from having used up the time earlier.

## What to build

- Under the evaluation graph in the summary, a chart with one bar per move: yours up, your opponent's down, and your mistakes marked. A tap opens that move.
- One sentence when the numbers support it, such as "Your three mistakes took 4 seconds on average, your other moves 12." Otherwise no sentence.
- In the review, the time spent beside the clock.

## Where to look

Paths start in `hindsight/`.

- `lib/coach/game_digest.dart`: `thinkTimes(game, side)` already works out the milliseconds per move, increment included.
- `lib/ui/widgets/eval_widgets.dart`: `EvalGraph` for the style, and for tapping and dragging.
- `lib/ui/summary/summary_screen.dart`, and `PlayerStrip` in `lib/ui/review/review_screen.dart`.

## Watch out for

- Many games have no clocks, or only some. Then there is no chart, and no empty box.
- One long think flattens every other bar. A square-root scale helps, but then say what the bars mean.
- Claim nothing from two moves. Put the smallest number of moves the sentence needs in one named constant.
- The mark on a mistake needs a shape, not only a colour, and the chart a spoken summary.

## Done when

- The sentence comes from a plain function with tests: enough moves, too few, no clocks.
- A widget test taps a bar and lands on that move.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
