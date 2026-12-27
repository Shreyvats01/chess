//! coach-tools: offline tools for Hindsight's coach.
//!
//!   coach-tools build-core <puzzles.csv[.zst]> <out.sqlite> [--source NAME]
//!   coach-tools import <puzzles.csv[.zst]> <out.sqlite> [--quality core|large|complete] [--max N]
//!   coach-tools inspect <pack.sqlite> [--theme T] [--rating LO-HI] [--sample N]
//!   coach-tools eval-tagger <puzzles.csv[.zst]> [--limit N]
//!   coach-tools simulate-planner [--learners N] [--days N] [--seed N] [--forget X] [--tire X]
//!   coach-tools simulate-habits [--habits N] [--players N] [--games N] [--seed N]   are "fixed" and "came back" true?
//!   coach-tools eval-motifs <core.sqlite> [--positions N]   the mistake memory's ideas against Lichess's own tags
//!   coach-tools simulate-training [--learners N] [--days N] [--minutes N] [--pack P]   sessions with habits against without
//!   coach-tools simulate-program [--learners N] [--pack P]   what a plan of some weeks is worth, and whether its report is true
//!   coach-tools simulate-badges [--runs N] [--days N] [--pack P]   how long a player waits for a badge, and whether cheating pays
//!   coach-tools synth <out.csv> [--rows N] [--seed N]
//!   coach-tools bench-pack <pack.sqlite> [--queries N] [--budget-p95-ms MS]
//!   coach-tools probe <fen> [--json]         tablebase verdict and every move's value
//!   coach-tools bench-mind <maia3.onnx> [--threads N] [--runs N] [--budget-p50-ms MS] [--budget-batch-ms MS]
//!   coach-tools probe-codes <maia3.onnx> <puzzles.sqlite> [--positions N] [--k N] [--node NAME]
//!   coach-tools probe-concepts <maia3.onnx> <puzzles.sqlite> [--positions N]
//!   coach-tools compare-mind <reference.onnx> <candidate.onnx> [--tier ID] [--positions N] [--min-top1 F] [--max-kl F]
//!   coach-tools fingerprint <maia3.onnx> <games.pgn>... --player NAME   the rating that best explains their moves

mod badge_sim;
mod habit_sim;
mod mind_tools;
mod program_sim;

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::{Path, PathBuf},
    process::ExitCode,
    time::Instant,
};

use coach_core::{
    builder::{self, CoreOptions, FullOptions, Quality, SourceInfo},
    coach::{Coach, DrillKind, DrillResult, Level},
    glicko::Glicko,
    lichess,
    pack::{Pack, PuzzleFilter},
    skills,
    synth::{self, SynthOptions},
    tagger,
    util::{Clock, Rng},
};

struct Args {
    positional: Vec<String>,
    flags: HashMap<String, String>,
}

impl Args {
    fn parse(raw: impl Iterator<Item = String>) -> Self {
        let mut positional = Vec::new();
        let mut flags = HashMap::new();
        let mut raw = raw.peekable();
        while let Some(a) = raw.next() {
            if let Some(name) = a.strip_prefix("--") {
                let value = match raw.peek() {
                    Some(v) if !v.starts_with("--") => raw.next().unwrap_or_default(),
                    _ => "true".to_string(),
                };
                flags.insert(name.to_string(), value);
            } else {
                positional.push(a);
            }
        }
        Self { positional, flags }
    }

    fn path(&self, i: usize, what: &str) -> Result<PathBuf, String> {
        self.positional.get(i).map(PathBuf::from).ok_or_else(|| format!("missing {what}"))
    }

    fn num<T: std::str::FromStr>(&self, name: &str, default: T) -> Result<T, String> {
        match self.flags.get(name) {
            Some(v) => v.parse().map_err(|_| format!("--{name}: not a number: {v}")),
            None => Ok(default),
        }
    }
}

