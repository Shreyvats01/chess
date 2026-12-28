# Plan: the coach upgrade

Status: approved, being built (December 2026). Written 2026-12-26 against `main` at dd23bb1.

The rules for XP, streaks and freezes, and the badge pictures, have changed since: see [A coach you come back to](engagement-plan.md).

## What is built, and where it differs from this plan

The rest of this document is the plan as approved. This section is kept up to date with what the code does. Where the two disagree, this section is right.

| Milestone | State |
| --- | --- |
| CU1 Backup | Built, and tried in the desktop build. Not tried on a phone (see below) |
| CU2 Punishment | Built, and tried in the desktop build. Checked on synthetic puzzles; real ones and a phone are still to come (see below) |
| CU3 Whole-game session | Built, and tried in the desktop build |
| CU4 Badge engine | Built |
| CU5 Badges in the app | Built, and tried in the desktop build with four simulated months of training |
| CU6 Strength | Built, and tried in the desktop build |
| CU7 Program engine | Built |
| CU8 Plan in the app | Built, and tried in the desktop build with a simulated month. Reminders have not been seen on a phone (see below) |
| CU9 Play-outs | Built, and tried in the desktop build |
| CU10 Reasons | Built, in a small version. Read over on the fixture games; not checked on 200 labelled mistakes (see below) |
| CU11 Blunder and clock drills | Built, in a small version, and tried in the desktop build (see below) |
| CU12 Offline start | Built, and walked through in the desktop build on a fresh install, from the first screen to a reviewed game |
| CU13 Strategy lessons | Built: twelve lessons, every move answer checked with Stockfish 19 |
| CU14 Openings | Built: nine openings to choose from (16 since), and your own lines from a PGN; tried in the desktop build |
| CU15 Report | Written: the table below |

**What changed, and why**

*CU1, backup*

- **A restore needs no restart by hand.** The app closes everything, puts the backup in place and starts again on the spot. If it is ended on the way, the next launch carries on from the same step, or goes back.
- **The review database is copied table by table,** not with `VACUUM INTO`: Android 10 and older ship an SQLite that lacks it. The coach's own database brings its SQLite with it and does use it.
- **Some settings stay with the phone:** its memory limit, and when it last saved a backup. A Polyglot book is a file outside the backup, so on another phone it has to be chosen again; until then the built-in openings are used.
- **Checked by a test at every step:** the app is ended before each rename and delete of a restore and of an undo, and the next start always finds either all of the old data or all of the restored data. Bytes altered all over a backup are either refused or make no difference to what comes out.
- **Found on the way,** by running the whole thing in the desktop build: leaving Settings always failed, so a changed strictness or strength never reached the open review; leaving Review while exploring a line failed too, and left the background analysis paused; and Settings could not be drawn when the coach had not opened, which is when Backup is needed most. All three are fixed and tested (`test/leaving_screens_test.dart`).
- **Not checked:** the file dialogs of Android and iOS, and copying the reviews with Android's own SQLite.
- **Left to the phone's own system:** Android's phone-to-phone copy during set-up, and iPhone device backups. Neither is ours; both can be switched off in the same way if you want only the file.

*CU2, punishment*

- **The engine answers every wrong move,** also in positions from your own games. The stored `punish_line` only covers the one move you played there, and the engine needs 0.3 seconds for any move.
- **A piece is named only when it falls at once,** by the reply or the capture after it. Deeper in the engine's short look the material is often won back, so there the sentence says "material". Late pawns are not mentioned at all.
- **"Loses" must agree with the evaluation.** When the position makes up for the material, the sentence says where the move leaves you instead: "Bc4 is met by gxf4, which leaves you only a small edge."
- **Hidden replies:** one that moves the target away, lands on the solution's square or takes the piece the solution moves is not shown, and not named.
- **Checked by a test** (`test/coach/punishment_sample_test.dart`), which plays wrong moves in sampled puzzles and holds each sentence against a much longer look. The last 180 synthetic puzzles: no wrong sentence, no leak. The answer took 0.31 seconds at the 95th percentile on the build machine, and is shown with the move's own 0.32 second slide.
- **Found on the way:** after a puzzle's result, "Try again" put the pieces back but the board took no moves. Fixed.
- **Not checked:** 200 real Lichess puzzles, and the time on a mid-range phone.

*CU3, whole-game session*

- **Endgames and openings take turns.** Sessions of 10 minutes hold one of the two, in place of the warm-up. From 15 minutes there is room for both, and on a game day for one. Whichever has waited longer goes first. In 5 minutes either would be most of the session, so there it comes at most two days out of three.
- **A new endgame** is offered when none is due and the last one was three days ago. It is the first untried one rated about right for you.
- **A game comes in sessions of 20 minutes or more,** when the last one was two days ago or longer: 10 + 5, or 15 + 10 when that much time is left. It stands last in the session. Imported games count as games too.
- **Played anywhere, it counts.** An endgame from the Endgames list, or any game of eight moves or more from the Play tab, completes that part of today's session.
- **"Not today"** drops the endgame or the game until its turn comes again. Nothing is lost by it.
- **Checked by a test** over 30 days with 5, 10 and 20 minutes: no kind of due work waits longer than three days, and no session is planned over its time by more than a quarter. The exception is older than this change: a 5-minute session can still hold one 6-minute lesson.
- **The simulators agree:** the weak skill still ends in the bottom three for 12 of 12 simulated learners, and habits still cost 56% fewer points with training (55% before).
- **Play-outs of your own positions** joined with CU9.

*CU4, badge engine*

- **Twelve badges first, the thirteenth with the plan maker.** Plan Keeper needs a plan to keep, so it came with CU7.
- **Shorter ladders than in section 5.3.** The numbers there came from a script that guessed how much a player does. The real coach, run for two simulated years, serves fewer puzzles, because a session also holds lessons, endgames and games. The steps are now 3 clean games, 15 puzzles or 20 positions apart after the six quick ones, and a crown takes twice a step. The current numbers are in `rust/coach_core/data/badges.json`.
- **The pacing gate is met by two players of three.** Longest wait for a step, in days (first 90 / rest of year 1 / year 2):

  | | Casual | Regular | Keen | Gate |
  | --- | --- | --- | --- | --- |
  | CU4 alone | 10 / 23 / 32 | 10 / 15 / 20 | 4 / 11 / 12 | 12 / 22 / 28 |
  | With the quests of CU5 | 9 / 19 / 30 | 6 / 12 / 16 | 5 / 12 / 12 | 12 / 22 / 28 |
  | With the plan maker of CU7 | 6 / 15 / 24 | 6 / 10 / 14 | 4 / 8 / 11 | 12 / 22 / 28 |

  No ladder I tried closes the gap for the casual player, who does too little for it. Plan Keeper and the lessons a plan schedules do, and since CU7 the gate holds for all three.
- **Fair play holds.** Puzzle Rush, weak bots, one game's mistakes and one endgame again and again earn at most 1% of what training earns (gate: 5%). Throwing a rating away for easy puzzles earns less than solving puzzles without doing so (56 steps against 75).
- **Sharp Eye allows puzzles 250 below you, not 150.** The coach pitches most about 190 below, where they are solved three times out of four. It compares with your rating for that skill, so training a weak one counts.
- **How strong you are, for a fair bot,** is the strongest bot you beat without help, or your puzzle rating less 300. CU6 brings a better measure.
- **Ladder counts any win without help,** however short. The bot's rating says enough.
- **Bot games from before this version count for nothing,** because they never recorded whether there was help. Your other games all count, from the first launch.
- **A game's step is dated when the coach learned the game,** not when it was played.
- **A step stays earned,** whatever happens to the games, the rating or the rules.

*CU5, badges in the app*

- **A quest is counted from what you did, not from where you tapped.** A lesson opened from Train finishes the lesson quest. A session that starts before midnight and ends after it counts for its own day.
- **The skill quest asks for less than planned:** 2 to 5 puzzles, by the length of your session. The first version asked for 3 to 6. The simulator showed that a session holds only about one of any single skill, so the quest took far more than the five extra minutes it may.
- **Today's session works on the skill the quest names,** so the two never pull in different directions.
- **The month's badge takes 60% of its quests,** as planned. A training day is one with a finished session or the goal met. The first version counted any day with XP, which a game analysed in the background gives too, and simulated players earned 4 to 8% of their months. Now it follows effort (one simulated year):

  | Of the quests a session leaves open, done | Casual | Regular | Keen |
  | --- | --- | --- | --- |
  | 3 in 10 | 23% of months | 55% | 100% |
  | 5 in 10 | 50% | 68% | 86% |
  | 7 in 10 | 64% | 86% | 100% |

