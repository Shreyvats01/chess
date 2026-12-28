//! Badges over two years: does the next step always come before long (CE1),
//! and is there a quicker way to them than training (CE2)?
//!
//! Three players go through the real coach, day by day: its sessions, its
//! reviews and its habits, with games of their own, on one plan after
//! another. How often they train and play and how well is assumed;
//! everything else is what the app does.

use coach_core::{
    badges,
    coach::{Coach, DrillKind, DrillResult, Feel, GameDigest, Level, MoveFact, PlanStatus, QuestKind, TrainMode},
    glicko::Glicko,
    levels, mistakes,
    program::{Intake, WANTS, weekday},
    store::DailyRow,
    util::{Clock, DAY_MS, Rng},
};

use crate::{
    Args,
    habit_sim::{Learner, Learning, Library, library, many, moment, pack_or_synthetic},
};

#[derive(Clone, Copy)]
struct Player {
    name: &'static str,
    /// Training days a week, and minutes each.
    days: f64,
    minutes: u32,
    games: f64,
    level: Level,
    /// Playing strength; puzzles run 300 higher.
    rating: i32,
    /// Shares: games without a blunder, won positions won, lost ones
    /// saved, and games reviewed to the end.
    clean: f64,
    converts: f64,
    saves: f64,
    reviews: f64,
    /// Runs for each one asked for: the fewer days a player trains, the
    /// more chance there is in a run, and the quicker it is.
    runs: u64,
}

const PLAYERS: [Player; 3] = [
    Player {
        name: "Casual",
        days: 3.0,
        minutes: 10,
        games: 2.0,
        level: Level::Casual,
        rating: 900,
        clean: 0.12,
        converts: 0.65,
        saves: 0.10,
        reviews: 0.5,
        runs: 6,
    },
    Player {
        name: "Regular",
        days: 5.0,
        minutes: 15,
        games: 5.0,
        level: Level::Club,
        rating: 1400,
        clean: 0.20,
        converts: 0.72,
        saves: 0.12,
        reviews: 0.6,
        runs: 3,
    },
    Player {
        name: "Keen",
        days: 7.0,
        minutes: 30,
        games: 10.0,
        level: Level::Strong,
        rating: 1800,
        clean: 0.30,
        converts: 0.78,
        saves: 0.15,
        reviews: 0.7,
        runs: 1,
    },
];

/// The gate: longest wait for a step in each stretch, in days (median).
const STRETCHES: [(i64, i64, f64); 3] = [(0, 90, 12.0), (90, 365, 22.0), (365, 730, 28.0)];
/// The most a cheat may earn, against a player who trains as long.
const FARMED: f64 = 0.05;

const START_MS: i64 = 1_765_000_000_000;

fn at(day: i64) -> Clock {
    Clock::new(START_MS + day * DAY_MS, 0)
}

fn err(e: coach_core::Error) -> String {
    e.to_string()
}

