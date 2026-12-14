# The coach: architecture

Hindsight started as a game reviewer. The coach turns it into a trainer that remembers you. It learns from your games and your puzzles, finds what costs you the most, and builds a few minutes of practice each day. Everything runs on the phone. There are no accounts and no server, and no language model writes the advice.

This document covers:
- what the coach borrows from other products;
- how the pieces fit;
- the models behind the decisions;
- where the data comes from;
- how it is tested.

## What we borrowed

| Product | Idea taken | Left out |
| --- | --- | --- |
| Chess.com (Game Review, Insights, Coach) | Retry key moves after a review. Hints start with an idea before they show a piece. Insights across all your games | Server-side analysis, paywalls, generic lesson suggestions |
| Lichess (Puzzle Dashboard, "Learn from your mistakes") | Per-theme puzzle results. Your own mistakes as exercises. The open puzzle database itself | A dashboard that never builds a plan |
| Aimchess | Patterns across many games ("missed forks cost you…"). Tactics weighted toward weak themes | Cloud-only, subscription |
| Chessable MoveTrainer, the Woodpecker method | Spaced repetition of positions you got wrong | Fixed intervals: we use FSRS, which fits your own forgetting curve |
| Duolingo (Birdbrain, half-life regression) | Rating the learner and the item together and serving items at the right difficulty. Short sessions, streaks with freezes, XP, a daily goal, a path of units | Leagues and social features, which need a server |

## Pieces

```
Flutter UI (Dart): Today · Train · Play · Review · Progress
  lib/coach/            providers, CoachService, game digests, puzzle controller
  lib/session/          review session (existing), batch analyser
  ├── review_core       move classes, accuracy, explanations, motifs, training moments
  ├── stockfish_bridge  Stockfish 19 over FFI (C++)
  └── coach_bridge      flutter_rust_bridge plugin ──► rust/coach_api ──► rust/coach_core
rust/coach_tools        offline CLI: build-core, import, inspect, eval-tagger, simulate-planner, synth, bench-pack, probe
```

**Why Rust for the coach.** The same crate serves two jobs:
- the offline data tools: streaming 6M puzzles out of a zstd file, then validating and tagging them;
- the code on the phone: puzzle queries, the tagger, the skill model, FSRS and the planner.

So the build tools and the app share identical code. The libraries it needs are mature and run on phones:
- `shakmaty` for move generation (GPL-3.0, like the app);
- `fsrs`, the same scheduler and optimiser AnkiDroid and AnkiMobile ship;
- `rusqlite` with bundled SQLite;
- `ruzstd`, a pure-Rust zstd decoder.

`flutter_rust_bridge` 2 generates the Dart bindings, and cargokit builds the library for Android, iOS and Linux. Dart keeps the UI and the tested review code. Stockfish stays C++.

### Crates

| Crate | Role |
| --- | --- |
| `coach_core` | All logic. Modules: `chess` (FEN/UCI, packing, SEE), `themes` (128-bit theme sets), `skills` (21 coaching skills mapped to Lichess themes), `glicko`, `lichess` (CSV rows), `pack` (puzzle SQLite and queries), `builder` (core pack and full import), `tagger`, `memory` (FSRS), `model` (skills and impact), `planner`, `habits`, `lessons`, `tablebase` (exact KQK, KRK, KPK), `endgames` (the drill catalogue), `coach::openings` (the repertoire), `coach::facts` (your move record), `store` (coach.sqlite), `coach` (the facade) |
| `coach_api` | The bridge surface: one `Coach` behind a mutex, plain DTOs mirrored to Dart, a stream for import progress |
| `coach_tools` | `coach-tools`, the offline CLI |

## The coach's "brain"

All of it is small, explainable models, not a black box. Every number the UI shows comes from these.

1. **Evidence.**
   - Puzzles: each attempt records success, time and hints.
   - Games: each reviewed game becomes a `GameDigest`, built by `review_core`'s `trainingMoments`:
     - your mistakes, with the position, the move, the best line, the punishing line, the expected-points loss, the phase, the clock and the motif;
     - critical moves you found, where the best move beat the next by at least 0.15 expected points.

     The Rust tagger then labels each moment with themes from the best and punishing lines.
2. **Skill ratings (Glicko-2).** There are 21 skills: forks, pins and skewers, mating patterns, back rank, loose pieces, defence, endgames by type, conversion, time management, and others.
   - A puzzle is a game against an opponent at the puzzle's rating, with its deviation.
   - Solving with hints scores less than 1.
   - A mistake in your game is a loss against a virtual puzzle of the moment's difficulty, with a wide deviation so one game can't swing much. A critical move found is a win.
