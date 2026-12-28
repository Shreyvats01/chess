# Plan: a coach you come back to

Status: built (December 2026). Written 2026-12-28, together with the code. It is the second version of the XP, streaks, quests and badges of [the coach upgrade](coach-upgrade-plan.md), whose research and pacing it builds on.

## 1. What was asked, and how it was read

The request: the badge and XP system is not engaging enough next to Duolingo. Read the documentation of other apps and university research, plan a new version, make the badge icons better and more accurate, and make the whole system more accurate.

"More addictive" was read as **worth coming back to**, not as compulsive. There are two reasons:

- **The research.** Duolingo learners who chase points report less interest and less confidence in what they learn (HKUST, 2022). A leaderboard with coins lowered motivation and exam scores (Ohio State, 2015).
- **The ground rules** in [CONTRIBUTING.md](../../CONTRIBUTING.md): no server, honest numbers, no dark patterns, no guilt over a missed day.

So this version makes progress easier to see, more pleasant to get and harder to fake. It adds no pressure.

**What nobody can claim yet:** that players will come back more often. The app has no analytics and no server, so it cannot measure that. The simulator measures pacing and fairness. Whether it is fun, only players can say.

## 2. What was wrong

Found by reading the code and by measuring it.

| Defect | What it did |
| --- | --- |
| XP led nowhere | It filled a ring for a day and was then forgotten |
| Puzzle Rush paid **75 XP a minute**, four times what training pays | The best way to earn was to rush through easy puzzles |
| Guesses paid. So did a review repeated at once | One game's mistakes solved again and again: 16 XP a minute |
| Every solved puzzle paid 10, easy or hard | The reward did not follow the difficulty |
| Bringing in a game from elsewhere paid 15, without a move being trained | XP and a kept day for nothing |
| Reviewing a game to the end, the most useful thing in the app, paid nothing | The reward pointed away from it |
| The streak counted only days that met the XP goal | A finished five-minute session could still end a streak |
| A freeze came only when a drill reached the goal, not when a game or the end of a session did, and frozen days counted toward the next one | It came at the wrong time, or not at all |
| A session whose last part was put off never added its 20 XP to the day | A finished session could look unfinished |
| All 13 badges were one chess piece in one frame with a small generic icon | At a glance, no badge could be told from another |
| A session ended with a line of text | The best moment of the day passed unmarked |

## 3. What the research says, and what it changed

How each source was read: **read** (the paper or page itself, in full or in the parts used), **abstract**, or **summary** (only what a web search reported of it; the site refused automated reading or was not reachable). Figures marked *summary* were not checked at the source.

### From universities

| Finding | Source | What it changed |
| --- | --- | --- |
| Effort rises as a badge gets near and falls once it is won. Several badges work best evenly spaced | Anderson et al. 2013, Cornell and Stanford (read) | Levels stop growing at 250 XP, so there is always one near |
| Showing locked badges and "how many more" worked best in a randomised trial | Anderson et al. 2014, Stanford and Cornell (read) | Every badge has a picture before it is earned, and every bar says what is left |
| Learners wanted game features to be optional, and rewards that follow difficulty. One who learns at weekends called the daily streak "completely unusable" | Hadi Mogavi et al. 2022, HKUST (read) | One switch hides all of it. XP follows how hard a puzzle is for you. Days off in a plan never break a streak |
| In 133 million online chess games, players tried harder near their personal best, and stopped more often after beating it | Anderson & Green 2018, Toronto and Pennsylvania (summary) | The race of the week is against your own weeks. Passing the usual one shows the best one, not an end |
| An uncertain reward can motivate more than a certain one, but only when it is resolved at once | Shen, Fishbach & Hsee 2015; Shen, Hsee & Talloen 2018, Chicago (summary) | The sealed move: unknown until opened, known at once after |
| Points for effort, strategy and progress kept 15,000 children playing a maths game longer. Points given at random did not | O'Rourke et al. 2014, 2016, Washington and Stanford (summary) | XP is never random. The surprise is what is in the envelope, not whether you get one |
| Strong visual and sound effects help up to a point, and too many hurt | Kao 2020 (summary) | One sound that rises with a run of right answers, one animation at the end, nothing on the board |
| An icon is recognised faster when its picture is close in meaning to what it stands for | McDougall et al. (summary) | Each badge shows what earns it: a scoresheet with a tick, an elephant, a ladder |
| Badges mainly serve the feeling of competence | Sailer et al. 2017 (summary) | A badge page says what you did, with the games that prove it |
| Gamified learning raises intrinsic motivation a little: g = 0.26 over 35 interventions | A meta-analysis of 2023 (summary) | Modest expectations |

### From other apps

