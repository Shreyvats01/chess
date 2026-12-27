# An opening explorer that works offline

**Size** L · **You need** Flutter

## Today

The app contains an opening book: about 3,900 named openings, and how games between players of your rating went. Reviews and the opening trainer use it, but you can't look around in it.

## What to build

- A board with the book's moves under it. A tap plays one, Back takes it back.
- For each move: the name of the opening it leads to, and how White, draws and Black did in your rating range, with the number of games.
- A search by name: type "Caro" and go there.
- Ways in: from *Train › Your openings*, and from a review with the position on the board.

## Where to look

Paths start in `hindsight/`.

- `lib/data/book_repository.dart`: `movesFrom`, `namesAt`, `resultsAt`, `lineTo` and `resultBand` do nearly all of the reading.
- `lib/ui/train/opening_suggestion_screen.dart` shows results and how they are put into words.
- `lib/ui/widgets/board/chess_board.dart`: `onMove` for playing moves on the board.

## Watch out for

- The book has names and lines, but its `games` for a move are 0. Take the order from `lines`, and the results from `resultsAt` for the position *after* the move.
- Only some positions have results, about 3,100 rows in four rating ranges. Without them show no bar, not an empty one.
- 12 games prove nothing. Show the number, and hold back the percentage below a limit, as the suggestions do.
- A position can be reached by several move orders. The book goes by position, so your path has to be kept apart from it.
- A bar of three colours needs its numbers as text, and a spoken label.

## Done when

- You can leave the book by a move it doesn't know, are told so, and can come back.
- Tests cover the order of the moves, a transposition, a position without results, and the search.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
