# Plan: the memory manager

Status: built (December 2026). Written 2026-12-20 against `main` at 36fabf1.

## What was built, and where it differs from this plan

The rest of this document is the plan as approved. This section is kept up to date with what the code does. Where the two disagree, this section is right.

| Milestone | State |
| --- | --- |
| MM1 Mistake record | Built |
| MM2 Diagnosis and habits | Built, except two causes (see below) |
| MM3 Chances and state | Built; both gates pass, one after it was lowered (see below) |
| MM4 Training loop | Built; ME5 passes in simulation, ME4 was not run (see below) |
| MM5 In the app | Built |
| MM6 Device memory | Built; the soak test passes. Not checked on a phone or on iOS (see below) |
| MM7 Déjà vu and variations | Built; ME3 passes on real puzzles (see below) |
| MM8 Report and final checks | Done: the results below, [coach-architecture.md](coach-architecture.md) brought up to date |

**What changed, and why**

- **A chance depends on the position alone.** A moment is a chance when the best move is at least 0.15 expected points ahead of the next one and is not a plain recapture. It does not depend on what was played, so chances taken and missed are counted alike. Every one is recorded, also the finds the coach gives no credit for.
- **One mistake can count for two things.** The loss is split: up to the gap to the second-best move for the chance that was missed, the rest for what the move allowed.
- **"Allowed" is counted per game, not per 100 moves.** A game with enough judged moves is one chance: it happened or it did not.
- **Habits are not stored.** They are worked out by replaying the recorded games in played order, so importing an old game or changing a rule gives the answer as if it had always been so. Migration 6 therefore adds two tables (`moment`, `moment_game`), not four.
- **The key is kind and motif only.** Splitting by piece and phase left too few chances per habit. Piece, phase and cause are said as a description, when they cover at least 70% of four or more mistakes (60% for a cause).
- **Evidence ages by chances, not days:** half after 25 chances (missed) or 30 games (allowed). A break from chess does not make the coach forget.
- **"Fixed" is judged from the chances after the habit formed,** starting from the belief that it is still there at the rate it formed at.
- **The headline is points lost per game to all mistakes,** not to known habits. A habit is noticed when it is at its worst, so its own cost tends to fall afterwards even when nothing was learned.
- **Causes:** time trouble, rushed and blind spot, and, with the coach brain, "most at your level see it" (below your level). "Beyond your level" is not a cause: a chance that fewer than 15% of players at your level take is not counted for or against a habit at all. The habit page also shows how often players at your level miss the same chances.
- **Backfill** comes from the stored reviews, because `game_event` lacks what a chance needs. For games played in the app whose record of help is gone, only the finds credited at the time count.
- **What you see is counts, not estimates.** The careful estimate behind "fixed" lags on purpose, so it can still say 40% when you missed 1 of your last 10. The app shows the 1 of 10, and uses the estimate only for the status.
- **The blunder check** stays at its strictest for ideas you keep allowing, and names the habit when it stops a move. It relaxes for them once they are fixed. Seven ideas have a pattern it can recognise: pieces left hanging, forks, pins, skewers, the back rank, mate in one and longer mates.
- **`coach-tools habits <pgns>` was not built.** A PGN carries no engine verdicts, so it would have to run the engine over every game first; the app already does that. `coach-tools eval-motifs` checks the habits' names instead, against Lichess's own puzzle tags.

**Results** (`coach-tools simulate-habits` and `simulate-training`; both run in CI and fail on a missed gate)

| Gate | Result |
| --- | --- |
| ME1: a habit foretells the next chance better than your average rate | Passes. Log-loss 0.607 against 0.648 for missed habits (better for 58 of 60 simulated players), 0.175 against 0.185 for allowed ones (59 of 60). BKT was not tried |
| ME2: under 20% of fixed habits come back within ten chances | Passes. 1.8% (missed), 5.7% (allowed) |
| A habit that has not changed is rarely called fixed | 2.0% (missed), 7.2% (allowed) |
| A habit that fades is called fixed | 91% (missed; after 26 chances in the middle case), 77% (allowed; after 47 games). **The gate for allowed habits was lowered from 80% to 70%:** one yes or no a game is too little to be both quick and right, and being right came first |
| A habit that comes back is noticed | 98% (missed), 92% (allowed) |
| ME5: at least 10% fewer points lost than the same coach without habits, after 60 days | Passes. 55% fewer; between 31% and 74% over ten settings of how fast the learner learns, forgets and carries over, and how long the sessions are. **With real Lichess puzzles: 24% fewer** (0.020 against 0.026 a game; 20 of 24 learners better off; z = 4.3). There, sixteen ideas have positions, and a quarter of an hour a day teaches the learner without habits nearly everything too, so less is left to gain |
| The habits' names match Lichess's own tags (no gate; 20,000 real puzzles) | 71% of puzzles are read as an idea, and Lichess agrees with 91% of those (see below) |

**Do the habits' names say the right thing?** `coach-tools eval-motifs` reads 20,000 real puzzles and compares each name with Lichess's tags. The first version agreed in 70% of cases, the current one in 91% (CI run 51248432019):

| Agreement | Ideas |
| --- | --- |
| 98 to 100% | mates, mates in one, passed pawns, quiet moves, all four kinds of endgame |
| 83 to 95% | forks 95%, discovered attacks 91%, skewers 86%, removing a defender 83% |
| 73 to 77% | pins 77%, attacks on the king 74%, trapped pieces 73% |
| 53 to 64% | in-between moves 64%, back-rank mates 57%, free pieces 53% |