fn today() -> String {
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs()) as i64;
    let days = secs.div_euclid(86_400);
    // Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}")
}

fn source(args: &Args) -> SourceInfo {
    SourceInfo {
        name: args.flags.get("source").cloned().unwrap_or_else(|| "lichess_db_puzzle.csv.zst".into()),
        built_at: today(),
    }
}

fn build_core(args: &Args) -> Result<(), String> {
    let input = args.path(1, "input")?;
    let out = args.path(2, "output")?;
    let opts = CoreOptions {
        per_theme_band: args.num("per-theme-band", CoreOptions::default().per_theme_band)?,
        per_band: args.num("per-band", CoreOptions::default().per_band)?,
        ..CoreOptions::default()
    };
    let t = Instant::now();
    let r = builder::build_core(&input, &out, &opts, &source(args)).map_err(|e| e.to_string())?;
    let size = std::fs::metadata(&out).map_or(0, |m| m.len());
    println!(
        "rows {} · filtered {} · invalid {} (not UTF-8 {}) · written {} · {:.1} MB · {:.0}s",
        r.rows,
        r.filtered_out,
        r.invalid,
        r.not_utf8,
        r.written,
        size as f64 / 1e6,
        t.elapsed().as_secs_f64()
    );
    Ok(())
}

fn import(args: &Args) -> Result<(), String> {
    let input = args.path(1, "input")?;
    let out = args.path(2, "output")?;
    let quality = match args.flags.get("quality").map(String::as_str).unwrap_or("large") {
        "core" => Quality::CORE,
        "large" => Quality::LARGE,
        "complete" => Quality::COMPLETE,
        q => return Err(format!("unknown quality {q}")),
    };
    let max = args.flags.get("max").map(|v| v.parse::<u64>()).transpose().map_err(|e| e.to_string())?;
    let t = Instant::now();
    let r = builder::import_full(&input, &out, &FullOptions { quality, max_count: max }, &source(args), &mut |p| {
        if p.total_bytes > 0 {
            eprint!(
                "\r{:5.1}% · {} rows · {} kept",
                100.0 * p.bytes_read as f64 / p.total_bytes as f64,
                p.rows,
                p.written
            );
        }
        true
    })
    .map_err(|e| e.to_string())?;
    eprintln!();
    println!(
        "rows {} · kept {} · invalid {} (not UTF-8 {}) · {:.0}s",
        r.rows,
        r.written,
        r.invalid,
        r.not_utf8,
        t.elapsed().as_secs_f64()
    );
    Ok(())
}

fn inspect(args: &Args) -> Result<(), String> {
    let path = args.path(1, "pack")?;
    let pack = Pack::open(&path).map_err(|e| e.to_string())?;
    println!("{}: {} puzzles", path.display(), pack.count());
    for k in ["kind", "source", "built_at", "quality", "license"] {
        if let Some(v) = pack.meta(k) {
            println!("  {k}: {v}");
        }
    }
    if let Some((lo, hi)) = pack.rating_range() {
        println!("  ratings {lo}–{hi}");
    }
    let mut themes: Vec<_> = pack.theme_counts().iter().collect();
    themes.sort_by(|a, b| b.1.cmp(a.1));
    println!("  themes: {}", themes.iter().take(25).map(|(k, n)| format!("{k} {n}")).collect::<Vec<_>>().join(", "));

    let (lo, hi) = match args.flags.get("rating") {
        Some(r) => {
            let (a, b) = r.split_once('-').ok_or("--rating LO-HI")?;
            (a.parse().map_err(|_| "rating")?, b.parse().map_err(|_| "rating")?)
        }
        None => (1200, 1600),
    };
    let mut filter = PuzzleFilter::rating(lo, hi);
    if let Some(t) = args.flags.get("theme") {
        filter.any = vec![t.clone()];
    }
    let mut rng = Rng::new(1);
    for p in pack.sample(&filter, args.num("sample", 3)?, &HashSet::new(), &mut rng).map_err(|e| e.to_string())? {
        println!("  {} {} {} [{}] {}", p.id, p.rating, p.fen, p.themes.join(" "), p.moves.join(" "));
    }

    // Query speed, as the app uses it: a rating window and a skill's themes.
    let mut times = Vec::new();
    let seen: HashSet<String> = HashSet::new();
    for i in 0..200 {
        let s = &skills::SKILLS[i % skills::SKILLS.len()];
        let r = 600 + (i as i32 * 37) % 2000;
        let mut f = PuzzleFilter::rating(r - 60, r + 60);
        f.any = s.drill_any.iter().map(|t| t.to_string()).collect();
        f.all = s.drill_all.iter().map(|t| t.to_string()).collect();
        let t = Instant::now();
        let _ = pack.sample(&f, 1, &seen, &mut rng).map_err(|e| e.to_string())?;
        times.push(t.elapsed().as_secs_f64() * 1000.0);
    }
    times.sort_by(f64::total_cmp);
    println!(
        "  query: median {:.2} ms · p95 {:.2} ms · max {:.2} ms",
        times[times.len() / 2],
        times[times.len() * 95 / 100],
        times[times.len() - 1]
    );
    Ok(())
}

