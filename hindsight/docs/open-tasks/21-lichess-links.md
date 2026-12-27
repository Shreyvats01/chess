# Open a game from a Lichess link

**Size** M · **You need** Flutter, a little Kotlin

## Today

Hindsight is in Android's share sheet. Share a game from the Lichess app and nothing happens, because what is shared is a link, and the app only accepts PGN text.

## What to build

- Sharing a Lichess game to Hindsight, or pasting its link where a PGN goes, fetches the game and opens the review.
- A link with `/black` reviews it from Black's side.
- For a Chess.com game link, say that the site offers no way to fetch one game by its link, and offer to fetch by username instead.

## Where to look

Paths start in `hindsight/`.

- `android/app/src/main/kotlin/dev/hindsight/hindsight/MainActivity.kt`: `pgnFrom` drops every text that doesn't pass `looksLikePgn`.
- `lib/platform/incoming_files.dart`: the texts arrive in Dart here.
- `lib/ui/import/paste_pgn_screen.dart` and `openPgnText` in `lib/ui/import/import_flow.dart`.
- `lib/data/online_games.dart`: `_get` with its waiting on "too many requests". Lichess gives one game at `https://lichess.org/game/export/{id}`.

## Watch out for

- A game id has 8 characters. A player's own link has 12, and the first 8 are the game. Studies, puzzles, tournaments and profiles have links too; say which kind works.
- Accept `lichess.org` over https only, and build the request from the id. Never fetch an address that was shared.
- Shared text can have words around the link.
- Without a connection, say so and keep the link, so that it can be tried again.
- A game that is still being played has no result yet. Don't review it.

## Done when

- A plain function turns text into a game id and side. Its tests cover all the shapes above, and links that only look like Lichess.
- You tried sharing from the Lichess app on a phone.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