3. **Impact.** For each skill, an average of the expected points you lose per game. It starts as a plain mean, then turns into an exponential average (α = 0.1) after ten games. This is what "What's costing you points" shows.
4. **Priority.**
   - Formula: impact × rating gap (how far the skill sits below your overall rating).
   - The planner draws one Thompson sample of it, taking both the rating and the impact from their uncertainty. A skill it knows little about still gets tried.
   - Before any games are in, unexplored skills follow the path's order.
5. **Memory (FSRS-6).**
   - Every mistake from your games and every failed puzzle becomes a card.
   - A card is graded from success, hints and time against a target time, and returns just before you would forget it (90% target retention).
   - Once 400 reviews are logged, the optimiser refits the parameters to your own history.
6. **Planner.** It builds a session for your time budget:
   - warm-up (target 85% success);
   - due reviews;
   - your own recent mistakes;
   - a focus block on the chosen skill;
   - a mix.

   Puzzles are picked where your expected score is about 75%. Three misses in a row lower the pitch, and three quick clean solves raise it. Inside the focus block, a small bandit chooses between a lesson and plain practice, rewarded by rating gained per minute. Every block carries a "Why this?" with the numbers behind it.
7. **Habits.** XP, a daily goal (20, 50 or 100 XP), and a streak that counts days the goal is met. A freeze is earned every 7 days, up to 2.
8. **Path.**
   - Each unit is a short concept card (text written for Hindsight), two worked examples from the puzzle database, three practice puzzles, and stars.
   - Units are ordered by what will help most.

The `coach-tools simulate-planner` run checks the loop end to end. It generates synthetic learners with hidden weaknesses and has them play 30 days. The planner finds the weakest skill in its bottom three for every learner, and spends about a third of focus time on it.

## Data

### Puzzles