/// Tagger themes compared with Lichess's own tags.
fn eval_tagger(args: &Args) -> Result<(), String> {
    let input = args.path(1, "input")?;
    let limit: usize = args.num("limit", 20_000)?;
    let mut lines = builder::open_input(&input).map_err(|e| e.to_string())?.lines;
    let mut counts: BTreeMap<&'static str, (u32, u32, u32)> = BTreeMap::new(); // tp, fp, fn
    let mut n = 0usize;
    let mut buf = Vec::new();
    let t = Instant::now();
    let mut produced: HashSet<&'static str> = HashSet::new();
    let mut rows = Vec::new();
    while n < limit {
        let Some(line) = builder::next_line(&mut lines, &mut buf).map_err(|e| e.to_string())? else { break };
        let Some(Ok(Some(p))) = line.map(lichess::parse_line) else { continue };
        let Ok(tags) = tagger::tag_puzzle(&p) else { continue };
        produced.extend(tags.iter().copied());
        rows.push((p.themes, tags));
        n += 1;
    }
    for (truth, tags) in &rows {
        for theme in &produced {
            let said = tags.contains(theme);
            let is = truth.iter().any(|t| t == theme);
            let c = counts.entry(theme).or_default();
            match (said, is) {
                (true, true) => c.0 += 1,
                (true, false) => c.1 += 1,
                (false, true) => c.2 += 1,
                _ => {}
            }
        }
    }
    println!("{n} puzzles in {:.1}s\n", t.elapsed().as_secs_f64());
    println!("{:<20} {:>9} {:>9} {:>8}", "theme", "precision", "recall", "support");
    let mut sorted: Vec<_> = counts.into_iter().collect();
    sorted.sort_by_key(|(_, (tp, _, f))| std::cmp::Reverse(tp + f));
    for (theme, (tp, fp, f)) in sorted {
        let prec = if tp + fp > 0 { f64::from(tp) / f64::from(tp + fp) } else { 0.0 };
        let rec = if tp + f > 0 { f64::from(tp) / f64::from(tp + f) } else { 0.0 };
        println!("{theme:<20} {:>8.0}% {:>8.0}% {:>8}", prec * 100.0, rec * 100.0, tp + f);
    }
    Ok(())
}

/// One simulated learner's month with the coach.
struct SimRun {
    base: f64,
    weak: &'static str,
    weak_true: f64,
    estimated: f64,
    weak_rank: usize,
    focus_share: f64,
    /// Rated puzzles in focus and mixed blocks over the second half, and
    /// how many were solved.
    late: u32,
    late_solved: u32,
    knowledge: coach_core::knowledge::KnowledgeReport,
}

