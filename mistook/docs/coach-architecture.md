# The coach: architecture

Mistook started as a game reviewer, under the name Hindsight. The coach turns it into a trainer that remembers you. It learns from your games and your puzzles, finds what costs you the most, and builds a few minutes of practice each day. Everything runs on the phone. There are no accounts and no server, and no language model writes the advice.

This document covers:
- what the coach borrows from other products;
- how the pieces fit;
- the models behind the decisions, including the memory of your mistakes;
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
  lib/memory/           what may be in the phone's memory at once
  ├── review_core       move classes, accuracy, explanations, motifs, training moments
  ├── stockfish_bridge  Stockfish 19 over FFI (C++)
  └── coach_bridge      flutter_rust_bridge plugin ──► rust/coach_api ──► rust/coach_core
rust/coach_tools        offline CLI: build-core, import, inspect, eval-tagger, simulate-planner, simulate-habits, simulate-training, simulate-badges, simulate-program, synth, bench-pack, probes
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
| `coach_core` | All logic. Modules: `chess` (FEN/UCI, packing, SEE), `themes` (128-bit theme sets), `skills` (21 coaching skills mapped to Lichess themes), `glicko`, `lichess` (CSV rows), `pack` (puzzle SQLite and queries), `builder` (core pack and full import), `tagger`, `memory` (FSRS), `model` (skills and impact), `planner`, `habits`, `lessons`, `tablebase` (exact KQK, KRK, KPK), `endgames` (the drill catalogue), `coach::openings` (the repertoire), `coach::playouts` (where your games turned), `coach::facts` (your move record), `mistakes` (what a moment turned on, and the habits it belongs to), `recall` (position codes), `store` (coach.sqlite), `coach` (the facade) |
| `coach_api` | The bridge surface: one `Coach` behind a mutex, plain DTOs mirrored to Dart, a stream for import progress |
| `mind` | The Mind: Maia-3 on tract (`maia`), its input and output encoding (`encode`), the two accepted model files (`tiers`), the rating fingerprint (`fingerprint`) |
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
   - an endgame to play out, or moves from your openings: the two take turns, so neither waits over three days;
   - your own recent mistakes;
   - the habit most worth fixing (see "The mistake memory");
   - a focus block on the chosen skill;
   - a mix;
   - in 20 minutes or more, every other day, a game.

   The endgame and the game open their own screens from the session. Played from anywhere else in the app they complete the same block (`Coach::record`, `Coach::game_played`), and "Not today" (`Coach::put_off`) leaves them for another day.

   Puzzles are picked where your expected score is about 75%. Three misses in a row lower the pitch, and three quick clean solves raise it. Inside the focus block, a small bandit chooses between a lesson and plain practice, rewarded by rating gained per minute. Every block carries a "Why this?" with the numbers behind it.
