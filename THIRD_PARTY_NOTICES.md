# What Hindsight contains from others

Hindsight itself is [GPL-3.0-or-later](LICENSE). It has to be: Stockfish, shakmaty and dartchess are under the GPL and are part of the app. If you pass on a build, also a changed one, you have to offer its complete source under the same licence. A closed-source app can't be made from this code.

| What | Where | Licence |
| --- | --- | --- |
| [Stockfish 19](https://github.com/official-stockfish/Stockfish), the engine, and its network | `packages/stockfish_bridge/src/stockfish`; the network is downloaded | GPL-3.0 |
| [Maia-3](https://github.com/CSSLab/maia3) by the University of Toronto's CSSLab, the models of how people play | Downloaded; the small one is in the app | Used with permission. See below |
| [Lichess puzzle database](https://database.lichess.org/#puzzles) | Downloaded, and bundled as a starter pack | CC0-1.0 |
| [Lichess opening names](https://github.com/lichess-org/chess-openings) | `assets/openings` | CC0-1.0 |
| [Lichess open database](https://database.lichess.org/#standard_games), how players score with each opening | Counted in `assets/book/book.sqlite` | CC0-1.0 |
| Lichess's `Divider`, which finds the phases of a game | Ported in `packages/review_core/lib/src/divider.dart` | MIT, notice in the file |
| [dartchess](https://pub.dev/packages/dartchess), [shakmaty](https://crates.io/crates/shakmaty), the rules of chess | Packages | GPL-3.0 |
| [fsrs](https://crates.io/crates/fsrs), spaced repetition | Package | BSD-3-Clause |
| [tract](https://crates.io/crates/tract-onnx), runs the models | Package | MIT or Apache-2.0 |
| [flutter_rust_bridge](https://crates.io/crates/flutter_rust_bridge), [rusqlite](https://crates.io/crates/rusqlite), [ruzstd](https://crates.io/crates/ruzstd) | Packages | MIT |
| [cargokit](https://github.com/irondash/cargokit), builds the Rust part for phones | `packages/coach_bridge/cargokit` | MIT or Apache-2.0, see its `LICENSE` |
| [Geist and Geist Mono](https://github.com/vercel/geist-font), the typefaces | `assets/fonts` | OFL-1.1, see `OFL.txt` |
| [Phosphor](https://phosphoricons.com), the icons | `assets/fonts` | MIT, see `Phosphor-LICENSE.txt` |

Paths are inside [`hindsight/`](hindsight). The other packages are listed with their versions in `pubspec.lock` and `rust/Cargo.lock`; all of them have licences that go with the GPL.

The name, the logo, the piece sets, the palette and the sounds are Hindsight's own work.

**Maia-3.** The models are not in this repository. The maintainer has permission to use them in Hindsight. If you publish your own version of the app, read the terms of the [Maia project](https://github.com/CSSLab/maia3) first, or leave the models out: the app works without them, except for human-like opponents and the "at your level" notes.

Chess.com and Lichess are names of their owners. Hindsight reads their public game archives and is not affiliated with either.