Eight puzzles that differed were looked at for each idea, and the rules changed where the name was wrong: a pawn with something behind it is not pinned, a rook endgame does not have a queen each, a pawn counts as a passed pawn's push from the seventh rank, and a move that attacks something is not quiet. Fewer puzzles are named than before (82% at first), because some names were wrong.

Two rules were left as they are, because the name was right in the examples read. In all eight back-rank examples the king is mated on its back rank behind its own pieces; Lichess leaves them out when one of those pieces is attacked. In the eight free-piece examples the piece had no defender (six) or only ones that could not take back (two); Lichess leaves most of these out because the opponent then wins something back.

**Device memory (MM6)**

*The engine is larger than this plan assumed.* Measured on Linux, built as for phones:

| Part | Planned | Measured |
| --- | --- | --- |
| Stockfish, 4 threads, 64 MB hash | about 163 MB | 283 MB: 110 network, 109 tables of the threads, 64 hash |
| Stockfish, 1 thread, 16 MB hash (its smallest) | | 163 MB |
| Stockfish while it loads | | 110 MB more, for a second copy of the network |
| Coach brain, Light | 60 MB | 40 to 55 MB |
| Coach brain, Full | 120 MB, 165 while loading | 92 to 114 MB, 153 while loading |

So the budgets for the heavy parts are 260, 400 and 600 MB (200, 350 and 500 were planned), and when memory is short the engine gives up hash first, then threads.

| Soak test: the engine reviewing with 4 threads and the brain answering, at once | Most the process took for both |
| --- | --- |
| Light brain, budget 260 MB (phones under 3 GB) | 270 MB |
| Full brain, budget 400 MB (3 to 6 GB) | 384 MB |
| Full brain, budget 600 MB (6 GB or more) | 434 MB |
| After leaving the app | 4 to 17 MB |

*What it does:* the engine and the brain ask before they load. When both do not fit, one that is idle is freed, then the one in use shrinks; work nobody waits for waits. A game or an open screen always goes ahead. Both are freed after a few idle minutes, and three seconds after the app goes out of sight. The network is copied out of the APK a megabyte at a time (on iOS it is used where it is, which saves the 98 MB copy). Settings › Memory use shows all of this.

*Where it differs from section 9:*

- **Leaving the app ends the engine, not only its hash.** The network is most of it, and starting again takes under a second here. A review picks up at the position it was at.
- **Work the player started is not cut off when they leave the app.** A rating measurement or a rival study finishes if the system lets it, and the brain is freed right after. Batch analysis pauses.
- **A kill counts only if the app was in front.** Being ended in the background is ordinary on Android and says nothing about the budget.
- **There is no switch from Full to Light on the fly,** because only one model file is kept. After a kill, Settings › Coach brain recommends Light and says why.
- **Freed is not returned.** After unloading, 60 to 110 MB of the brain stayed with the allocator. It is now asked to give that back.
- **Memory pressure:** Flutter forwards Android's warnings from `TRIM_MEMORY_RUNNING_LOW` up (checked in the engine's source). It stays a backstop.

*Not checked:* the numbers are from Linux. Android's allocator and iOS's limits may differ, reading how the last run ended needs a real kill, and the iOS code has not been built, as there is no iOS CI.

**Déjà vu and variations (MM7)**

Results on 4,000 real Lichess puzzles (`coach-tools probe-codes`, CI run 51232764947):

| Do the 5 nearest positions share an idea? | Light | Full |
| --- | --- | --- |
| By position code, as stored | 41.3% | 43.8% |
| By position code, unfolded | 41.5% | 44.4% |
| By the board (which piece is where) | 29.8% | 29.8% |
| Random positions | 18.7% | 18.7% |

ME3 asked for 10 points over the board, and both models clear it. It was measured on puzzles, not on players' own mistakes, for which there is no data yet.

| What is built | How it decides |
| --- | --- |
| **Reading.** The brain reads each recorded moment once, in the background, and keeps a code (2 KB) and how likely players at your level were to find the move | It waits while the app is hidden, a review or a batch runs, or a game holds the engine. The newest 3,000 are kept, about 6 MB |
| **Review: "Most like this one".** A mistake links to the earlier one most like it | Same idea, and similarity of at least 0.84 (Light) or 0.91 (Full). Above that, 65% of nearest puzzles share an idea without being asked to |
| **In a game: "Seen this before?"** With hints on, before you move: "This looks like your game against X. You missed a chance there. What was it?" | A chance is there now, you missed one with the same idea before (and it is not a habit you have fixed), and that position is that similar. Twice a game at most. A move made after it counts as helped, so it is no evidence that a habit is fixed |
| **Practice.** New positions for a habit start with those most like your own mistakes | 24 puzzles at your level are compared with your last three. The three closest have 0.43 tags in common with a position, against 0.36 for any three, and 0.39 when compared by the board. The gain is real but modest |

*Where it differs from the plan:*

- **A code is 2 KB, not 256 or 512 bytes.** The small pooled code did not get more trustworthy as similarity rose. The large one, taken square by square, does; it is folded to 2 KB, which moves a similarity by less than 0.01 in the middle case.
- **Nothing waits for the brain.** Without a model, or when loading it would push out the engine, practice is chosen by idea and rating as before, and the reminder is left out.
- **Schedules are not nudged.** The plan would have brought cards forward when a similar mistake recurs (KARL). When a fixed habit comes back, its card is due at once, and a habit still open is trained in the daily session. The cards of other mistakes that merely look similar keep their own dates.

*Found on the way:* on Linux the app crashed when the brain loaded. The bridge switched on stack traces for every internal error of the network's library, and unwinding clashes with Flutter's own library there. The bridge no longer does that, on any platform.

