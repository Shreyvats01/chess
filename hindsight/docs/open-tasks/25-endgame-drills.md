# More endgames to practise

**Size** M · **You need** endgame knowledge; hardly any code

## Today

There are 12 endgame drills: basic mates, king and pawn, Lucena, Philidor, and bishop and knight. Many endings that decide real games are missing.

## What to build

- At least eight new drills. Suggestions: queen against a pawn on the seventh (a win, and the drawn rook's and bishop's pawn), the wrong bishop with a rook's pawn, opposite-coloured bishops two pawns down, two bishops against a king, Vancura, a rook behind a passed pawn, the outside passed pawn, and triangulation.
- For each, one idea in one or two sentences that a player at that rating can use.

## Where to look

Paths start in `hindsight/`.

- `rust/coach_core/data/endgames.json` holds them all: position, goal, move limit, skill, rating, idea.
- `rust/coach_core/src/endgames.rs`: what each field means, and the tests `the_catalogue_is_sound` and `tablebase_drills_have_the_stated_result`.
- `rust/coach_core/src/skills.rs` for the names of the skills, such as `pawn_endgames` and `queen_endgames`.
- `lib/ui/train/endgame_screen.dart` shows them by group.

## Watch out for

- The exact tables cover king and queen, king and rook, and king and pawn against a king. Everything else has `"judge": "engine"`, needs a `par`, and should be a clear win or a clear draw.
- Check every position with the seven-piece tables at [syzygy-tables.info](https://syzygy-tables.info), and say in the pull request what they gave.
- A draw to hold needs a real defence to find, not a position where every move draws.
- The ideas are your own words. Positions are free to use; sentences from a book are not.
- `limit` leaves room for a player who finds a slower win.

## Done when

- The Rust tests pass, and you have played each drill through on the app, both the right way and a wrong one.
- The drills are in order of difficulty within their group.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
