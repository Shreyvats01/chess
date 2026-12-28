<div align="center">

<img src=".github/images/icon.png" width="96" alt="">

# Mistook

**Blunder once. Not twice.**<br>
A chess coach that remembers your mistakes and trains you until they stop. It lives on your phone.

[![Checks](https://github.com/Shreyvats01/chess/actions/workflows/android-ci.yml/badge.svg?branch=main)](https://github.com/Shreyvats01/chess/actions/workflows/android-ci.yml)
[![Licence: GPL-3.0-or-later](https://img.shields.io/badge/licence-GPL--3.0--or--later-0F4C3A)](LICENSE)
[![Android 7.0+](https://img.shields.io/badge/Android-7.0%2B-0F4C3A)](https://github.com/Shreyvats01/chess/releases)
[![Contributions welcome](https://img.shields.io/badge/contributions-welcome-0F4C3A)](CONTRIBUTING.md)

[Download](https://github.com/Shreyvats01/chess/releases) · [Documents](mistook/docs/README.md) · [Contribute](CONTRIBUTING.md) · [Report a problem](https://github.com/Shreyvats01/chess/issues/new/choose)

<a href=".github/images/hindsight-film-1080p.mp4?raw=true"><img src=".github/images/film.webp" alt="Watch the film about Mistook, made when it was called Hindsight, 1 minute: the chess coach that learns from your games"></a>

<a href=".github/images/google-play"><img src=".github/images/screens.webp" alt="Eight screens: today's session, the review of Morphy's queen sacrifice in the Opera Game, a habit the coach has named, a blunder check in a game against the coach bot, the report of a game, a weekly plan, how each opening scores, and a puzzle in dark mode"></a>

</div>

No account, no ads, no server. The engine, the coach and your games stay on the device.

## What it does

- **Reviews your games** with Stockfish 19: what every move was worth, both players' accuracy, where the game turned, and why, in plain words. Step through the better line, or try the move again.
- **Remembers your habits.** The mistakes you repeat get a name ("You miss forks"), are trained on your own positions, and are watched in your later games until they stop.
- **Works on your openings:** how each one does in your games, the moves that cost you points and what to play instead, and another opening to try when one keeps losing.
- **Plans your practice.** Four questions, then two to eight weeks built around what costs you the most points. Each day is a session that fits your time.
- **Trains** puzzles at your level, openings, endgames, strategy, blunder checks and decisions against the clock.
- **Plays you** at your strength, with a blunder check and hints when you want them, and a focus mode when you don't.
- **Shows what changed:** your skills, your playing strength, and badges that measure your chess and not your time.

Games come in by PGN, or by username from Chess.com and Lichess. That and the optional larger downloads are the only times the app goes online.

## Install

Take `mistook.apk` from the newest release on the [releases page](https://github.com/Shreyvats01/chess/releases), open it on the phone, and allow the install when Android asks. Android 7.0 or newer.

> **Mistook was called Hindsight.** Release 1.0.0 still has the old name, and its file is `hindsight.apk`. Your phone sees Mistook as a new app, so take your data along: in Hindsight, *Settings › Backup › Save a backup*; in Mistook, *Settings › Backup › Restore from a file*. Then uninstall Hindsight.

The iOS project is set up but has not been tried on a phone. [Help is welcome](CONTRIBUTING.md#good-places-to-start).

## Build it yourself

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.50+, [Rust](https://rustup.rs) 1.97+, and the Android SDK with an NDK.

```sh
git clone https://github.com/Shreyvats01/chess.git
cd chess/mistook
tool/setup.sh     # checks your tools and fetches the engine's network
flutter run
```

More in [Building and testing](mistook/docs/building.md).

## How it works

```mermaid
flowchart LR
  UI["Flutter app<br><i>Dart</i>"]
  UI --> RC["review_core<br><i>Dart</i><br>grades moves, explains them"]
  UI --> SF["stockfish_bridge<br><i>C++</i><br>Stockfish 19"]
  UI --> CB["coach_bridge"]
  CB --> CC["coach_core<br><i>Rust</i><br>skills, habits, plans, puzzles"]
  CB --> MI["mind<br><i>Rust</i><br>Maia-3: how people play"]
  CC --> DB[("SQLite<br>on the phone")]
```

The coach is made of small models whose numbers can be explained: ratings for each skill, the points each weakness costs you, spaced repetition, and a planner. No language model writes the advice. [Read the architecture](mistook/docs/coach-architecture.md).

| Folder | What it is |
| --- | --- |
| [`mistook/lib`](mistook/lib) | The Flutter app |
| [`mistook/packages`](mistook/packages) | The review logic, the engine and the bridge to Rust |
| [`mistook/rust`](mistook/rust) | The coach and its command-line tools |
| [`mistook/docs`](mistook/docs/README.md) | Guides and design records |

## Contribute

You don't have to write code: a position where the coach was wrong is one of the most useful things you can send. [CONTRIBUTING.md](CONTRIBUTING.md) shows how to set up, what to check, and where to start. Everyone here follows the [code of conduct](CODE_OF_CONDUCT.md). Security problems go [here](SECURITY.md), not into an issue.

## Licence

[GPL-3.0-or-later](LICENSE). Mistook contains Stockfish, so every build you pass on has to come with its complete source under the same licence.

It stands on [Stockfish](https://stockfishchess.org), [Maia](https://maiachess.com), the [Lichess](https://lichess.org) puzzle database, opening results and opening names, [shakmaty](https://github.com/niklasf/shakmaty) and [FSRS](https://github.com/open-spaced-repetition). Everything it contains, with its licence: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Mistook is not affiliated with Chess.com or Lichess.
