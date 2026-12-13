# Hindsight

Hindsight is an on-device chess game reviewer for Android and iOS, built with Flutter.
You give it a finished game and it shows:

- what each move was worth (Best, Excellent, Good, Inaccuracy, Mistake, Blunder, and Book, Forced, Brilliant, Great and Miss),
- each player's accuracy and Game Rating,
- a grade for each phase,
- an opening report,
- plain-language coach notes.

It does nothing else: no playing, puzzles, accounts or ads. Everything runs offline except fetching games by username.

The name, logo, icons, palette and piece sets are original.

The interface follows the flow of a game review (headline accuracy, a short coach line, the evaluation graph, key moves, then a move-by-move walk-through) with its own design. It is described in [docs/ui-redesign-plan.md](docs/ui-redesign-plan.md).

## Layout

| Path | What it is |
| --- | --- |
| `lib/` | The app: Home, Analyzing, Review Summary, Review, Advanced Settings |
| `lib/design/` | Design system: colour, type and spacing tokens, theme, buttons, rows, sheets, move badges, icons |
| `assets/fonts/` | Geist and Geist Mono (OFL) and Phosphor icon fonts (MIT) |
| `packages/review_core/` | Pure Dart scoring package: classification, accuracy, Game Rating, Divider port, openings, coach text. No Flutter, fully unit-tested |
| `packages/stockfish_bridge/` | Flutter FFI plugin that compiles Stockfish 19 into the app |
| `assets/config/review_config.json` | Every threshold and weight used by the review (see [Tuning](#tuning-the-review)) |
| `assets/book/book.sqlite` | Opening book (built by `tool/build_book.py`) |
| `assets/openings/` | Named opening lines from lichess-org/chess-openings (CC0) |
| `assets/nnue/` | Stockfish's network; downloaded, not committed |
| `tool/` | Data and calibration scripts (Python) |

## Building

You need:

- Flutter 3.50 or later (Dart 3.14).
- For Android: the Android SDK with an NDK and CMake. The engine is C++.
- For iOS: Xcode and CocoaPods.
- Python 3 for the tools.

```sh
tool/fetch_nnue.sh          # Stockfish 19's network, ~98 MB, checked by SHA-256
flutter pub get
flutter run                 # a connected phone or emulator

flutter build apk --release --split-per-abi
flutter build ipa --release
```

### Chess.com contact address

Chess.com asks API clients to put a contact address in their User-Agent. The app sends `Hindsight/1.0 (chess game review app)`. To add your address, build with:

```sh
flutter build apk --dart-define=CONTACT_EMAIL=you@example.com
```

### Desktop development builds

`flutter run -d linux` works for development: the engine builds for Linux too. Two environment variables stand in for phone features:

- `HINDSIGHT_OPEN_PGN=/path/game.pgn` opens a file at launch, like "Open with".
- `HINDSIGHT_TEXT_SCALE=1.6` simulates a large system text size.

Sound needs GStreamer's WAV plugin (`gstreamer1.0-plugins-good`).

### Tests

```sh
cd packages/review_core && dart test     # scoring package
flutter test                              # app: import client, settings, helpers
python3 tool/calibrate.py selftest        # calibration model vs the Dart package
```

The Divider acceptance test compares the port with Lichess's own split on 50 games. It is skipped until the fixture exists:

```sh
python3 packages/review_core/tool/fetch_lichess_divisions.py --user <lichess-user> --max 60
```

## Releases and CI

Two GitHub Actions workflows build the app:

| Workflow | Runs on | Does |
| --- | --- | --- |
| [Android CI](../.github/workflows/android-ci.yml) | Pull requests and pushes to `main` that change `hindsight/`, or *Run workflow* in the Actions tab | `flutter analyze`, the app and `review_core` tests, then a release-mode arm64 APK. The APK is under *Artifacts* on the run's page for 14 days. It is signed with a throwaway debug key, for testing only |
| [Android release](../.github/workflows/android-release.yml) | Pushing a tag like `v1.0.0` | The same checks, then signed APKs (universal and one per ABI), an app bundle for Google Play and `SHA256SUMS.txt`, published on the repository's Releases page with install notes |

Both share their setup (Java 21, Flutter, Gradle cache, the Stockfish network) in [`.github/actions/setup-hindsight`](../.github/actions/setup-hindsight/action.yml). Its `flutter-version` input pins Flutter; change it there when moving to a new Flutter release.

### Publishing a release

```sh
git tag v1.0.0
git push origin v1.0.0
```

The version name comes from the tag; `pubspec.yaml`'s version is only for local builds. A suffix (`v1.1.0-beta.1`) makes a pre-release. The version code is the workflow's run number, so it always increases, and every file in a release shares it, so a phone can switch between the universal and per-ABI APKs. To rebuild an existing tag, run *Android release* from the Actions tab and enter the tag.

### Signing key (once, before the first public release)

Android installs an update only if it is signed with the same key as the installed app. Create an upload key and keep a backup of it outside the repository: if it is lost, everyone has to uninstall the app (and lose their saved reviews) to get later versions.

```sh
keytool -genkeypair -v -keystore upload-keystore.jks -storetype PKCS12 \
  -keyalg RSA -keysize 4096 -validity 10000 -alias upload
```

Add it as repository secrets (Settings → Secrets and variables → Actions), or with the GitHub CLI:

```sh
base64 -w0 upload-keystore.jks | gh secret set ANDROID_KEYSTORE_BASE64   # macOS: base64 -i upload-keystore.jks
gh secret set ANDROID_KEYSTORE_PASSWORD
gh secret set ANDROID_KEY_ALIAS --body upload
gh secret set ANDROID_KEY_PASSWORD        # optional: PKCS12 keys share the store password
```

Without these secrets a release is still published, signed with a temporary key; the workflow and the release notes both warn about it.

To sign local release builds with the same key, create `android/key.properties` (ignored by git):

```properties
storeFile=/absolute/path/to/upload-keystore.jks
storePassword=...
keyAlias=upload
keyPassword=...
```

### Who can download

Releases and artifacts of a private repository are visible only to people with access to it. For anyone to download the app, the repository has to be public, which also meets Stockfish's GPLv3 condition that the source be offered with the binaries. On a private repository, Actions minutes count against the account's monthly allowance.

## How Stockfish is bundled

`packages/stockfish_bridge` vendors the Stockfish 19 source (`src/stockfish`, with one small patch listed in `PATCHES.md`) and compiles it into the app:

- **Android:** the plugin's Gradle file builds `src/CMakeLists.txt` with the NDK for arm64-v8a, armeabi-v7a and x86_64.
- **iOS:** the podspec compiles the same sources for arm64 and the simulators.
- **Linux:** `linux/CMakeLists.txt`, for development.

How it runs:

- The engine runs in-process, on its own native thread. `stockfish_bridge.cpp` redirects its UCI input and output to in-memory queues and exposes them over C.
- Dart drives it from a background isolate (`StockfishEngine`), so analysis never blocks the UI.
- The NNUE network is an app asset. On first launch it is copied to app storage, then passed with `setoption name EvalFile`.
- Threads and hash come from Advanced Settings.
- Analysis pauses while the app is in the background.

To update Stockfish:

1. Replace `src/stockfish` and reapply `PATCHES.md`.
2. Update the network name and SHA-256 in `tool/fetch_nnue.sh` and `lib/engine/engine_host.dart`.
3. Change the `sf19` prefix of `AppSettings.engineKey` so cached reviews are marked stale.

### Licence (GPLv3)

Stockfish is GPLv3, and Hindsight links it into the app binary. So any build you distribute must be under the GPLv3 (or a compatible licence), with its complete source offered to users.

If you need a closed-source app, the engine has to be replaced with one whose licence allows that. Decide this before distributing.

Other licences:

- Opening names: CC0.
- `divider.dart`: a port of Lichess's MIT-licensed `Divider.scala`; the notice is kept in the file.
- Geist and Geist Mono: SIL Open Font License 1.1 (`assets/fonts/OFL.txt`).
- Phosphor icons: MIT (`assets/fonts/Phosphor-LICENSE.txt`). The font files are bundled and used through `lib/design/icons.dart` rather than the `phosphor_flutter` package, which fails to compile on Flutter 3.50 (it subclasses `IconData`, which that release forbids).

## The review pipeline

1. **Import.** The app parses the main line of the PGN; variations and comments are ignored, except `[%clk]`. It reads SetUp/FEN, players, ratings and time control.
2. **Quick pass.** Depth 12, MultiPV 5, on every position. This drives the first summary, and Game Rating needs its top five moves.
3. **Full pass.** At the chosen strength (Fast 12, Standard 18, Deep 22 or Custom), MultiPV 2. It refines the review live while you read it.
4. **Scoring** (`review_core`):
   - Expected points use slope k = 0.00368208, bent by rating when rating-aware.
   - Moves are classified.
   - Accuracy uses Lichess's formula.
   - Game Rating uses the Regan–Haworth move-choice model with a rating prior.
   - Phases use the Divider port, then get grades, the opening report, key moments and coach text.
5. **Cache.** Analyses are stored by a hash of the game (start position and moves), together with the engine settings they used.
   - Opening a cached game re-scores it from the stored analysis with the current classification settings and config.
   - If the engine settings have changed since, the review is marked stale and the app offers to re-run it.

## Tuning the review

`assets/config/review_config.json` holds every number. **Bump `version` whenever you change it**, so cached reviews are recomputed.

| Section | Controls |
| --- | --- |
| `winProbability` | EP curve slope `k`, centipawn clamp, and the rating-aware bend (`ratingAware.base`/`slope`/`min`/`max`) |
| `classification.thresholds` | Expected-points loss limits: Excellent ≤ 0.02, Good ≤ 0.05, Inaccuracy ≤ 0.10, Mistake ≤ 0.20 (inclusive), else Blunder |
| `classification.strictness` | Multipliers on those limits for Lenient / Standard / Strict |
| `classification.book` | Book frequency (`minGames` 50), soundness (`maxLoss` 0.05), and the thematic allowlist (Bongcloud and friends) |
| `classification.brilliant` | Sacrifice size (`minSacrifice` 3 points, or 2 below rating 1200), and the conditions it must meet |
| `classification.great` | Only-move gap, turnaround bands, check escapes, `winningCaptureMinGain` (see below) |
| `classification.miss` | When failing to cash in a winning position counts as a Miss |
| `accuracy` | Lichess accuracy constants, volatility window and weights, accuracy credited to Book moves |
| `gameRating` | Rating grid, sensitivity s(R), consistency c, tempering τ, lapse rate, prior (opponent weight w, σ₀), scoring-move rules; `byTimeControl` and `ratingScales` hold fitted overrides |
| `phases` | Divider thresholds |
| `phaseGrades` | Minimum scoring moves, performance prior, Δ bands for each icon, blunder overrides |
| `keyMoments` | How many key moments, and the minimum swing |

Choices to know about:

- **Great excludes winning captures.** A capture that wins material by static exchange (`winningCaptureMinGain`, 2 points) is graded Best, not Great. Finding a free piece is not a great move. Set it to 0 to turn this off.
- **Lapse rate.** `lapseRate` 0.02 mixes a small uniform chance into the Game Rating model, so one wild move can't send the estimate to the grid's edge.
- **Rating scales.** Lichess and Chess.com ratings are different scales. The game's Site header picks the parameter table. Chess.com games use Chess.com's time-control boundaries (rapid from 10 minutes).

## Calibration

The Game Rating starting parameters are principled guesses. `tool/calibrate.py` fits them to real games, offline, once per release.

```sh
pip install -r tool/requirements-calibration.txt

# 1. Collect rated games, filling every 100-point band of each time class.
python3 tool/calibrate.py collect-chesscom --seeds seeds.txt \
    --contact you@example.com --out data/chesscom.jsonl
#    Optional, on its own rating scale:
python3 tool/calibrate.py collect-lichess-db \
    --pgn lichess_db_standard_rated_2026-10.pgn.zst --out data/lichess.jsonl

# 2-5. Analyse with Stockfish at the app's quick-pass settings, run the
#      app's review on every game, fit, and write the config.
python3 tool/calibrate.py run --games data/chesscom.jsonl data/lichess.jsonl \
    --stockfish /usr/local/bin/stockfish --recorded data/recorded.csv \
    --work data/work --out assets/config/review_config.json
```

What `fit` does:

- **s(R) and c(R)** are fitted per time control by maximum likelihood, with R = each player's listed rating.
- **τ** is set so the 80% intervals contain the listed rating 80% of the time on held-out games.
- **w and σ₀** are set to minimise the mean absolute error against Game Ratings that Chess.com displayed. The target is ≤ 150 on held-out players.
- **Phase-icon band edges** are fitted when you record phase icons.

Fitting needs the recorded file. Chess.com's API doesn't include Game Rating, so it is recorded by hand: `url,side,game_rating[,opening,middlegame,endgame]`, one row per reviewed player. Phase columns hold icon names (`best`, `mistake`, …) or `-`.

The script also:

- checks on every run that its port of the model reproduces the app's Game Rating;
- writes a `_calibration` block with the fit statistics;
- bumps `version`.

Run `selftest` after changing either implementation.

## Other tools

| Script | Purpose |
| --- | --- |
| `tool/build_book.py` | Builds `book.sqlite` from the named lines, plus Lichess database games (2200+, CC0) for frequency counts. The committed book has the named lines only. Run it with `--pgn` to add frequencies, so Book follows the 50-game rule rather than named lines alone |
| `tool/fetch_nnue.sh` | Downloads the network and checks its SHA-256 |
| `tool/make_icons.py` | Draws the launcher icons (Android legacy and adaptive, iOS): the ivory mark on graphite, the same glyph the app paints in `HindsightMark` |
| `tool/make_sounds.py` | Synthesises the four sound effects |