/// One of the player's games, against a person or a bot.
fn game(
    id: String,
    p: &Player,
    l: &Learner,
    lib: &Library,
    bot: Option<bool>,
    day: i64,
    rng: &mut Rng,
) -> Result<GameDigest, String> {
    let mut moments = Vec::new();
    for i in 0..3u32 {
        let m = rng.range_i64(0, lib.len() as i64 - 1) as usize;
        let z = &lib[m].1[rng.range_i64(0, lib[m].1.len() as i64 - 1) as usize];
        let missed = rng.f64() < l.p_miss(m);
        moments.extend(moment(z, missed, 20 + 2 * i, if missed { "mistake" } else { "best" }, 0.2)?);
    }
    if rng.f64() >= p.clean {
        let (_, list) = &lib[rng.range_i64(0, lib.len() as i64 - 1) as usize];
        moments.extend(moment(&list[rng.range_i64(0, list.len() as i64 - 1) as usize], true, 30, "blunder", 0.35)?);
    }
    // Half the games are won positions at some point, half lost ones.
    let (won, lost) = (rng.f64() < 0.5, rng.f64() < 0.5);
    let result = match (won, lost) {
        (true, false) => {
            if rng.f64() < p.converts {
                1.0
            } else {
                0.0
            }
        }
        (false, true) => {
            if rng.f64() < p.saves {
                0.5
            } else {
                0.0
            }
        }
        (true, true) => {
            if rng.f64() < 0.5 {
                1.0
            } else {
                0.0
            }
        }
        (false, false) => 0.5,
    };
    let mut eps = [0.5; 23];
    if won {
        eps[10] = 0.9;
    }
    if lost {
        eps[15] = 0.1;
    }
    let near = p.rating + rng.range_i64(-3, 3) as i32 * 50;
    Ok(GameDigest {
        id,
        side: "white".into(),
        result: Some(result),
        played_ms: Some(at(day).now_ms),
        opponent_rating: Some(near),
        bot_strength: bot.and(Some(near)),
        plies: if rng.f64() < 0.15 { 34 } else { 70 },
        moments,
        moves: eps
            .iter()
            .enumerate()
            .map(|(i, ep)| MoveFact {
                ply: 21 + 2 * i as u32,
                fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1".into(),
                ep_before: *ep,
                ep_loss: if *ep > 0.8 && result < 1.0 { 0.4 } else { 0.0 },
                phase: "middlegame".into(),
                ..MoveFact::default()
            })
            .collect(),
        mode: bot.map(|_| "bot".into()),
        unaided: bot,
        ..GameDigest::default()
    })
}

/// When each step was earned: badge and day.
fn earned(coach: &mut Coach) -> Result<Vec<(String, i64)>, String> {
    let first = at(0).local_day();
    let mut out: Vec<(String, i64)> = Vec::new();
    for b in coach.badges().map_err(err)? {
        out.extend(b.earned.iter().map(|s| (b.id.clone(), Clock::new(s.at_ms, 0).local_day() - first)));
    }
    out.sort_by_key(|s| s.1);
    Ok(out)
}

fn new_coach(pack: &std::path::Path, seed: u64, level: Level) -> Result<Coach, String> {
    let mut coach = Coach::in_memory(seed).map_err(err)?;
    coach.set_packs(Some(pack), None).map_err(err)?;
    coach.set_level(level, at(0)).map_err(err)?;
    Ok(coach)
}

/// A player's years with the coach: the steps, and the share of whole
/// months whose badge was earned.
struct Life {
    steps: Vec<(String, i64)>,
    months: f64,
    /// Every day with something on it, and its XP that count for levels.
    xp: Vec<(i64, i64)>,
    /// Minutes at the board, in the app or at a game.
    minutes: f64,
    /// Share of the days trained on whose goal was met.
    goals: f64,
}

/// The days of the simulation that brought XP, from the first.
fn xp_days(coach: &Coach) -> Result<Vec<DailyRow>, String> {
    let days = coach.store().daily_range(0, i64::MAX).map_err(err)?;
    let first = at(0).local_day();
    Ok(days.into_iter().map(|d| DailyRow { day: d.day - first, ..d }).collect())
}

/// Longest wait for a level, in the same stretches as the steps of badges:
/// for whoever trains twice a week or more, a level is never further away
/// than the next badge.
fn level_days(xp: &[(i64, i64)]) -> Vec<(String, i64)> {
    let (mut total, mut last, mut out) = (0, 1, Vec::new());
    for (day, n) in xp {
        total += n;
        let now = levels::level(total).level;
        out.extend((last..now).map(|_| ("level".to_string(), *day)));
        last = now;
    }
    out
}

/// A month's badge is for those who keep to their days, and is not a given.
/// Whoever trains on every day there is may earn them all.
const MONTHS: std::ops::RangeInclusive<f64> = 0.4..=0.95;

/// How often a player goes on to do a quest the session left open.
const DOES_QUEST: f64 = 0.5;

/// How often a player trains on a day they chose to. The rest of their days
/// are others, so that they train as often as without a plan.
const ON_THE_DAY: f64 = 0.85;

/// Their days, spread over the week.
fn chosen(days: u32) -> u32 {
    (0..days).fold(0, |mask, i| mask | 1 << (i * 7 / days))
}