**How to read ME5.** The simulated learner gets better at an idea by practising that idea. Under that assumption the result says the coach finds the right habits and spends the time on them. It does not say how much a person will improve, and the sizes above should not be quoted as if it did.

**ME4** (scheduling the idea or the position) was not run. In a simulator the answer follows directly from how much practice on one position is assumed to help on another, so it would only repeat the assumption. Both kinds of card are kept, and each habit card uses a new position each time.

**ME6** (do mistakes "below your level" fix faster) was not run either, for the same reason: a simulated learner would only show what it was told to do. The cause is recorded with every mistake, so players' own games can answer it later.

## In one paragraph

The coach already notices mistakes: it tags them, turns them into cards, and moves skill ratings. What it lacks is a memory of mistakes as **habits**: things you do again and again, across games, that it can name, train, and then check in your real games until they are gone. This plan adds that memory, the *mistake memory*, and the loop around it:

1. **Detect** a repeated mistake.
2. **Diagnose** why it happens.
3. **Train** it with your own positions and similar new ones.
4. **Verify** in your later games that it has stopped.
5. **Keep** it fixed with occasional checks.

It also adds the *device memory governor*, the piece the earlier plan called O5. It keeps the chess engine and the coach brain within the phone's memory, so the app is never killed for using too much.

## What "memory manager" covers

There are two parts. Only the first helps you improve. The second keeps the first safe to run on a phone.

| Part | What it manages | Why it matters |
| --- | --- | --- |
| **Mistake memory** (most of this plan) | Every mistake and every critical move you found; the habits they form; whether each habit is still happening; what to train next | This is the part that finds your mistakes and checks that they stop |
| **Device memory governor** (section 9) | Which heavy parts are in RAM at once: Stockfish (98.5 MB network plus its hash table) and the coach brain (about 60 MB Light, 120 MB Full, 165 MB peak while loading) | Without it, a phone with 3–4 GB can kill the app while you play, review, or train |

## 1. What exists today, and what is missing

What the code already records and learns:

| Piece | Where | What it holds |
| --- | --- | --- |
| Game moments | `game_event` table; `Coach::ingest_game` in `coach_core/src/coach/games.rs` | Each mistake, each critical move found, each mistake the blunder check caught. Each has the position, played and best moves, the expected-points loss, the phase, tagged themes for what was missed and what was allowed, skills, and clock |
| Every judged move | `move_fact` (migration 4); `coach/facts.rs` | All your non-book moves with cost and clock. Already used for "where your mistakes cluster" (`SlipReport`, two-proportion tests with Bonferroni) |
| Cards | `card` and `review_log`; FSRS-6 in `memory.rs` | One card per costly mistake (loss ≥ 0.1), scheduled per position |
| Skills | `skill`, `skill_history`; 21 skills in `skills.rs` | Glicko-2 rating per skill, plus *impact*: average points lost per game |
| Knowledge memory | `knowledge.rs` | A shadow-gated correction to the puzzle success estimate, for time away and fatigue |
| Slip model | `mind/src/personal.rs` | P(you slip in this position), from what the coach brain sees at your rating |
| Position codes | `Maia::load_with_code` | The network's summary of a position. On 3,000 real puzzles, the five nearest positions by code shared the motif 41% of the time, against 29% for board features and 18% for random positions |
| Concept probes | `coach-tools probe-concepts` | Linear read-outs of concepts from the codes, for example "mate in one available" (AUC 0.95, against 0.57 for board features). Measured only |

What is missing for "identify my mistakes and improve them over time":

1. **No unit between one position and a whole skill.** A card is one position. A skill such as "Forks" is very broad. A habit sits between them: "you miss knight forks after trading queens", "you leave the back rank without an escape square". Nothing stores habits, names them, or follows them over time.
2. **No check in real games that a mistake has stopped.** The loop measures puzzle success. The goal, though, is fewer mistakes in your games. To say a habit is fixed, the coach must count the times the same chance came up in later games and whether you took it. That count, the *denominator*, is not kept per habit.
3. **No reason given.** A missed fork while rushing, a missed fork with plenty of time, and a fork that players at your level rarely find need different help. Clock, think time and difficulty at your level are all recorded, but nothing combines them.
4. **Cards drill the exact position.** Repeating one position can teach its answer rather than its idea. Nothing yet serves similar but new positions, although the position codes can now find them.
5. **Nothing stops RAM getting too high.** Stockfish is never unloaded. The coach brain unloads only after it has been idle a while. Nothing checks how much room is left before a 165 MB load.

## 2. Research behind the design

What each source says, and what this plan takes from it. Sources marked † were read only through their abstracts or search summaries, because their full text is not reachable from this environment. Their figures should be checked before anyone relies on them.