- **Until there is a plan,** the month's days come from your last four weeks (four a week when you are new), and every day is a training day. Days off already leave a streak alone; CU7 lets you take them.
- **Bringing a streak back** takes twice your daily goal in one day, rather than two sessions. That is the same effort, and it counts however you train.
- **News waits for you.** A step, a month, a find or a record earned in the background stays as one row on Today until you open it. After a session, steps are lines below the result, and only a new piece or more gets a screen.
- **Nine finds,** each told once: an underpromotion that was the best move, a smothered mate, mate by a pawn, a king move, castling or en passant, a brilliant move, a draw or win from 5% or less, and an accuracy of 97% or more. They come from your own games, and from bot games without help.
- **Records:** best game, strongest opponent beaten, games in a row without a blunder, longest streak, Puzzle Rush. Only the first two are news when beaten, and only after five games.
- **A review counts** when every key moment was looked at and each of your own mistakes among them was tried again, whether or not you found the move. The app says how many are left.
- **One switch hides quests, badges and streaks** (Settings › Coach). They go on counting, so nothing is lost by hiding them.
- **Not checked:** a screen reader on a phone. The spoken labels are tested.

*CU6, strength and bot levels*

- **The weak bots were mislabelled, and are fixed.** Stockfish's `Skill Level` picks its move at depth 1 + level, and the app did not know that. Measured on one scale, "900" played like 1735 and "1300" like 2470, so "1300" beat "1350" 20 games out of 20, and "400" scored 45% against "1350". Now every level is what it says. A player who had settled on a low bot will find it a good deal weaker.
- **The scale is ours, and it is even.** It starts at Stockfish's own figure for level 0, 1320, and goes up and down by matches of 150 to 900 games between neighbours. Stockfish's own `UCI_Elo` steps turned out to be a staircase (2200 to 2300: 2 points; on average 72 for each 100), so the app no longer uses them. Below 1320 a bot plays a share of careless moves; above it, two neighbouring levels take turns.
- **The coach brain's bots are weaker than their names,** as engines count: they play the moves of people of that rating one at a time, without looking ahead. "Human 2600" plays about like the Coach bot of 1700. The table is in `HumanBot.strengthOf`; badges and your strength use it, and Play says it below the slider.
- **Nothing is stored for strength.** There is no `strength` table: the line is worked out from the games. The `game_extra` table got two columns instead, the bot's strength and your own rating at the site.
- **Chess.com and Lichess ratings are taken from the games,** not worked out again. The sites know all your games; the app knows some.
- **Bot games from before this version** do not count for strength, because the bots were mislabelled. Your own games do, from the first launch.
- **CE8 passes for all 24 steps from 400 to 2800.** At every step the bot that is 100 higher wins the match, by 58 to 184 points (200 games a step up to 2100, 120 above). The coach brain's bots play within 47 points of the table. The top levels were corrected by these matches and by matches between Skill Levels 6 to 12.
- **Play suggests a bot from your results** once there are 10 games without help. Until then your puzzle rating less 300 fills in.
- **The gate** (CE8) is `test/play/bot_levels_test.dart`, and a workflow runs it whenever a bot or Stockfish changes.

*CU7, program engine*

- **A plan has its own session builder** (`planner::program_session`). Weighting today's planner towards the goal, as section 4.6 says, left the goal about three positions a day: reviews, the warm-up and the extras took the time. Now the goal's share is set aside first. Without a plan the planner is unchanged.
- **Weeks are made when they open,** not all at the start, so each one fits what happened before it. The preview shows how they would look today.
- **The plan schedules one lesson a week,** the goal's first and then the next on the path. There is none in the last week, and none on the day someone comes back after a break.
- **Goals after the first round.** A goal that holds makes way, and the side goal moves up. When an eight-week plan goes round again, the coach chooses by what costs most *now*, which may be the same goal. Always taking a new one lost 13% more points in the simulator.
- **The five shares became rules for each day:** the goal's share comes from the table, reviews get at most 30% of a session, endgames keep to their number for the week. Games are counted, not timed.
- **"Too easy" and "too hard"** move the success target. Only "too hard" after a week with missed days also takes the minutes down a step.
- **Days off begin the day after** a plan starts or changes, so no plan can rescue a streak. Training on a day off instead is fine: it counts for the week and brings its quests.
- **A week is kept** with all of its days but one (all of them, when there are only two). A week the player looks in on but does not train starts again.
- **Play-outs** joined with CU9.
- **Plan Keeper** counts one week a week, and needs two days of training in it, however small the plan or often it is started again.
- **CE3 passes:** the same 120 simulated learners with a plan and without, at the end of the plan.

  | Plan | Points lost in all | To the goal |
  | --- | --- | --- |
  | 4 weeks, 5 × 10 min | 4.8% fewer (± 0.3) | 14% fewer |
  | 4 weeks, 5 × 15 min | 1.7% fewer (± 0.3) | 15% fewer |
  | 4 weeks, 5 × 30 min | 2.4% fewer (± 0.3) | 16% fewer |
  | 8 weeks, 5 × 15 min | the same (+0.2% ± 0.6) | 27% fewer |

  So a plan mostly moves the work to where it was asked for. The daily coach was already good at finding what costs most. The gate allows 1% more points lost, or two standard errors.
- **CE4 passes:** with up to 60% of the days missed, no week asks for more than 84% of the chosen time, and the goal keeps its third of the positions. Whoever misses no day can do every task of every week.
- **CE5 passes:** with 600 goals in each row, players who did not change at all are told "Clear" for 3% of goals (3 games a week), 5% (one a day), 5% (eight weeks later) and 8% (three a day). That took one more guard against the trap in 4.4: a stretch that was *better* than usual is not drawn up to the usual. The price: of players who did improve, 33% are told "Clear" after four weeks at 3 games a week, and 57% at one a day.
- **CE6, reported:** with half the goal's share, the goal gains up to 6% less and up to 5% fewer points are lost in all; with half as much again, the goal gains 3 to 5% more and up to 7% more points are lost in all. The table stays as it is.
- **Fixed on the way:** quests about Blunder check, Opening, Middlegame plans, Converting a win and Time management could never be finished, because their puzzles were not recognised; a lesson could never end when the puzzle library had no positions for it; and no quest now asks for puzzles the library does not have.
- **The simulators are models.** They show that the plan does what it says with learners who learn as assumed. Only players can show that it helps.

*CU8, plan in the app*

- **The plan speaks in one place at a time.** Today's strip says where the plan is, and below it at most one thing: the look back on the week, or the offer of a smaller plan, or the latest change. The session stays the focal point.
- **Today's headline follows the plan** ("Find forks. This week: understand the idea."). Before, it could name another habit than the plan was about.
- **The look back** is offered from the last training day of a week and can be skipped. A week that nobody looks back on closes by itself.
- **The focus card** appears in Play and before a practice game, in Apply and Prove weeks only. It is one sentence for the main goal, or the first question of that skill's checklist.
- **Reminders are set ahead, never sent.** At most five are held, each naming something that waits that day, and they are set anew after every change. After five that went by without training they stop and the plan says so. "Not now" is final until you turn them on in the plan or in Settings.
- **New on Android:** the permission to show notifications (asked for only when you want reminders), and a receiver that sets them again after a restart. No permission for exact alarms, so a phone may show one some minutes late.
- **The report is saved as a picture** through the system's file dialog, like a backup. There is no share button.
- **The length of a session in Settings** also changes the running plan's minutes, so the two never disagree.
- **Faster:** what the plan measures is kept until a game changes it. With 3,000 games, working out the plan took 93 ms on a desktop after every exercise, and now takes 8 ms.
- **Checked:** a simulated month opened in the real app at the end of weeks 1, 3 and 4, with its report; the smaller plan, the pause and the report also with text at 1.6 times the size. Two rows of the report ran off a small screen with large text, and are fixed.
- **The Android app was built with it** (a release APK for 64-bit phones): the permission, both receivers and the reminder's icon are in it. The newer Android SDK the notifications need broke the build of the Rust part, whose script could not read "37.0" as a version. That is repaired.
- **Not checked:** a real phone, so neither the look of a reminder nor how late phones show them, and nothing on iOS.

*CU9, play out your own positions*

- **Which position:** the last move that let a win go in a game that was not won, or else the last move that lost a game for good. A game that opened up again afterwards did not turn there, so it is left out. One per game, at most 30 waiting. Positions where the best move mates stay with the puzzles.
- **How it ends:** by mate or a saved draw, or after 12 moves if there is still enough left (80% expected points for a win, 25% to hold). A move that costs as much as the one in the game stops play, is named with its answer, and has to be taken back. The attempt then counts as a miss.
- **It survives a restart,** with its slips: closing the app after a bad move does not undo the miss.
- **One board for both:** play-outs and endgame drills share their controller, screen and buttons.
- **In the session, the plan and the quests:** a play-out is a step of its own that can wait a day, a weekly task in Drill and Apply weeks, and a quest. Once a win has been played out, results there move the `conversion` skill and puzzles no longer do.
- **Fixed on the way:** reminders could never name a due endgame (since CU8).
- **Tested on** the six sides of the fixture games: exactly one position comes out, and it is the right one.

*CU10, reasons*

- **How it works:** `reasons.dart` compares the end of the played line with the end of the best one: material, a sacrifice allowed, files opened next to the king, castling given up, passed pawns, isolated and doubled pawns, development, a piece made passive. The largest difference speaks, and only when no tactic already explained the move.
- **On the fixture games:** all 10 mistakes, blunders and misses now get a reason, and 15 of the 20 comments on errors do (8 before). Read by hand, none was wrong.
- **Not done:** the 200 labelled mistakes from Lichess games (CE7), so how often a reason is right beyond these games is not measured. Threats that were ignored and overloaded defenders have no detector of their own yet.

