# review_core

What a reviewed game says: grades for the moves, accuracy, phases, the opening, and the explanations. Pure Dart, no Flutter and no engine: it gets the engine's lines and returns the review. Used by Hindsight; not published.

| File in `lib/src` | What it does |
| --- | --- |
| `classification.dart` | Best to Blunder, and Book, Forced, Brilliant, Great, Miss |
| `accuracy.dart`, `game_rating.dart` | Accuracy, and the rating a game was played like |
| `divider.dart`, `openings.dart`, `polyglot.dart` | Opening, middlegame and endgame; the opening's name; book moves |
| `explain.dart`, `reasons.dart`, `punish.dart`, `summary.dart` | The sentences: what a move did, why another was better, what happens next |
| `tactics.dart`, `training.dart` | The motifs on the board, and which moments become exercises |
| `config.dart` | Reads `assets/config/review_config.json`, which holds every threshold |

```sh
dart test
```

How the pieces work together, and how to tune them: [How a game is reviewed](../../docs/review.md).