| Source | Finding | What we take |
| --- | --- | --- |
| **Southwick et al., *Psychological Science* 2026**: 44,213 Chess.com players† | Over 90% of player time goes to games, but practice activities were linked to a 3.61× advantage in rating gain per hour over playing. A secondary summary says lessons and *game reviews* stood out, and puzzles did not differ significantly from play | Reviewing your own games is among the most efficient things a player can do. The mistake memory turns each review into training aimed at your habits, not generic puzzles. Plain puzzle volume is not the lever |
| **Charness et al. 2005**; **Burgoyne et al. 2019** reanalysis | Serious solo study is the strongest predictor of chess skill. Individualised practice matters more than the hours alone | Training is chosen per person, per habit |
| **Anderson, Kleinberg & Mullainathan, KDD 2016** | In chess, how hard the position is predicts errors better than the player's skill or their time left | Every mistake is judged against *how hard it was at your level*. Missing what most players at your rating find is a different problem from missing what few find |
| **Metcalfe 2017**, *Learning from Errors*; the hypercorrection effect | Making an error and then getting corrective feedback helps learning, and errors made with high confidence are corrected best. The feedback must state the correct answer | Remediation starts from *your* error, then shows the correct move and idea explicitly. A fast move (a confidence proxy) that turned out wrong gets the prompt, explicit correction |
| **Bisra et al. 2018**, a meta-analysis of self-explanation | Prompting learners to explain gives a medium effect (g ≈ 0.55 over 64 reports) | One short "why did this fail?" question per habit, with answers built from the tagger's facts |
| **Cepeda et al. 2008**, the spacing ridgeline | The best gap between reviews grows with how long you need to remember: about 20–40% of the retention interval at one week, 5–10% at one year | Keep FSRS spacing, and space the habit's checks too. A fixed habit gets maintenance checks at growing intervals |
| **Brunmair & Richter 2019**, a meta-analysis of interleaving | Interleaving helps (g = 0.42), and helps most when the categories are similar to each other and hard to tell apart | Mix each habit with its confusable neighbours (pins with skewers, forks with double attacks), not with random puzzles |
| **Variable practice** (schema theory); near-transfer meta-analyses | Varied examples build transferable schemas. Near transfer is reliable, while far transfer is weak | Train each habit on *similar but new* positions found by position-code similarity: near transfer, not rote recall |
| **Corbett & Anderson 1995** (Bayesian Knowledge Tracing); **Khajah, Lindsey & Mozer 2016**, *How deep is knowledge tracing?* | A small, interpretable mastery model with the right extensions (forgetting among them) can match deep knowledge tracing | Model each habit's state with a small probabilistic model with forgetting. Compare it with a deep model only as an experiment |
| **Koedinger et al.**: the Additive Factors Model, Performance Factors Analysis, learning curves | Learning curves per knowledge component show whether a component is defined well. Irregular curves expose a bad split | Use each habit's error rate over its chances as a learning curve. A habit whose curve does not fall is either mis-grouped or too hard: split it or step down |
| **LefoKT (AAAI 2025)**, **KVFKT (COLING 2025)**, DKT-Forget† | Recent knowledge tracing adds forgetting by elapsed time, item by item | Discount old evidence by played time, not by import time |
| **KARL** (Shu et al., EMNLP 2024) | Retrieving past study items that are *similar in content* predicts recall better than the last few items, and a learning-gain policy beat FSRS in a live study | Retrieve your similar past mistakes by position code (déjà vu). When a habit recurs, bring its related cards forward |
| **McIlroy-Young et al. 2020/2022**; **personalised blunder prediction, *Applied Intelligence* 2026**† | Personal models predict a player's own blunders better than population models. The 2026 paper reports AUC 0.80 and separates blunders that cost on the very next move from ones that cost later | Keep "missed" (the best move was not played) apart from "allowed" (your move let the opponent in), and immediate apart from delayed. They are different habits |
| **Maia-2** (NeurIPS 2024); **Jiao et al. 2026**, *Playing Dumb* | Concept knowledge in these networks is flat across ratings, while skill-dependent judgement varies with rating | Detectors and probes trained once work at every rating, so one habit detector serves every player |
| **Android memory guidance** (`ComponentCallbacks2`; low-memory-killer docs) | From Android 14 only the `UI_HIDDEN` and `BACKGROUND` trim levels are delivered. Google says trim callbacks have not helped prevent low-memory kills, and suggests `ApplicationExitInfo` to learn why the last run died | The governor must keep *budgets* up front, not wait for warnings. Read the last exit reason at start-up and step down if it was a low-memory kill |
| **iOS**: jetsam limits; `os_proc_available_memory()` | iOS kills by the process's memory footprint, and limits differ by device | Ask how much headroom is left before loading the Full brain. Never hard-code a number |

## 3. The unit: one mistake record

Each moment from a reviewed game becomes one row in a new `mistake` table (migration 6). That covers mistakes, critical moves found, and mistakes the blunder check caught. It adds to `game_event` what the loop needs:

| Field | Source | Use |
| --- | --- | --- |
| game, ply, played time | `GameDigest.played_ms`, or the import time if unknown | Order by *when you played*, so an imported history gives a real timeline |
| outcome | `found`, `missed`, `caught` | Caught moments count as "needed help". They are never counted as a success |
| kind | `missed` (best move not played), `allowed` (your move let the opponent in), or both | Different habits |
| immediacy | Whether the cost lands on the opponent's very next move | Immediate vs delayed, after the 2026 blunder paper |
| motif and themes | Tagger, as today: missed themes from the best line, allowed themes from the refutation | The habit's label |
| piece and phase | The moving piece, the target piece, and the phase | Finer labels ("knight forks", "endgame") |
| loss | Expected points | Cost |
| think time | Clock difference plus increment, where `[%clk]` exists | Rushed or not; a confidence proxy |
| your usual think time | Median over your recent moves | For comparison |
| clock left | `clock_ms / base_ms` | Time trouble |
| difficulty at your level | The coach brain's probability of the best move at your rating then. Without the brain, the Glicko expected score from `model::moment_difficulty` | Below your level or beyond it |
| code | The position code, int8 with one scale (256 bytes Light, 512 Full), tied to the model id | Similarity, déjà vu, finding variations |

These are *facts plus things derived from them*. The code and the difficulty are recomputed when the model changes, as `mind_score` already is.

**Backfill:** on first run after the update, every stored `game_event` is turned into a `mistake` row. Codes are added in the background as idle jobs under the governor.