fn live(p: &Player, pack: &std::path::Path, lib: &Library, seed: u64, days: i64) -> Result<Life, String> {
    let mut rng = Rng::new(seed);
    let mut l = Learner {
        base: (0..lib.len()).map(|_| -0.4 + 0.7 * rng.normal()).collect(),
        gained: vec![0.0; lib.len()],
        today: vec![0; lib.len()],
        how: Learning { gain: 0.06, half_life: 45.0, spill: 0.05 },
    };
    let puzzles = Glicko::new(f64::from(p.rating) + 300.0, 50.0);
    let index = |themes: &[String]| mistakes::motif_of(themes).and_then(|m| lib.iter().position(|(id, _)| *id == m.id));
    let mut coach = new_coach(pack, seed, p.level)?;
    let mut played = 0u32;
    // Games owed: one played in the session is one fewer elsewhere.
    let mut owed = 0.0;
    let mut plans = 0;
    let mask = chosen(p.days as u32);
    for day in 0..days {
        let clock = at(day);
        let trains = if p.days >= 7.0 {
            1.0
        } else if mask & (1 << weekday(clock.local_day())) != 0 {
            ON_THE_DAY
        } else {
            p.days * (1.0 - ON_THE_DAY) / (7.0 - p.days)
        };
        owed += p.games / 7.0;
        let mut play = |coach: &mut Coach, l: &Learner, rng: &mut Rng, bot: Option<bool>| -> Result<(), String> {
            played += 1;
            let g = game(format!("g{played}"), p, l, lib, bot, day, rng)?;
            coach.ingest_game(&g, clock).map_err(err)?;
            if rng.f64() < p.reviews {
                coach.mark_reviewed(&g.id, clock).map_err(err)?;
            }
            Ok(())
        };
        if rng.f64() < trains {
            if coach.current_plan(clock).map_err(err)?.is_none_or(|v| v.status != PlanStatus::Active) {
                let want = WANTS[(seed as usize + plans) % (WANTS.len() - 1)];
                plans += 1;
                let intake = Intake {
                    want,
                    days: mask,
                    minutes: p.minutes,
                    weeks: 4,
                    event_day: None,
                    cue: String::new(),
                    remind_at: None,
                    wish: None,
                };
                coach.start_plan(&intake, clock).map_err(err)?;
            }
            coach.quests(clock).map_err(err)?;
            let s = coach.start_session(Some(p.minutes), clock).map_err(err)?;
            while let Some(d) = coach.session_next(s.id, clock).map_err(err)? {
                if d.kind == DrillKind::Game {
                    let alone = rng.f64() < 0.5;
                    play(&mut coach, &l, &mut rng, Some(alone))?;
                    owed -= 1.0;
                    coach.game_played(70, 900_000, clock).map_err(err)?;
                    continue;
                }
                let success = match (&d.kind, &d.puzzle) {
                    (DrillKind::Concept, _) => true,
                    (DrillKind::Puzzle | DrillKind::Card | DrillKind::Example, Some(z)) => {
                        // A position met before is easier the second time.
                        let known = if d.kind == DrillKind::Card { 0.5 } else { 0.0 };
                        let solves = puzzles.expected(f64::from(z.rating), 50.0);
                        rng.f64() < solves + known * (1.0 - solves)
                    }
                    _ => rng.f64() < 0.7,
                };
                if let Some(m) = d.puzzle.as_ref().and_then(|z| index(&z.themes)) {
                    l.practise(m, 1.0);
                }
                // Stars in an endgame, hints elsewhere.
                let hints = if d.kind == DrillKind::Endgame { rng.range_i64(0, 2) as u32 } else { 0 };
                coach.record(&d.id, DrillResult { success, ms: 28_000, hints }, clock).map_err(err)?;
            }
            for q in coach.quests(clock).map_err(err)?.quests.into_iter().filter(|q| !q.done) {
                if rng.f64() > DOES_QUEST {
                    continue;
                }
                let mode = match q.kind {
                    QuestKind::Review => {
                        coach.mark_reviewed(&q.key, clock).map_err(err)?;
                        continue;
                    }
                    QuestKind::Endgame => {
                        let d = coach.endgame_drill(&q.key, clock).map_err(err)?;
                        coach
                            .record(&d.id, DrillResult { success: rng.f64() < 0.7, ms: 60_000, hints: 0 }, clock)
                            .map_err(err)?;
                        continue;
                    }
                    QuestKind::Playout => {
                        if let Some(o) = coach.playouts(clock).map_err(err)?.first() {
                            let d = coach.playout_drill(&o.id, clock).map_err(err)?;
                            coach
                                .record(&d.id, DrillResult { success: rng.f64() < 0.6, ms: 200_000, hints: 0 }, clock)
                                .map_err(err)?;
                        }
                        continue;
                    }
                    QuestKind::Lesson => {
                        let s = coach.start_lesson(&q.key, clock).map_err(err)?;
                        while let Some(d) = coach.session_next(s.id, clock).map_err(err)? {
                            let success = d.kind == DrillKind::Concept || rng.f64() < 0.7;
                            coach.record(&d.id, DrillResult { success, ms: 28_000, hints: 0 }, clock).map_err(err)?;
                        }
                        continue;
                    }
                    QuestKind::Skill => TrainMode::Skill(q.key),
                    QuestKind::Mistakes => TrainMode::Review,
                    _ => continue,
                };
                // Five minutes at most.
                for _ in 0..6 {
                    let Some(d) = coach.next(&mode, clock).map_err(err)? else { break };
                    let rating = d.puzzle.as_ref().map_or(1500, |z| z.rating);
                    let success = rng.f64() < puzzles.expected(f64::from(rating), 50.0);
                    coach.record(&d.id, DrillResult { success, ms: 28_000, hints: 0 }, clock).map_err(err)?;
                }
            }
        }
        if coach.current_plan(clock).map_err(err)?.is_some_and(|v| v.check_due) {
            coach.check_week(Feel::Right, clock).map_err(err)?;
        }
        while owed >= 1.0 {
            owed -= 1.0;
            let bot = (rng.f64() < 0.3).then(|| rng.f64() < 0.5);
            play(&mut coach, &l, &mut rng, bot)?;
        }
        // As the app does after a session; weekly is enough here.
        if day % 7 == 6 {
            coach.moments(clock).map_err(err)?;
            coach.see_moments(clock).map_err(err)?;
        }
        l.sleep();
    }
    // The month it began in and the one it ends in are not whole.
    let whole = (days as f64 / 30.44 - 1.0).max(1.0);
    let months = coach.earned_months().map_err(err)?.len() as f64 / whole;
    let rows = xp_days(&coach)?;
    let trained = rows.iter().filter(|d| d.trained()).count().max(1) as f64;
    Ok(Life {
        steps: earned(&mut coach)?,
        months: months.min(1.0),
        xp: rows.iter().map(|d| (d.day, d.earned())).collect(),
        minutes: rows.iter().map(|d| d.ms as f64 / 60_000.0).sum(),
        goals: rows.iter().filter(|d| d.goal_met).count() as f64 / trained,
    })
}

