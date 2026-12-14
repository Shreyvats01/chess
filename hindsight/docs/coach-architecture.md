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
rust/coach_tools        offline CLI: build-core, import, inspect, eval-tagger, simulate-planner, synth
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
| `coach_core` | All logic. Modules: `chess` (FEN/UCI, packing, SEE), `themes` (128-bit theme sets), `skills` (21 coaching skills mapped to Lichess themes), `glicko`, `lichess` (CSV rows), `pack` (puzzle SQLite and queries), `builder` (core pack and full import), `tagger`, `memory` (FSRS), `model` (skills and impact), `planner`, `habits`, `lessons`, `store` (coach.sqlite), `coach` (the facade) |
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

Every row is checked before it goes into a pack: its moves must be legal (shakmaty) and the line must end on the solver's move. Positions and moves are stored packed, and themes as a bitmask. Queries use a rating index, filter on the bitmask, and skip puzzles you have seen.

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
| `session` | Daily sessions and lessons: plan JSON, progress, XP |
| `daily` | XP, minutes, puzzles, goal met (streaks) |
| `bandit_arm` | Rating gained per minute for each activity (lesson or practice) |
| `lesson_progress` | Step and stars per path unit |

## The app

| Tab | What it does |
| --- | --- |
| Today | Coach line, streak, daily-goal ring, the session card (5, 10 or 20 minutes), due reviews, background analysis progress, weekly report |
| Train | Puzzles at your level, review, Puzzle Rush, by theme, the skill path |
| Play | Placeholder for the next round (play the coach) |
| Review | The original game reviewer. Finished reviews of your own games feed the coach. The summary offers "Learn from this game" for any game |
| Progress | Puzzle rating and trend, what costs you points, skills by group, accuracy by phase, time-trouble mistakes, your openings, training totals |

Onboarding asks for your level, your daily goal, and optionally a Chess.com or Lichess username. "Learn from all" on the fetched list analyses those games in the background:
- a quick pass at depth 12 with MultiPV 3;
- it waits whenever a review on screen is using the engine.

## Testing

```sh
cd rust && cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings
cargo run -p coach_tools -- simulate-planner        # planner on synthetic learners
cargo run -p coach_tools -- eval-tagger <csv.zst>   # tagger precision/recall vs Lichess's tags
cd packages/review_core && dart test                # motifs, training moments
cargo build -p coach_api && (cd packages/coach_bridge && flutter test)   # the bridge, end to end
flutter test                                         # widgets: Today, Progress, puzzle controller, batch pass
```

CI runs all of these except `eval-tagger`, which runs only when the puzzle export is present.

## Next round

- **Play with the coach:** Stockfish at a chosen strength, with a blunder check before moves, idea → piece → move hints, and commentary that fades as skills improve. Plus an opening trainer built from your own repertoire, and authored endgame drills.
- **Human-like model:** Maia-2 exported to ONNX and run in Rust with `tract`. It would play like a human at your rating and judge how hard a position is for a human. It stays behind a licence check.