## 4. Diagnosis: why a mistake happened

Each missed or allowed moment gets **one main cause**, from simple rules checked in order. Every rule names the evidence it used, so the coach never claims more than it knows.

| Cause | Rule (first match wins) | What helps |
| --- | --- | --- |
| **Time trouble** | Clock below 10% of the base, or under 30 s | Time management: the `time` skill, plus a clock-aware hint in games |
| **Rushed** | Think time below a third of your usual, with more than 25% of the clock left | A blunder-check habit: the "check, capture, threat" scan, and the blunder check in bot games |
| **Below your level** | Players at your rating find the best move at least 60% of the time | Attention, not knowledge. Short drills of the same pattern, mixed in |
| **Beyond your level** | Players at your rating find it under 15% of the time | Knowledge or calculation. Lessons and a step down in difficulty. It is not counted as a habit to "fix" until your level reaches it |
| **Blind spot** | Anything else, with a tagged motif | The main training target |

Thresholds start from these values and are tuned in the simulation (section 10). "Beyond your level" matters most for fairness and motivation: the coach should not nag you about moves almost nobody at your rating finds.

## 5. Habits: grouping mistakes

A **habit** is a group of mistakes that share a meaning, not just a look.

**The key** is symbolic and readable:

> kind (missed or allowed) · motif · piece (optional) · phase (optional)

For example "missed · fork · knight", or "allowed · back-rank mate · · endgame". Every key has a plain label ("You miss knight forks"; "You leave your back rank open in endgames").

**Forming a habit:**
- Start with the coarse key (kind and motif) and split by piece or phase only when the narrower group has enough mistakes on its own.
- A habit forms at **3 or more mistakes across 2 or more games** in the last 120 days of play. That stops a single bad game from becoming a habit.
- It is *shown* with a "more often than usual" claim only if its miss rate is clearly above your base rate. That uses the same two-proportion test as `SlipReport`, with the number of keys compared in the correction.

**Position codes** do two jobs. They never decide the label.
- **Merging and splitting.** If two keys' mistakes sit in one tight cluster of codes, the coach suggests merging them. If one key's mistakes form two far-apart clusters, the coach splits by the tag that separates them best. This follows the learning-curve test (Koedinger): a habit whose error rate does not fall over its chances is a candidate for splitting.
- **Finding training positions:** the puzzle-library positions nearest to the habit's mistakes (section 8).

**Without the coach brain,** habits still form from the keys alone, and variations come from the puzzle themes. The brain makes them better, not possible.

## 6. Chances: counting in real games

To say a habit is getting better, the coach needs to know **how often the same chance came up and what you did**.

- **For "missed" habits**, a chance is any critical moment in your games whose best line carries the habit's motif. Mistakes and found moves both count, so the record already holds the numerator and the denominator. A caught moment counts as "needed help".
- **For "allowed" habits**, the chance is harder to see: every quiet move is a chance not to allow something. The rate is counted *per 100 moves in the habit's phase*. Later, where it improves on that, a detector replaces it: for example "your back rank has no escape square and a heavy piece can reach it". Each detector is a tagger-style rule in Rust, run on every `move_fact`.
- **What counts:**
  - Chances in your rated imported games and in bot games with the guidance off.
  - Games with hints are counted as "with help" and kept apart.
  - Puzzles are *practice evidence*, never *proof*: a habit is fixed only by your games.

## 7. Is it fixed? The habit's state

### The model

Each habit keeps a **discounted beta-binomial estimate** of its miss rate over chances.

- **Prior:** centred on your own base rate for that kind of chance, with the strength of 4 chances (empirical Bayes over your habits).
- **Discounting:** each chance counts with weight 0.5^(age/60 days of play), so a habit's state follows the last few months. That is the forgetting idea from recent knowledge tracing in its simplest form.
- **Why this form:** it is small and robust with the dozens of chances a real habit gets. It also gives honest intervals ("missed 2 of the last 7 chances"). It is the baseline for experiment ME1. The richer model, BKT with learning and forgetting (Khajah et al.), replaces it only if it predicts the next chance better on your own record.

### The life of a habit

```
 New ──(6+ chances)──▶ Active ──(rate falling)──▶ Improving ──(rules below)──▶ Fixed ──▶ Maintained
  ▲                       ▲                                                      │
  │                       └──────────────── Relapsed (2 misses in 10 chances) ◀──┘
  └── Dormant (no chance for 180 days; kept, not deleted)
```

- **Improving:** the posterior probability that the current rate is below the rate when training began is at least 0.9, over at least 6 chances.
- **Fixed:** all three must hold:
  - at least 8 chances since the last miss;
  - the 90% upper bound of the discounted miss rate is at most the larger of (a) half the rate when the habit formed and (b) the rate expected at your level;
  - at least 3 distinct games among those chances.
- **Relapsed:** a fixed habit missed twice within 10 chances. It goes back to Active with a "came back" mark, and its cards are brought forward.
- **Maintained:** a fixed habit gets one variation puzzle at growing intervals, scheduled with FSRS (the spacing ridgeline). A miss there doesn't un-fix the habit, because only games do that, but it brings a check forward.

Every threshold above is tuned in simulation for one property: **fewer than 20% of habits marked Fixed relapse within their next 10 chances** (experiment ME2). The status history is stored, so the Progress screen can draw each habit's curve.

## 8. Training a habit

### The remediation session

The planner's "From your games" block becomes **"Fix a habit"** (about 6–8 minutes):

