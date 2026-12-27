# Fetch older games, and only the kind you want

**Size** M · **You need** Flutter, HTTP

## Today

"Fetch games" shows the 20 newest from Chess.com or Lichess. Someone who played 20 bullet games last night can't reach the rapid game they want to study.

## What to build

- "Load more" at the end of the list, 20 at a time.
- Filters for speed: bullet, blitz, rapid, classical. The choice is remembered.
- "Learn from all" says how many games it means, and takes what is listed.

## Where to look

Paths start in `hindsight/`.

- `lib/data/online_games.dart`: `recentGames`, `_chessCom` and `_lichess`.
- `lib/ui/import/fetch_games_screen.dart`.
- Lichess takes `until` and `perfType` in its [export API](https://lichess.org/api#tag/Games/operation/apiGamesUser). Chess.com has one archive per month, which the code already walks from the newest back.

## Watch out for

- Be a good guest: one request at a time, as now, and don't fetch the same month twice while the screen is open.
- With a filter, Chess.com may need many months for 20 games. Stop after a few, show what there is, and let "Load more" go on from there.
- The two sites name speeds differently (`classical`, `daily`, `ultraBullet`). Games sent by post belong nowhere near bullet.
- `until` can return the last game again. Don't list it twice.
- Fetching happens only when the player asks.

## Done when

- `test/online_games_test.dart` covers a second page, a filter and the end of the list for both sites with `MockClient`, and that requests stay one at a time.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