*CU11, blunder checks*

- **Two questions, one screen:** "Is it safe?" and "Which of these two?", eight to a round. "Against the clock" is five of them in 90 seconds.
- **Where they come from:** your own moves that cost 0.15 or more are the wrong ones and those that cost at most 0.02 the sound ones; moves in between are never asked about. The rest come from puzzles, whose first move is the blunder. The engine shows what answers a wrong move.
- **Left out:** "Stop or go?", because the size of the gap to the second-best move is not kept for every move; the badges Safe Hands and Clock Sense; and the drill rating in shadow. A round earns XP, but no skill rating moves with it yet.

*CU12, offline start*

- **The Light coach brain (10.8 MB) comes with the app,** by decision 2. It is unpacked and checked the first time something needs it. Removing it in Settings keeps it removed; "Use Light" brings it back without a connection. The Full model is still a download.
- **A game can be entered on the board:** both sides' moves, undo, result, your side, the opponent's name. Mate and other endings set the result by themselves.
- **The first screens offer four equal starts:** a bot, a game on the board, Chess.com or Lichess, or puzzles. The two sites say that they need a connection.
- **Builds:** `tool/fetch_maia3.sh` puts the file into `assets/mind/`, which is not committed. A build without it works, and downloads as before.

*CU13, strategy lessons*

- **Twelve lessons in Train › Strategy,** three steps each: an idea shown on the board, then moves to find and questions to answer. Weak pawns, open files, outposts, bishops, trades, space, pawn breaks, attacking, defending, the isolated pawn, winning a won game, making a plan.
- **The answers are checked.** At depth 18 every move a lesson accepts is within 0.05 expected points of the best one (`test/coach/strategy_test.dart`, with the engine). That check found one wrong answer. Reading the rest again then found positions that did not fit their text, now corrected. The questions with choices rest on judgement, and no engine can check them.
- **A lesson counts once** for XP. Repeating it is free.
- **Left out:** classic games, and lessons that branch on a wrong move. A wrong move gets a second try, then the answer.

*CU14, openings*

- **Choose what to learn** in Train › Your openings: as White, against 1.e4 and against 1.d4, three openings each. 1.e4 with the Italian, the London, the Queen's Gambit; the Caro-Kann, 1...e5, the French; the Queen's Gambit Declined, the Slav, the King's Indian.
- **Or paste your own lines,** a PGN with variations. It must start from the usual position.
- **Practice asks for these lines only.** A move you miss becomes a review card, and later answers at that position count as its review.
- **Checked with Stockfish 19** at depth 15, 365 positions: no move the lines teach costs 0.08 expected points or more, which is what a review calls a mistake.
- **A PGN of 495 lines** is read in 0.12 seconds on the test computer (the plan asked for under 2).
- **Left out:** answers to 1.c4, 1.Nf3 and other first moves, and explanations inside the lines. The openings from your own games work as before.

*CU15, the gates on the finished code*

| Gate | Result |
| --- | --- |
| CE1 next badge step | **Passes.** Longest median wait of the three players: 7 days in the first 90, 14 in the rest of year 1, 26 in year 2 |
| CE2 farming | **Passes for five of six ways:** rush only, weak bots, repeats of a game or an endgame earn 0 to 1% of an honest player's steps. **Not within 5% for the sixth:** throwing a rating away and then solving easy puzzles earns 54%. The same training without the trick earns 72%, so the trick does not pay, and that is what the simulator checks |
| CE3 plan against planner | **Passes.** 8 to 27% fewer points lost overall, 22 to 47% fewer to the goal |
| CE4 missed days | **Passes.** No week asks for more than 89% of the chosen time, with up to 60% of days missed |
| CE5 honest verdicts | **Passes,** with little room: "Clear" for 2 to 9% of goals of players who did not change (gate 10%) |
| CE6 shares | Reported in CU7 above |
| CE7 explanations | **Not measured.** It needs 200 labelled Lichess mistakes |
| CE8 bot order | **Passed** in CU6, for all 24 steps from 400 to 2800. Not run again, because the bots have not changed |

These are simulated players. They test the machinery, and say nothing about whether people train more or play better.

**Not checked by anything so far:**
- a real phone: Android or iPhone, real reminders, speed on a mid-range phone, a screen reader, moving a backup between phones. iOS has never been built;
- the punishment sentences on 200 real puzzles (CU2) and the reasons on 200 labelled mistakes (CU10). Both need `database.lichess.org`.

**Left out of the small versions, from CU10 on:** detectors for ignored threats and overloaded defenders; "Stop or go?" and a rating for the drills; classic games and lessons that branch; answers to first moves other than 1.e4 and 1.d4; and the badges Safe Hands, Clock Sense, Student of the Masters and Repertoire.

Hindsight already knows a lot about its player: 21 skills, habits, spaced cards, every judged move. It uses that knowledge one day at a time. This plan adds the two things that make a player stay and improve over months, a **plan maker** and a **badge system**, together with the **ten improvements** from the December review.