1. **Your own moment.** Your game's position is shown before your move: "You played Qd2 here. What did your opponent have?" You answer by playing their move, so you predict and get corrected (Metcalfe). If you had moved quickly, a high-confidence error, the correction is shown at once and in full: the move, the line, and one sentence of idea.
2. **One "why" question.** For example "What made the fork work?", with options built from the tagger's facts: "the king and rook were a knight's jump apart", "the f7 square was undefended", and so on. The wrong options come from other themes. Self-explanation gives g ≈ 0.55.
3. **Three to five similar new positions.** Library puzzles with the habit's motif, ranked by position-code closeness to your mistakes. Without the brain they are ranked by theme and rating. They are pitched at a 0.75 success chance by the knowledge memory, which is already in `pitch_for`. This is near transfer.
4. **One or two confusable positions** from a neighbouring habit (pins with skewers, forks with double attacks), interleaved so you must tell them apart (Brunmair & Richter).
5. **At most two of your own old positions** as review cards, so you don't memorise answers.

### Scheduling the habit, not only the position

- Today each card is one position with its own FSRS state.
- The plan adds a **habit card**: one FSRS memory state per habit. Each review draws a *new* instance: one of your positions, or a near-transfer puzzle. The grade comes from success, hints and time, as `Grade::for_attempt` does now. This schedules the *idea* rather than the board.
- Position cards stay. A position card graded Easy three times in a row hands over to its habit card.
- Experiment ME4 decides whether habit-level scheduling becomes the default.

### Card hygiene, the storage side of memory