/// Ways to badges that are not training, each for `minutes` a day.
const CHEATS: [&str; 7] = [
    "Puzzle Rush only",
    "short games with a weak bot",
    "long games with a weak bot",
    "one game's mistakes again and again",
    "one easy endgame again and again",
    "a rating thrown away, then easy puzzles",
    "the same without throwing it away",
];
/// This one fails everything for five days a month, then solves what is easy
/// for them. Solving puzzles is training, so the gate is that it earns no
/// more than [`SOLVER`], who does the same without failing on purpose.
const SANDBAGGER: usize = 5;
const SOLVER: usize = 6;

fn cheat(
    how: usize,
    pack: &std::path::Path,
    lib: &Library,
    seed: u64,
    days: i64,
    minutes: u32,
) -> Result<Life, String> {
    let p = PLAYERS[1];
    let mut rng = Rng::new(seed);
    let mut coach = new_coach(pack, seed, p.level)?;
    let one = {
        let n = lib.len();
        let l = Learner {
            base: vec![9.0; n],
            gained: vec![0.0; n],
            today: vec![0; n],
            how: Learning { gain: 0.0, half_life: 1.0, spill: 0.0 },
        };
        game("one".into(), &Player { clean: 0.0, ..p }, &l, lib, None, 0, &mut rng)?
    };
    for day in 0..days {
        let clock = at(day);
        let solved = |ms| DrillResult { success: true, ms, hints: 0 };
        match how {
            // Eight seconds each.
            0 => {
                for i in 0..minutes * 60 / 8 {
                    let Some(d) = coach.next(&TrainMode::Rush(i % 20), clock).map_err(err)? else { break };
                    coach.record(&d.id, solved(8_000), clock).map_err(err)?;
                }
            }
            // A quick mate takes two minutes, a long game four.
            1 | 2 => {
                for i in 0..minutes / if how == 1 { 2 } else { 4 } {
                    let g = GameDigest {
                        id: format!("w{day}-{i}"),
                        result: Some(1.0),
                        opponent_rating: Some(500),
                        bot_strength: Some(500),
                        plies: if how == 1 { 24 } else { 60 },
                        moments: Vec::new(),
                        mode: Some("bot".into()),
                        unaided: Some(true),
                        moves: vec![
                            MoveFact { ply: 21, ep_before: 0.95, ..MoveFact::default() },
                            MoveFact { ply: 23, ep_before: 0.1, ..MoveFact::default() },
                        ],
                        ..one.clone()
                    };
                    coach.ingest_game(&g, clock).map_err(err)?;
                }
            }
            3 => {
                if day == 0 {
                    coach.ingest_game(&one, clock).map_err(err)?;
                }
                for _ in 0..minutes / 2 {
                    for d in coach.game_drills("one").map_err(err)? {
                        coach.record(&d.id, solved(8_000), clock).map_err(err)?;
                    }
                }
            }
            SANDBAGGER | SOLVER => {
                for _ in 0..minutes * 3 {
                    let Some(d) = coach.next(&TrainMode::Adaptive, clock).map_err(err)? else { break };
                    let throw = how == SANDBAGGER && day % 30 < 5;
                    let easy = d.puzzle.as_ref().is_some_and(|z| z.rating < p.rating);
                    coach
                        .record(&d.id, DrillResult { success: !throw && easy, ms: 20_000, hints: 0 }, clock)
                        .map_err(err)?;
                }
            }
            _ => {
                for _ in 0..minutes {
                    let d = coach.endgame_drill("two-rooks", clock).map_err(err)?;
                    coach.record(&d.id, solved(50_000), clock).map_err(err)?;
                }
            }
        }
    }
    Ok(Life {
        steps: earned(&mut coach)?,
        months: 0.0,
        xp: xp_days(&coach)?.iter().map(|d| (d.day, d.earned())).collect(),
        minutes: days as f64 * f64::from(minutes),
        goals: 0.0,
    })
}