| What they do | Source | What it changed |
| --- | --- | --- |
| Duolingo let one lesson keep the streak, whatever the daily goal. Reported: 3.3% more learners still there on day 14 | Duolingo blog (summary) | A finished session keeps the day, however short |
| An animation when a streak reaches a mark: 1.7% more new learners still there after a week | Duolingo blog (summary) | Marks at 3, 7, 14, 30, 50 and 100 days, then every 50, and each full year |
| Achievements moved to a visible shelf, with records and hidden surprises | Duolingo blog (summary) | The shelf by kind of badge, and the album |
| Never use the same picture for two achievements. Give a sense of progress | Apple, Human Interface Guidelines, Game Center (read) | 13 pictures for 13 badges, 9 for 9 finds, and a test that no two are alike |
| Secret awards stay hidden until earned. A rating award never comes after a loss | Chess.com help (summary) | Finds stay hidden until they happen |

## 4. What was built

### Levels: the pawn's walk

All the XP you ever earned makes a level, shown as a pawn on its file. Five steps take it from the second rank to the eighth, where it becomes a queen, and the pawn on the next file sets off. Eight queens fill a board.

The first step takes 30 XP, each later one 20 more, and from 250 XP on they are all alike. XP you earned before counts, except what the app credited for learning games in the background. A level is never lost and buys nothing: it says how much you trained, and the ratings say how well.

### The sealed move

Two of a day's quests earn an envelope. Inside is one move to find: a famous one, from 27 checked positions, or one of your own best moves, at least five days old and more than a piece taken back. It pays no XP, it cannot be bought, and one you earned waits until you open it. What you opened is kept in an album.

In an adjourned game a player wrote down the next move and sealed it in an envelope. That is where the idea comes from.

### The week

- **The strip** shows what became of each day: trained, frozen, day off, or not yet. A missed day is a blank, not a cross.
- **The race** compares this week with your usual week (the median of the last four) and with your best one. There is no opponent.
- **The streak** opens a page with the next mark, the freezes, and all days ever trained. That last number never goes down.

### The end of a session

One screen says what the session moved: XP, solved, the best run, the skill that grew, then your level, the day, the quests it finished and the nearest badge. It shows only what changed. A new level, piece or mark still comes on a page of its own, after the session and never during it.

### The badge pictures

Every badge and every find has a drawing of its own, made in code (`lib/ui/badges/badge_art.dart`), so it stays sharp at any size and follows light and dark.

- **What** the badge is for is the picture.
- **Which piece** it has reached is the shape of the frame: circle, shield, hexagon, square, and two with lobes. The piece itself sits on a small chip.
- **How far** to the next is the rim, in thirds.
- **The kind** of badge is the colour: your games, solving, study and memory, keeping at it. The shelf is sorted the same way, with headings, so colour never says it alone.

There is no bronze, silver or gold. The piece carries the rank.

### Fairer numbers

| What | Before | Now |
| --- | --- | --- |
| A puzzle solved | 10, less with hints | 3 to 15, by how likely you were to solve it. About 10 at your level |
| A miss | 2 | 2, or nothing under 4 seconds |
| Puzzle Rush, a puzzle | 10 | 2. A miss gives nothing |
| A review before it was due | 8 | 2 |
| An endgame or position played out | 8 | 16 |
| A game brought in | 15 | 0. Reviewing one of 20 or more of your own moves to the end: 15, once |
| A short game against a bot | 15 | 0 under 10 moves of your own |
| A session whose last part was put off | 20, but not added to the day | 20. Nothing if nothing was done in it |
| Keeps the day | The XP goal | The XP goal, or a finished session |
| A freeze | Each 7th day of the streak, frozen days included | Each 7th day trained |

A session that goes on past midnight now counts for the day it began.

Days you had already kept stay kept, and past days with a finished session are now kept too, so an old streak can only have grown. No badge gets smaller.

## 5. What the simulator says

`simulate-badges` sends three players through two years with the real coach, and then six more who look for the cheapest way to earn, and one who only solves puzzles. It now also measures XP and levels. Both runs use the default settings.

| | Before | Now |
| --- | --- | --- |
| Longest wait for a badge step in the first week, month and quarter (median days): Casual | 7 / 14 / 26 | 7 / 15 / 26 |
| Regular | 5 / 12 / 18 | 5 / 12 / 18 |
| Keen | 3 / 8 / 10 | 3 / 8 / 10 |
| Longest wait for a level: Casual | no levels | 10 / 12 / 12 |
| Regular | | 5 / 6 / 6 |
| Keen | | 2 / 2 / 2 |
| Level after a week, a month, a year: Regular | | 8 / 19 / 163 |
| XP a minute, honest training | 19.0 / 19.0 / 18.7 | 20.2 / 18.0 / 15.4 |
| **Puzzle Rush only** | **75.0** | **15.0** |
| One game's mistakes again and again | 16.0 | 4.0 |
| One easy endgame again and again | 8.0 | 2.0 |
| Games against a weak bot, short / long | 7.5 / 3.0 | 7.5 / 3.0 |
| A rating thrown away, then easy puzzles | 21.1 | 22.6 |
| The same puzzles without throwing it away | 23.3 | 24.3 |

