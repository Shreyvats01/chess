//! coach-tools: offline tools for Hindsight's coach.
//!
//!   coach-tools build-core <puzzles.csv[.zst]> <out.sqlite> [--source NAME]
//!   coach-tools import <puzzles.csv[.zst]> <out.sqlite> [--quality core|large|complete] [--max N]
//!   coach-tools inspect <pack.sqlite> [--theme T] [--rating LO-HI] [--sample N]
//!   coach-tools eval-tagger <puzzles.csv[.zst]> [--limit N]
//!   coach-tools simulate-planner [--learners N] [--days N] [--seed N]
//!   coach-tools synth <out.csv> [--rows N] [--seed N]

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    io::BufRead,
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
        "rows {} · filtered {} · invalid {} · written {} · {:.1} MB · {:.0}s",
        r.rows,
        r.filtered_out,
        r.invalid,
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
            eprint!("\r{:5.1}% · {} rows · {} kept", 100.0 * p.bytes_read as f64 / p.total_bytes as f64, p.rows, p.written);
        }
        true
    })
    .map_err(|e| e.to_string())?;
    eprintln!();
    println!("rows {} · kept {} · invalid {} · {:.0}s", r.rows, r.written, r.invalid, t.elapsed().as_secs_f64());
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
    let mut line = String::new();
    let t = Instant::now();
    let mut produced: HashSet<&'static str> = HashSet::new();
    let mut rows = Vec::new();
    while n < limit {
        line.clear();
        if lines.read_line(&mut line).map_err(|e| e.to_string())? == 0 {
            break;
        }
        let Ok(Some(p)) = lichess::parse_line(&line) else { continue };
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

/// Synthetic learners with hidden strengths train with the coach for a
/// number of days. Checks that the coach finds their weak skills, spends
/// time on them, and that its estimates converge.
fn simulate_planner(args: &Args) -> Result<(), String> {
    let learners: u64 = args.num("learners", 6)?;
    let days: i64 = args.num("days", 30)?;
    let seed: u64 = args.num("seed", 7)?;
    let dir = std::env::temp_dir().join(format!("coach-sim-{}", std::process::id()));
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let csv = dir.join("synth.csv");
    std::fs::write(&csv, synth::rows(&SynthOptions { rows: 40_000, seed, invalid_share: 0.0 })).map_err(|e| e.to_string())?;
    let pack = dir.join("core.sqlite");
    let opts = CoreOptions { quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 }, ..CoreOptions::default() };
    builder::build_core(&csv, &pack, &opts, &SourceInfo::default()).map_err(|e| e.to_string())?;

    let tactics: Vec<&str> = skills::SKILLS
        .iter()
        .filter(|s| s.group == skills::SkillGroup::Tactics && !s.evidence.is_empty())
        .map(|s| s.id)
        .collect();
    let mut found_weak = 0;
    let mut weak_focus_share = 0.0;
    let mut errors = Vec::new();
    for l in 0..learners {
        let mut rng = Rng::new(seed * 1000 + l);
        let base = 1000.0 + 800.0 * rng.f64();
        let weak = tactics[rng.range_i64(0, tactics.len() as i64 - 1) as usize];
        let truth: HashMap<&str, f64> = tactics
            .iter()
            .map(|s| (*s, if *s == weak { base - 350.0 } else { base + 80.0 * rng.normal() }))
            .collect();
        let mut coach = Coach::in_memory(seed + l).map_err(|e| e.to_string())?;
        coach.set_packs(Some(&pack), None).map_err(|e| e.to_string())?;
        coach.set_level(Level::Casual, Clock::new(0, 0)).map_err(|e| e.to_string())?;
        let mut focus_weak = 0;
        let mut focus_total = 0;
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
            while let Some(d) = coach.session_next(s.id, clock).map_err(|e| e.to_string())? {
                let success = match (&d.kind, &d.puzzle) {
                    (DrillKind::Puzzle | DrillKind::Card | DrillKind::Example, Some(p)) => {
                        let strength = skills::skills_for_themes(p.themes.iter().map(String::as_str))
                            .iter()
                            .filter_map(|s| truth.get(s.id))
                            .copied()
                            .fold(f64::INFINITY, f64::min);
                        let strength = if strength.is_finite() { strength } else { base };
                        let p_win = Glicko::new(strength, 50.0).expected(f64::from(p.rating), 50.0);
                        rng.f64() < p_win
                    }
                    _ => true,
                };
                coach
                    .record(&d.id, DrillResult { success, ms: 25_000, hints: 0 }, clock)
                    .map_err(|e| e.to_string())?;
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
        let rank = est.iter().position(|(s, _)| *s == weak).unwrap_or(99);
        if rank < 3 {
            found_weak += 1;
        }
        let share = if focus_total > 0 { f64::from(focus_weak) / f64::from(focus_total) } else { 0.0 };
        weak_focus_share += share;
        errors.push((progress.rating - base).abs());
        println!(
            "learner {l}: base {base:.0}, weak {weak} (true {:.0}) · estimated overall {:.0} · weak ranked #{} · focus on it {:.0}%",
            truth[weak],
            progress.rating,
            rank + 1,
            share * 100.0
        );
    }
    let _ = std::fs::remove_dir_all(&dir);
    println!(
        "\nweak skill in bottom 3: {found_weak}/{learners} · mean focus share {:.0}% (uniform would be {:.0}%) · mean overall error {:.0}",
        100.0 * weak_focus_share / learners as f64,
        100.0 / tactics.len() as f64,
        errors.iter().sum::<f64>() / errors.len() as f64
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

fn usage() -> &'static str {
    "usage: coach-tools <build-core|import|inspect|eval-tagger|simulate-planner|synth> …\n\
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
        Some("synth") => synth_csv(&args),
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