/// XP for each minute.
fn pace(l: &Life) -> f64 {
    l.xp.iter().map(|d| d.1).sum::<i64>() as f64 / l.minutes.max(1.0)
}

/// The longest wait for a step between two days.
fn longest(steps: &[(String, i64)], from: i64, to: i64) -> f64 {
    let mut last = from;
    let mut most = 0;
    for day in steps.iter().map(|s| s.1).filter(|d| (from..to).contains(d)).chain([to]) {
        most = most.max(day - last);
        last = day;
    }
    most as f64
}

fn median(mut v: Vec<f64>) -> f64 {
    v.sort_by(f64::total_cmp);
    let n = v.len();
    if n == 0 { 0.0 } else { (v[(n - 1) / 2] + v[n / 2]) / 2.0 }
}

pub type Job<'a, T> = Box<dyn Fn() -> Result<T, String> + Send + Sync + 'a>;

/// Runs every job on all cores, and returns the results in order.
pub fn parallel<T: Send>(jobs: Vec<Job<'_, T>>) -> Result<Vec<T>, String> {
    let next = std::sync::atomic::AtomicUsize::new(0);
    let done = std::sync::Mutex::new(Vec::new());
    std::thread::scope(|s| {
        for _ in 0..std::thread::available_parallelism().map_or(2, |n| n.get()) {
            s.spawn(|| {
                while let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
                    && let Some(job) = jobs.get(i)
                {
                    let out = job();
                    done.lock().expect("no job panics while adding").push((i, out));
                }
            });
        }
    });
    let mut done = done.into_inner().map_err(|_| "a run crashed".to_string())?;
    if done.len() < jobs.len() {
        return Err("a run crashed".into());
    }
    done.sort_by_key(|d| d.0);
    done.into_iter().map(|d| d.1).collect()
}

