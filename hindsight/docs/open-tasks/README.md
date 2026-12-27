# Open tasks

Thirty-five changes that would make Hindsight better, each written so that someone new to the project can pick it up and turn it into a pull request. Every one says what is missing, where the code is, what usually goes wrong, and when it is done.

| Size | What it means |
| --- | --- |
| S | One or two files. A good first contribution |
| M | Several files, or a new screen or widget |
| L | Several layers, a stored format, or a design to agree on first. Can be more than one pull request |

## Playing

| | Task | Size | You need |
| --- | --- | --- | --- |
| 1 | [Set your own time control](01-custom-time-control.md) | S | Flutter |
| 2 | [Play again from the result card](02-play-again.md) | S | Flutter |
| 3 | [Start a game from any position](03-start-from-a-position.md) | L | Flutter, chess rules |
| 4 | [Play on from a position in a review](04-play-on-from-review.md) | M | Flutter |
| 5 | [Premoves](05-premoves.md) | L | Flutter, state machines |
| 6 | [Sounds for check, the end of a game and low time](06-more-sounds.md) | S | Flutter, a little Python |
| 7 | [A switch for vibration](07-vibration-switch.md) | S | Flutter |
| 8 | [Choose a promotion on the board, and always a queen if you like](08-promotion.md) | M | Flutter |
| 9 | [Play and review with the keyboard](09-keyboard.md) | M | Flutter |

## The board

| | Task | Size | You need |
| --- | --- | --- | --- |
| 10 | [Draw your own arrows and circles](10-draw-on-the-board.md) | M | Flutter, gestures |
| 11 | [A board you can use with a screen reader](11-board-for-screen-readers.md) | L | Flutter semantics, TalkBack or VoiceOver |
| 12 | [A board for eyes that see less contrast or colour](12-high-contrast-board.md) | M | Flutter, design |

## Reviews

| | Task | Size | You need |
| --- | --- | --- | --- |
| 13 | [Search and filter your reviews, and reach the old ones](13-find-a-review.md) | M | Flutter, SQL |
| 14 | [Undo deleting a review](14-undo-delete.md) | S | Flutter |
| 15 | [Export a review as an annotated PGN](15-annotated-pgn.md) | M | Dart, PGN |
| 16 | [Save a review as a picture](16-review-picture.md) | M | Flutter, design |
| 17 | [Show how long you thought about each move](17-time-per-move.md) | M | Flutter, custom painting |
| 18 | [Write notes on a move](18-notes.md) | L | Flutter, SQLite migrations |

## Getting games in

| | Task | Size | You need |
| --- | --- | --- | --- |
| 19 | [Fetch older games, and only the kind you want](19-more-online-games.md) | M | Flutter, HTTP |
| 20 | [Learn from every game in a PGN file](20-learn-from-a-file.md) | M | Flutter |
| 21 | [Open a game from a Lichess link](21-lichess-links.md) | M | Flutter, a little Kotlin |

## The coach's explanations

| | Task | Size | You need |
| --- | --- | --- | --- |
| 22 | [Say when a move ignored a threat](22-ignored-threat.md) | L | Dart, chess |
| 23 | [Explain a trapped piece](23-trapped-piece.md) | M | Dart, chess |
| 24 | [Explain an overloaded or removed defender](24-overloaded-defender.md) | L | Dart, chess tactics |

## Training

| | Task | Size | You need |
| --- | --- | --- | --- |
| 25 | [More endgames to practise](25-endgame-drills.md) | M | Endgame knowledge; hardly any code |
| 26 | [More strategy lessons](26-strategy-lessons.md) | M | Positional chess (about 1800 or better), a little JSON |
| 27 | [Guess the move in classic games](27-guess-the-move.md) | L | Flutter, chess history |
| 28 | ["Stop or go?": a drill for when to think](28-stop-or-go.md) | L | Rust, SQLite, Flutter |
| 29 | [A trainer for the names of the squares](29-coordinates.md) | M | Flutter |
| 30 | [More ways to play Puzzle Rush](30-rush-modes.md) | M | Flutter |
| 31 | [See the puzzles you solved and missed](31-puzzle-history.md) | L | Rust, Flutter |

## Openings and progress

| | Task | Size | You need |
| --- | --- | --- | --- |
| 32 | [An opening explorer that works offline](32-opening-explorer.md) | L | Flutter |
| 33 | [A calendar of your training days](33-training-calendar.md) | M | Rust, Flutter |

## The app and its tools

| | Task | Size | You need |
| --- | --- | --- | --- |
| 34 | [A page with the licences of everything in the app](34-licences-page.md) | S | Flutter |
| 35 | [Build the iOS app on every change that could break it](35-ios-build.md) | M | GitHub Actions, Xcode, CocoaPods |
