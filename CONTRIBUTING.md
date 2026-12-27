# Contributing to Hindsight

Thank you for helping. This page tells you what to work on, how to set up, and what happens to your pull request.

- [Ways to help](#ways-to-help)
- [What fits, and what doesn't](#what-fits-and-what-doesnt)
- [Set up](#set-up)
- [Make a change](#make-a-change)
- [What we look for](#what-we-look-for)
- [Good places to start](#good-places-to-start)
- [Licence of your contribution](#licence-of-your-contribution)

## Ways to help

| You | Do this |
| --- | --- |
| Play chess | Send a position where the coach was [wrong or unclear](https://github.com/Shreyvats01/chess/issues/new?template=coach_mistake.yml) |
| Found a bug | [Report it](https://github.com/Shreyvats01/chess/issues/new?template=bug_report.yml), with the steps |
| Have an idea | [Describe the problem it solves](https://github.com/Shreyvats01/chess/issues/new?template=feature_request.yml) |
| Write code | Pick an [open issue](https://github.com/Shreyvats01/chess/issues), or a [good place to start](#good-places-to-start) |
| Write | Fix or shorten a document. Small pull requests need no issue |

Search the open issues first. Before you spend more than an evening on something, open an issue and say how you would do it, so that nobody's work is wasted.

## What fits, and what doesn't

Hindsight is a coach that runs on the phone. That decides a lot:

- **No server, no accounts, no online play, no ads, no tracking.** Nothing about the player leaves the phone.
- **Works offline.** The network is only for importing games and for downloads the player asks for.
- **Advice can be explained.** Every sentence comes from the engine, a rule or a small model that can be looked at. No language model writes it.
- **Honest numbers.** An estimate shows its range, and "not sure yet" is an answer.
- **Calm.** No dark patterns, no guilt over a missed day.

A change that goes against one of these won't be merged, however well it is made.

## Set up

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.50+, [Rust](https://rustup.rs) 1.97+, and for phones the Android SDK with an NDK. Details, and Linux and iOS: [Building and testing](hindsight/docs/building.md).

```sh
# Fork the repository on GitHub, then:
git clone https://github.com/<you>/chess.git
cd chess
git remote add upstream https://github.com/Shreyvats01/chess.git
cd hindsight
tool/setup.sh
flutter run            # or: flutter run -d linux
```

The code is mapped in [the app's README](hindsight/README.md#layout), and how the pieces work together in [the architecture](hindsight/docs/coach-architecture.md).

## Make a change

1. **Branch** from an up-to-date `main`: `git fetch upstream && git switch -c fix-castling-hint upstream/main`.
2. **Change one thing.** Two unrelated fixes are two pull requests.
3. **Add a test** that fails without your change. For a bug this comes first.
4. **Check it:**

   ```sh
   tool/format.sh          # formats Dart and Rust
   tool/check.sh --quick   # the app: a minute or two
   tool/check.sh           # everything a pull request has to pass on your machine
   ```

5. **Commit** with a subject that completes "This commit will…", up to about 72 characters, and a body that says *why* if it isn't obvious:

   ```
   Name the piece in a castling hint

   The hint said "move the king" for a move the player makes by
   dragging the rook, so it read as wrong.
   ```

6. **Note it** under *Unreleased* in [CHANGELOG.md](CHANGELOG.md) if a player would notice.
7. **Open a pull request** and fill in the template. Draft pull requests are welcome for early questions.

GitHub then checks [only what your change touches](hindsight/docs/releasing.md#only-what-a-change-touches): a new screen runs the app's tests in 2 to 3 minutes, a change to the coach also its simulations. *All checks passed* has to be green. For a first contribution, a maintainer has to start the checks.

A maintainer reviews every pull request. Expect questions, and ask back. Push further commits instead of rewriting the branch while a review is going on. If a week passes without an answer, a friendly comment is fine.

## What we look for

**Everywhere.** Follow the code around you. Comments say why, not what. No new dependency without a reason in the pull request, and its licence has to be compatible with the GPLv3.

**Dart and the interface**

- Colours, type, spacing and motion come from [`lib/design`](hindsight/lib/design), never from a number in a widget.
- Look at it in light *and* dark, on a small phone, and with large text (`HINDSIGHT_TEXT_SCALE=1.6`). Put screenshots into the pull request.
- Everything that can be tapped has a spoken label. Colour never carries a meaning alone.

**Words in the app**

- Short, calm, in the second person: "Your queen on h5 can be taken." No exclamation marks, no praise for its own sake.
- Say what happened on the board, then what to do instead.

**Rust and the coach**

- `cargo clippy` without warnings, no new `unsafe`, no panics on bad input.
- A change to how the coach decides needs a number: run the simulation that covers it and put before and after into the pull request ([Testing](hindsight/docs/coach-architecture.md#testing)).
- After a change to the bridge's API, [regenerate the bindings](hindsight/docs/building.md#changing-the-rust-api).
- Players' data outlives versions: a change to a stored format needs a migration and a test for it.

**The review's thresholds.** After any change to `review_config.json`, raise its `version`, or saved reviews keep the old grades ([Tuning](hindsight/docs/review.md#tuning)).

**Copied code.** Stockfish and cargokit are copies. Fix them upstream; a patch Stockfish can't do without goes into its [`PATCHES.md`](hindsight/packages/stockfish_bridge/src/stockfish/PATCHES.md). Never commit networks, models, puzzle packs, keys, or games of people who haven't agreed to it.

## Good places to start

Issues marked [good first issue](https://github.com/Shreyvats01/chess/labels/good%20first%20issue) are small and explained. These always help too:

- **Try it on your phone** and report the model, the Android version, and what felt slow or looked wrong.
- **Read the coach's explanations** against your own games, and report the ones a stronger player would disagree with.
- **iOS.** The project builds from the same code but has never been tried on an iPhone.
- **A licences page.** The app should show the licences of what it contains; Flutter's `showLicensePage` does most of it.
- **Accessibility.** Go through a game and a review with TalkBack.

## Licence of your contribution

Hindsight is [GPL-3.0-or-later](LICENSE). By opening a pull request you agree that your contribution is published under the same licence, and that you have the right to give it. You keep your copyright. If you bring in someone else's work, say so in the pull request and add it to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

By taking part, you agree to the [code of conduct](CODE_OF_CONDUCT.md).
