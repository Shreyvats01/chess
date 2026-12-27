//! `coach-tools simulate-program`: what a plan of some weeks is worth, and
//! whether what it says at the end is true.
//!
//! Learners with two planted weaknesses go through the real coach, day by
//! day, once with a plan and once without, with the same games on the same
//! days. How practice helps is assumed ([`Learning`]); everything else is
//! what the app does. The gates:
//!
//! - **CE3** with a plan at least as few points are lost overall, and at
//!   least 10% fewer to what the plan is about.
//! - **CE4** whoever misses days never gets a bigger week for it, and the
//!   main goal keeps its place.
//! - **CE5** players who do not change are told of a clear change for at
//!   most one goal in ten, though each goal was picked at its worst.

use std::collections::BTreeMap;

use coach_core::{
    coach::{Coach, DrillKind, DrillResult, GameDigest, Level, MoveFact, PlanView, TaskView},
    mistakes,
    program::{self, Intake, TaskKind, Verdict, WANTS, Want},
    util::{Clock, DAY_MS, Rng},
};

use crate::{
    Args,
    badge_sim::{Job, parallel},
    habit_sim::{Learner, Learning, Library, library, many, moment, pack_or_synthetic},
};

/// A Monday at noon, seven weeks after the first games.
const START: i64 = 51;
/// Monday to Friday.
const WORKDAYS: u32 = 0b1_1111;
const LOSS: f64 = 0.25;
const CHANCES: u32 = 3;

fn at(day: i64) -> Clock {
    Clock::new(1_765_000_000_000 + day * DAY_MS, 0)
}

fn err(e: coach_core::Error) -> String {
    e.to_string()
}