7. **Habits.** XP, a daily goal (20, 50, 100 or 150 XP), and a streak that counts days with a finished session or the goal met. A freeze is earned with every 7 days trained, up to 2. See [XP, levels and streaks](#xp-levels-and-streaks).
8. **Path.**
   - Each unit is a short concept card (text written for Mistook), two worked examples from the puzzle database, three practice puzzles, and stars.
   - Units are ordered by what will help most.

9. **Knowledge memory** (`coach_core::knowledge`). It corrects the skill ratings' chance of solving a puzzle for what Glicko cannot see:
   - **Form:** logit p = w₀ + w₁·logit p_Glicko + w₂·ln(1 + days since the skill was practised) + w₃·(puzzles today / 10) + w₄·(last result ±1).
   - **Start:** exactly the ratings' chance (w = [0, 1, 0, 0, 0]).
   - **Learning:** one Bayesian logistic step after each rated puzzle (an extended Kalman filter update, with a little drift so it keeps adapting).
   - **Shadow mode:** before each result, both it and the ratings predict, and their log-losses are kept. This is prequential evaluation: each prediction is judged on a result it had not seen.
   - **Gate:** it is used only after 200 predictions, and only while it beats the ratings by 0.003 nats a puzzle with the gain at least two standard errors above zero.
   - **Use:** it pitches puzzles so the corrected chance hits the block's target. Progress shows "Your form": what a week away and a long day of puzzles cost you, with a switch to stop it picking puzzles.
   - **Why not a deep network:** the plan named a DKVMN-style network, but with a few hundred results a month, simple knowledge-tracing models match deep ones (simpleKT, Liu et al., ICLR 2023). This is experiment E6, met on each phone by its own gate.

The `coach-tools simulate-planner` run checks the loop end to end. It generates synthetic learners with hidden weaknesses and has them play 30 days. The planner finds the weakest skill in its bottom three for every learner, and spends about a third of focus time on it.

With `--forget` and `--tire`, the learners also forget skills they leave and tire over a day's puzzles. Each learner then trains twice, with the knowledge memory and without. Results for 24 learners:

| Learners | Memory switched on | Late success rate's distance from the 75% target, with / without |
| --- | --- | --- |
| No forgetting or fatigue, 30 days | 0 of 24 | 5.7 / 6.0 points |
| Moderate (0.6 log-odds per ln day away, 1.2 per ten puzzles), 60 days | 3 of 24 | 6.7 / 6.2 points |
| Strong (1.0 and 2.0), 60 days | 9 of 24 | 9.7 / 10.0 points |

- **The gate works.** With no habits planted, it never switches on. Without the significance test, one learner in six switched on from noise; the test was added for that. Where it switches on, it predicts clearly better: log-loss 0.47–0.49 against the ratings' 0.49–0.51.
- **Its effect on difficulty is within noise.** The ratings and the three-misses rule already absorb most fatigue, so pitching with it moves the success rate by less than a point.
- **What it is for, then:** telling you how your form changes, once that is clear. It stays a gated, switchable aid to picking puzzles, not a claimed improvement.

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
| `puzzle_attempt` | Every attempt: puzzle, time, result, hints, mode, rating before and after, and the rating it was chosen by |
| `game`, `game_event` | Digests of learned games and their moments |
| `game_extra` | What a game was, for badges: against a bot or not, played without help, your own moves, the best and worst you stood, whether it counts, and when you reviewed it (migration 8); how strong the bot played, and your own rating at the site (migration 9) |
| `card`, `review_log` | FSRS cards and every grade (the optimiser's input), and whether the card was due |
| `repertoire`, `repertoire_game` | Your openings: each move by position and side, with games, points lost, book and the best move; what kind of mistake it was, the line it runs into, and a game it was played in (migration 12); the games already counted |
| `move_fact` | Every judged move of your games (not book, not forced): position, move, best move, expected points before and lost, class, phase, clock. The newest 40,000 are kept |
| `moment`, `moment_game` | Every chance and mistake of your games, read: the idea, the piece, what it cost, think time, whether you had help. The newest 20,000 are kept (migration 6) |
| `moment_mind` | Per model and moment: the position code (2 KB) and the share of players at your level who find the move. Derived; the newest 3,000 (migration 7) |
| `mind_score` | Per model and recorded move: its log-probability at each fingerprint anchor and which anchors had it first. Derived; dropped with its move |
| `session` | Daily sessions and lessons: plan JSON, progress, XP |
| `daily` | XP, minutes, puzzles, goal met and session finished (streaks), days of rest, and XP from before migration 13 that nobody worked for |
| `badge_step` | Every badge step earned: when, at what value, the games or positions that earned it, and whether you were told |
| `sealed` | The envelopes: the day each was earned, what was in it, and whether you found it (migration 13) |
| `quest`, `month_badge`, `record` | Daily quests, the month's badge, and your records and finds (a find is a record named `find.<id>`) |
| `program`, `program_week`, `program_change` | Your plan: what you asked for, its goals with what was counted before, its state; each week's tasks, days, and what came of it; every change with its reason (migration 10) |
| `bandit_arm` | Rating gained per minute for each activity (lesson or practice) |
| `lesson_progress` | Step and stars per path unit |

### Backup

Settings › Backup saves one file and restores from one (`lib/data/backup.dart`). There is no other copy: nothing runs on its own, and Android's own backup is off.

- **The file** (`.mistook`) is a zip: `coach.sqlite` (a `VACUUM INTO` copy, `coach_core::backup`), `reviews.sqlite`, `settings.json`, and `manifest.json` with versions, counts, and the size and SHA-256 of each. The engine, the puzzle packs, the brain and the phone's own memory limit are left out.
- **The old name:** up to 1.0.0 the app was called Hindsight. A `.hindsight` backup, whose manifest says `hindsight`, restores like any other, and a game with the `HindsightPlayer` tag still says which side the player had. Keep both readable.
- **Checked before anything changes:** the checksums, SQLite's own integrity check, no triggers or views, and a version this app knows. An older coach database is brought up to date.
- **Put in place** by `PendingRestore` at a start of the app, before anything is opened, with the old data set aside until the restored data has opened. `restart` in `main.dart` closes everything and starts again, so the player does not have to.

A new migration needs nothing here: `a_backup_from_any_older_version_is_brought_up_to_date` covers it. A new file with the player's data has to be added to `backup.dart`.

## The app

| Tab | What it does |
| --- | --- |
| Today | Coach line, streak and the week, daily-goal ring, your level, quests, your plan, the session card (5, 10 or 20 minutes; up to 30 with a plan), due reviews, background analysis progress, weekly report |
| Train | Your openings and which one to change; puzzles at your level, review, Puzzle Rush, blunder check, against the clock, strategy, endgames, play it out, by theme; the skill path |
| Play | A game against the coach bot (400 to 2800), with clocks and the coach's help. See "Playing the coach" below |
| Review | The original game reviewer. Finished reviews of your own games feed the coach. The summary offers "Learn from this game" for any game |
| Progress | Puzzle rating and trend, playing strength, what costs you points, skills by group, accuracy by phase, time-trouble mistakes, when you slip, your openings, training totals |

Onboarding asks for your level, your daily goal, and optionally a Chess.com or Lichess username. "Learn from all" on the fetched list analyses those games in the background:
- a quick pass at depth 12 with MultiPV 3;
- it waits whenever a review on screen is using the engine.

### A wrong answer

A wrong move in a puzzle, or in Review's Retry, is played on the board, answered with the engine's best reply, explained in one sentence and taken back. `Refuter` (`lib/coach/refuter.dart`) runs the shared Stockfish for 0.3 seconds, with background reviews paused, and gives up after 1.5 seconds: then the move is simply taken back. `punish()` (`packages/review_core/lib/src/punish.dart`) turns the engine's line into the sentence. It names a piece only when the piece falls at once and stays lost to the end of the line, and it hides a reply that would point at the solution. A rush has no time for this and skips it.

`test/coach/punishment_sample_test.dart` checks the sentences on sampled puzzles with the real engine. It is skipped unless the engine library and a puzzle file are given.

## Playing the coach

The Play tab sets up a game: the bot's rating (the coach suggests your own), your colour, a time control, and how much the coach helps. A game survives an app restart, and a finished game goes to your reviews and through the background review, so the coach learns from it like any of your games.

### The bot

`StockfishBot` (`lib/play/bot.dart`) plays at a rating by blending two weaker players, move by move (`BotStrength`):
- from 1320 up, two neighbouring `Skill Level`s of Stockfish: "2.3" is level 3 in three moves of ten;
- below it, level 0 and careless moves: any legal move, the better ones more often (`pickCareless`).

The scale is measured. It starts at Stockfish's own figure for level 0, 1320, and 100 points more score 64% against the level below. `test/play/bot_levels_test.dart` plays the matches, and the workflow `weekly.yml` runs them when a bot or Stockfish changes. Stockfish's `UCI_Elo` limit is not used: its steps are uneven, and 100 points of it are worth about 70.

The coach brain's bots carry the rating of the *people* they imitate. `HumanBot.strengthOf` says which Coach bot plays as strongly, and that figure counts for the player's strength and for badges.

It is the bots' own scale. How a person rated 1500 somewhere does against the bot of 1500 is not known.

It thinks for a share of its clock (1/40 of what is left, plus most of the increment, between 0.1 and 3 s) and waits a human-looking moment before moving. While a game holds the engine, the background review waits and the review on screen pauses.

### Playing strength

`strength.rs` rates the player on each scale apart: against the app's bots, and at each site and speed they have games from. The scales are never mixed.
- **Against the bots** it is Glicko-2, game by game, from games without help only. It is shown after 10 games, as a range.
- **At a site** it is the rating in the game itself. The site has every game; the app has some.

Nothing is stored: it is worked out from the games each time. The bot suggested in Play follows it. Until there are 10 games, the puzzle rating less 300 stands in for the missing ones.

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

## Play-outs

Train › Play it out holds positions from your own games, from the move where they turned (`coach::playouts`). `turning_points` finds, per game, the last move that gave a win away, or else the last that lost a game that never opened up again. You play on against the coach bot at your level (`PlayoutController`); Stockfish judges every move at depth 14. Expected points under the goal after a loss of 0.15 or more stop play until the move is taken back. An attempt left in the middle is kept in the settings under `playout.current` and goes on from there. Results are spaced like other cards and move `conversion` or `defence`.

## Blunder checks

Train › Blunder check asks whether a move is safe, or which of two is (`coach::checks`). Questions come from the player's recorded moves (`check_moves`: at least 0.15 lost, or at most 0.02) and from puzzles. `Refuter` shows the answer to a wrong move. The count and the best timed round are kept under `checks` in `coach.sqlite`.

## Strategy lessons

Train › Strategy has twelve lessons in `assets/lessons/strategy.json`. A step says something about a position, asks for a move, or asks a question with choices. `Coach::strategy_done` records a finished lesson, as practice only the first time. `test/coach/strategy_test.dart` checks with the engine that each accepted move is within 0.05 expected points of the best. The questions with choices are not checked by anything.

## Openings

Train › Your openings shows how each of your openings does, what to play instead of one that keeps losing, what goes wrong in your first moves, and lines to learn.

**How each opening does** (`Coach::opening_records`):
- Games are grouped by the opening's name without its variation ("Sicilian Defense"), for White and Black apart. An opening is judged on its latest 20 games, and not before it has five.
- Your points are compared with what was to be expected: from the ratings of both players when they are known, else from your score in your other openings, kept between 40% and 60%.
- **It keeps losing** when you scored under 45%, lost at least three games, and are at least 1.28 standard deviations under the expected points (a one in ten chance if nothing is wrong). The advice therefore goes out on some openings that were only unlucky. It costs little to be wrong here, and the points and the games are always shown with it.
- **Where the games go wrong:** `move_fact` has your expected points at the end of the opening. Under 48% as White or 45% as Black on average, the opening is the problem. Otherwise the games are lost later, and the advice says that a new opening alone will not fix it.

**What to play instead** (`lib/coach/opening_advice.dart`):
- The suggestions come from `assets/openings/systems.json`: 16 openings for the three slots below, each with its style (solid, balanced, sharp), how much there is to learn (1 to 3), what to play for, and its lines.
- **Another opening** is one whose lines do not go through the one that keeps losing. As White that means another first move, because what follows is Black's choice. One that leads to another opening you keep losing with is left out.
- **The same opening, played another way:** the first move of a line that differs from what you usually play, such as 2.c3 against the Sicilian. It is left out when players of your level score better with your move.
- They are ranked by style and study (a low rating counts study more), your own results with them, and how players of your level score with them. At most three are shown, both ways out if there are both.
- **How players of your level score** comes from Lichess's open database (CC0), in the `results` table of the book: games, White's wins and draws after each move of the named lines and one move beyond them, for ratings under 1200, 1200 to 1600, 1600 to 2000 and over 2000. Both players are in the band, and bullet is left out. Nothing is shown from fewer than 400 games. In the ranking a score is compared with the usual one for that side, and counts less the fewer games there are.
- "Learn this opening" makes it your choice for that slot and starts its lines.

**What goes wrong** (`packages/review_core/lib/src/opening_mistakes.dart`):
- An opening mistake is a move of the opening phase, in the first 24 plies, that costs at least 0.05 expected points and is not book.
- Each has one of nine kinds: lost material, king left unsafe, queen out too early, same piece twice, slow development, centre given up, weak pawns, passive piece, or just a better move missed. The kind comes from the position, the engine's reply and the better move. The same rules explain moves in the review (`whyWorse`).
- **What to play instead** lists the engine's best move, the others within 0.05 of it, and main moves of theory the engine did not look at. A named move is a main move when at least a twentieth as many named lines go on with it as with the most common one. Many poor moves have a name: 2.Qg4 against the Sicilian does.
- The game report lists the opening mistakes of the game under Opening, and says when it is an opening that keeps losing. In Your openings, the same mistakes are added up over all games, by kind and by move.

**Lines to learn** (`lib/coach/chosen_lines.dart`):
- There are three slots: as White, against 1.e4 and against 1.d4. Each holds one of the 16 openings in `assets/openings/systems.json`, or the player's own PGN with variations. The choice is kept in the profile (`repertoire.chosen`), so a backup has it.
- `LineBook` merges the lines by position. The same trainer as below asks for them, without the book and without your games.
- A miss becomes a card (`opening:<side>-line:<position>`, `Coach::line_missed`), apart from the leak cards.
- `test/coach/chosen_lines_test.dart` checks that the lines are legal and, with the engine, that no move costs 0.08 or more.

**The repertoire of your games** (`coach_core::coach::openings`, migration 3):
- Every game the coach learns from adds its first 24 plies, both sides', to a tree keyed by position (a FEN without move counters, so transpositions meet). Each game counts once.
- Each of your moves keeps:
  - how often you played it;
  - the expected points it lost on average;
  - whether it is a book move;
  - the review's best move there, and the other moves within 0.03 of it.
- **A leak** is a move of yours that is not book, costs at least 0.05 on average, and is not the best move. The threshold is lower than a game mistake's (0.08) because small losses repeat in every game you reach that position.
- **Leak cards.** Each leak becomes a card (`opening:<side>:<position>`) that starts with the opponent's move, like a puzzle. Playing the same move in a later game brings its card due again. A move that is already a game-mistake card is not carded twice.
- **Backfill.** Games learned before the repertoire existed can be added from the Openings screen. Their stored analyses are reviewed again, without the engine. Games learned before mistakes had a kind are read again once, in the background.

**The screen** (`lib/ui/train/openings_screen.dart`):
- White and Black are shown apart. Openings that keep losing come first, then all of them with their score. Each opens its own page (`opening_detail_screen.dart`): its mistakes, variations and latest games, and practice that starts from its first position.
- "What goes wrong" adds up the leaks by kind, with advice for each.
- Leaks are listed with the line that reaches them and are ordered by points lost over all games. Each opens `opening_mistake_screen.dart`: the move and what it runs into, the moves to play instead, each to look at on the board, and its card as a drill.
- **"Practise your lines"** (`lib/coach/opening_trainer.dart`) plays from the start:
  - Your opponents answer with the moves they actually played, as often as they played them. Where your games run out, the book's main moves answer.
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

## The mistake memory

A mistake you make again and again is a **habit**: "You miss forks", "You leave your back rank open". The mistake memory names it, trains it, and then watches your later games until it has stopped. The design, its sources and every result are in [memory-manager-plan.md](memory-manager-plan.md).

1. **Record.** Each learned game leaves its moments (`coach::moments`). A moment is a *chance* when the best move is at least 0.15 expected points ahead of the next one, whatever you then played, so chances taken and missed are counted alike.
2. **Diagnose** (`mistakes`). Each moment is read as one of 19 ideas, from its best line (what you missed) or its punishing line (what you allowed). On 20,000 real puzzles, Lichess's own tags agree with 91% of these names. The cause is time trouble, rushing, something most players at your level see, or a blind spot. A chance that fewer than 15% of players at your level take is left out.
3. **Follow** (`mistakes::habit`). A habit forms at three misses in two games (three games for something allowed) within 120 days. Its rate is a beta estimate in which old chances fade, and it moves through *new*, *active*, *improving*, *fixed* and *returned*. Nothing of this is stored: it is replayed from the moments, so a changed rule or an imported old game gives the answer as if it had always been so.
4. **Train** (`coach::habit_memory`). "Fix a habit" shows one of your own positions, asks what gave the idea away, then gives new positions with the same idea. Later reviews use a new position each time. The habit is picked by what it costs you a game, with a little luck, as skills are.
5. **Check.** Only chances in later games can fix a habit; puzzles cannot. A move made with the coach's help counts for nothing. A fixed habit that returns is due for review at once.

| Checked on simulated players (`simulate-habits`, `simulate-training`; CI fails on a missed gate) | Result |
| --- | --- |
| A habit's rate foretells the next chance better than your average does | Better for 58 of 60 players (missed), 59 of 60 (allowed) |
| Fixed habits that come back within ten chances | 1.8% (missed), 5.7% (allowed) |
| Points lost per game after 60 days, against the same coach without habits | 55% fewer on made-up positions, 24% fewer on real Lichess puzzles |

The last line assumes that practising an idea makes you better at it. It shows that the coach finds the right habits and spends the time on them. It does not show how much a person will improve; only your own later games can, and Progress › Your habits is where you see that.

## Badges

`badges.rs` holds the rules, `data/badges.json` the names, texts and ladders, `coach/badges.rs` what the app asks for.

- **Evidence.** Each badge is a list of what counts, in order: a clean game, a habit that stayed fixed, a puzzle solved at the first try. `evidence()` reads it from the tables above and changes nothing. What is easy, repeated or helped is never on the list.
- **Steps.** The ladder says how much evidence each step takes, so a step knows its date and its proof, and an old history counts at once. `award()` adds new steps to `badge_step` and never removes one.
- **When.** Nothing runs in the background. Opening the badges (`badges`) or asking for news (`moments`, after a session or game) awards first. News stays until `see_moments`. After two years of daily training that takes about 30 ms on a desktop.

Four smaller things sit beside the badges:

- **Quests** (`coach/quests.rs`). Three are made when a day is first looked at. How far each is comes from that day's attempts, reviews, lessons and games, so nothing has to report to them. The planner takes its focus from the skill quest (`quest_focus`).
- **The month.** `month_badge` fixes a target when the month is first looked at, from the days a week you train, and counts the month's finished quests.
- **The sealed move** (`coach/sealed.rs`). Two of a day's quests earn an envelope, which waits until it is opened. What is in it is picked then: a famous move from `data/classics.json`, or one of the player's own best. It pays nothing. A new famous move needs an entry with a position and a move that an engine agrees with; a test checks that each is legal.
- **Finds and records** (`coach/finds.rs`). `moments` looks through the games learned since the last time. A new find needs an entry in `FINDS` and a rule in `scan_finds`.

In the app, `lib/ui/badges/` holds the drawings (`badge_art.dart`, shown by `emblem.dart`), the news (`moments.dart`), the badge pages, the level (`level.dart`), the week, race and streak page (`week.dart`), the sealed move and its album (`sealed_screen.dart`), the quests card, and what each quest and badge starts (`training.dart`). `lib/session/review_track.dart` decides when a review was gone through to the end.

A new badge needs an entry in `badges.json`, a rule in `evidence()`, and a drawing and a family in `badge_art.dart`; a test fails when two look alike or one is missing. Then run `simulate-badges`: it sends three players through two years with the real coach, and fails when a badge step or a level takes too long to come, the month's badge is out of reach or a given, or cheating pays, in steps or in XP.

### XP, levels and streaks

The research and the numbers behind this are in [the engagement plan](engagement-plan.md).

- **XP** (`habits.rs`) follows how hard something was for this player, not how much was tapped: `xp_for_puzzle` pays by the chance they had to solve it. Guesses and early repeats pay little or nothing, and Puzzle Rush a flat 2.
- **One place adds it:** `Coach::earn` (`coach/days.rs`). It also keeps the day, brings back a streak, earns a freeze and notes a milestone. Whatever pays XP calls it, so nothing is forgotten on the way.
- **A day is trained** when its session was finished or its goal met (`DailyRow::trained`). A session that goes on past midnight counts for the day it began.
- **Levels** (`levels.rs`) are worked out from all XP ever earned, and nothing about them is stored except the last one shown. Five make a queen, eight queens a board.
- **The race** compares this week with the median of the last four and with the best.
- **The end of a run** (`lib/ui/train/recap.dart`) reads Today and the quests before and after, and shows only what is different.

## The plan maker

A plan of two to eight weeks is a **program** in the code, because `planner::Plan` is one day's session. `program.rs` holds the rules and no state, `data/program.json` the shares of time by level, and `coach/program.rs` everything that reads or writes the store.

- **Making one.** `candidates` lists what the plan could be about (habits, skills, games won and thrown away, endgames, openings, the clock), each with its cost in points a game. `choose` doubles what the player asked for and takes the best two. `preview_plan` and `start_plan` make the same draft; only the second keeps it.
- **Weeks.** Learn, Drill, Apply, Prove. A week's tasks are made when it opens, with as many as fit the days and minutes. Their progress is counted from attempts, reviews, lessons and games, as with quests.
- **A day.** `program_day` tells the planner what today is about (`planner::ProgramDay`): the goal's skills and share, and whether a lesson, a game, an endgame or the closing check is due. `planner::program_session` sets the goal's share aside and fills the rest from what is due. The plan never picks positions.
- **Settling.** `settle_program` runs before anything reads the plan. It marks days off in `daily.rest`, closes weeks that are over, opens the next, and starts a week again for someone who was away for more than seven days.
- **Adapting.** `close_week` keeps what was done, and `adapt` and `review_goals` make the changes. Every change is a sentence in `program_change`.
- **Verdicts.** `program::verdict` compares what was counted before the goal was chosen with everything since: a beta distribution for chances, a normal one for points. "Before" is drawn towards the player's usual, because a goal is chosen when it looks its worst. A verdict goes on counting after the plan has ended.

- **What it measures by.** `Evidence` is read once for each question. Its slow part, `Past` (points lost and chances, from every moment), is kept until `games_changed`, like the habits.

**In the app** (`lib/ui/plan/`): `make_plan_screen.dart` (the four questions and the preview), `plan_card.dart` (Today's strip and the focus card), `plan_screen.dart`, `week_check_screen.dart` and `report_screen.dart`. They read `planProvider`, which is null when there is no plan. A finished plan stays in it until its report was read.

**Reminders.** `coach/program/reminders.rs` decides when and what: at most five ahead, on training days only, none for a day already trained. `lib/reminders/reminders.dart` hands them to the phone with `flutter_local_notifications`. `ReminderKeeper.sync` runs whenever the plan was read again, and replaces all that were set. The phone sits behind `ReminderPhone`, so tests use a fake one. A new line goes into `lines()`; it has to name something true about that day, and never speaks of streaks or falling behind.

Outside a plan, `lib/reminders/daily.dart` adds the daily reminder and the one about a streak, when the player turned them on in Settings › Notifications. Both follow the plan's rules: never two on a day, none once trained, five ahead and then silence.

## Work in the background

Downloads (`lib/downloads/downloads.dart`) and the analysis of fetched games (`lib/session/batch_analyzer.dart`) belong to no screen. Both write down what is left in the phone's settings, so the next start goes on with it, and neither travels in a backup.

`lib/notifications/background_work.dart` watches the two and keeps the notification panel in step:

- **One notice for all of it.** `describeWork` turns the state into a title, a line, a percentage and buttons. The title carries the count: folded, Android shows the bar in place of the line. It changes at most once a second, because Android drops faster ones.
- **Android** keeps the app running with a foreground service of the type `dataSync`. It can only begin with the app in sight. After six hours out of sight Android ends such a service, so the app stops half an hour earlier by itself and says that it paused.
- **Memory.** `MemoryGovernor.working` is the leave to go on: without it everything heavy is let go when the app is hidden, and the batch waits (`resting`). With it, only what the work does not use goes, and the engine takes half the threads.
- **iOS** has no such service. There the work waits until the app is opened again.
- **Results** are only said with the app out of sight, and without a sound from 22:00 to 8:00.

The phone sits behind `NoticePanel`, so tests use a fake one. A new kind of notice needs a channel in `NoticeChannel` when a player may want to silence it alone, and a `NoticeTarget` for its tap. The app asks to show notices once, when the player starts something that goes on in the background (`askForNotices`).

After a change to any of this, run `simulate-program` and `simulate-badges`; CI runs both.

## Device memory

Stockfish takes 163 to 283 MB and the coach brain 40 to 114 MB (153 while loading), so both at once can get the app killed on a small phone. `lib/memory/memory_governor.dart` decides what may be loaded:

- **Budget.** 260 MB for a phone under 3 GB, 400 MB under 6 GB, 600 MB above. A phone that was killed for memory while the app was in front gets a smaller one.
- **Asking first.** The engine and the brain ask before they load. An idle one is freed, then the one in use shrinks (hash first, then threads), and background work waits. A game or an open screen always goes ahead.
- **Letting go.** Both are freed after a few idle minutes, and three seconds after the app goes out of sight.

`test/memory/soak_test.dart` runs the real engine and the real brain together in CI and fails when they go over budget. Settings › Memory use shows what is loaded.

## The Mind

The Mind is Maia-3 (Monroe et al., ICLR 2026), a transformer trained on human games to predict the move a player of a given rating makes. It takes the rating of the side to move and of its opponent as inputs, so one network covers every level. It stays frozen: everything personal sits on top of it and is learned from your move record.

### The models

| | Light | Full |
| --- | --- | --- |
| File | `maia3-5m.fp16.onnx`, 10.8 MB | `maia3-23m.fp16.onnx`, 45.8 MB |
| Parameters | 5.2M | 22.7M |
| One position (x86, 1 thread) | 15–16 ms | 41–44 ms |
| Batches of 8, per position | 10–12 ms | 23–34 ms |
| Memory while loaded | about 60 MB | about 120 MB (165 MB peak while loading) |
| For | phones under 4 GB of memory, or slow ones | everyone else |

The app recommends a model from the phone's memory (`/proc/meminfo`), and suggests Light when Full takes over 150 ms a move on the phone (Settings › Coach brain › Measure its speed). It loads the model on first use, when the memory governor has room for it, and unloads it after three idle minutes.

**Where it comes from.** The Light model is bundled with the app, used with permission (decision 2 of the upgrade plan): `tool/fetch_maia3.sh` puts it into `assets/mind/`, and `MindService.installed` unpacks it when it is first needed, unless the player removed it. The Full model is a download from this repository's public "Important-files" release, unless the build names another source (`--dart-define=MIND_MODEL_URL=…/`, empty for none), or a file on the phone. A file is accepted only when its size and SHA-256 match one of the two published files (`mind::tiers`). The check runs again at every load, so a damaged file never runs. CI fetches the files from this repository's release with its token.

### Runtime: tract, fp16 widened to fp32

The decision was made on measurements, not guesses:

- **tract** is a pure-Rust ONNX runtime with no native library, so it builds the same way for Android, iOS and Linux. It runs every operator the graph uses (Einsum, Erf, LayerNormalization, Gemm, Gather, Tile, Clip).
- **Widen to fp32 at load.** The published graph computes in fp16. Most CPUs have no fast fp16 arithmetic, so tract emulated it at 444 ms a position for Light. Widening to fp32 (tract's `f16_to_f32` transform) brings it to 15 ms and is closer to the exact network.
- **Accuracy.** On 120 reference cases (30 positions × 4 rating pairs), tract matches ONNX Runtime run on the same widened graph within 0.0022 on every logit and value. Top-1 agrees on all 120. Against ONNX Runtime's own fp16 arithmetic, top-1 differs on 1 to 2 near-ties.
- **onnxruntime** was the fallback. It needs a native library per platform, and with ORT_ENABLE_ALL it crashed on this graph. With basic optimisation and 2 threads, one position took 17.5 ms (Light) and 74 ms (Full), slower than tract at batch 1.

**fp16 files, not fp32 or int8.** The fp32 originals are in the project's "Maia-models" release. `coach-tools compare-mind <reference> <candidate>` measures one export against another on 800 positions from self-play at random ratings.

| Export | File | Peak memory | One position | Batch of 8, a position | Same first move as fp32 | Mean KL from fp32 |
| --- | --- | --- | --- | --- | --- | --- |
| Full, fp16 widened at load (shipped) | 45.8 MB | 163 MB | 36 ms | 24 ms | 100% | 0.00000 |
| Full, int8 dynamic per-channel (`ml/quantize_maia3.py`) | 25.2 MB | 90 MB | 132 ms | 44 ms | 97.0% | 0.0014 |
| Light, fp16 widened at load (shipped) | 10.8 MB | 60 MB | 15 ms | 10 ms | 100% | 0.00000 |
| Light, int8 dynamic per-channel | 6.6 MB | 53 MB | 42 ms | 19 ms | 97.25% | 0.0011 |

- **fp16 loses nothing.** The fp16 weights reproduce the fp32 networks: the largest probability gap was 0.0008 (Full) and 0.0009 (Light). The app downloads them at half the size.
- **int8 stays off.** Both sizes fail the plan's gate: the same first move in 97% of positions, where the gate is 99%. They are also 3 to 4 times slower on one position, because tract's integer matrix kernels are slower than its fp32 ones here.
  - Full: saves 73 MB of peak memory.
  - Light: saves only 7 MB, because most of its memory is the runtime, not the weights.
  - Phones short of memory get Light instead (about 60 MB).

`rust/mind/tests/golden.rs` holds the runtime to the reference numbers. They come from `ml/golden_maia3.py`, using pinned versions in `ml/requirements.txt`. The test also checks the legal-move probabilities against the Python encoding.

### Encoding (established by experiment)

The files come without a description of their inputs. What the network expects was worked out on the fixture games:

- **Inputs.** `tokens` [batch, 64, 12]: squares a1 to h8, each with 12 planes. The first six are the side to move's pawn, knight, bishop, rook, queen and king; the next six are the opponent's.
- **Black to move.** The board is mirrored rank by rank (square XOR 56). This explains Black's moves better than XOR 63 (paired t = 2.12 on Light, 3.15 on Full) and far better than XOR 0 or 7 (t > 6).
- **Ratings.** `elo_self` and `elo_oppo` are raw ratings; the graph clips them to 0–5000.
- **Policy.** 4,352 outputs: from × 64 + to in the mirrored frame. Promotions are 4096 + from_file × 32 + to_file × 4 + piece, with the pieces in the order queen, rook, bishop, knight. The knight slot rises in knight-fork promotions (17.6 against 14.0). Castling is the king's two-square move.
- **Legal moves only.** The raw policy puts real probability on illegal moves, because training masked them. The softmax is always over legal moves only.
- **Value.** Loss, draw and win for the side to move.

### The rating you play like (fingerprint)

For each of your recent recorded moves (up to 600), the network gives the probability of the move you played at nine anchor ratings, 600 to 2600. For you overall, and separately for openings, middlegames, endgames and moves made short of time, the rating with the highest total log-likelihood is your fit, refined between anchors with a parabola. The range around it is the 95% profile-likelihood interval, made twice as wide because moves from one game are not independent. Each move's probability is floored at 10⁻⁴, so one absurd move cannot outweigh dozens of explained ones. A group says nothing until it has 40 moves.

This works because Maia-3's concept knowledge is flat across ratings: weaker players use the same knowledge differently (Jiao et al., 2026). Each move's scores are kept in `mind_score` per model, so a weekly refit only scores new games. A fit older than a week is redone when Progress opens. The overall rating is kept for each fit as your history.

Checked with `coach-tools fingerprint`: the 500-rated fixture game's moves fit best at the lowest anchor, and Kasparov's against Deep Blue at the highest.

### Human opponent and your Shadow

In Play, "Human" is Maia-3 at the chosen rating (600 to 2600), with your rating as its opponent's. It draws its move from the network's probabilities, dropping only the rarest moves (the last 5% of the probability). Its win and draw chances stand in for an engine score in the shared draw-offer rules.

"Your shadow" (once you have a fingerprint) is the same network playing like you:
- **Each phase at your rating for it.** It uses the review's own divider on the game so far. When its clock is short (the move record's line), it uses your short-of-time rating. A phase without enough moves falls back to your overall rating.
- **Your own openings.** Your moves in the position, from your repertoire for that colour, are blended into the network's probabilities with a Dirichlet prior: (games + 4 × network) / (all games + 4). A move you have played four times carries half the weight.
- **Your style,** once your style model has passed its test (below).

"Next-level you" is your Shadow 200 points stronger in every phase, keeping your openings and style. "Nemesis" (once your slip model has passed its test) plays at the chosen rating:
- it takes the moves at least 5% of players of its rating play here (up to six);
- for each, it asks your slip model how likely you are to slip in the position that follows, and the network at 2600 what that position is worth;
- it plays the likeliest trap among those that give you at most 0.15 expected points more than its soundest choice. The plan allowed 0.3; tightened so the traps stay sound.

"Rival" is a named player, studied from their last 30 public games on Lichess or Chess.com (the existing read-only game client; nothing about you is sent):
- **Their moves:** read with the review's phase divider, newest game first. At least 20 games are needed: Maia4All personalises from about 20.
- **Their fingerprint:** fitted the same way as yours.
- **Their style residual:** gated on their newest games, as yours is. This is experiment E8; the plan's bar of +1.5 points of move-matching is reported, not enforced.
- **Their openings:** their moves in the first 20 plies, counted once a game.

The bot plays each phase at their rating and blends their opening moves in like your Shadow's. One rival is kept at a time (`mind.rival` and `mind.rival.style` in the profile), tied to the network that studied them.

### Your style and your slips

Each fingerprint fit goes on to run the network once more on each of your recorded moves, at the rating you play that kind of move at (short of time, the phase, overall). Two small models are fitted on those predictions (`mind::personal`). Each is judged on your newest tenth of games, which it never saw, and is used only if it beats the plain network there. Both need 200 moves.

**Style residual (35 weights).**
- **Form:** Δlogit(move) = w · φ(move), added to the network's log-probabilities. φ has:
  - 16 move features: capture and its value, check, castling, promotion, which piece, forward, retreat, escaping an attack, moving onto an attacked square, flank pawn;
  - the same 16 again for moves made short of time. The network has no clock input; the repeat is experiment E1, and the report compares held-out short-of-time moves with and without it;
  - 3 history features read from the last two moves: taking the piece that just moved, moving the same piece again, and moving a piece the opponent's last move attacks. Maia-3 sees only the board, and Otter (2026) found the recent moves help predict people. The report compares held-out moves with and without these terms, the same way as for the clock.
- **Where the history comes from.** Only your judged moves are recorded, not the opponent's. The opponent's move is recovered when your previous recorded move in the same game and the current position are exactly one legal move apart. Otherwise the history features are zero. In play, the Shadow and Rival bots pass the game's last two moves.
- **Fit:** penalised maximum likelihood by Newton's method. The penalty (a Gaussian prior on w) is picked by five-fold cross-validation over whole games, so little data keeps the residual near zero (the Maia4All lesson).
- **Gate:** held-out log-likelihood at least 0.005 nats a move better, and at least as many moves predicted first.
- **Checked on the real network** (`mind/tests/personal.rs`, the Light model): games where "you" are Maia at 1500 with a planted habit (captures and checks e^1.2 times likelier).
  - On 524 moves the residual found check +1.35 and capture +1.33.
  - Held-out log-likelihood went from −1.554 to −1.504, against −1.484 for the planted habit itself.
  - With no habit it picked the strongest prior and stayed off.
  - Picking the prior on a single split instead found the habit but failed the gate; cross-validation fixed that.
  - With the history terms, a planted habit of moving the piece the opponent's last move attacks (e^1.5 times likelier) was found as the top trait (+0.78). On held-out moves with known history, log-likelihood was −1.323 with the history terms against −1.365 without.

**Slip model.**
- **Form:** Bayesian logistic regression (Gaussian prior, Laplace posterior) on what the network sees in a position at your rating: how spread its prediction is, how sure its first choice is, how many legal moves there are, the clock, the phase, being in check, its expected score, and the material. A slip is losing at least 0.1 expected points. Predictions are moderated by the posterior's spread (MacKay's probit approximation).
- **Held-out measures:** AUC, calibration error (ten bins), and log-loss against always predicting your slip rate.
- **Gate:** AUC at least 0.6, log-loss below the base rate's, and at least 3 held-out slips.
- **What Progress names:** only factors whose 95% interval excludes "no effect", as odds ratios. These are adjusted for each other, unlike the slip patterns above them.
- **Engine-free,** so the Nemesis can use it during play.

Progress shows both under the fingerprint. Only the models in use are stored (`mind.personal` in the profile, tied to the network that made them); a different network refits.

### At your level

In Review, a move's explanation adds what players at the mover's rating (the rating the review used, kept to 600–2600) play in that position: the network's three likeliest moves with their shares, the share that would have played your move and the share that finds the best one. A best move under 15% is called "a hard find at this level"; one at 50% or more is one "most of them find". Without the coach brain the section is not shown.

**The best move you could realistically find** (after Matilda, Carlson 2026: a human prior over engine-sound moves). Among the engine's candidate lines in the position (the quick pass's MultiPV), the moves within 0.05 expected points of the best are kept. The one players at that rating are likeliest to play is named when it differs from the best and is clearly likelier: at least 10% and 1.5 times the best move's share. For example: "Realistic at this level: Nf3, which 41% of them find, for only 2% of a point less than the best." The rule is `realisticMove` in `lib/ui/review/at_your_level.dart`.

### Position codes and déjà vu

A position code is a short summary of what the network sees in a position. Two positions with close codes tend to share an idea, so the coach uses them to find which of your past mistakes a new one resembles.

- **What it is.** `Maia::predict_with_code` reads the network's final state of every square (64 × 256 values for Light, 64 × 512 for Full) along with its prediction, and `recall::Code` folds them to 2,048 bytes. Similarity is the cosine of two codes. Folding moves a similarity by 0.003 in the middle case and 0.010 in the worst twentieth for Full (0.009 and 0.025 for Light).
- **Reading.** `lib/ml/moment_reader.dart` has each recorded moment read once per model, eight at a time, in the background. It waits while the app is hidden, a review or a batch runs, or a game holds the engine. The codes and the share of players at your level who find the move go to `moment_mind`. The newest 3,000 moments are read.
- **When two positions look alike.** They must share the idea, and be at least 0.84 (Light) or 0.91 (Full) similar (`recall::alike`).

| Where | What it does |
| --- | --- |
| Review, "Most like this one" | Links a mistake to the earlier one most like it |
| In a game with hints on, "Seen this before?" | Before you move: the position resembles one where you missed the same idea, and a chance is there now. Shown at most twice a game. The move that follows counts as helped |
| Practice for a habit | 24 puzzles with the idea, at your level, are put in order by how closely they resemble your last three mistakes (`Coach::near_task`, `rank_near`) |

None of these waits for the brain. Without a model, or when loading it would push out something in use, practice is picked by idea and rating, and the reminder is left out.

**Do close codes share an idea?** Measured with `coach-tools probe-codes` on 4,000 real Lichess puzzles (CI run 51232764947), the 5 nearest of each:

| Similarity by | Light | Full |
| --- | --- | --- |
| Code, as stored | 41.3% | 43.8% |
| Code, unfolded | 41.5% | 44.4% |
| The board (one-hot pieces) | 29.8% | 29.8% |
| Random pairs | 18.7% | 18.7% |

It rises with similarity: in the fifth of positions with the closest neighbour, 65% share an idea, against 48–49% in the next fifth. The thresholds above are where that top fifth starts. The network's smaller pooled code (256 or 512 values) scored about as well overall but did not rise with similarity in an earlier run, so it cannot say when to speak up.

**Does ordering practice by code help?** Among 24 puzzles that already share the idea, the three closest have 0.43 of their tags in common with the position, against 0.36 for any three and 0.39 for the three closest by board. It is a modest gain, and it was measured on puzzles rather than players' mistakes.

### Concept and look-ahead probes (experiments)

`coach-tools probe-concepts` asks what the network's states expose. Linear probes (L2 logistic regression, penalty picked on a validation slice, judged on a held-out quarter) read exact facts about the position from the pooled code, the mean of the per-square states, and the board. A shared linear probe over the per-square states then tries to name the square of the solver's second move (two plies ahead), as Jenner et al. (2024) did in Leela. Its control is the solution's own square, against the network's own first choice.

**Results on 3,000 real Lichess puzzles** (CI run 49536285029; a second run agreed). Held-out AUC (in check and two-pawn leads were too rare to test):

| Fact (share of positions) | Light | Full | Board |
| --- | --- | --- | --- |
| A check is available (85%) | 0.932 | 0.949 | 0.755 |
| Mate in one is available (10%) | 0.907 | 0.946 | 0.567 |
| An enemy piece hangs (32%) | 0.922 | 0.944 | 0.581 |
| One of ours hangs (44%) | 0.896 | 0.899 | 0.614 |
| We have a passed pawn (28%) | 0.866 | 0.850 | 0.761 |
| The solution captures (37%) | 0.896 | 0.892 | 0.640 |

Look-ahead (E4), top-1 square on 697 held-out puzzles with a second solver move:

| | Light | Full |
| --- | --- | --- |
| The solution's square: the network's own first choice | 61.0% | 63.8% |
| The solution's square: probe on per-square states | 68.3% | 75.5% |
| Two plies ahead: probe on per-square states | 28.3% | 31.6% |
| Two plies ahead: probe on the pieces on each square | 7.2% | 7.2% |

What follows:
- **Concept probes work.** Linear probes read hanging pieces, mates and checks from the network's states far better than from the board. This agrees with Jiao et al. (2026), "Playing Dumb". "You saw it but played elsewhere" explanations are grounded, but not built yet.
- **Look-ahead misses its gate.** The states carry where the solution goes two plies on: 4 times the board baseline. But 32% is far below the plan's 80%, so "the line you should picture" stays off.

## Testing

```sh
cd rust && cargo test --workspace && cargo clippy --workspace --all-targets -- -D warnings
cargo run -p coach_tools -- simulate-planner        # planner on synthetic learners (add --forget 1 --tire 2 --days 60 --learners 24 for the knowledge memory)
cargo run --release -p coach_tools -- simulate-habits   # is "fixed" true, are relapses noticed
cargo run --release -p coach_tools -- simulate-training [--pack <puzzles.sqlite>]   # the coach with habits against without
cargo run --release -p coach_tools -- simulate-badges [--runs N]   # how long until the next badge step, and whether cheating pays
cargo run --release -p coach_tools -- simulate-program [--learners N] [--only 3|4|5]   # a plan against no plan, missed days, and false verdicts (--show SEED prints every session)
cargo run --release -p coach_tools -- eval-motifs <puzzles.sqlite> [--examples 8]   # habit names vs Lichess's tags
cargo run -p coach_tools -- eval-tagger <csv.zst>   # tagger precision/recall vs Lichess's tags
cd packages/review_core && dart test                # motifs, training moments
cargo build -p coach_api && (cd packages/coach_bridge && flutter test)   # the bridge, end to end
MAIA3_DIR=~/.cache/mistook/maia3 cargo test -p mind    # Mind golden tests and the style residual on the real network (tool/fetch_maia3.sh gets the files)
cargo run --release -p coach_tools -- bench-mind <maia3.onnx>             # latency and memory
cargo run --release -p coach_tools -- fingerprint <maia3.onnx> <games.pgn> --player NAME
cargo run --release -p coach_tools -- compare-mind <reference.onnx> <candidate.onnx> --tier maia3-23m   # one export against another
cargo run --release -p coach_tools -- probe-codes <maia3.onnx> <puzzles.sqlite> [--node NAME]          # do close codes share a motif?
cargo run --release -p coach_tools -- probe-concepts <maia3.onnx> <puzzles.sqlite>                    # concept and look-ahead probes
BOT_GAMES=200 flutter test test/play/bot_levels_test.dart    # the bots against each other (see the file for what it needs; hours)
flutter test test/memory/soak_test.dart              # memory budgets, on the real engine and brain (see the file for what it needs)
flutter test                                         # widgets and controllers: Today, Progress, puzzles, batch pass, Play, endgames, openings
```

CI runs all of these except `eval-tagger` (only when the puzzle export is present) and `fingerprint`. It runs the Mind golden tests and `bench-mind` with both models, and fails if latency goes over about 2.5 times what a 4-core x86 machine measures.

The endgame drill tests replay real table verdicts from `test/fixtures/endgame_probes.json`. To record new positions, run `cargo build --release -p coach_tools`, then run the tests with `UPDATE_ENDGAME_PROBES=1`.

## Next round

The Mind's runtime, model checks, rating fingerprint, style residual, slip model, the Human, Shadow, Next-level, Nemesis and Rival opponents, and the 'At your level' line with the realistic move are in. These parts of the plan's Phase 5 remain:

- **The residual on the network's own square features.** The runtime can now read the hidden states (`Maia::load_with_code`), so the plan's (U·z_s)ᵀ(V·z_d) form can be tried.
- **Probe-based explanations** ("you saw the loose knight but played elsewhere"). They passed on real puzzles and are the next feature to build. The look-ahead line failed its gate.
- **The teaching agent** (picking each drill by predicted learning gain, KARL-style) and its experiment E7. The knowledge memory above is the predictor it would use. The simulation shows how little room the current planner leaves on difficulty, so E7 needs learners whose learning depends on what they practise, not just on how hard it is.
- **Experiments E2–E5, E7 and E8,** each with its gate. E1 (clock and history terms) is measured in every style fit, and E6 is the knowledge memory's own gate. Verdicts on both need players' real games.
- **A better int8.** Plain dynamic int8 failed the gate and was slower (see the runtime section). Two candidates: keeping the policy head and attention in fp32, or a runtime with fast integer kernels on phones.