The [Lichess puzzle database](https://database.lichess.org/#puzzles) is CC0 and holds about 6 million puzzles. Each has a Glicko-2 rating and deviation, a popularity score, a play count, themes and opening tags.

| Pack | Built by | Contents |
| --- | --- | --- |
| Core, bundled | `tool/fetch_puzzles.sh` → `coach-tools build-core` (CI) | Stratified by theme × 100-point band (≤ 70 per cell, ≤ 3,000 per band), popularity ≥ 80, ≥ 200 plays, RD ≤ 85 |
| Full, optional | Settings › Puzzle library, on the phone | "Best" (popularity ≥ 85, ≥ 300 plays, RD ≤ 80; about 1M) or "Everything" (all but the disliked and barely played; about 3M) |

Every row is checked before it goes into a pack: its moves must be legal (shakmaty) and the line must end on the solver's move. The export is read by a pure-Rust zstd decoder (`ruzstd`, so phones need no native library). It handles every frame of a file, steps over skippable frames (the Lichess export starts with one, as `pzstd` writes it), and checks each frame's checksum. A row that is not text is counted and skipped, and a file that gives no rows is an error, not an empty pack. If the build still fails in CI, `tool/fetch_puzzles.sh` checks the download with the `zstd` tool and builds from its output. Positions and moves are stored packed, and themes as a bitmask. Queries use a rating index, filter on the bitmask, and skip puzzles you have seen.

The core pack is not committed. CI builds it from the monthly export and caches it, like the Stockfish network. A checkout without it still runs: the app offers the download in Settings, and tests use synthetic rows (`coach_core::synth`).

### coach.sqlite

The coach's own database lives in the app's support folder.

| Table | Holds |
| --- | --- |
| `profile` | Key/values: goal, budget, level, onboarding, Rush best, learned games |
| `skill`, `skill_history` | Glicko-2 per skill, impact, daily snapshots for trends |
| `puzzle_attempt` | Every attempt: puzzle, time, result, hints, mode, rating before and after |
| `game`, `game_event` | Digests of learned games and their moments |
| `card`, `review_log` | FSRS cards and every grade (the optimiser's input) |
| `repertoire`, `repertoire_game` | Your openings: each move by position and side, with games, points lost, book and the best move; the games already counted |
| `move_fact` | Every judged move of your games (not book, not forced): position, move, best move, expected points before and lost, class, phase, clock. The newest 40,000 are kept |
| `session` | Daily sessions and lessons: plan JSON, progress, XP |
| `daily` | XP, minutes, puzzles, goal met (streaks) |
| `bandit_arm` | Rating gained per minute for each activity (lesson or practice) |
| `lesson_progress` | Step and stars per path unit |

## The app

| Tab | What it does |
| --- | --- |
| Today | Coach line, streak, daily-goal ring, the session card (5, 10 or 20 minutes), due reviews, background analysis progress, weekly report |
| Train | Puzzles at your level, review, Puzzle Rush, your openings, endgames, by theme, the skill path |
| Play | A game against the coach bot (400 to 2800), with clocks and the coach's help. See "Playing the coach" below |
| Review | The original game reviewer. Finished reviews of your own games feed the coach. The summary offers "Learn from this game" for any game |
| Progress | Puzzle rating and trend, what costs you points, skills by group, accuracy by phase, time-trouble mistakes, when you slip, your openings, training totals |

Onboarding asks for your level, your daily goal, and optionally a Chess.com or Lichess username. "Learn from all" on the fetched list analyses those games in the background:
- a quick pass at depth 12 with MultiPV 3;
- it waits whenever a review on screen is using the engine.

## Playing the coach

The Play tab sets up a game: the bot's rating (the coach suggests your own), your colour, a time control, and how much the coach helps. A game survives an app restart, and a finished game goes to your reviews and through the background review, so the coach learns from it like any of your games.

### The bot

`StockfishBot` (`lib/play/bot.dart`) plays near a rating:
- from 1320 up, with Stockfish's own `UCI_Elo` limit;
- below it, with `Skill Level` and a depth cap, set by feel.

It thinks for a share of its clock (1/40 of what is left, plus most of the increment, between 0.1 and 3 s) and waits a human-looking moment before moving. While a game holds the engine, the background review waits and the review on screen pauses.

### Clocks

Clocks read a monotonic stopwatch, so a late timer never costs time. Each side's clock starts after both have moved. No clock runs while the game is out of sight, whether the app is in the background or the screen is closed.

### The coach's help

| Level | What you get |
| --- | --- |
| Off | A real game: no help, no takebacks |
| Blunder check | Before a move counts, the coach checks it |
| Hints | Blunder check, plus hints when you ask: the idea, then the piece, then the move |
| Coach | Hints, plus a line on each of your moves |

**How a move is checked** (`lib/play/game_coach.dart`, `position_judge.dart`):
1. While you think, a full-strength search runs on your position (depth 12, MultiPV 3, at most 0.8 s).
2. After you move, a second search runs on the new position (depth 10, at most 0.4 s). Neither is taken from your clock.
3. The move's loss in expected points is the review's own measure, from the first search's lines where possible, so the best move never shows a loss from search noise. It is classified with the review's own classifier.
4. A move that loses at least the threshold is held on the board with the reason, for example "Your bishop on a6 can be taken." or "This allows mate in one.", and the punishing reply is drawn as a red arrow. You choose: play it anyway, or take it back. A game that is already lost is left alone.
5. Without the engine, a quick check still runs: mate in one, and pieces left where they can be won (by static exchange evaluation).

**Training wheels that fade.** The threshold is 0.15 expected points until the coach knows your Blunder check skill. With "Ease off as I improve" on, the threshold rises in a straight line:
- 0.15 when the skill is 100 points below your overall rating;
- 0.35 when it is 200 points above.

So the check gets out of your way as you get better at checking your own moves, and it never lets a big blunder through.

**What the coach learns from the help.** The help used in a game is kept beside it (`play.assists.<review id>`) until the coach has learned the game:
- A move found after a hint or a warning earns no credit: its "found" moment is dropped.
- A move the check stopped and you took back is learned as a `caught` moment. It counts against the skills it shows, and it becomes a card, so you practise that position. It is left out of the game's own figures: mistakes, blunders, points lost, and what costs you points.

## Endgames

Train › Endgames holds 12 drills (`rust/coach_core/data/endgames.json`): the basic mates, king and pawn (winning and holding), the Lucena and Philidor positions, and bishop and knight. You take the side to move. The other side defends perfectly, and every move you make is judged, so a slip is caught on the move that makes it.

**Exact tables** (`coach_core::tablebase`). King and queen, rook or pawn against king are solved by retrograde analysis the first time they are needed, in about 0.3 s:
- Every legal position is stored with its distance to mate in plies, or as a draw: 512 KiB per ending.
- Mates are found first, then the search works outward one ply at a time. A won position is reached first by its quickest win. A lost one is settled only when its last escape is closed, so it gets its longest defence.
- King and pawn looks up promotions in the queen and rook tables, so its values are distances to mate too.
- Tests check the known longest mates (10 moves with the queen, 16 with the rook), textbook pawn endings, mirroring for Black, and that a spread of over 2,000 positions per table equals the minimax of its moves.

`coach-tools probe <fen> [--json]` prints a verdict and every move's value.

**The drill** (`lib/coach/endgame_controller.dart`):
- **Table drills.** Each of your moves is looked up. One that throws the result away (stalemate, a hanging queen, a pawn push that lets the king in front) stops play until you take it back or end the attempt. The defender plays the longest resistance. When you are the one holding a draw, the attacker plays the move that leaves you the fewest saving replies.
- **Engine drills.** Full-strength Stockfish plays the defence. A win counts as slipping below +2 pawns (unless the engine sees mate), and a hold counts as falling to −2.5. Background reviews wait while a drill uses the engine.
- **Finishing.** A drill ends at mate, at a safe promotion, or once the draw has been held for the set number of moves.
- **Stars.** A clean finish starts at three stars:
  - one star off for more than one wasted move against perfect play (or over par in an engine drill), and two off past four wasted moves (or past halfway from par to the limit);
  - one star off for any help (hints or takebacks), two for three or more.

  A drill finished after a slip counts as a miss.
- **Scheduling.** Each drill you have tried is a card (`endgame:<id>`) on the usual FSRS schedule. Its target time is 20 seconds a move, and its result updates the drill's skill. Endgame cards are kept out of the general review queue: the list marks them "Due again".

## Openings

Train › Your openings is built from your own games. Nothing is typed in.

**The repertoire** (`coach_core::coach::openings`, migration 3):
- Every game the coach learns from adds its first 24 plies, both sides', to a tree keyed by position (a FEN without move counters, so transpositions meet). Each game counts once.
- Each of your moves keeps:
  - how often you played it;
  - the expected points it lost on average;
  - whether it is a book move;
  - the review's best move there, and the other moves within 0.03 of it.
- **A leak** is a move of yours that is not book, costs at least 0.05 on average, and is not the best move. The threshold is lower than a game mistake's (0.08) because small losses repeat in every game you reach that position.
- **Leak cards.** Each leak becomes a card (`opening:<side>:<position>`) that starts with the opponent's move, like a puzzle. Playing the same move in a later game brings its card due again. A move that is already a game-mistake card is not carded twice.
- **Backfill.** Games learned before the repertoire existed can be added from the Openings screen. Their stored analyses are reviewed again, without the engine.

**The screen** (`lib/ui/train/openings_screen.dart`):
- White and Black are shown apart.
- Leaks are listed with the line that reaches them and are ordered by points lost over all games. Each one opens its card as a drill.
- **"Practise your lines"** (`lib/coach/opening_trainer.dart`) plays from the start:
  - Your opponents answer with the moves they actually played, as often as they played them. Where your games run out, the book's top moves answer.
  - Your move counts as right if it is the review's best move, one of the moves about as good, or one of your own sound moves (book, or under 0.03 lost).
  - Where you have no games yet, any book move counts as right.
  - After a miss, play waits for the better move. When the position has a leak card, the answer counts as that card's review.

## Your move record

Every game the coach learns from adds each judged move of yours to `move_fact` (migration 4): the position, your move, the best move, your expected points before it and what it cost, the review's class, the phase and your clock. These are facts, not anything learned. They do not depend on a model, so anything later fitted to them (the human-model layers in the plan) can be rebuilt from them. Games learned before the record existed are read in once, in the background, from their stored analyses.

**When you slip** (Progress). Your mistakes (moves classed mistake, miss or blunder) are compared across seven situations:
- winning, level or worse (expected points ≥ 0.7, between, ≤ 0.3);
- a low clock (under a tenth of the starting time, or 30 seconds), counted only for moves with a recorded clock;
- the opening, middlegame and endgame.

Each situation's mistake rate is tested against your other moves. A pattern shows only when all of these hold:
- at least 300 moves are on record, and at least 60 on each side of the comparison;
- a two-proportion z-test gives |z| ≥ 2.69 (5% two-sided, Bonferroni-corrected for the seven comparisons);
- the rate is at least a quarter higher.

Each pattern names the skill that trains it, and tapping it starts practice. Until there is enough evidence, the card says how many moves it has seen.

## Testing

```sh
cd rust && cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings
cargo run -p coach_tools -- simulate-planner        # planner on synthetic learners
cargo run -p coach_tools -- eval-tagger <csv.zst>   # tagger precision/recall vs Lichess's tags
cd packages/review_core && dart test                # motifs, training moments
cargo build -p coach_api && (cd packages/coach_bridge && flutter test)   # the bridge, end to end
flutter test                                         # widgets and controllers: Today, Progress, puzzles, batch pass, Play, endgames, openings
```

CI runs all of these except `eval-tagger`, which runs only when the puzzle export is present.

The endgame drill tests replay real table verdicts from `test/fixtures/endgame_probes.json`. To record new positions, run `cargo build --release -p coach_tools`, then run the tests with `UPDATE_ENDGAME_PROBES=1`.

## Next round

- **Human model (Phase 5 of the plan):** Maia-3 (5M parameters for low-end phones, 23M for others) as a frozen, rating-conditioned model of human play, with small personal layers on top learned from your move record: a rating fingerprint, a residual policy, an opening prior, a mistake predictor and a knowledge memory. It powers human-like bots (Shadow, Next-level, Nemesis, Rival) and "the best move you could realistically find". It waits for the model files. The weights' licence is unstated upstream, so the app will download them on request with attribution, never bundle them.