The gates for a wait are 12, 22 and 28 days, for badges and levels alike. All of them pass.

`simulate-program` gives the same results as before in every line: none of this changes what is trained.

**Two things that did not go smoothly:**

- **The first version of the new XP failed.** Paying by difficulty alone still gave Puzzle Rush 64.1 XP a minute, because its puzzles are solved in seconds. It now pays a flat 2.
- **The gate on XP was changed after it had failed.** It first compared every cheat with the honest Regular. That also failed a player who only solves puzzles, honestly, because one of theirs takes 20 seconds and the Regular's 28. Now that player is not a cheat, and the one who throws the rating away is compared with them. The badge gate already worked this way. Throwing a rating away pays less than not doing so, by 22.6 to 24.3, but the margin is small, and solving only puzzles does pay more XP a minute than a whole session.

## 6. Left out on purpose

- **Leagues and leaderboards.** They need a server, and they are what the studies warn about most.
- **Hearts, energy, gems, a shop, paid freezes.** They limit practice or put a price on it.
- **Guilt.** No "you are about to lose", no sad face, no cross over a missed day.
- **Pretend rivals.** The race shows your own weeks and says so.
- **Random XP and multipliers.** They would make the number mean less.

## 7. Not checked, and what could come next

**Checked** in the desktop build, with a simulated player's 125 days: Today, a session to its end, the news, the badge shelf, the streak page and a sealed move. That run found what tests had not: a number of waiting envelopes that read like overdue work, a plain recapture offered as a sealed move, a mark told after its streak had ended, a crown count nobody could read, and an end screen that left out the 20 XP for the session. All are fixed.

**Not checked:** a real phone, and with the engine. The screens were also drawn at phone sizes in light and dark, on a small phone, and with text at twice the size, but nobody has held them. The new sounds were made by `tool/make_sounds.py` and have not been listened to on a phone speaker.

**Next, if players ask for it:** boards and piece sets that come with a full board of queens, new badge families, and more famous moves (an entry in `classics.json` and the tests check it).

## References

**University research.**
Anderson, Huttenlocher, Kleinberg & Leskovec (2013), Steering user behavior with badges, WWW, [PDF](https://www.cs.cornell.edu/home/kleinber/www13-badges.pdf).
Anderson et al. (2014), Engaging with massive online courses, WWW, [arXiv:1403.3100](https://arxiv.org/abs/1403.3100).
Hadi Mogavi et al. (2022), When gamification spoils your learning, Learning @ Scale, [arXiv:2203.16175](https://arxiv.org/abs/2203.16175).
Anderson & Green (2018), Personal bests as reference points, *PNAS*, [doi:10.1073/pnas.1706530115](https://www.pnas.org/doi/10.1073/pnas.1706530115).
Shen, Fishbach & Hsee (2015), The motivating-uncertainty effect, *Journal of Consumer Research*, and Shen, Hsee & Talloen (2018), told in [Chicago Booth Review](https://www.chicagobooth.edu/review/uncertainty-can-improve-motivation).
O'Rourke et al. (2014), Brain Points, CHI, and the follow-up of 2016, [PDF](https://grail.cs.washington.edu/wp-content/uploads/2015/08/orourke2014bpa.pdf).
Kao (2020), on visual and sound effects in an action game.
McDougall et al., on semantic distance in icons.
Sailer et al. (2017), How gamification motivates, *Computers in Human Behavior*.
A meta-analysis of gamification and intrinsic motivation (2023), [doi:10.1007/s11423-023-10337-7](https://link.springer.com/article/10.1007/s11423-023-10337-7).
The studies on streaks, habits and rewards behind the first version are listed in [the coach upgrade](coach-upgrade-plan.md#references).

**Other apps.**
Apple, [Human Interface Guidelines: Game Center](https://developer.apple.com/design/human-interface-guidelines/game-center) and [Rewarding players with achievements](https://developer.apple.com/documentation/gamekit/rewarding-players-with-achievements).
Duolingo, [Improving the streak](https://blog.duolingo.com/improving-the-streak), [Streak milestone animation](https://blog.duolingo.com/streak-milestone-design-animation) and [Achievement badges](https://blog.duolingo.com/achievement-badges).
Chess.com, [What are awards](https://support.chess.com/en/articles/19108270-what-are-awards-on-chess-com).
