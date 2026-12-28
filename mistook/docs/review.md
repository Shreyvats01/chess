# How a game is reviewed

## The pipeline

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

## Tuning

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