/// A game with three chances, some careless moves besides, and an advantage
/// or trouble now and then.
fn game(
    id: String,
    day: i64,
    l: &Learner,
    lib: &Library,
    planted: &[usize; 2],
    rng: &mut Rng,
) -> Result<GameDigest, String> {
    let mut moments = Vec::new();
    for i in 0..CHANCES {
        // The planted ideas come up a little more.
        let m = if rng.f64() < 0.3 {
            planted[(rng.next_u64() % 2) as usize]
        } else {
            rng.range_i64(0, lib.len() as i64 - 1) as usize
        };
        let z = &lib[m].1[rng.range_i64(0, lib[m].1.len() as i64 - 1) as usize];
        let missed = rng.f64() < l.p_miss(m);
        moments.extend(moment(z, missed, 20 + 2 * i, if missed { "mistake" } else { "best" }, LOSS)?);
    }
    let endgame = rng.f64() < 0.4;
    for i in 0..3 {
        if rng.f64() < 0.35 {
            let list = &lib[rng.range_i64(0, lib.len() as i64 - 1) as usize].1;
            let z = &list[rng.range_i64(0, list.len() as i64 - 1) as usize];
            if let Some(mut m) = moment(z, true, 40 + 2 * i, "mistake", 0.1 + 0.2 * rng.f64())? {
                m.phase = if endgame {
                    "endgame"
                } else if rng.f64() < 0.3 {
                    "opening"
                } else {
                    "middlegame"
                }
                .into();
                m.clock_ms = Some(if rng.f64() < 0.3 { 12_000 } else { 200_000 });
                moments.push(m);
            }
        }
    }
    let (won, lost) = (rng.f64() < 0.5, rng.f64() < 0.5);
    let result = match (won, lost) {
        (true, false) => {
            if rng.f64() < 0.7 {
                1.0
            } else {
                0.0
            }
        }
        (false, true) => {
            if rng.f64() < 0.12 {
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
    Ok(GameDigest {
        id,
        side: "white".into(),
        result: Some(result),
        played_ms: Some(at(day).now_ms),
        plies: 70,
        base_ms: Some(600_000),
        moments,
        moves: (0..23)
            .map(|i| MoveFact {
                ply: 21 + 2 * i,
                fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1".into(),
                ep_before: if won && i == 10 {
                    0.9
                } else if lost && i == 15 {
                    0.1
                } else {
                    0.5
                },
                ep_loss: if won && i == 10 && result < 1.0 { 0.4 } else { 0.0 },
                phase: if endgame && i > 14 { "endgame" } else { "middlegame" }.into(),
                ..MoveFact::default()
            })
            .collect(),
        ..GameDigest::default()
    })
}

struct Setup<'a> {
    pack: &'a std::path::Path,
    lib: &'a Library,
    seed: u64,
    weeks: u32,
    minutes: u32,
    how: Learning,
    want: Want,
    /// Games a day.
    games: f64,
    /// Share of the training days that is missed.
    misses: f64,
    /// Days of games after the plan.
    after: i64,
    plan: bool,
    /// Prints the sessions.
    show: bool,
}

/// What became of one learner.
#[derive(Default)]
struct Run {
    /// Expected points lost a game at the end: to everything, and to what
    /// the plan is about.
    lost: f64,
    goal: Option<f64>,
    /// Of all positions trained, those about the main goal.
    share: f64,
    /// The most any week asked for, as a share of the time chosen.
    load: f64,
    /// Minutes trained, as a share of the time chosen.
    trained: f64,
    /// Tasks of the weeks done, and all of them, by kind.
    tasks: Vec<(TaskKind, bool)>,
    /// What the plan says of each goal in the end.
    verdicts: Vec<(String, Verdict)>,
}

/// Minutes a week's tasks take, games beside the plan left out.
fn takes(tasks: &[TaskView], minutes: u32) -> f64 {
    let each = |t: &TaskView| match t.kind {
        TaskKind::Lesson => 6.0,
        TaskKind::Goal | TaskKind::Mixed | TaskKind::Check => 1.0,
        TaskKind::Endgames => 3.0,
        TaskKind::Playouts => 4.0,
        TaskKind::Games | TaskKind::Alone if minutes >= 20 => 25.0,
        _ => 0.0,
    };
    tasks.iter().map(|t| f64::from(t.target) * each(t)).sum()
}

/// What the plan says of its goals.
fn verdicts(v: &PlanView) -> Vec<(String, Verdict)> {
    v.goals
        .iter()
        .map(|g| {
            (
                g.id.split(':').take(if g.id.starts_with("habit") { 2 } else { 1 }).collect::<Vec<_>>().join(":"),
                g.verdict,
            )
        })
        .collect()
}

/// The idea a goal is about, if it is one the learner can train.
fn idea_of_goal(id: &str, lib: &Library) -> Option<usize> {
    let motif = id.strip_prefix("habit:missed:")?;
    lib.iter().position(|(m, _)| *m == motif)
}

/// `about`: the main goals the learner had with a plan, to measure the same
/// things without one.
fn go(s: &Setup<'_>, about: &[usize]) -> Result<(Run, Vec<usize>), String> {
    let mut rng = Rng::new(s.seed);
    let n = s.lib.len();
    let mut l = Learner {
        base: (0..n).map(|_| -0.6 + 0.3 * rng.normal()).collect(),
        gained: vec![0.0; n],
        today: vec![0; n],
        how: s.how,
    };
    let first = rng.range_i64(0, n as i64 - 1) as usize;
    let planted = [first, (first + 1 + rng.range_i64(0, n as i64 - 2) as usize) % n];
    for m in planted {
        l.base[m] = 1.2;
    }
    let index =
        |themes: &[String]| mistakes::motif_of(themes).and_then(|m| s.lib.iter().position(|(id, _)| *id == m.id));
    let mut coach = Coach::in_memory(s.seed).map_err(err)?;
    coach.set_packs(Some(s.pack), None).map_err(err)?;
    coach.set_level(Level::Casual, at(0)).map_err(err)?;
    // The games, and the days missed, are the same with and without a plan.
    let mut play = Rng::new(s.seed ^ 0xABCD);
    let mut skip = Rng::new(s.seed ^ 0x51C1);
    let mut owed = 0.0;
    let mut played = 0;
    let end = START + 7 * i64::from(s.weeks);
    let last = end - 14;
    let mut out = Run::default();
    let mut main = about.to_vec();
    let (mut lost, mut own, mut days) = (0.0, 0.0, 0.0);
    let (mut positions, mut on_goal, mut time) = (0u32, 0u32, 0.0);
    for day in 0..=end + s.after {
        let clock = at(day);
        if day == START && s.plan {
            let intake = Intake {
                want: s.want,
                days: WORKDAYS,
                minutes: s.minutes,
                weeks: s.weeks,
                event_day: (s.want == Want::Event).then(|| at(end).local_day()),
                cue: String::new(),
                remind_at: None,
                wish: None,
            };
            coach.start_plan(&intake, clock).map_err(err)?;
        }
        if s.plan && (START..end).contains(&day) && (day - START) % 7 == 0 {
            // From the second round on, the goal may be another.
            let v = coach.current_plan(clock).map_err(err)?.ok_or("no plan")?;
            let now = v.goals.iter().filter(|g| g.main && !g.over).filter_map(|g| idea_of_goal(&g.id, s.lib));
            main.extend(now.filter(|m| !main.contains(m)).collect::<Vec<_>>());
        }
        let trains = (START..end).contains(&day) && program::trains_on(WORKDAYS, clock.local_day());
        if trains && skip.f64() >= s.misses {
            let before = time;
            coach.quests(clock).map_err(err)?;
            let session = coach.start_session(if s.plan { None } else { Some(s.minutes) }, clock).map_err(err)?;
            while let Some(d) = coach.session_next(session.id, clock).map_err(err)? {
                time += match d.kind {
                    DrillKind::Game => 13.0,
                    DrillKind::Endgame => 3.0,
                    DrillKind::Playout => 4.0,
                    DrillKind::Concept | DrillKind::Example => 1.0,
                    DrillKind::Card => 0.8,
                    _ => 1.0,
                };
                if d.kind == DrillKind::Game {
                    // One of the day's games, played here.
                    coach.game_played(70, 780_000, clock).map_err(err)?;
                    continue;
                }
                // A position whose tags name no idea trains one all the same.
                let any = rng.range_i64(0, n as i64 - 1) as usize;
                let idea = d.puzzle.as_ref().map(|p| index(&p.themes).unwrap_or(any));
                let success = match (d.kind, idea) {
                    (DrillKind::Question, _) => rng.f64() < 0.7,
                    (_, Some(m)) => rng.f64() < 0.9 - 0.45 * l.p_miss(m),
                    _ => rng.f64() < 0.7,
                };
                match (d.kind, idea) {
                    (DrillKind::Question, Some(m)) => l.practise(m, 0.5),
                    (DrillKind::Puzzle | DrillKind::Card | DrillKind::Example | DrillKind::Moment, Some(m)) => {
                        l.practise(m, 1.0);
                        positions += 1;
                        on_goal += u32::from(main.contains(&m));
                    }
                    _ => {}
                }
                coach.record(&d.id, DrillResult { success, ms: 25_000, hints: 0 }, clock).map_err(err)?;
            }
            if s.show {
                let v = coach.session(session.id).map_err(err)?;
                let blocks: Vec<String> =
                    v.blocks.iter().map(|b| format!("{} {}/{}", b.title, b.done, b.count)).collect();
                println!("    day {:>2}: {:>4.1} min: {}", day - START, time - before, blocks.join(", "));
            }
        }
        owed += s.games;
        while owed >= 1.0 {
            owed -= 1.0;
            played += 1;
            let g = game(format!("g{played}"), day, &l, s.lib, &planted, &mut play)?;
            coach.ingest_game(&g, clock).map_err(err)?;
            // The first of a day is reviewed.
            if owed < s.games {
                coach.mark_reviewed(&g.id, clock).map_err(err)?;
            }
        }
        if day == end && s.plan {
            let v = coach.current_plan(clock).map_err(err)?.ok_or("no plan at its end")?;
            let chosen = f64::from(WORKDAYS.count_ones() * s.minutes);
            for w in &v.weeks {
                out.load = out.load.max(takes(&w.tasks, s.minutes) / chosen);
                out.tasks.extend(w.tasks.iter().map(|t| (t.kind, t.done)));
            }
            out.verdicts = verdicts(&v);
        }
        if (last..end).contains(&day) {
            let mean = (0..n).map(|m| l.p_miss(m)).sum::<f64>() / n as f64;
            let two = planted.iter().map(|m| l.p_miss(*m)).sum::<f64>() / 2.0;
            lost += f64::from(CHANCES) * LOSS * (0.7 * mean + 0.3 * two);
            for m in &main {
                let often = 0.7 / n as f64 + if planted.contains(m) { 0.15 } else { 0.0 };
                own += f64::from(CHANCES) * LOSS * often * l.p_miss(*m) / main.len() as f64;
            }
            days += 1.0;
        }
        l.sleep();
    }
    if s.plan && s.after > 0 {
        // The plan goes on being judged by the games played since.
        let clock = at(end + s.after);
        if let Some(v) = coach.current_plan(clock).map_err(err)? {
            out.verdicts = verdicts(&v);
        }
    }
    out.lost = lost / days;
    out.goal = (!main.is_empty()).then_some(own / days);
    out.share = f64::from(on_goal) / f64::from(positions.max(1));
    out.trained = time / (f64::from(s.weeks * WORKDAYS.count_ones() * s.minutes) * (1.0 - s.misses));
    Ok((out, main))
}

fn mean(v: impl Iterator<Item = f64>) -> f64 {
    let (n, sum) = v.fold((0.0, 0.0), |(n, s), x| (n + 1.0, s + x));
    if n == 0.0 { 0.0 } else { sum / n }
}

/// `coach-tools simulate-program [--learners N] [--only 3|4|5] [--pack P]`
/// or `--show SEED [--weeks N] [--minutes N]` for one learner's days.
pub fn simulate_program(args: &Args) -> Result<(), String> {
    let learners: u64 = args.num("learners", 24)?;
    let seed: u64 = args.num("seed", 5)?;
    let how = Learning {
        gain: args.num("gain", 0.04)?,
        half_life: args.num("half-life", 30.0)?,
        spill: args.num("spill", 0.05)?,
    };
    let (pack, dir) = pack_or_synthetic(args, seed)?;
    let mut rng = Rng::new(seed);
    let lib = many(&library(&pack, &mut rng)?, 400, &mut rng);
    let (pack, lib) = (pack.as_path(), &lib);
    let mut failed = Vec::new();
    let base = Setup {
        pack,
        lib,
        seed: 0,
        weeks: 4,
        minutes: 15,
        how,
        want: Want::Tactics,
        games: 1.0,
        misses: 0.0,
        after: 0,
        plan: true,
        show: false,
    };
    if args.flags.contains_key("show") {
        let s = Setup {
            seed: args.num("show", 1)?,
            weeks: args.num("weeks", 4)?,
            minutes: args.num("minutes", 15)?,
            show: true,
            ..base
        };
        let main = go(&s, &[])?.1;
        go(&Setup { plan: false, ..s }, &main)?;
        return Ok(());
    }

    // One of the three alone, for a closer look.
    let only: u32 = args.num("only", 0)?;
    let part = |ce: u32| only == 0 || only == ce;
    println!("CE3: the same learners with a plan and without, {learners} of each kind, at the end of the plan");
    println!(
        "{:<26} {:>30} {:>14} {:>8} {:>15} {:>14}",
        "", "points lost", "to the goal", "", "goal's share", "minutes used"
    );
    for (weeks, minutes) in [(4, 10), (4, 15), (4, 30), (8, 15)].into_iter().filter(|_| part(3)) {
        let jobs: Vec<Job<'_, (Run, Run)>> = (0..learners)
            .map(|i| -> Job<'_, (Run, Run)> {
                Box::new(move || {
                    let s = Setup { seed: seed * 1000 + i, weeks, minutes, ..base };
                    let (with, main) = go(&s, &[])?;
                    let (without, _) = go(&Setup { plan: false, ..s }, &main)?;
                    Ok((with, without))
                })
            })
            .collect();
        let runs = parallel(jobs)?;
        let (with, without) = (mean(runs.iter().map(|r| r.0.lost)), mean(runs.iter().map(|r| r.1.lost)));
        let goal = |f: fn(&(Run, Run)) -> Option<f64>| mean(runs.iter().filter_map(f));
        let (own, other) = (goal(|r| r.0.goal), goal(|r| r.1.goal));
        let less = 1.0 - own / other;
        let diffs: Vec<f64> = runs.iter().map(|r| r.0.lost - r.1.lost).collect();
        let d = mean(diffs.iter().copied());
        let error =
            (diffs.iter().map(|x| (x - d).powi(2)).sum::<f64>() / (diffs.len() as f64 - 1.0) / diffs.len() as f64)
                .sqrt();
        println!(
            "{:<26} {with:>6.3} / {without:.3} ({:+.1}% ± {:.1}) {own:>7.3} / {other:.3} {:>7} {:>6.0}% / {:.0}% {:>7.0}% / {:.0}%",
            format!("{weeks} weeks of 5 × {minutes} min"),
            100.0 * d / without,
            100.0 * error / without,
            format!("{:+.0}%", -100.0 * less),
            100.0 * mean(runs.iter().map(|r| r.0.share)),
            100.0 * mean(runs.iter().map(|r| r.1.share)),
            100.0 * mean(runs.iter().map(|r| r.0.trained)),
            100.0 * mean(runs.iter().map(|r| r.1.trained)),
        );
        // Small enough, or too small to tell from luck.
        if d > (0.01 * without).max(2.0 * error) {
            failed.push(format!(
                "{weeks} weeks of {minutes} minutes: {:.1}% more points lost with a plan",
                100.0 * (with / without - 1.0)
            ));
        }
        if less < 0.10 {
            failed.push(format!(
                "{weeks} weeks of {minutes} minutes: only {:.1}% fewer points lost to the goal",
                100.0 * less
            ));
        }
        let mut kinds: Vec<(TaskKind, u32, u32)> = Vec::new();
        for (k, done) in runs.iter().flat_map(|r| &r.0.tasks) {
            match kinds.iter_mut().find(|x| x.0 == *k) {
                Some(x) => (x.1, x.2) = (x.1 + u32::from(*done), x.2 + 1),
                None => kinds.push((*k, u32::from(*done), 1)),
            }
        }
        let list: Vec<String> =
            kinds.iter().map(|(k, d, n)| format!("{k:?} {:.0}%", 100.0 * f64::from(*d) / f64::from(*n))).collect();
        println!("  tasks done by whoever trains every day: {}", list.join(", "));
        for (k, d, n) in kinds {
            if f64::from(d) < 0.85 * f64::from(n) {
                failed.push(format!("{weeks} weeks of {minutes} minutes: {k:?} was done in {:.0}% of the weeks by someone who missed no day", 100.0 * f64::from(d) / f64::from(n)));
            }
        }
    }

    println!("\nCE4: missing days, 4 weeks of 5 × 20 min");
    let mut whole = 0.0;
    for misses in [0.0, 0.2, 0.4, 0.6].into_iter().filter(|_| part(4)) {
        let jobs: Vec<Job<'_, Run>> = (0..learners)
            .map(|i| -> Job<'_, Run> {
                Box::new(move || Ok(go(&Setup { seed: seed * 2000 + i, minutes: 20, misses, ..base }, &[])?.0))
            })
            .collect();
        let runs = parallel(jobs)?;
        let load = runs.iter().map(|r| r.load).fold(0.0, f64::max);
        let share = mean(runs.iter().map(|r| r.share));
        println!(
            "  {:.0}% missed: the biggest week asks for {:.0}% of the time chosen; {:.0}% of the positions are about the goal; {:.0}% of the days' minutes used",
            100.0 * misses,
            100.0 * load,
            100.0 * share,
            100.0 * mean(runs.iter().map(|r| r.trained))
        );
        if load > 1.1 {
            failed.push(format!(
                "a week asked for {:.0}% of the time chosen, with {:.0}% of the days missed",
                100.0 * load,
                100.0 * misses
            ));
        }
        if misses == 0.0 {
            whole = share;
        } else if share < 0.8 * whole {
            failed.push(format!(
                "the goal's share fell from {:.0}% to {:.0}% with {:.0}% of the days missed",
                100.0 * whole,
                100.0 * share,
                100.0 * misses
            ));
        }
    }

    println!("\nCE5: what the report says of the goals");
    println!("  {:<44} {:>7} {:>8} {:>8} {:>7}", "", "goals", "clear", "likely", "open");
    let still = Learning { gain: 0.0, half_life: 30.0, spill: 0.0 };
    for (name, how, games, after) in [
        ("no change, 3 games a week", still, 3.0 / 7.0, 0),
        ("no change, a game a day", still, 1.0, 0),
        ("no change, a game a day, 8 weeks later", still, 1.0, 56),
        ("no change, 3 games a day", still, 3.0, 0),
        ("learning, 3 games a week", base.how, 3.0 / 7.0, 0),
        ("learning, a game a day", base.how, 1.0, 0),
        ("learning, 3 games a day", base.how, 3.0, 0),
    ]
    .into_iter()
    .filter(|_| part(5))
    {
        let per_want = (learners / 2).max(4);
        let jobs: Vec<Job<'_, Run>> = (0..per_want * WANTS.len() as u64)
            .map(|i| -> Job<'_, Run> {
                let want = WANTS[(i % WANTS.len() as u64) as usize];
                Box::new(move || Ok(go(&Setup { seed: seed * 3000 + i, how, want, games, after, ..base }, &[])?.0))
            })
            .collect();
        let runs = parallel(jobs)?;
        let list: Vec<&(String, Verdict)> = runs.iter().flat_map(|r| &r.verdicts).collect();
        let all: Vec<Verdict> = list.iter().map(|v| v.1).collect();
        let share = |v: Verdict| all.iter().filter(|x| **x == v).count() as f64 / all.len().max(1) as f64;
        println!(
            "  {name:<44} {:>7} {:>7.0}% {:>7.0}% {:>6.0}%",
            all.len(),
            100.0 * share(Verdict::Clear),
            100.0 * share(Verdict::Likely),
            100.0 * share(Verdict::Open)
        );
        let mut kinds: BTreeMap<&str, (u32, u32)> = BTreeMap::new();
        for (kind, v) in list {
            let k = kinds.entry(kind).or_default();
            *k = (k.0 + u32::from(*v == Verdict::Clear), k.1 + 1);
        }
        println!(
            "      clear of each kind: {}",
            kinds.iter().map(|(k, (c, n))| format!("{k} {c}/{n}")).collect::<Vec<_>>().join(", ")
        );
        // One in ten, and no more over that than luck explains (one in twenty).
        let n = all.len().max(1) as f64;
        if how.gain == 0.0 && share(Verdict::Clear) > 0.10 + 1.645 * (0.10 * 0.90 / n).sqrt() {
            failed.push(format!("{name}: {:.0}% of the goals were called clear", 100.0 * share(Verdict::Clear)));
        }
    }
    if let Some(dir) = dir {
        let _ = std::fs::remove_dir_all(&dir);
    }
    if failed.is_empty() {
        println!("\nEvery gate passed.");
        Ok(())
    } else {
        Err(format!("gates failed:\n  {}", failed.join("\n  ")))
    }
}