- **Leeches:** a card failed 8 times (Anki's default threshold) is suspended and replaced by a lesson step for its habit. Repeating it is clearly not working.
- **Duplicates:** the same position and the same best move from different games merge into one card.
- **Cards of fixed habits** move to a long maintenance interval rather than being deleted.
- **"Forget this habit"** removes the habit and suspends its cards. "Reset the mistake memory" rebuilds everything from the stored facts.

### Choosing what to train

The planner picks the habit with the highest **expected points saved per game**:

> cost per game (the discounted sum of the habit's losses divided by games played) × P(the habit is still active) × trainability

- Trainability is 1 for blind spots and "below your level", and 0.5 for "beyond your level".
- Relapsed habits get a boost.
- As in the focus block, Thompson sampling over these posteriors lets the planner explore rather than fixate. The "why" line quotes the numbers: "Knight forks cost you about 0.12 points a game; you missed 4 of your last 6."

## 9. The device memory governor

### What uses memory now

| Part | Cost | Lifetime today |
| --- | --- | --- |
| Stockfish network | 98.5 MB (`nn-1a298aa575a0.nnue`) | Loaded at first use, never unloaded |
| Stockfish hash | 64 MB by default | With the engine |
| Coach brain | Light about 60 MB; Full about 120 MB, 165 MB peak while loading | Loaded on demand; unloaded after a few idle minutes |
| First-run copy of the network | `rootBundle.load` reads all 98.5 MB into the Dart heap once, to copy it to a file | First start only |
| Puzzle pack and coach database | SQLite page caches, a few MB | Always |

A review on the Full brain, with a bot game in progress, can hold more than 300 MB on top of Flutter itself. That is fine on most phones while the app is in front, and it is risky on 3–4 GB phones or once the app goes to the background.

### Design

- **Device class at start-up:**
  - Android: `ActivityManager.MemoryInfo.totalMem`, plus `isLowRamDevice()`.
  - iOS: `ProcessInfo.physicalMemory`.
  - Classes: low (under 3 GB), mid (3–6 GB), high (6 GB or more).
  - Each class has a **budget for heavy parts**: starting at 200, 350 and 500 MB, tuned by measurement.
- **Leases.** Each heavy part (engine, hash, brain, batch analysis, background fits) asks the governor before it loads or grows. It names its cost, its priority and its purpose:
  - **P0:** a game in progress (the bot's move, the blunder check).
  - **P1:** a screen you are looking at (review, analysis, "At your level").
  - **P2:** work you started (fingerprint fit, rival study, rebuilding codes).
  - **P3:** opportunistic work (backfill, batch analysis of an import).

  A request that does not fit evicts idle holders of lower priority first: unload the brain, shrink the hash to 16 MB, pause batch analysis. If it still does not fit, it waits (P2, P3) or runs reduced (P1, with Light in place of Full and a smaller hash). P0 always runs and preempts the rest.
- **Signals:**
  - App hidden: release P2 and P3 at once. Unload the brain and shrink the hash after a short grace period, so switching apps for a moment doesn't reload them.
  - Flutter's memory-pressure callback: release everything but P0. On Android, Flutter forwards only some trim levels, and Android 14 stopped sending most of them. This callback is therefore a backstop, not the plan. That claim is to be checked against the engine source in MM6.
- **Learning from a kill.**
  - At start-up on Android 11 and later, read `ApplicationExitInfo`. If the last run ended with `REASON_LOW_MEMORY`, step down: lower the budget one class, prefer the Light brain, halve the hash. Say so once in Settings › Coach brain.
  - On iOS, check `os_proc_available_memory()` before loading Full, and require 1.5 times its cost free.
- **Cheaper first run.** Copy the network from the app bundle to its file *in chunks*, through the platform's asset stream, so it is never held whole in the Dart heap. A separate option, which needs your decision: download the network on first run as the coach brain is downloaded. That would shrink the APK from about 139 MB to about 40 MB.
- **Measured, not guessed.**
  - Rust reports the process's resident memory (`/proc/self/status` on Android and Linux; `phys_footprint` on iOS) to the Debug screen, with the peak per session. All local.
  - CI gains a **soak test** on Linux: Stockfish with the network, plus the Full brain, analysing and predicting at once for several minutes. It fails if peak resident memory goes over the high-class budget.

## 10. Experiments and their gates

Each part ships only if it clears its gate. Otherwise the simpler baseline stays.

| # | Question | Method | Gate |
| --- | --- | --- | --- |
| ME1 | Do habit-level estimates predict your next chance better than your overall rate? Does BKT with forgetting beat the discounted beta? | Prequential log-loss on chances in played-time order: on simulated learners, and on each phone in shadow | Habit estimates used for the planner only if they beat the overall rate by ≥ 0.005 nats with z ≥ 2 over ≥ 200 chances. BKT only if it beats the beta the same way |
| ME2 | Does "Fixed" mean fixed? | Simulation with planted habits; on the phone, relapses are tracked | Under 20% of Fixed habits relapse within their next 10 chances |
| ME3 | Which similarity finds *your* related mistakes? | Position codes vs board features vs theme only. Score: precision at 5 against the symbolic key on your mistakes, and on real Lichess puzzles in CI | Codes used if they beat board features by ≥ 10 points (on puzzles they did: 41% vs 29%) |
| ME4 | Habit-level scheduling vs position-level scheduling | FSRS recall prediction (log-loss), plus game miss rate in simulation | Habit level becomes the default if no worse on log-loss and better on the simulated game rate |
| ME5 | Does the whole loop beat today's planner? | `coach-tools simulate-planner`, extended with planted habits, practice-dependent learning and near-transfer strength | At least 10% fewer points lost per game after 60 simulated days, and no planted habit worse |
| ME6 | Do "below your level" mistakes fix faster than "beyond your level" ones? | Time to Fixed by cause, in simulation and on the phone | Reported, not gated. It informs the trainability weights |
| ME7 | Does the governor keep memory within budget? | CI soak test, plus governor unit tests with fake parts and a fake clock | Peak within budget; no crash; every eviction path covered |

**A limit to state plainly:** the simulation checks the *machinery*, not human learning. How fast people really unlearn a habit, and how much near-transfer practice carries over, are assumptions in a simulator. Only real players' games can settle ME2, ME4 and ME5 for people. That is why each part also runs in shadow on the phone before it takes over, as the knowledge memory does.

## 11. What you see in the app

- **Progress › Your habits**, a new section:
  - **Headline:** points lost per game to known habits, last 20 games against the 20 before ("0.42 → 0.27, down 36%"), and how many habits were fixed this month.
  - **One row per habit:**
    - the label and status chip: New, Active, Improving, Fixed or Came back;
    - "Missed 2 of your last 7 chances (was 7 of 9)", with a small curve;
    - the cost per game, and "players at your level find these 68% of the time";
    - three thumbnails from your games;
    - **Train**, **Show games** and **Forget**.
  - **Evidence rules:** no habit is shown before 3 mistakes in 2 games; "Fixed" never appears before 8 chances; counts are always shown.
- **After each game:** "Old habits: back-rank (1 chance, missed). Held: knight forks (2 of 2 found). New: none."
- **Review:**
  - on a mistake: "You've done this 4 times before", with links to those moments (déjà vu);
  - on a found move in a habit: "5 in a row".
- **In bot games:**
  - the blunder check fires for your *active habits*, and fades as each habit moves to Fixed;
  - at the Hints level, a déjà-vu nudge: "This looks like the position where you missed a fork against X in October."
- **Today:** "Fix a habit: back rank (came back)", with its numbers.
- **Settings:** a switch, and "Reset the mistake memory".

Nothing leaves the phone.

## 12. Storage limits

| Data | Size | Limit |
| --- | --- | --- |
| Mistake rows | About 200 bytes each | 20,000 rows (about 4 MB). Old found moments outside any habit are pruned first |
| Codes | 256 B (Light) or 512 B (Full) each | 20,000 (about 10 MB). Recomputed when the model changes, as an idle P3 job |
| Habits and their history | Small | No limit. Dormant habits kept |
| Nearest-neighbour search over 20,000 int8 codes | Under 3 ms by brute force | Target: under 5 ms on a mid phone |
| Updating habits after a game | — | Target: under 50 ms |

## 13. Milestones

Each ends with tests, a code-review pass, docs, and a green CI run before the next starts.

| Milestone | Contents | Done when |
| --- | --- | --- |
| **MM1. Mistake record** | Migration 6 (`mistake`, `habit`, `habit_chance`, `habit_status`); backfill from `game_event` in played-time order; think time and immediacy | Migration tests pass from every earlier version; the backfill on fixture games matches hand counts |
| **MM2. Diagnosis and habits** | Cause rules; symbolic keys and labels; formation and significance rules; `coach-tools habits <pgns>` report | Unit tests per rule; fixture games give the expected habits; no habit from a single game |
| **MM3. Chances and state** | Chance counting ("missed" from moments; "allowed" per 100 moves); discounted beta; life cycle; status history | ME1 and ME2 pass in simulation; property tests (state only changes on new chances) |
| **MM4. Training loop** | "Fix a habit" session; why-questions; near-transfer selection; interleaving; habit cards; leeches and merges; planner priority | ME4 and ME5 in simulation; coach-flow tests; planner "why" lines quote real numbers |
| **MM5. In the app** | Progress › Your habits; post-game line; Today block; Review links; Settings switch, forget and reset | Widget tests for empty, loading, few-data and full states; a Linux walkthrough |
| **MM6. Device memory governor** | Device class and budget; leases and priorities; eviction; lifecycle and pressure signals; exit-reason step-down; chunked network copy; resident-memory read-out | Governor unit tests; CI soak test within budget (ME7) |
| **MM7. Déjà vu and variations** | int8 code store; kNN; Review and in-game nudges; code-ranked near transfer | ME3 passes on real puzzles in the CI experiments job |
| **MM8. Report and docs** | Experiment results in `coach-architecture.md`; this plan updated with what was built and what was not | All gates reported, passes and failures alike |

MM6 can be built at any point, but it must land before MM7, which loads the coach brain more often.

## 14. Risks and open questions

- **Tagger accuracy limits the labels.** Before trusting habit names, measure the tagger against Lichess's own themes on real puzzles in the CI experiments job. Motifs it gets wrong more than a set share of the time are labelled more broadly.
- **Players with few games.** Habits need about 3 mistakes in 2 games, and Fixed needs 8 chances. A player with two games a week sees a habit move to Fixed only over weeks. The screen says so ("4 more chances needed") rather than guessing.
- **Fewer chances is not the same as fixed.** Openings and opponents change, and a habit may simply stop coming up. Fixed requires chances, not just time without a miss, and a habit with no chances goes Dormant, not Fixed.
- **Causation.** Falling miss rates may come from the training, from your games in general, or from easier opponents. The screen states what was measured, not what caused it.
- **Decision for you:** keep the Stockfish network in the APK (about 139 MB), or download it on first run like the coach brain (APK about 40 MB)?

## References

- Southwick, D. A., et al. (2026). Not all practice is created equal: Longitudinal evidence from over 40,000 chess players. *Psychological Science*, 37(7). [doi:10.1177/09567976261452568](https://journals.sagepub.com/doi/full/10.1177/09567976261452568) (abstract and secondary summaries only).
- Charness, N., Tuffiash, M., Krampe, R., Reingold, E., & Vasyukova, E. (2005). The role of deliberate practice in chess expertise. *Applied Cognitive Psychology*, 19(2). Reanalysis: [Burgoyne et al. 2019, *American Journal of Psychology*](https://englelab.gatech.edu/articles/2019/Burgoyne_et_al_2019_AJP.pdf).
- Anderson, A., Kleinberg, J., & Mullainathan, S. (2016). Assessing human error against a benchmark of perfection. KDD. [arXiv:1606.04956](https://arxiv.org/abs/1606.04956).
- Metcalfe, J. (2017). Learning from errors. *Annual Review of Psychology*, 68, 465–489. [PDF](https://wesleyan.edu/ofcd/resources/OFCD%20Resource%20Docs/Learning%20from%20Errors.pdf).
- Bisra, K., Liu, Q., Nesbit, J. C., Salimi, F., & Winne, P. H. (2018). Inducing self-explanation: A meta-analysis. *Educational Psychology Review*. [doi:10.1007/s10648-018-9434-x](https://doi.org/10.1007/s10648-018-9434-x).
- Cepeda, N. J., Vul, E., Rohrer, D., Wixted, J. T., & Pashler, H. (2008). Spacing effects in learning: A temporal ridgeline of optimal retention. *Psychological Science*, 19(11). [PubMed 19076480](https://pubmed.ncbi.nlm.nih.gov/19076480/).
- Brunmair, M., & Richter, T. (2019). Similarity matters: A meta-analysis of interleaved learning and its moderators. *Psychological Bulletin*. [PubMed 31556629](https://pubmed.ncbi.nlm.nih.gov/31556629/).
- Khajah, M., Lindsey, R. V., & Mozer, M. C. (2016). How deep is knowledge tracing? EDM. [arXiv:1604.02416](https://arxiv.org/abs/1604.02416).
- Corbett, A. T., & Anderson, J. R. (1995). Knowledge tracing: Modeling the acquisition of procedural knowledge. *User Modeling and User-Adapted Interaction*, 4.
- Additive Factors Model and Performance Factors Analysis: [robustness and generalisability of AFM](https://www.fi.muni.cz/~xpelanek/publications/afm-analysis.pdf); [Cen, Koedinger & Junker, Learning Factors Analysis](https://www.ml.cmu.edu/research/dap-papers/cen_kddpaper2.pdf).
- LefoKT, AAAI 2025: [paper](https://ojs.aaai.org/index.php/AAAI/article/view/34998/37153). KVFKT, COLING 2025: [paper](https://aclanthology.org/2025.coling-main.297.pdf). pyKT: [arXiv:2206.11460](https://arxiv.org/abs/2206.11460).
- Shu, M., Balepur, N., Feng, S., & Boyd-Graber, J. (2024). KARL: Knowledge-aware retrieval and representations aid retention and learning in students. EMNLP. [arXiv:2402.12291](https://arxiv.org/abs/2402.12291).
- McIlroy-Young, R., et al. (2020/2022). Learning models of individual behavior in chess. KDD. [arXiv:2008.10086](https://arxiv.org/abs/2008.10086).
- Personalised blunder prediction (2026). *Applied Intelligence*. [doi:10.1007/s10489-026-07131-2](https://link.springer.com/article/10.1007/s10489-026-07131-2) (abstract only).
- Tang, Z., et al. (2024). Maia-2: A unified model for human-AI alignment in chess. NeurIPS. [arXiv:2409.20553](https://arxiv.org/abs/2409.20553).
- Android: [ComponentCallbacks2](https://developer.android.com/reference/android/content/ComponentCallbacks2); [Low memory killers](https://developer.android.com/games/optimize/vitals/lmk); [ActivityManager](https://developer.android.com/reference/android/app/ActivityManager); [Memory Advice API](https://developer.android.com/games/sdk/memory-advice/overview).
- Flutter: [didHaveMemoryPressure](https://api.flutter.dev/flutter/widgets/WidgetsBindingObserver/didHaveMemoryPressure.html).