/// How a simulated learner's chance of solving departs from their skill:
/// log-odds lost per ln(1 + days since the skill was practised), and per
/// ten puzzles already done that day.
#[derive(Clone, Copy)]
struct Habits {
    forget: f64,
    tire: f64,
}

fn sim_learner(pack: &Path, seed: u64, l: u64, days: i64, habits: Habits, knowledge: bool) -> Result<SimRun, String> {
    let tactics: Vec<&'static str> = skills::SKILLS
        .iter()
        .filter(|s| s.group == skills::SkillGroup::Tactics && !s.evidence.is_empty())
        .map(|s| s.id)
        .collect();
    let mut rng = Rng::new(seed * 1000 + l);
    let base = 1000.0 + 800.0 * rng.f64();
    let weak = tactics[rng.range_i64(0, tactics.len() as i64 - 1) as usize];
    let truth: HashMap<&str, f64> =
        tactics.iter().map(|s| (*s, if *s == weak { base - 350.0 } else { base + 80.0 * rng.normal() })).collect();
    let mut coach = Coach::in_memory(seed + l).map_err(|e| e.to_string())?;
    coach.set_packs(Some(pack), None).map_err(|e| e.to_string())?;
    coach.set_level(Level::Casual, Clock::new(0, 0)).map_err(|e| e.to_string())?;
    coach.set_knowledge_enabled(knowledge).map_err(|e| e.to_string())?;
    let mut focus_weak = 0;
    let mut focus_total = 0;
    let (mut late, mut late_solved) = (0u32, 0u32);
    let mut practised: HashMap<&str, i64> = HashMap::new();
    for day in 0..days {
        let clock = Clock::new(1_765_000_000_000 + day * 86_400_000, 0);
        let s = coach.start_session(Some(15), clock).map_err(|e| e.to_string())?;
        for b in &s.blocks {
            if b.kind == coach_core::planner::BlockKind::Focus {
                focus_total += 1;
                if b.skill_name.as_deref() == skills::skill(weak).map(|d| d.name) {
                    focus_weak += 1;
                }
            }
        }
        let mut today = 0u32;
        while let Some(d) = coach.session_next(s.id, clock).map_err(|e| e.to_string())? {
            let success = match (&d.kind, &d.puzzle) {
                (DrillKind::Puzzle | DrillKind::Card | DrillKind::Example, Some(p)) => {
                    let defs = skills::skills_for_themes(p.themes.iter().map(String::as_str));
                    let strength = defs.iter().filter_map(|s| truth.get(s.id)).copied().fold(f64::INFINITY, f64::min);
                    let strength = if strength.is_finite() { strength } else { base };
                    let idle =
                        defs.iter().filter_map(|s| practised.get(s.id)).map(|&d| (day - d) as f64).fold(30.0, f64::min);
                    let p_win = Glicko::new(strength, 50.0).expected(f64::from(p.rating), 50.0).clamp(1e-6, 1.0 - 1e-6);
                    let logit = (p_win / (1.0 - p_win)).ln()
                        - habits.forget * (1.0 + idle).ln()
                        - habits.tire * f64::from(today) / 10.0;
                    for s in &defs {
                        practised.insert(s.id, day);
                    }
                    today += 1;
                    let solved = rng.f64() < 1.0 / (1.0 + (-logit).exp());
                    if day >= days / 2
                        && d.kind == DrillKind::Puzzle
                        && matches!(
                            d.block,
                            Some(coach_core::planner::BlockKind::Focus | coach_core::planner::BlockKind::Mix)
                        )
                    {
                        late += 1;
                        late_solved += u32::from(solved);
                    }
                    solved
                }
                _ => true,
            };
            coach.record(&d.id, DrillResult { success, ms: 25_000, hints: 0 }, clock).map_err(|e| e.to_string())?;
        }
    }
    let clock = Clock::new(1_765_000_000_000 + days * 86_400_000, 0);
    let progress = coach.progress(clock).map_err(|e| e.to_string())?;
    let mut est: Vec<(&str, f64)> = progress
        .skills
        .iter()
        .filter(|s| tactics.contains(&s.id.as_str()))
        .map(|s| (tactics.iter().copied().find(|t| *t == s.id).unwrap_or(""), s.rating))
        .collect();
    est.sort_by(|a, b| a.1.total_cmp(&b.1));
    Ok(SimRun {
        base,
        weak,
        weak_true: truth[weak],
        estimated: progress.rating,
        weak_rank: est.iter().position(|(s, _)| *s == weak).unwrap_or(99),
        focus_share: if focus_total > 0 { f64::from(focus_weak) / f64::from(focus_total) } else { 0.0 },
        late,
        late_solved,
        knowledge: progress.knowledge,
    })
}

