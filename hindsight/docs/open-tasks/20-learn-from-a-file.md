# Learn from every game in a PGN file

**Size** M · **You need** Flutter

## Today

Open a PGN file with 40 of your games, and you may pick one. Fetched games have "Learn from all"; a file doesn't. Players who keep their tournament games in a file have to open it 40 times.

## What to build

- On the list of games in a file, tick the games you want, or all of them, and "Learn from these".
- Ask once who you are: the app suggests the name that appears in most games, and you can choose another.
- They are analysed in the background, like fetched games.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/import/game_picker_screen.dart` and `openPgnText` in `lib/ui/import/import_flow.dart`.
- `lib/ui/import/fetch_games_screen.dart`: `_learnAll` builds a list of `BatchGame` and hands it to `batchAnalyzerProvider`. Share it instead of copying it.
- `sideFor` in `import_flow.dart` finds your side by name.

## Watch out for

- `sideFor` falls back to White when no name matches. For learning that would teach the coach someone else's mistakes. Leave such games out and say how many.
- "Kasparov, G." and "Garry Kasparov" may be one person. Let the player tick more than one name.
- Files can hold thousands of games. Cap a batch, say so, and keep the list quick.
- Games that can't be read are skipped, with their number at the end.

## Done when

- Tests cover the suggested name, games without the player, a broken game in the middle, and the cap.
- A tap on a single game still opens it as it does today.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