Contents: [1 Rules](#1-ground-rules) · [2 Today](#2-what-exists-and-what-is-missing) · [3 Research](#3-what-the-research-says-and-what-it-changes) · [4 Plan maker](#4-the-plan-maker) · [5 Badges](#5-badges) · [6 Ten improvements](#6-the-ten-improvements) · [7 Data and code](#7-data-and-code) · [8 Screens](#8-screens) · [9 Gates](#9-experiments-and-their-gates) · [10 Milestones](#10-milestones) · [11 Risks](#11-risks) · [12 Decisions](#12-decisions) · [References](#references)

## 1. Ground rules

- **No backend of any kind.** No server, account, online play, leaderboard or analytics.
- **What exists stays:** Chess.com and Lichess import, rival study, the puzzle library and coach brain downloads. All of it stays optional, and everything else works in flight mode.
- **Proof comes from games.** Practice earns progress; only games show improvement. The mistake memory already works this way.
- **No invented promises.** The coach never forecasts a rating by a date.
- **House style:** calm second-person copy, no exclamation marks, colour means classification, one focal point per screen.

## 2. What exists and what is missing

| Part | Today | Missing |
| --- | --- | --- |
| Daily planning | `planner.rs` builds one day's session from skills, habits and due cards | Any horizon past today: no goal, no weeks, no check of whether it worked |
| Whole-game training | Puzzles, reviews, habits, lessons | Endgame drills, opening lines and practice games are never in the daily session (`due_cards` leaves endgames out) |
| Motivation | XP, daily goal, streak, up to 2 freezes, a weekly card | Badges, quests, records. A player who trains 4 days a week cannot keep a streak |
| Strength | Puzzle rating per skill; "Played like" for one game | A playing rating over time |
| Explanations | 7 tactical detectors, then a sentence that restates the evaluation | A reason. On the three fixture games, **12 of 20 mistakes got none** |
| Safety of data | Everything is in `coach.sqlite` and `reviews.sqlite` on one phone | Any backup |
| Reminders | None; the manifest asks only for `INTERNET` | Local reminders |

## 3. What the research says, and what it changes

**How to read this table.** Items marked † were read as abstracts or summaries, not in full. For the three badge papers without a mark I read the paper itself: the findings, design and conclusion sections, not the mathematics. Effect sizes come from classrooms, shops and online courses, not from this app, so they choose the design and the gates in section 9 judge it.

### Badges and motivation

| Finding | Source | What it changes here |
| --- | --- | --- |
| On Stack Overflow, effort rose as a badge got near and fell back almost at once when it was won. In the authors' model, several badges for one activity work best evenly spaced and of equal value | Anderson, Huttenlocher, Kleinberg & Leskovec 2013 (Cornell, Stanford) | Equal steps (5.3), and the next one always in sight |
| The same data showed a side effect: people voted more generously just before a voting badge than after it | The same | Count quality, and test for farming (CE2) |
| In a randomised trial in a large online course, the version that worked best showed the locked badges, what each needs, and how many more to go after each win (p = 0.036). Only showing badges already won did less (p = 0.095). It measured forum activity, not learning | Anderson et al. 2014 (Stanford, Cornell) | Every badge page shows the whole ladder; every win names the next step and the number left |
| They gave simple counting badges only for safe actions, and quality badges for writing, so that nobody wrote junk to win | The same | The same split: showing up is counted, chess is judged |
| Gamified learning helps on average: g = 0.49 for learning, 0.36 for motivation. The motivation result is less stable in the stricter studies | Sailer & Homner 2020† | Worth doing, with measured expectations |
| Badges, coins and a leaderboard **lowered** motivation and, through it, exam scores over 16 weeks (71 students) | Hanus & Fox 2015 (Ohio State)† | No leaderboard, no coins, no shop |
| Tangible rewards for taking part, finishing or performing reduce later free-choice interest (d = −0.40, −0.36, −0.28; 128 studies). A badge is not a tangible reward, so this is a warning, not a measurement of badges | Deci, Koestner & Ryan 1999 (Rochester)† | A badge carries *information about your chess*, with the evidence attached. It never buys anything |
| Points and levels raised quantity, not quality | Mekler et al. 2017 (Basel)† | Count quality: first-try solves at your level, clean games, wins converted |
| Duolingo learners who chased points reported less interest and confidence in learning. The commonest cause was competing with others. All 15 people interviewed wanted game features to be optional, and one who can only learn at weekends called the daily streak "completely unusable". Forum posts and interviews, so no effect size | Hadi Mogavi et al. 2022 (HKUST) | No leaderboard; badges can be switched off from the start; rest days (5.7); rewards follow difficulty (5.5) |
| The effect of gamification dropped after about 4 weeks, for 2 to 6 weeks, then partly recovered (756 students, 14 weeks) | Rodrigues et al. 2022† | Something new each month, and new badge families arriving with later releases |
| Which badges help depends on the kind of badge and the learner's level | Abramovich, Schunn & Higashi 2013 (Pittsburgh, Carnegie Mellon)† | Mix effort badges with skill badges |
| People speed up near a goal, and a small head start raises completion (34% against 19% in a car-wash card trial) | Kivetz et al. 2006 (Columbia)†; Nunes & Drèze 2006 (USC)† | History counts from the first launch, so no badge starts at zero without cause |

### Streaks and habits

| Finding | Source | What it changes here |
| --- | --- | --- |
| A visible broken streak lowers what people do next; being able to repair it softens that | Silverman & Barasch 2023 (Delaware, INSEAD/Colorado)† | Streak repair, and a broken streak is never displayed as a loss |
| "Every day with 2 emergency skips" beats "5 days a week", though it is the same work | Sharif & Shu 2017 (UCLA)† | Keep the freezes |
| A habit took 66 days on average to form, from 18 to 254. One missed day did little harm | Lally et al. 2010 (University College London)† | Judge consistency over weeks, not days |
| People start more after a new week, month or birthday | Dai, Milkman & Riis 2014 (Wharton)† | Plans begin on a Monday or the 1st when one is near; badges by month |
| Counting an enjoyable activity raises output and lowers enjoyment, but not when the person is looking for what they can learn | Etkin 2016 (Duke)† | Numbers stay off the board and out of the drill. End screens lead with what was learned |

### Plans and goals

| Finding | Source | What it changes here |
| --- | --- | --- |
| Specific, hard goals beat "do your best" | Locke & Latham 2002 (Maryland, Toronto)† | Every goal has a number and a date |
| On complex tasks a specific *learning* goal beats a performance goal | Seijts & Latham 2004, 2005 (Western Ontario, Toronto)† | The plan's goal is "stop missing knight forks", not "reach 1400" |
| Near sub-goals built skill, confidence and interest; far goals did not (40 children) | Bandura & Schunk 1981 (Stanford)† | Weekly targets, visible from day one |
| If-then plans help people reach goals (d = 0.65, 94 tests), but in online courses one such prompt worked in only one of four | Gollwitzer & Sheeran 2006 (Konstanz)†; Rzepka et al.† | Ask "when will you train?" once. Expect a small gain |
| Checking progress helps (d = 0.40, 138 studies, 19,951 people), more when it is written down | Harkin et al. 2016 (Sheffield)† | A one-minute weekly check, kept in the plan's record |
| Choice raises motivation, most with 2 to 4 choices in a row | Patall, Cooper & Robinson 2008 (Duke)† | The plan maker asks four questions |

### Learning and chess

| Finding | Source | What it changes here |
| --- | --- | --- |
| Among 44,213 Chess.com players, deliberate-practice activities went with 3.61 times the rating gain of the same time spent playing. Observational: players chose what they did | Southwick et al. 2026 (Pennsylvania)† | Lessons and reviewed games get a fixed share of every week |
| Explained feedback beats "right/wrong" by far (0.49 against 0.05), with the correct answer alone between them (0.32) | Van der Kleij, Feskens & Eggen 2015† | Improvements 1 and 2 |
| Tutors that respond to each step reach d = 0.76; those that only mark the answer, 0.31 | VanLehn 2011 (Arizona State)† | Feedback on every move of a drill, not at the end |
| Practice had about six times the learning effect of reading (four courses, over 12,500 students) | Koedinger et al. 2016 (Carnegie Mellon)† | Strategy lessons are played, not read (improvement 9) |
| Learning to mastery before moving on: 0.52 SD over 108 evaluations | Kulik, Kulik & Bangert-Drowns 1990 (Michigan)† | A goal met early moves the plan on; one not met stays |
| Reminders lose force when the same one repeats | Yancey & Settles 2020 (Duolingo)† | Rotate the wording, and stop when ignored |

Spacing, interleaving, self-explanation and the 0.75 target are covered in [memory-manager-plan.md](memory-manager-plan.md) and stay as they are.

### Platform documentation (checked at the source)

| Fact | Where it matters |
| --- | --- |
| Android Auto Backup holds 25 MB per app. Over that, nothing is backed up. The engine network alone is about 98 MB and sits in the same folder as the coach's memory | Improvement 7: the automatic backup very likely saved nothing. It is now off (decision 1) |
| Android 13+ needs `POST_NOTIFICATIONS`, and apps should ask in context | Asked only after the player picks a reminder time |
| Inexact alarms need no special permission; their window is at least 10 minutes | Reminders are inexact |
| iOS keeps only 64 scheduled notifications | Schedule 14 days ahead, renewed at each launch |
| `flutter_local_notifications` 23.2 needs core library desugaring and a boot receiver | Android build change in CU8 |

## 4. The plan maker

### 4.1 What the player gets

A four-week plan with one main goal, a side goal, weekly targets and named training days. Each day's session comes from it, each week ends with a one-minute check, and the plan ends with an honest report.

In code it is a **program** (`program.rs`), because `planner::Plan` already means one day's session. In the app it is always "your plan".

### 4.2 Making one: four questions, about a minute

1. **What do you want?** Six choices, with the coach's own pick first and its reason:
   - "Stop losing won games" (*suggested: you were winning in 9 of your last 20 losses*)
   - Blunder less
   - See more tactics
   - Play better endgames
   - Know my openings
   - Get ready for an event (asks the date)
2. **Which days, and how long?** Day chips and 5, 10, 20 or 30 minutes.
3. **When?** "After breakfast", "On the way to work", "After dinner", "Before bed", or a time. The plan then says it as an if-then: "After dinner, I open Hindsight and do today's session." A reminder is offered here and only here.
4. **How long a plan?** Two, four (default) or eight weeks, or until the event.

Then one screen shows the whole plan, with **Start** and **Change**. A target rating can be written down as a wish. It is shown with its honest size, for example: "150 points is a real step. It takes about 40 rated games before a change that size can be told from luck."

### 4.3 The starting check

- **Enough history** (20 or more judged games in the last 90 days): none needed. The plan starts at once.
- **Otherwise** it is spread over the first three training days so it never feels like an exam: the existing 10 placement puzzles, two endgame drills, and one game without help.
- **At the end** the same kind of check runs again, with fresh positions of the same ratings and themes. Repeating the same ones would measure memory.

### 4.4 Choosing the goals

Each candidate is scored in the currency the coach already uses, expected points lost per game:

> value = points lost per game × chance the problem is still there × how well it responds to training

| Candidate | From | Measured by |
| --- | --- | --- |
| A habit ("You miss forks") | `habits.rs` | Missed chances out of chances |
| A weak skill | `skill.impact` | Points lost per game |
| Winning games not won | `move_fact`: at least 0.80 expected points, then no win | Won out of winning positions |
| Lost positions given up | `move_fact`: 0.20 or less | Saved out of lost positions |
| Clock trouble | Mistakes with a low clock | Points lost per timed game |
| An endgame type | Endgame cards and phase accuracy | Stars, then games |
| Openings left early | Repertoire leaks | Leaks per game |

The player's answer to question 1 doubles the value of the matching rows; it does not hide a bigger problem. If something else costs over twice as much, the coach says so once: "Your endgames cost you more than your openings. Shall we start there?"

**A trap to avoid.** A weakness is picked when it looks its worst, so it tends to improve afterwards even if nothing was learned (regression to the mean). The baseline is therefore the *shrunk* estimate, pulled toward the player's own average as the habit model already does, never the raw count at the moment of choosing.

### 4.5 The shape of four weeks

| Week | Purpose | What it contains |
| --- | --- | --- |
| 1 Learn | Understand the idea | The goal's lesson, worked examples, drills on that idea alone, your own mistakes with it |
| 2 Drill | Do it reliably | The same idea at 0.75 difficulty; confusable ideas mixed in; the side goal starts |
| 3 Apply | Do it when nobody says it is there | Mixed drills without a theme label; positions from your games played out; games with a focus card |
| 4 Prove | Do it in games | Games without help, each reviewed to the end; the closing check; the report |

Eight-week plans run the cycle twice with a new main goal. Two-week plans use weeks 1 and 4 with a shorter middle. Event plans count back from the date: the last week has no new material.

**Shares of weekly time.** These are my judgement, informed by Southwick. They are config values, and experiment CE6 checks them.

| Level | Games and their review | The goal | Spaced review | Endgames and play-outs | Openings and strategy |
| --- | --- | --- | --- | --- | --- |
| Under 800 | 30% | 40% | 10% | 15% | 5% |
| 800 to 1399 | 35% | 30% | 15% | 15% | 5% |
| 1400 to 1899 | 35% | 25% | 15% | 15% | 10% |
| 1900 and up | 35% | 20% | 15% | 15% | 15% |

At least a third of the game time is review. Imported Chess.com and Lichess games count as the plan's games.

### 4.6 From week to day

The plan does **not** fix puzzles in advance. It says what a week must contain; `planner::plan()` still chooses today's content from what is due and what is weak.

- `Inputs` gains `program: Option<ProgramDay>`: goal skills with weights, what is left of each weekly quota, whether today is a game day, and the week's purpose.
- The focus block multiplies its Thompson sample by the goal weight (2.0 main, 1.4 side), so the planner still explores.
- Quotas left over roll forward inside the week and expire at its end. Work never piles up.
- With no plan, the planner behaves exactly as today.

### 4.7 Adapting

Every change is stored with its reason and shown in one line.

| What happened | What the plan does | What it says |
| --- | --- | --- |
| One day missed | Moves the most valuable part to the next day | Nothing |
| Under 60% of a week done | Keeps the goal, drops the lowest-value items | "A busy week. I kept the fork work and dropped the opening lines." |
| Two such weeks in a row | Offers a smaller plan | "Three days of 10 minutes would fit better. Change it?" |
| Seven days away | Pauses by itself; the coming day is short and easy | "Good to see you. Ten minutes to get back in." |
| Goal met early | Moves the side goal up and picks a new one | "Forks are holding: 6 of the last 7 found. Next: back-rank mates." |
| No movement after 2 weeks and 8 or more chances | Changes the method: back to the lesson, easier drills, then play-outs | "The drills aren't carrying over to your games yet. Let's play it out instead." |
| Week rated "too hard" or "too easy" | Success target moves by 0.05 and minutes by a step | "A little easier this week." |

The plan never says "behind", and a missed day is never red.

### 4.8 The weekly check and the report

**Weekly check**, on the last training day, under a minute: what you did, one thing that moved, what changes next week, and one question (too easy, about right, too hard).

**The report** closes the plan. For each goal it gives before and after with counts, and one of three verdicts:

- **Clear:** at least 90% likely that the rate is better.
- **Likely:** 75 to 90%.
- **Can't tell yet:** anything less, with how many more chances it needs.

It ends with a suggested next plan. The report can be saved as an image and shared by the player.

### 4.9 What four weeks can prove

I worked this out before designing the report, because it limits what the app may claim.

**Rating.** The 95% range of a performance rating at an even score, ignoring draws:

| Games | 5 | 10 | 20 | 40 | 100 | 200 |
| --- | --- | --- | --- | --- | --- | --- |
| Range | ±305 | ±215 | ±152 | ±108 | ±68 | ±48 |

A player with 20 games in a plan cannot see even a 100-point gain. Rating is therefore a slow background line, never a plan's verdict.

**A habit.** The chance the report can call a real improvement "clear":

| Chances before / after | Miss rate 60% → 30% | 60% → 15% | Nothing changed, called clear anyway |
| --- | --- | --- | --- |
| 6 / 4 | 28% | 53% | 7% |
| 10 / 8 | 52% | 75% | 12% |
| 20 / 20 | 74% | 96% | 11% |
| 30 / 40 | 91% | 100% | 8% |

So one habit in four weeks will often end in "can't tell yet", even when the training worked. Three consequences:

1. The report leads with **points lost per game to all mistakes**, which uses every move, then the goals.
2. It always shows the work done, which is certain.
3. A verdict stays open after the plan and is updated as more games arrive: "Now clear: forks, 3 of 14 missed since October."

### 4.10 Playing strength

A new `strength.rs` keeps a Glicko-2 rating **per scale**: games against the app's bots, and imported games per site and time control. The scales are never mixed, because a Chess.com 1200 and a Lichess 1200 are different players.

- Shown as a range ("1130 to 1290 against the bots"), with a line over months. Nothing before 10 games.
- Only games without help count, using `Guidance.off` and an empty `GameAssists`.
- **Bot levels need calibrating first.** From 1320 up they use Stockfish's own Elo limit. Below that they are "set by feel" (`bot.dart`). A CI job plays neighbouring levels against each other, 200 games a pair, which places each to within about ±48. The label stays "against the app's bots": engine Elo is not human Elo.

### 4.11 Reminders

- Local only, inexact, at most one a day, only on training days, cancelled when the session is done.
- Asked for once, after the player picks a time. "Not now" is final until they turn it on in Settings.
- Wording rotates over about 20 lines, each naming something real: "Three positions are due, and a rook ending." Never guilt, never a threat to the streak.
- After 5 ignored in a row they stop by themselves, and the app says so at the next launch.

### 4.12 A worked example

Player: 1150 rapid, four days of 15 minutes and a game at the weekend. Goal: stop losing won games. Side goal: back-rank mates.

| Week | Targets shown on day one |
| --- | --- |
| 1 Learn | Lesson "Winning a won game" · 12 conversion positions · 2 back-rank examples · 1 game reviewed to the end |
| 2 Drill | 4 play-outs from your own games, 3 won · 15 mixed puzzles · rook ending drill to 2 stars · 1 game |
| 3 Apply | 6 play-outs · 20 puzzles without labels · 2 games with the focus card "Ahead: trade pieces, not pawns" |
| 4 Prove | 3 games without help, reviewed · closing check · report |

A possible report: "You won 7 of the 9 games you were winning (before: 11 of 20). *Likely.* Points lost per game: 1.9, was 2.3. *Clear.* You trained 14 of 16 days."

## 5. Badges

### 5.1 The idea in one sentence

A badge says something true about your chess, shows the games or positions that prove it, and always has a next step you can reach soon.

### 5.2 Four layers

| Layer | Rhythm | Job |
| --- | --- | --- |
| **Daily quests** | Each training day | A reason to start today |
| **Monthly badge** | Each month | Something new, and a fresh start |
| **Mastery badges** | Weeks to years | The long climb |
| **Records and finds** | Any time | Surprise and memory: your best game, your longest streak, your first smothered mate |

### 5.3 Mastery badges: six pieces, eighteen steps, then crowns

Each badge climbs **Pawn, Knight, Bishop, Rook, Queen, King**, with three steps in each piece. After the King, ten of the thirteen go on: each further step adds a crown. The pieces are the app's own, drawn on a plain disc whose rim fills in thirds. No bronze, silver and gold: colour in this app means move classification.

Thirteen badges at launch. The numbers are where each piece begins, the last step of the King, and how far apart the crowns are.

| Badge | What counts | Pawn | Knight | Bishop | Rook | Queen | King | Last | Crowns |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **Clean Game** | Games without a blunder, 20+ of your own moves | 1 | 5 | 18 | 42 | 66 | 90 | 106 | +8 |
| **Closer** | Winning positions you won | 1 | 6 | 22 | 52 | 82 | 112 | 132 | +10 |
| **Escape Artist** | Lost positions you saved | 1 | 4 | 11 | 23 | 35 | 47 | 55 | +4 |
| **Habit Breaker** | Habits fixed, and still fixed 5 chances later | 1 | 4 | 7 | 10 | 13 | 16 | 18 | +1 |
| **Ladder** | Strongest bot beaten without help | 500 | 800 | 1100 | 1400 | 1700 | 2000 | 2200 | ends |
| **Sharp Eye** | Puzzles near your level, first try, no hint | 10 | 60 | 250 | 610 | 970 | 1330 | 1570 | +120 |
| **Second Look** | Your own past mistakes solved when due | 5 | 30 | 110 | 260 | 410 | 560 | 660 | +50 |
| **Long Memory** | Positions remembered after 30 days or more | 3 | 15 | 50 | 110 | 170 | 230 | 270 | +20 |
| **Reviewer** | Games reviewed to the end, mistakes retried | 1 | 6 | 25 | 61 | 97 | 133 | 157 | +12 |
| **Endgame Technique** | Stars over the 12 endgame drills | 2 | 8 | 14 | 20 | 26 | 32 | 36 | ends |
| **Scholar** | Lessons finished with their practice | 1 | 4 | 7 | 10 | 13 | 17 | 21 | ends |
| **Regular** | Days you met your goal, in all | 3 | 10 | 36 | 81 | 126 | 171 | 201 | +15 |
| **Plan Keeper** | Weeks of a plan kept | 1 | 4 | 12 | 24 | 36 | 48 | 56 | +4 |

**How the steps are spaced.** Six quick ones first, so a new player gets going, then **equal steps**. The Cornell and Stanford model found that several badges for one activity work best when they are about evenly spaced and of about equal value.

Later releases bring their own, which also answers the novelty dip: **Safe Hands** (blunder-check drills), **Clock Sense** (timed games without time trouble), **Explainer** ("why" questions), **Repertoire** (opening lines known) and **Student of the Masters** (guess the move).

Five of the thirteen are won only in games, and Long Memory needs a position remembered a month later. One, Regular, rewards showing up: it counts all your training days, so nothing can break it. None counts minutes or games played.

### 5.4 Pacing: simulated, and changed twice

I simulated three players over three years. Two drafts failed before this one.

| Longest wait for a step, in days: first 90 / rest of year 1 / year 2 | Casual (3 × 10 min, 2 games a week) | Regular (5 × 15 min, 5 games) | Keen (7 × 30 min, 10 games) |
| --- | --- | --- | --- |
| Draft 1: five levels per badge | 21 / 54 / 116 | 17 / 46 / 140 | 14 / 57 / 200 |
| Draft 2: eighteen steps, each about 1.4 times the last | 8 / 22 / 38 | 7 / 22 / 46 | 6 / 25 / 70 |
| **This plan: eighteen even steps, then crowns** | **10 / 20 / 25** | **8 / 12 / 16** | **4 / 9 / 10** |
| Steps earned by day 7 / 30 / 90 / 365 | 4 / 22 / 45 / 107 | 14 / 40 / 74 / 171 | 24 / 60 / 114 / 256 |

*The rates behind it are assumptions, not data:* 0.55 puzzles and 0.30 reviews a minute, 68 to 72% solved first try, 12 to 30% of games without a blunder, 65 to 78% of winning positions won. CU4 replaces the script with `coach-tools simulate-badges`, and the ladders live in a JSON file so they can be retuned.

The last draft also swapped a best-streak badge, which stops growing, for Regular; part of the gain comes from that.

Early steps come fast, about 40 in a regular player's first month. So a step gets one quiet line, and only a **new piece** gets a moment.

### 5.5 Fair play

1. **Near your level.** A puzzle counts for Sharp Eye only if it is rated no more than 150 below you. Puzzle Rush never counts; it has its own record.
2. **Once each.** A puzzle, position or game counts once per badge. A card counts only when due.
3. **Real games.** At least 20 of your own moves. Bot games count only without help, against a bot no more than 200 below your strength.
4. **Never taken away.** If a habit returns, Habit Breaker stays and the habit page tells the truth. The five-chance hold is there because, in the repository's own simulation, 2 to 7% of habits that had not changed were called fixed.
5. **No XP for badges**, so nothing is paid twice.
6. **Evidence attached.** Every step links to its games or positions.
7. **Rules change forward.** New rules never remove a step already earned.

### 5.6 Daily quests and the monthly badge

**Three quests on a training day**, chosen by the plan, together no more than the day's session plus 5 minutes:

| Slot | Example | Chosen from |
| --- | --- | --- |
| Start | Finish today's session | Always |
| Skill | Find 3 forks on the first try | The plan's goal |
| Stretch | Win a position you once let slip · Review your last game to the end · Hold a rook ending | The week's open quota |

- No quest asks for bad chess ("make 5 captures"), for speed, or for more time than the player chose. One swap a day, no reason needed.
- **The monthly badge** needs 60% of the quests on that month's planned days, at least 12. Someone who trains 3 days a week needs about 23; 5 days a week, about 39. Starting mid-month scales it down.
- Its picture is drawn by the app from the month: a piece, a square pattern, the year. Twelve a year, kept on a calendar shelf. An unfinished month is simply absent.

### 5.7 Streaks that fit a real life

- **Rest days are neutral.** With a plan, days off neither add to the streak nor break it. Without this, a 4-day plan would break the streak every week. Without a plan, nothing changes.
- **Repair.** Within 2 days of a break, one double session restores the streak, once in 30 days. Free, like everything here.
- **Freezes** stay as they are: one for every 7 days, at most 2.
- **After a break**, the app shows the best run and total training days, not a zero.

### 5.8 Moments

| Event | What happens |
| --- | --- |
| A step | One line at the end of the session, always with what is left: "Closer: 12. Ten more to Bishop." |
| A new piece | One full screen, once: the piece, one sentence, the proof. "Closer: Bishop. You have won 22 games you were winning. The next step is 32." With a link to the games, a light haptic and one sound |
| Several at once | One screen lists them. Never a queue of pop-ups |
| First launch after the update | "What you had already earned": all of history in one screen |
| A find | Only after it happens: "Found in this game: an underpromotion that wins." Never listed in advance |

All moments wait for the end of a session or game. Nothing interrupts a board.

### 5.9 Left out on purpose

- **Leagues and leaderboards:** they need a server, and are part of the mix that backfired at Ohio State.
- **Hearts, energy, gems, a shop, paid freezes:** they limit practice or put a price on it.
- **Guilt:** no sad mascot, no "you are about to lose".
- **Badges for volume alone:** minutes, days since install, games played.
- **Duolingo's look:** the structure is general; its names, art and characters are not ours to use.

## 6. The ten improvements

Numbers match the December review. Size is relative: S, M or L.

### 1. Say why a move is bad (L)

*Today `explain.dart` runs seven tactical detectors and then `fallback()` restates the evaluation.*

- **Build** `packages/review_core/lib/src/explain/`, one file per detector: a threat that was ignored (found by letting the opponent move twice), king shelter and open lines to the king, a trapped or passive piece, pawn damage (isolated, doubled, backward), a passed pawn allowed, a bad trade (your active piece for a poor one, or trading when behind), castling rights lost, development in the opening, a removed or overloaded defender.
- **How a reason is chosen:** compare the position at the end of the line you played with the end of the best line. A detector speaks only if its feature differs between the two *and* is large enough. The largest wins. If none is confident, the present sentence stays.
- **Copy:** cause, then consequence, then what to look for. "This opens the g-file in front of your king, and the rook uses it in three moves. Before you push a pawn there, ask what stands behind it."
- **Done when:** on a hand-labelled set of 200 mistakes from CC0 Lichess games, at least 80% get a reason (now 8 of 20 on the fixtures) and at least 90% of reasons are judged right.

### 2. Show the punishment (S)

*Today a wrong answer gets "Not quite. Try another move." (`drill_widgets.dart:35`).*

- Play the best reply on the board, then one sentence, then take it back: "Qxd5 loses the queen to Rd1."
- Moments from games already store `punish_line`. For library puzzles, run the existing engine for up to 300 ms. The same goes for retries in Review.
- **Never reveal the solution:** if the refutation gives it away, show the result only.
- **Done when:** the reply appears within 700 ms at the 95th percentile on a mid-range phone, and 200 sampled puzzles show no wrong sentence and no leak.

### 3. Play out your own positions (M)

*`PlaySetup` has no start position, though the saved snapshot already carries `startFen`, and `EndgameController` already judges win-or-hold drills.*

- Take the last position before a won game turned (0.80 expected points or more, then a loss of 0.15 or more, then no win). Mirror it for lost positions worth defending.
- New card kind `playout`, scheduled by FSRS. Generalise `EndgameController` into `PlayoutController`: play a bot at your level; pass by mating, or by still being at 0.80 after 12 moves.
- **Done when:** the right positions come out of the fixture games, a play-out survives a restart, and results reach the `conversion` skill in place of puzzles.

### 4. Drills for blunder checks and the clock (M)

*Both skills are trained with ordinary tactics puzzles today (`skills.rs:191`, `:227`).*

- **Is it safe?** A position and a natural move: safe, or what does it lose?
- **Which of these two?** One holds, one is the blunder you or players like you made.
- **Stop or go?** Three seconds, then decide: routine move, or time to think. The truth is `only_move_gap`.
- **Clock budget:** five positions, 90 seconds in all, scored by points kept.
- **Done when:** answers are engine-checked in CI with a margin of 0.15, and the drill ratings run in shadow until they predict game blunders better than the puzzle-based rating.

### 5. A daily session that covers the whole game (S)

- New `BlockKind`s: `Endgame`, `Opening`, `Playout`, `Game`. `due_cards` stays for tactics; endgames, lines and play-outs get their own counts, so none crowds out another.
- The session runner hands over to the endgame, opening or game screen and takes the result back.
- A game is a day's appointment, not an extra on a 10-minute day.
- **Done when:** over 30 simulated days every due kind is served within 3 days, and time per session stays within the present test's limit.

### 6. The long-term plan (L)

Section 4.

### 7. Never lose the coach's memory (S, first)

- **Save:** Settings › Backup writes one `.hindsight` file, a zip of consistent copies of both databases (`VACUUM INTO`), the settings and a manifest with versions and checksums. The player chooses where, through `FilePicker.saveFile`. The engine, puzzles and brain are left out; they can be fetched again.
- **Restore:** check the checksums and `PRAGMA integrity_check`, refuse a newer schema, swap at the next launch before anything opens, and keep the old data until the restored one has opened.
- **Nothing automatic** (decision 1): no daily copy, and Android's own backup is switched off (`android:allowBackup="false"`).
- **Done when:** a round trip gives identical tables, backups from every schema version from now on restore, and a cut-off or altered file is refused with the old data untouched.

### 8. Fully offline from the first launch (M)

- **Enter a game on the board,** beside Paste PGN and Open a file: legal moves, undo, result and names, then the normal review.
- Onboarding offers that, a first bot game and placement puzzles as equals to Chess.com and Lichess import.
- Every online button says what it needs and what still works without it.
- The small brain (about 11 MB) goes into the app (decision 2).
- **Done when:** a fresh install in flight mode reaches a reviewed game and a first plan.

### 9. Strategy you play, not read (L)

*Today the 21 lessons are three paragraphs and a checklist.*

- A lesson format of steps, in JSON: `say`, `show`, `ask_move` with a reply for each likely wrong move, `ask_choice`, `play_out`.
- Twelve strategy lessons first: weak pawns, open files, outposts, good and bad bishops, trades, space, pawn breaks, attacking a castled king, defending, isolated queen's pawn, winning a won game, making a plan. Then convert the existing 21.
- **Guess the move:** about 60 classic games. Move scores are facts; the comments will be our own. Points for engine value, not for copying the master.
- **Done when:** CI checks every accepted move (within 0.05 of best) and every wrong one (at least 0.10 worse).

### 10. Choose an opening (M)

*Today the repertoire grows only from your own games.*

- Three questions (sharp or calm, how much to learn, what you play now), then one White system and two Black defences from a small set of 6 to 8, each with 30 to 60 positions, its ideas, typical plans and one trap.
- Import your own lines from PGN with variations; `dartchess` reads them.
- Lines are cards like any others. Leaks in your games bring a line forward.
- **Done when:** a chosen repertoire produces its first drill offline, and an import with 500 variations takes under 2 seconds.

## 7. Data and code

### Database

Migration 8, with badges (CU4 and CU5):

```sql
CREATE TABLE game_extra(            -- what a game was, for fair counting
  game TEXT PRIMARY KEY, mode TEXT NOT NULL, unaided INTEGER,   -- NULL: not known
  best_ep REAL, worst_ep REAL, own_moves INTEGER NOT NULL, reviewed_ms INTEGER) WITHOUT ROWID;
CREATE TABLE badge_step(            -- earned once, never deleted
  badge TEXT NOT NULL, step INTEGER NOT NULL, at_ms INTEGER NOT NULL,
  value REAL NOT NULL, proof TEXT NOT NULL, seen INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(badge, step)) WITHOUT ROWID;
CREATE TABLE quest(
  day INTEGER NOT NULL, slot INTEGER NOT NULL, kind TEXT NOT NULL, params TEXT NOT NULL,
  target INTEGER NOT NULL, progress INTEGER NOT NULL, done_ms INTEGER,
  PRIMARY KEY(day, slot)) WITHOUT ROWID;
CREATE TABLE month_badge(month INTEGER PRIMARY KEY, target INTEGER NOT NULL, points INTEGER NOT NULL, earned_ms INTEGER);
CREATE TABLE record(id TEXT PRIMARY KEY, value REAL NOT NULL, ref TEXT, at_ms INTEGER NOT NULL) WITHOUT ROWID;
ALTER TABLE daily ADD COLUMN rest INTEGER NOT NULL DEFAULT 0;
```

Migration 9, with the plan maker (CU6 and CU7):

```sql
CREATE TABLE program(
  id INTEGER PRIMARY KEY, created_ms INTEGER NOT NULL, start_day INTEGER NOT NULL, weeks INTEGER NOT NULL,
  status TEXT NOT NULL,             -- active, paused, finished, dropped
  intake TEXT NOT NULL, goals TEXT NOT NULL, baseline TEXT NOT NULL, report TEXT);
CREATE TABLE program_week(
  program INTEGER NOT NULL, week INTEGER NOT NULL, purpose TEXT NOT NULL,
  quotas TEXT NOT NULL, done TEXT NOT NULL, feel INTEGER, checked_ms INTEGER,
  PRIMARY KEY(program, week)) WITHOUT ROWID;
CREATE TABLE program_change(id INTEGER PRIMARY KEY, program INTEGER NOT NULL, at_ms INTEGER NOT NULL, reason TEXT NOT NULL, detail TEXT NOT NULL);
CREATE TABLE strength(scale TEXT NOT NULL, game TEXT NOT NULL, at_ms INTEGER NOT NULL, rating REAL NOT NULL, rd REAL NOT NULL, PRIMARY KEY(scale, game)) WITHOUT ROWID;
```

**Backfill.** `best_ep`, `worst_ep` and `own_moves` come from `move_fact`, so most badges count the player's whole history. Two things cannot be recovered. Help was never recorded in the coach's database, so an old bot game is "not known" and counts for no game badge. Finished reviews were never recorded either, so Reviewer starts from zero.

### Rust (`coach_core`)

| New | Job |
| --- | --- |
| `badges.rs`, `data/badges.json` | Ladders (`first` steps, then `every` so many) and rules. `values(&Store)` is a pure read; `award()` writes new steps |
| `quests.rs` | Picks the day's three, tracks them, keeps the month |
| `program.rs`, `data/program.json` | Goals, weeks, quotas, adapting, report |
| `strength.rs` | Rating per scale |
| `coach/badges.rs`, `coach/program.rs` | The facade |

| Changed | How |
| --- | --- |
| `planner.rs` | `Inputs.program`, new block kinds |
| `habits.rs` | `streak()` and `settle()` skip rest days; repair |
| `coach/drills.rs`, `coach/games.rs`, `coach/sessions.rs` | Call `award()` once, at the end |
| `GameDigest` | `mode`, `unaided`, both optional so old callers still work |

### Bridge (`coach_api`)

`badges(clock)`, `badge_proof(id, step)`, `take_moments(clock)`, `quests(clock)`, `swap_quest(slot, clock)`, `records()`, `mark_reviewed(game, clock)`, `plan_options(clock)`, `preview_plan(intake, clock)`, `start_plan(intake, clock)`, `current_plan(clock)`, `check_week(feel, clock)`, `change_plan(change, clock)`, `plan_report(id)`, `strength(clock)`, `snapshot(path)`, `check_snapshot(path)`. All day-dependent calls take a `Clock`, as now. `preview_plan` writes nothing.

### Flutter

New: `lib/ui/plan/`, `lib/ui/badges/`, `lib/reminders/`, `lib/data/backup.dart`. New packages: `flutter_local_notifications`, `timezone`, `archive`. No others.

## 8. Screens

**Today** keeps one focal point, the session. The plan is a strip above it and quests a row below.

```
 Week 2 of 4 · Drill                      ●●●○ days
 ┌────────────────────────────────────────────┐
 │  Today, 15 minutes                         │
 │  Win a won game · 2 play-outs, 6 puzzles   │
 │  [ Start ]                     Why this?   │
 └────────────────────────────────────────────┘
 Quests   ✓ Session   ○ 3 forks first try   ○ Review a game
 December badge  ▓▓▓▓▓▓▓░░░  27 of 39
```

**Your plan** (from the strip): goals with their evidence, the four weeks, this week's targets, what changed and why, Pause and Change.

**Badges** (in Progress, below the headline): the two nearest to a new piece first, then all of them, the month shelf, and records.

```
 Nearest
 ♘ Closer        ▓▓▓▓▓▓▓▓░░   20 of 22, then Bishop
 ♘ Long Memory   ▓▓▓▓▓▓▓░░░   44 of 50, then Bishop
 All badges  ♙ ♙ ♘ ♗ ♖ ♙ …       2026  [Oct][Nov][Dec]
```

**A badge:** the whole ladder with the steps still to come, what counts in one sentence, the proof as a list of games or positions, how many more to the next step, and a button that starts exactly that.

**Settings** gains Backup, Reminders, and one switch that hides quests, badges and streaks. The first badge screen offers the same switch, with one line: "Badges here measure your chess, not your time." The plan works without them.

**Accessibility:** each badge has a spoken label ("Closer, Knight, step three of three, 20 of 22 to Bishop"); progress is never shown by colour alone; moments respect reduced motion.

## 9. Experiments and their gates

| # | Question | Method | Gate |
| --- | --- | --- | --- |
| CE1 | Is there always a next badge step? | `simulate-badges`: 3 players, 200 runs, 2 years | Longest wait for a badge step, median: 12 days in the first 90, 22 in the rest of year 1, 28 in year 2, without counting the monthly badge |
| CE2 | Can badges be farmed? | A simulated farmer: easy puzzles, short games, weak bots, repeats | No more than 5% of an honest player's quality steps for the same time |
| CE3 | Does the plan beat today's planner? | `simulate-planner` with a plan, planted weaknesses, 28 and 56 days | At least as few points lost per game overall, and 10% fewer on the main goal |
| CE4 | Does the plan survive real life? | Simulated players who miss 20, 40 and 60% of days | Weekly load never above the chosen minutes + 10%; the goal still gets its share |
| CE5 | Are the report's verdicts honest? | Simulated players with no change at all, picked at their worst | "Clear" in at most 10% of goals. My calculation gave 7 to 12% *before* the regression trap, so the threshold will probably rise |
| CE6 | Are the time shares sensible? | Vary the shares in the simulator | Reported, not gated |
| CE7 | Are explanations right? | 200 hand-labelled mistakes | 80% covered, 90% right |
| CE8 | Are the bot levels in order? | 200 games per neighbouring pair | Every level beats the one below, and the 95% range excludes an even score |

**The limit, plainly:** simulation tests the machinery, not people. Whether badges and plans make *people* train more can only be seen in their use, and with no backend that data never reaches us. An optional "Copy my summary" button could let testers send numbers by hand.

## 10. Milestones

Each ends with tests, a review pass, updated docs and green CI before the next begins.

| Milestone | Contents | Size | Done when |
| --- | --- | --- | --- |
| **Release A: safe and sharper** | | | |
| CU1 Backup | Improvement 7 | S | Its "done when" |
| CU2 Punishment | Improvement 2 | S | Its "done when" |
| CU3 Whole-game session | Improvement 5; block kinds without play-outs | S | Its "done when" |
| **Release B: badges** | | | |
| CU4 Badge engine | Migration 8, backfill, ladders, fair play, `simulate-badges` | M | CE1, CE2; migration tests from every older version |
| CU5 Badges in the app | Quests, monthly badge, rest days, repair, moments, screens | M | Widget tests for empty, first-launch, many-at-once and full states |
| **Release C: the plan maker** | | | |
| CU6 Strength | Rating per scale, bot calibration | M | CE8 |
| CU7 Program engine | Migration 9, goals, weeks, quotas, adapting, report | L | CE3, CE4, CE5 |
| CU8 Plan in the app | Questions, plan screen, weekly check, report, reminders | M | A simulated month run through the real app; reminder tests with a fake clock |
| **Release D: a deeper teacher** | | | |
| CU9 Play-outs | Improvement 3 | M | Its "done when" |
| CU10 Reasons | Improvement 1 | L | CE7 |
| CU11 Blunder and clock drills | Improvement 4; Safe Hands and Clock Sense | M | Its "done when" |
| **Release E: a full course** | | | |
| CU12 Offline start | Improvement 8 | M | Its "done when" |
| CU13 Strategy | Improvement 9; Student of the Masters | L | Its "done when" |
| CU14 Openings | Improvement 10; Repertoire | M | Its "done when" |
| CU15 Report | Results in this file and `coach-architecture.md` | S | Every gate reported, failures too |

**Why this order.** Backup comes first because everything after it makes the data more precious. Badges come before the plan maker because they need only data that exists, and the plan maker then has quests to steer. The deeper teaching follows, each part bringing its own badge. Until CU9, the plan's "Apply" week uses endgame drills and focused games in place of play-outs.

If you want the largest gain for the least work, build CU1 to CU5 and stop to look.

## 11. Risks

- **Badges crowd out chess.** The counts are about quality, moments wait for the end, and one switch hides it all. If CE2 fails, the badge is cut rather than patched.
- **Too much on Today.** One focal point stays. If the quest row competes with the session, it moves to the end screen.
- **Verdicts disappoint.** "Can't tell yet" will be common for players with few games. The report leads with the work and the all-mistakes figure, and verdicts stay open.
- **Wrong explanations** are worse than none. Detectors stay silent when unsure.
- **Rest days change old streaks.** They apply from the first plan on; past days are never re-judged.
- **Phones that kill alarms.** Some makers delay or drop them, so a reminder is a help and nothing depends on it.
- **Content is the slow part.** Lessons, openings and classic games need careful writing, more than code. They are last, and each can ship in pieces.
- **iOS** is untested throughout, as in earlier plans.

## 12. Decisions

Answered by the project's owner on 2026-12-26.

1. **Android's own backup: no.** There is one backup, the file the player saves by hand. Nothing copies on its own.
2. **The brain inside the app: yes.** The owner has permission to use Maia, so the small brain is bundled (CU12). The notes in the code and the README that say it is never bundled change with it.
3. **Order: as written,** A to E, badges before the plan maker.

## References

The three papers marked ‡ were read directly; the rest as abstracts or summaries. Springer and the self-determination theory site refuse automated reading, so those papers stay unread in full.

**Motivation.**
‡ Anderson, Huttenlocher, Kleinberg & Leskovec (2013), Steering user behavior with badges, WWW, [PDF](https://www.cs.cornell.edu/home/kleinber/www13-badges.pdf).
‡ Anderson et al. (2014), Engaging with massive online courses, WWW, [arXiv:1403.3100](https://arxiv.org/abs/1403.3100).
Sailer & Homner (2020), The gamification of learning, *Educational Psychology Review*, [doi:10.1007/s10648-019-09498-w](https://link.springer.com/article/10.1007/s10648-019-09498-w).
Hanus & Fox (2015), Assessing the effects of gamification in the classroom, *Computers & Education* 80.
Deci, Koestner & Ryan (1999), *Psychological Bulletin*, [PubMed 10589297](https://pubmed.ncbi.nlm.nih.gov/10589297/).
Mekler et al. (2017), *Computers in Human Behavior* 71, [PDF](https://glassmanlab.seas.harvard.edu/annotated_works/mekler17.pdf).
‡ Hadi Mogavi et al. (2022), When gamification spoils your learning, Learning @ Scale, [arXiv:2203.16175](https://arxiv.org/abs/2203.16175).
Rodrigues et al. (2022), Gamification suffers from the novelty effect but benefits from the familiarization effect, [doi:10.1186/s41239-021-00314-6](https://link.springer.com/article/10.1186/s41239-021-00314-6).
Abramovich, Schunn & Higashi (2013), Are badges useful in education?, [PDF](https://www.lrdc.pitt.edu/Schunn/papers/Abramovich-Schunn-Higashi.pdf).
Kivetz, Urminsky & Zheng (2006), The goal-gradient hypothesis resurrected, *Journal of Marketing Research* 43, [PDF](https://business.columbia.edu/sites/default/files-efs/pubfiles/1200/goalgradient.pdf).
Nunes & Drèze (2006), The endowed progress effect, *Journal of Consumer Research* 32.

**Streaks and habits.**
Silverman & Barasch (2023), On or off track, *Journal of Consumer Research* 49(6), [record](https://udspace.udel.edu/items/42ce576b-8e1f-429a-8541-e29e48dbcfbb).
Sharif & Shu (2017), The benefits of emergency reserves, *Journal of Marketing Research* 54, [doi:10.1509/jmr.15.0231](https://journals.sagepub.com/doi/10.1509/jmr.15.0231).
Lally et al. (2010), [UCL summary](https://www.ucl.ac.uk/news/2009/aug/how-long-does-it-take-form-habit).
Dai, Milkman & Riis (2014), The fresh start effect, *Management Science*, [PDF](https://faculty.wharton.upenn.edu/wp-content/uploads/2014/06/Dai_Fresh_Start_2014_Mgmt_Sci.pdf).
Etkin (2016), The hidden cost of personal quantification, *Journal of Consumer Research* 42(6), [Duke summary](https://www.fuqua.duke.edu/duke-fuqua-insights/etkin-counting-steps).
Yancey & Settles (2020), A sleeping, recovering bandit algorithm for optimizing recurring notifications, KDD, [doi:10.1145/3394486.3403351](https://doi.org/10.1145/3394486.3403351).

**Goals and plans.**
Locke & Latham (2002), *American Psychologist*, [PDF](https://goal-lab.psych.umn.edu/orgpsych/2020/readings/5.%20Motivation/Locke%20&%20Latham%20(2002).pdf).
Seijts et al. (2004), [PDF](https://leeds-faculty.colorado.edu/dahe7472/Sejits%202004.pdf); Seijts & Latham (2005), [PDF](https://wku.edu/cebs/doctorate/documents/readings/seijts_latham_2005_learning_vs_performance_goals.pdf).
Bandura & Schunk (1981), *Journal of Personality and Social Psychology* 41(3).
Gollwitzer & Sheeran (2006), [record](https://www.socmot.uni-konstanz.de/publications/implementation-intentions-and-goal-achievement-meta-analysis-effects-and-processes).
Rzepka et al., planning prompts in online courses, [PDF](https://rem.rc.iseg.ulisboa.pt/lese/5e3/files/Papers/planning-prompts_Rzepka.pdf).
Harkin et al. (2016), *Psychological Bulletin* 142(2), [record](https://eprints.whiterose.ac.uk/id/eprint/87431/).
Patall, Cooper & Robinson (2008), *Psychological Bulletin* 134, [PubMed 18298272](https://pubmed.ncbi.nlm.nih.gov/18298272/).

**Learning and chess.**
Southwick et al. (2026), Not all practice is created equal, *Psychological Science* 37(7), [PubMed 42335356](https://pubmed.ncbi.nlm.nih.gov/42335356/).
Van der Kleij, Feskens & Eggen (2015), *Review of Educational Research* 85(4), [doi:10.3102/0034654314564881](https://doi.org/10.3102/0034654314564881).
VanLehn (2011), The relative effectiveness of human tutoring, [ERIC EJ946764](https://eric.ed.gov/?id=EJ946764).
Koedinger, McLaughlin, Jia & Bier (2016), Is the doer effect a causal relationship?, LAK.
Kulik, Kulik & Bangert-Drowns (1990), Effectiveness of mastery learning programs, *Review of Educational Research*.

**Platform (checked at the source).**
[Android Auto Backup](https://developer.android.com/identity/data/autobackup),
[notification permission](https://developer.android.com/develop/ui/compose/notifications/notification-permission),
[alarms](https://developer.android.com/develop/background-work/services/alarms),
[flutter_local_notifications](https://pub.dev/packages/flutter_local_notifications),
[file_picker](https://pub.dev/packages/file_picker),
[timezone](https://pub.dev/packages/timezone),
[archive](https://pub.dev/packages/archive).