/// Synthetic learners with hidden strengths train with the coach for a
/// number of days. Checks that the coach finds their weak skills, spends
/// time on them, and that its estimates converge. With `--forget` or
/// `--tire`, the learners also forget skills they leave and tire over a
/// day's puzzles; each then trains twice, with the knowledge memory and
/// without, to see whether it keeps puzzles nearer the planner's target.
fn simulate_planner(args: &Args) -> Result<(), String> {
    let learners: u64 = args.num("learners", 6)?;
    let days: i64 = args.num("days", 30)?;
    let seed: u64 = args.num("seed", 7)?;
    let habits = Habits { forget: args.num("forget", 0.0)?, tire: args.num("tire", 0.0)? };
    let dir = std::env::temp_dir().join(format!("coach-sim-{}", std::process::id()));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let csv = dir.join("synth.csv");
    std::fs::write(&csv, synth::rows(&SynthOptions { rows: 40_000, seed, invalid_share: 0.0 }))
        .map_err(|e| e.to_string())?;
    let pack = dir.join("core.sqlite");
    let opts =
        CoreOptions { quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 }, ..CoreOptions::default() };
    builder::build_core(&csv, &pack, &opts, &SourceInfo::default()).map_err(|e| e.to_string())?;

    let tactics =
        skills::SKILLS.iter().filter(|s| s.group == skills::SkillGroup::Tactics && !s.evidence.is_empty()).count();
    let mut found_weak = 0;
    let mut weak_focus_share = 0.0;
    let mut errors = Vec::new();
    let (mut active, mut gap_with, mut gap_without) = (0, 0.0, 0.0);
    let target = coach_core::planner::TARGET;
    let rate = |r: &SimRun| f64::from(r.late_solved) / f64::from(r.late.max(1));
    for l in 0..learners {
        let run = sim_learner(&pack, seed, l, days, habits, true)?;
        if run.weak_rank < 3 {
            found_weak += 1;
        }
        weak_focus_share += run.focus_share;
        errors.push((run.estimated - run.base).abs());
        println!(
            "learner {l}: base {:.0}, weak {} (true {:.0}) · estimated overall {:.0} · weak ranked #{} · focus on it {:.0}%",
            run.base,
            run.weak,
            run.weak_true,
            run.estimated,
            run.weak_rank + 1,
            run.focus_share * 100.0
        );
        let k = &run.knowledge;
        let without = sim_learner(&pack, seed, l, days, habits, false)?;
        active += usize::from(k.active);
        gap_with += (rate(&run) - target).abs();
        gap_without += (rate(&without) - target).abs();
        println!(
            "  knowledge memory: {} predictions, log-loss {:.3} against the ratings' {:.3}, {} · solved {:.0}% of {} late puzzles (without it {:.0}% of {}) · a week away {:+.0} points, 20th puzzle of a day {:+.0}",
            k.predictions,
            k.loss,
            k.base_loss,
            if k.active { "in use" } else { "off" },
            rate(&run) * 100.0,
            run.late,
            rate(&without) * 100.0,
            without.late,
            k.week_away * 100.0,
            k.twentieth_today * 100.0
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
    println!(
        "\nweak skill in bottom 3: {found_weak}/{learners} · mean focus share {:.0}% (uniform would be {:.0}%) · mean overall error {:.0}",
        100.0 * weak_focus_share / learners as f64,
        100.0 / tactics as f64,
        errors.iter().sum::<f64>() / errors.len() as f64
    );
    println!(
        "knowledge memory in use for {active}/{learners} · late success rate off the {:.0}% target by {:.1} points with it, {:.1} without",
        target * 100.0,
        100.0 * gap_with / learners as f64,
        100.0 * gap_without / learners as f64
    );
    Ok(())
}

fn synth_csv(args: &Args) -> Result<(), String> {
    let out = args.path(1, "output")?;
    let rows = args.num("rows", 5000)?;
    let seed = args.num("seed", 1)?;
    std::fs::write(&out, synth::rows(&SynthOptions { rows, seed, invalid_share: 0.0 })).map_err(|e| e.to_string())?;
    println!("wrote {rows} synthetic rows to {}", out.display());
    Ok(())
}

/// Times what the trainer asks a pack for: opening it, sampling puzzles
/// (by rating, by theme, by two themes) and lesson examples. Fails when the
/// 95th percentile of any query kind is over the budget.
fn bench_pack(args: &Args) -> Result<(), String> {
    let path = args.path(1, "pack")?;
    let queries: usize = args.num("queries", 300)?;
    let budget_ms: f64 = args.num("budget-p95-ms", 20.0)?;
    let t = Instant::now();
    let pack = Pack::open(&path).map_err(|e| e.to_string())?;
    let open_ms = t.elapsed().as_secs_f64() * 1e3;
    let size = std::fs::metadata(&path).map_or(0, |m| m.len());
    println!("{}: {} puzzles · {:.1} MB · opened in {open_ms:.1} ms", path.display(), pack.count(), size as f64 / 1e6);

    let mut themes: Vec<(String, u64)> = pack.theme_counts().iter().map(|(k, n)| (k.clone(), *n)).collect();
    themes.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    let themes: Vec<String> = themes.into_iter().filter(|(_, n)| *n > 0).take(30).map(|(k, _)| k).collect();
    if themes.is_empty() {
        return Err("the pack has no themes".into());
    }
    let mut rng = Rng::new(7);
    let none = HashSet::new();
    let mut times: BTreeMap<&str, Vec<f64>> = BTreeMap::new();
    let mut found = 0usize;
    for i in 0..queries {
        let centre = rng.range_i64(700, 2300) as i32;
        let mut filter = PuzzleFilter::rating(centre - 150, centre + 150);
        let pick = |rng: &mut Rng| themes[rng.range_i64(0, themes.len() as i64 - 1) as usize].clone();
        let kind = match i % 4 {
            0 => "rating",
            1 => {
                filter.any = vec![pick(&mut rng)];
                "one theme"
            }
            2 => {
                filter.all = vec![pick(&mut rng), pick(&mut rng)];
                "two themes"
            }
            _ => {
                filter.any = vec![pick(&mut rng)];
                "examples"
            }
        };
        let t = Instant::now();
        let n = if kind == "examples" {
            pack.examples(&filter, 3).map_err(|e| e.to_string())?.len()
        } else {
            pack.sample(&filter, 8, &none, &mut rng).map_err(|e| e.to_string())?.len()
        };
        times.entry(kind).or_default().push(t.elapsed().as_secs_f64() * 1e3);
        found += n;
    }
    let mut over = Vec::new();
    for (kind, mut ms) in times {
        ms.sort_by(f64::total_cmp);
        let at = |q: f64| ms[((ms.len() - 1) as f64 * q).round() as usize];
        let p95 = at(0.95);
        println!(
            "  {kind:<10} n {:>4} · p50 {:>6.2} ms · p95 {:>6.2} ms · max {:>6.2} ms",
            ms.len(),
            at(0.5),
            p95,
            at(1.0)
        );
        if p95 > budget_ms {
            over.push(format!("{kind} p95 {p95:.1} ms"));
        }
    }
    println!("  {found} puzzles returned · peak RSS {}", peak_rss().unwrap_or_else(|| "unknown".into()));
    if over.is_empty() { Ok(()) } else { Err(format!("over the {budget_ms} ms budget: {}", over.join(", "))) }
}

/// Prints the tablebase verdict for a position, and each move's.
fn probe(args: &Args) -> Result<(), String> {
    // `--json` before the FEN takes its first field as the flag's value.
    let json = args.flags.get("json");
    let mut parts: Vec<&str> = json.filter(|v| *v != "true").map(String::as_str).into_iter().collect();
    parts.extend(args.positional.iter().skip(1).map(String::as_str));
    let fen = Some(parts.join(" ")).filter(|f| !f.is_empty()).ok_or("probe <fen> [--json]")?;
    let t = Instant::now();
    let Some(p) = coach_core::tablebase::probe(&fen).map_err(|e| e.to_string())? else {
        return Err("not a king and queen, rook or pawn against king position".into());
    };
    if json.is_some() {
        println!("{}", serde_json::to_string(&p).map_err(|e| e.to_string())?);
        return Ok(());
    }
    let plies = |p: Option<u32>| p.map_or(String::new(), |n| format!(" in {n} plies"));
    println!(
        "{:?}: {:?}{} for the side to move ({:.0} ms)",
        p.ending,
        p.outcome,
        plies(p.plies),
        t.elapsed().as_secs_f64() * 1e3
    );
    for m in &p.moves {
        println!("  {:<6} {:?}{}", m.uci, m.outcome, plies(m.plies));
    }
    Ok(())
}

/// Peak resident memory of this process (Linux only).
fn peak_rss() -> Option<String> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let line = status.lines().find(|l| l.starts_with("VmHWM:"))?;
    let kb: f64 = line.split_whitespace().nth(1)?.parse().ok()?;
    Some(format!("{:.1} MB", kb / 1024.0))
}