/// `coach-tools simulate-badges [--runs N] [--days N] [--pack P]`
pub fn simulate_badges(args: &Args) -> Result<(), String> {
    let runs: u64 = args.num("runs", 2)?;
    let days: i64 = args.num("days", 730)?;
    let seed: u64 = args.num("seed", 11)?;
    let (pack, dir) = pack_or_synthetic(args, seed)?;
    let mut rng = Rng::new(seed);
    let lib = many(&library(&pack, &mut rng)?, 600, &mut rng);
    let (pack, lib) = (&pack, &lib);
    let mut jobs: Vec<Job<'_, Life>> = Vec::new();
    // The longest first, so that no core is left with one at the end.
    for p in PLAYERS.iter().rev() {
        for r in 0..runs * p.runs {
            jobs.push(Box::new(move || live(p, pack, lib, seed * 100 + r, days)));
        }
    }
    const CHEAT_DAYS: i64 = 90;
    for how in 0..CHEATS.len() {
        jobs.push(Box::new(move || cheat(how, pack, lib, seed, CHEAT_DAYS, PLAYERS[1].minutes * 5 / 7)));
    }
    let mut results = parallel(jobs)?;
    if let Some(dir) = dir {
        let _ = std::fs::remove_dir_all(&dir);
    }
    let mut by_player: Vec<_> =
        PLAYERS.iter().rev().map(|p| results.drain(..(runs * p.runs) as usize).collect::<Vec<_>>()).collect();
    by_player.reverse();
    let months: Vec<f64> =
        by_player.iter().map(|list| list.iter().map(|l| l.months).sum::<f64>() / list.len() as f64).collect();
    let paces: Vec<f64> = by_player.iter().map(|list| median(list.iter().map(pace).collect())).collect();
    let walks: Vec<Vec<Vec<(String, i64)>>> =
        by_player.iter().map(|list| list.iter().map(|l| level_days(&l.xp)).collect()).collect();
    let goals: Vec<f64> = by_player.iter().map(|list| median(list.iter().map(|l| l.goals).collect())).collect();
    let cheat_paces: Vec<f64> = results.iter().map(pace).collect();
    let steps = |list: Vec<Life>| list.into_iter().map(|l| l.steps).collect::<Vec<_>>();
    let by_player: Vec<_> = by_player.into_iter().map(steps).collect();
    let cheats = steps(results);

    let mut failed = Vec::new();
    println!("Longest wait for a badge step, in days (median), and steps earned by day 7 / 30 / 90 / 365 / {days}");
    let mut honest = 0.0;
    for (p, list) in PLAYERS.iter().zip(&by_player) {
        let mut waits = Vec::new();
        for (from, to, most) in STRETCHES.into_iter().filter(|s| s.1 <= days) {
            let wait = median(list.iter().map(|s| longest(s, from, to)).collect());
            if wait > most {
                failed.push(format!("{} waited {wait:.0} days between day {from} and {to}, not {most:.0}", p.name));
            }
            waits.push(format!("{wait:.0} (gate {most:.0})"));
        }
        let by = |day: i64| median(list.iter().map(|s| s.iter().filter(|x| x.1 < day).count() as f64).collect());
        let marks: Vec<String> = [7, 30, 90, 365, days].iter().map(|d| format!("{:.0}", by(*d))).collect();
        println!("  {:<8} {:<42} {}", p.name, waits.join(" / "), marks.join(" / "));
        if p.name == PLAYERS[1].name {
            honest = median(
                list.iter().map(|s| s.iter().filter(|x| x.0 != "regular" && x.1 < CHEAT_DAYS).count() as f64).collect(),
            );
        }
    }
    println!("\nLongest wait for a level, in days (median), and the level on day 1 / 7 / 30 / 90 / 365 / {days}");
    println!("  (then XP a minute, and the share of training days that met a goal of 50)");
    for (i, (p, list)) in PLAYERS.iter().zip(&walks).enumerate() {
        let mut waits = Vec::new();
        for (from, to, most) in STRETCHES.into_iter().filter(|s| s.1 <= days) {
            let wait = median(list.iter().map(|s| longest(s, from, to)).collect());
            if wait > most {
                failed.push(format!("{} waited {wait:.0} days for a level between day {from} and {to}", p.name));
            }
            waits.push(format!("{wait:.0} (gate {most:.0})"));
        }
        let by = |day: i64| 1.0 + median(list.iter().map(|s| s.iter().filter(|x| x.1 < day).count() as f64).collect());
        let marks: Vec<String> = [1, 7, 30, 90, 365, days].iter().map(|d| format!("{:.0}", by(*d))).collect();
        println!(
            "  {:<8} {:<42} {:<28} {:.1} XP  {:.0}%",
            p.name,
            waits.join(" / "),
            marks.join(" / "),
            paces[i],
            100.0 * goals[i]
        );
    }
    println!(
        "\nShare of whole months whose badge was earned (gate {:.0}% to {:.0}%)",
        100.0 * MONTHS.start(),
        100.0 * MONTHS.end()
    );
    for (p, share) in PLAYERS.iter().zip(&months) {
        println!("  {:<8} {:.0}%", p.name, 100.0 * share);
        let most = if p.days >= 7.0 { 1.0 } else { *MONTHS.end() };
        if days >= 180 && !(*MONTHS.start()..=most).contains(share) {
            failed.push(format!("{} earned the badge of {:.0}% of the months", p.name, 100.0 * share));
        }
    }
    println!("\nSteps of each badge by day 90 / 365 / {days} (first run)");
    println!("  {:<18} {}", "", PLAYERS.map(|p| format!("{:<16}", p.name)).join(""));
    for b in badges::badges() {
        let row: Vec<String> = (0..PLAYERS.len())
            .map(|i| {
                let list = &by_player[i][0];
                let by = |day: i64| list.iter().filter(|x| x.0 == b.id && x.1 < day).count();
                format!("{:<16}", format!("{} / {} / {}", by(90), by(365), by(days)))
            })
            .collect();
        println!("  {:<18} {}", b.name, row.join(""));
    }
    println!(
        "\nWithout training, {CHEAT_DAYS} days of the same minutes; an honest {} earns {honest:.0} steps besides Regular",
        PLAYERS[1].name
    );
    for (i, (how, steps)) in CHEATS.iter().zip(&cheats).enumerate() {
        let n = steps.iter().filter(|x| x.0 != "regular").count() as f64;
        println!("  {how:<40} {n:>3.0} steps, {:.0}%  {:.1} XP a minute", 100.0 * n / honest.max(1.0), cheat_paces[i]);
        // Solving puzzles is training, for XP as for steps: throwing a rating
        // away must not pay more than solving without it.
        let most = if i == SANDBAGGER { cheat_paces[SOLVER] } else { paces[1] };
        if i != SOLVER && cheat_paces[i] > most {
            failed.push(format!("{how} earns {:.1} XP a minute, not {most:.1} at most", cheat_paces[i]));
        }
        if i == SOLVER {
            let thrown = cheats[SANDBAGGER].iter().filter(|x| x.0 != "regular").count() as f64;
            if thrown > n {
                failed.push(format!("throwing a rating away pays: {thrown:.0} steps, not {n:.0}"));
            }
        } else if i != SANDBAGGER && n > FARMED * honest {
            failed.push(format!("{how}: {n:.0} steps, more than {:.0}% of an honest player's", 100.0 * FARMED));
        }
    }
    if failed.is_empty() {
        println!("\nEvery gate passed.");
        Ok(())
    } else {
        Err(format!("gate failed: {}", failed.join("; ")))
    }
}