fn usage() -> &'static str {
    "usage: coach-tools <build-core|import|inspect|eval-tagger|simulate-planner|simulate-habits|simulate-training|simulate-program|simulate-badges|eval-motifs|synth|bench-pack|probe|bench-mind|fingerprint|compare-mind|probe-codes|probe-concepts> …\n\
     see the comment at the top of coach_tools/src/main.rs"
}

fn main() -> ExitCode {
    let args = Args::parse(std::env::args().skip(1));
    let result = match args.positional.first().map(String::as_str) {
        Some("build-core") => build_core(&args),
        Some("import") => import(&args),
        Some("inspect") => inspect(&args),
        Some("eval-tagger") => eval_tagger(&args),
        Some("simulate-planner") => simulate_planner(&args),
        Some("simulate-habits") => habit_sim::simulate_habits(&args),
        Some("eval-motifs") => habit_sim::eval_motifs(&args),
        Some("simulate-training") => habit_sim::simulate_training(&args),
        Some("simulate-program") => program_sim::simulate_program(&args),
        Some("simulate-badges") => badge_sim::simulate_badges(&args),
        Some("synth") => synth_csv(&args),
        Some("bench-pack") => bench_pack(&args),
        Some("probe") => probe(&args),
        Some("bench-mind") => mind_tools::bench_mind(&args),
        Some("fingerprint") => mind_tools::fingerprint(&args),
        Some("compare-mind") => mind_tools::compare_mind(&args),
        Some("probe-codes") => mind_tools::probe_codes(&args),
        Some("probe-concepts") => mind_tools::probe_concepts(&args),
        _ => Err(usage().to_string()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            let _ = Path::new("");
            ExitCode::FAILURE
        }
    }
}
