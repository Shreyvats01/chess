//! The Mind's offline tools: `bench-mind` and `fingerprint`.

use std::{path::Path, time::Instant};

use mind::{
    HumanModel, Maia, Query,
    fingerprint::{self, Phase, Sample},
    tiers,
};
use shakmaty::{Chess, Color, Position, san::San};

use crate::{Args, peak_rss};

fn load(path: &Path, threads: usize) -> Result<Maia, String> {
    load_as(path, threads, None)
}

/// Loads a published file, or with `tier` any other export of that network
/// (an fp32 original, a quantised copy) for comparison.
fn load_as(path: &Path, threads: usize, tier: Option<&str>) -> Result<Maia, String> {
    let tier = match tiers::identify(path) {
        Ok(t) => t,
        Err(e) => match tier {
            Some(id) => tiers::by_id(id).ok_or_else(|| format!("unknown tier {id}"))?,
            None => return Err(format!("{e} (name its network with --tier maia3-5m or maia3-23m)")),
        },
    };
    let t = Instant::now();
    let maia = Maia::load(path, tier, threads).map_err(|e| e.to_string())?;
    println!(
        "{} ({}, {:.1}M parameters): loaded in {:.0} ms, {threads} thread(s)",
        tier.id,
        tier.name,
        f64::from(tier.params) / 1e6,
        t.elapsed().as_secs_f64() * 1e3
    );
    Ok(maia)
}

fn pct(sorted: &[f64], q: f64) -> f64 {
    sorted[((sorted.len() - 1) as f64 * q).round() as usize]
}

/// Latency of one position and of batches of eight, on positions from real
/// games, with optional budgets that fail the run.
pub fn bench_mind(args: &Args) -> Result<(), String> {
    let path = args.path(1, "model file")?;
    let threads: usize = args.num("threads", 2)?;
    let runs: usize = args.num("runs", 60)?;
    let budget_single: f64 = args.num("budget-p50-ms", f64::INFINITY)?;
    let budget_batch: f64 = args.num("budget-batch-ms", f64::INFINITY)?;
    let maia = load_as(&path, threads, args.flags.get("tier").map(String::as_str))?;
    let mut positions = vec![Chess::default()];
    let mut p = Chess::default();
    for san in "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6 O-O Be7 Re1 b5 Bb3 d6 c3 O-O h3 Nb8 d4 Nbd7".split(' ') {
        let m = san.parse::<San>().map_err(|e| e.to_string())?.to_move(&p).map_err(|e| e.to_string())?;
        p.play_unchecked(m);
        positions.push(p.clone());
    }
    let q = |i: usize| Query { position: &positions[i % positions.len()], elo_self: 1500.0, elo_oppo: 1500.0 };
    maia.predict(&[q(0)]).map_err(|e| e.to_string())?;
    let mut single = Vec::with_capacity(runs);
    let mut batch = Vec::with_capacity(runs);
    for i in 0..runs {
        let t = Instant::now();
        maia.predict(&[q(i)]).map_err(|e| e.to_string())?;
        single.push(t.elapsed().as_secs_f64() * 1e3);
        let qs: Vec<Query<'_>> = (0..8).map(|k| q(i + k)).collect();
        let t = Instant::now();
        maia.predict(&qs).map_err(|e| e.to_string())?;
        batch.push(t.elapsed().as_secs_f64() * 1e3 / 8.0);
    }
    single.sort_by(f64::total_cmp);
    batch.sort_by(f64::total_cmp);
    println!("one position:        p50 {:.1} ms · p90 {:.1} ms", pct(&single, 0.5), pct(&single, 0.9));
    println!("batches of 8:        p50 {:.1} ms a position · p90 {:.1} ms", pct(&batch, 0.5), pct(&batch, 0.9));
    if let Some(rss) = peak_rss() {
        println!("peak memory:         {rss}");
    }
    let mut over = Vec::new();
    if pct(&single, 0.5) > budget_single {
        over.push(format!("one position p50 {:.1} ms > {budget_single} ms", pct(&single, 0.5)));
    }
    if pct(&batch, 0.5) > budget_batch {
        over.push(format!("batch p50 {:.1} ms > {budget_batch} ms", pct(&batch, 0.5)));
    }
    if over.is_empty() { Ok(()) } else { Err(format!("over budget: {}", over.join("; "))) }
}

/// Movetext of each game in a PGN file, with the tags we need.
struct Game {
    white: String,
    black: String,
    sans: Vec<String>,
}

fn read_pgn(text: &str) -> Vec<Game> {
    let mut games = Vec::new();
    let mut cur = Game { white: String::new(), black: String::new(), sans: Vec::new() };
    let mut movetext = String::new();
    let flush = |cur: &mut Game, movetext: &mut String, games: &mut Vec<Game>| {
        if !movetext.trim().is_empty() {
            cur.sans = tokens(movetext);
            games.push(std::mem::replace(cur, Game { white: String::new(), black: String::new(), sans: Vec::new() }));
        }
        movetext.clear();
    };
    for line in text.lines() {
        let line = line.trim();
        if let Some(tag) = line.strip_prefix('[') {
            if !movetext.trim().is_empty() {
                flush(&mut cur, &mut movetext, &mut games);
            }
            let mut parts = tag.splitn(2, ' ');
            let (name, value) =
                (parts.next().unwrap_or(""), parts.next().unwrap_or("").trim_end_matches(']').trim_matches('"'));
            match name {
                "White" => cur.white = value.to_string(),
                "Black" => cur.black = value.to_string(),
                _ => {}
            }
        } else {
            movetext.push_str(line);
            movetext.push(' ');
        }
    }
    flush(&mut cur, &mut movetext, &mut games);
    games
}

/// SAN tokens of the main line: comments, variations, NAGs, move numbers and
/// the result are dropped.
fn tokens(movetext: &str) -> Vec<String> {
    let (mut depth, mut comment) = (0usize, false);
    let mut clean = String::new();
    for c in movetext.chars() {
        match c {
            '{' if depth == 0 => comment = true,
            '}' => comment = false,
            '(' if !comment => depth += 1,
            ')' if !comment => depth = depth.saturating_sub(1),
            _ if comment || depth > 0 => {}
            _ => clean.push(c),
        }
    }
    clean
        .split_whitespace()
        .filter(|t| !["1-0", "0-1", "1/2-1/2", "*"].contains(t))
        .map(|t| t.trim_start_matches(|c: char| c.is_ascii_digit() || c == '.'))
        .filter(|t| !t.is_empty() && !t.starts_with('$'))
        .map(|t| t.trim_end_matches(['!', '?']).to_string())
        .collect()
}

fn phase(pos: &Chess, ply: usize) -> Phase {
    if ply < 24 {
        return Phase::Opening;
    }
    let b = pos.board();
    let material = 3 * (b.knights() | b.bishops()).count() + 5 * b.rooks().count() + 9 * b.queens().count();
    if material <= 26 { Phase::Endgame } else { Phase::Middlegame }
}

/// The rating fingerprint of one player's moves in PGN files.
pub fn fingerprint(args: &Args) -> Result<(), String> {
    let model = args.path(1, "model file")?;
    let player = args.flags.get("player").ok_or("--player NAME is required")?.to_lowercase();
    let maia = load(&model, args.num("threads", 2)?)?;
    let mut samples = Vec::new();
    for file in args.positional.iter().skip(2) {
        let text = std::fs::read_to_string(file).map_err(|e| format!("{file}: {e}"))?;
        for g in read_pgn(&text) {
            let side = if g.white.to_lowercase().contains(&player) {
                Color::White
            } else if g.black.to_lowercase().contains(&player) {
                Color::Black
            } else {
                continue;
            };
            let mut pos = Chess::default();
            for (ply, san) in g.sans.iter().enumerate() {
                let m = san
                    .parse::<San>()
                    .ok()
                    .and_then(|s| s.to_move(&pos).ok())
                    .ok_or_else(|| format!("{file}: cannot play {san} at ply {}", ply + 1))?;
                if pos.turn() == side && pos.legal_moves().len() > 1 {
                    samples.push(Sample {
                        position: pos.clone(),
                        played: m,
                        phase: phase(&pos, ply),
                        low_clock: false,
                    });
                }
                pos.play_unchecked(m);
            }
        }
    }
    if samples.is_empty() {
        return Err(format!("no moves by a player matching {player:?}"));
    }
    let t = Instant::now();
    let f = fingerprint::fit(&maia, maia.tier().id, &samples, &mut |_| true).map_err(|e| e.to_string())?;
    println!("{} moves in {:.1} s", f.moves, t.elapsed().as_secs_f64());
    print!("{:<12}{:>6}", "group", "moves");
    for a in fingerprint::ANCHORS {
        print!("{a:>7}");
    }
    println!("   fit (95%)          top-1");
    for e in &f.groups {
        print!("{:<12}{:>6}", format!("{:?}", e.group).to_lowercase(), e.moves);
        for l in &e.loglik {
            print!("{l:>7.2}");
        }
        match (e.rating, e.low, e.high) {
            (Some(r), Some(lo), Some(hi)) => println!("   {r:>5} ({lo}–{hi})   {:>5.0}%", e.top1 * 100.0),
            _ => println!("   too few moves (need {})", fingerprint::MIN_MOVES),
        }
    }
    Ok(())
}

/// How closely `candidate` reproduces `reference` (another export of the same
/// network): on positions from games the reference plays against itself at
/// random ratings, the share of positions where both pick the same first
/// move, the mean KL divergence of the candidate's move probabilities from
/// the reference's, the largest probability gap and the mean gap in expected
/// score. With `--min-top1` and `--max-kl` it fails outside those bounds
/// (the plan's quantisation gate: 0.99 and 0.02).
pub fn compare_mind(args: &Args) -> Result<(), String> {
    let reference = args.path(1, "reference model file")?;
    let candidate = args.path(2, "candidate model file")?;
    let tier = args.flags.get("tier").map(String::as_str);
    let threads: usize = args.num("threads", 2)?;
    let count: usize = args.num("positions", 600)?;
    let min_top1: f64 = args.num("min-top1", 0.0)?;
    let max_kl: f64 = args.num("max-kl", f64::INFINITY)?;
    let a = load_as(&reference, threads, tier)?;
    let b = load_as(&candidate, threads, tier)?;
    if a.tier().id != b.tier().id {
        return Err(format!("{} and {} are different networks", a.tier().id, b.tier().id));
    }
    // Positions from self-play, sampled from the reference at random ratings.
    let mut seed = 0x9e3779b97f4a7c15u64;
    let mut rand = move || {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((seed >> 40) as f32) / (1u64 << 24) as f32
    };
    let anchors = fingerprint::ANCHORS;
    let mut cases: Vec<(Chess, f32, f32)> = Vec::new();
    while cases.len() < count {
        let mut pos = Chess::default();
        for _ in 0..160 {
            if pos.legal_moves().is_empty() || cases.len() >= count {
                break;
            }
            let me = anchors[(rand() * anchors.len() as f32) as usize % anchors.len()] as f32;
            let them = anchors[(rand() * anchors.len() as f32) as usize % anchors.len()] as f32;
            let p = a
                .predict(&[Query { position: &pos, elo_self: me, elo_oppo: them }])
                .map_err(|e| e.to_string())?
                .pop()
                .ok_or("no prediction")?;
            cases.push((pos.clone(), me, them));
            let mut x = rand();
            let mut pick = p.moves[0].0;
            for &(m, q) in &p.moves {
                x -= q;
                if x < 0.0 {
                    pick = m;
                    break;
                }
            }
            pos.play_unchecked(pick);
        }
    }
    let t = Instant::now();
    let (mut same, mut kl_sum, mut kl_max, mut gap_max, mut value_sum) = (0usize, 0.0f64, 0.0f64, 0.0f32, 0.0f64);
    for chunk in cases.chunks(mind::maia::MAX_BATCH) {
        let qs: Vec<Query<'_>> =
            chunk.iter().map(|(p, me, them)| Query { position: p, elo_self: *me, elo_oppo: *them }).collect();
        let pa = a.predict(&qs).map_err(|e| e.to_string())?;
        let pb = b.predict(&qs).map_err(|e| e.to_string())?;
        for (x, y) in pa.iter().zip(&pb) {
            same += usize::from(x.moves.first().map(|m| m.0) == y.moves.first().map(|m| m.0));
            let mut kl = 0.0f64;
            for &(m, p) in &x.moves {
                let q = y.prob(m);
                gap_max = gap_max.max((p - q).abs());
                if p > 0.0 {
                    kl += f64::from(p) * (f64::from(p) / f64::from(q.max(1e-9))).ln();
                }
            }
            kl_sum += kl;
            kl_max = kl_max.max(kl);
            let ex = x.value.win + x.value.draw / 2.0;
            let ey = y.value.win + y.value.draw / 2.0;
            value_sum += f64::from((ex - ey).abs());
        }
    }
    let n = cases.len() as f64;
    let top1 = same as f64 / n;
    let kl = kl_sum / n;
    println!("{} positions from self-play, compared in {:.1} s", cases.len(), t.elapsed().as_secs_f64());
    println!("same first move:          {:.2}%", top1 * 100.0);
    println!("KL(reference ‖ candidate): mean {kl:.5} nats · worst {kl_max:.4}");
    println!("largest probability gap:  {gap_max:.4}");
    println!("expected-score gap:       mean {:.5}", value_sum / n);
    if top1 < min_top1 || kl > max_kl {
        return Err(format!(
            "outside the gate: first move {:.2}% (≥ {:.0}%), KL {kl:.4} (≤ {max_kl})",
            top1 * 100.0,
            min_top1 * 100.0
        ));
    }
    Ok(())
}

/// Tactical motifs of the puzzle themes, for judging what similar codes share.
const MOTIFS: [&str; 22] = [
    "fork",
    "pin",
    "skewer",
    "discoveredAttack",
    "hangingPiece",
    "backRankMate",
    "doubleCheck",
    "deflection",
    "attraction",
    "trappedPiece",
    "promotion",
    "advancedPawn",
    "kingsideAttack",
    "queensideAttack",
    "sacrifice",
    "exposedKing",
    "capturingDefender",
    "interference",
    "xRayAttack",
    "quietMove",
    "intermezzo",
    "clearance",
];
/// Themes that say nothing of what a position is like.
const UNLIKE: [&str; 11] = [
    "oneMove",
    "short",
    "long",
    "veryLong",
    "advantage",
    "crushing",
    "equality",
    "master",
    "masterVsMaster",
    "superGM",
    "mate",
];
const PHASES: [&str; 3] = ["opening", "middlegame", "endgame"];

/// The board one-hot (12 piece kinds × 64 squares) from the mover's side:
/// the baseline the network's codes must beat.
fn board_code(pos: &Chess) -> Vec<f32> {
    let mut v = vec![0.0f32; 768];
    let us = pos.turn();
    for sq in pos.board().occupied() {
        if let Some(p) = pos.board().piece_at(sq) {
            let own = usize::from(p.color != us);
            let sq = if us == Color::White { sq as usize } else { sq as usize ^ 56 };
            v[(own * 6 + p.role as usize - 1) * 64 + sq] = 1.0;
        }
    }
    v
}

fn normalised(mut v: Vec<f32>) -> Vec<f32> {
    let mean = v.iter().sum::<f32>() / v.len().max(1) as f32;
    v.iter_mut().for_each(|x| *x -= mean);
    let n = v.iter().map(|x| x * x).sum::<f32>().sqrt().max(1e-9);
    v.iter_mut().for_each(|x| *x /= n);
    v
}

/// Experiment for the déjà-vu memory: do positions whose codes are close
/// share their tactics? On puzzle positions (the solver to move), each
/// position's nearest neighbours by cosine similarity are compared with it
/// on motif and phase themes, for the network's codes, for the board itself
/// and for random pairs; then motif agreement by similarity, to pick the
/// threshold for "this looks like ...".
pub fn probe_codes(args: &Args) -> Result<(), String> {
    use std::collections::HashSet;

    use coach_core::{
        pack::{Pack, PuzzleFilter},
        recall::Code,
        util::Rng,
    };
    let model = args.path(1, "model file")?;
    let pack_path = args.path(2, "puzzle pack")?;
    let want: usize = args.num("positions", 3000)?;
    let k: usize = args.num("k", 5)?;
    let node = args.flags.get("node").map_or(mind::maia::CODE_NODE, String::as_str);
    let tier = tiers::identify(&model).map_err(|e| e.to_string())?;
    let maia = Maia::load_with_code(&model, tier, args.num("threads", 2)?, node).map_err(|e| e.to_string())?;
    if maia.code_width() == 0 {
        return Err("this model file exposes no position code".into());
    }
    let pack = Pack::open(&pack_path).map_err(|e| e.to_string())?;
    let mut rng = Rng::new(7);
    let mut seen = HashSet::new();
    struct Item {
        pos: Chess,
        motifs: HashSet<String>,
        phase: Option<&'static str>,
        /// Every theme that says what the position is like.
        tags: HashSet<String>,
    }
    let mut items: Vec<Item> = Vec::new();
    let mut tries = 0;
    while items.len() < want && tries < want {
        tries += 1;
        let batch = pack.sample(&PuzzleFilter::rating(400, 3200), 40, &seen, &mut rng).map_err(|e| e.to_string())?;
        for p in batch {
            if !seen.insert(p.id.clone()) || items.len() >= want {
                continue;
            }
            let Ok(mut pos) =
                p.fen.parse::<shakmaty::fen::Fen>().map_err(|e| e.to_string()).and_then(|f| {
                    f.into_position::<Chess>(shakmaty::CastlingMode::Standard).map_err(|e| e.to_string())
                })
            else {
                continue;
            };
            let Some(first) = p.moves.first().and_then(|u| u.parse::<shakmaty::uci::UciMove>().ok()) else { continue };
            let Ok(m) = first.to_move(&pos) else { continue };
            pos.play_unchecked(m);
            let motifs: HashSet<String> = p.themes.iter().filter(|t| MOTIFS.contains(&t.as_str())).cloned().collect();
            let phase = PHASES.iter().copied().find(|ph| p.themes.iter().any(|t| t == ph));
            if !motifs.is_empty() {
                let tags = p.themes.iter().filter(|t| !UNLIKE.contains(&t.as_str())).cloned().collect();
                items.push(Item { pos, motifs, phase, tags });
            }
        }
    }
    let t = Instant::now();
    let mut codes = Vec::with_capacity(items.len());
    for chunk in items.chunks(mind::maia::MAX_BATCH) {
        let qs: Vec<Query<'_>> =
            chunk.iter().map(|i| Query { position: &i.pos, elo_self: 1500.0, elo_oppo: 1500.0 }).collect();
        for pr in maia.predict_with_code(&qs).map_err(|e| e.to_string())? {
            codes.push(normalised(pr.code));
        }
    }
    let boards: Vec<Vec<f32>> = items.iter().map(|i| normalised(board_code(&i.pos))).collect();
    let n = items.len();
    // What the app keeps of each code.
    let folded: Vec<Vec<f32>> = codes
        .iter()
        .map(|c| normalised(Code::fold(c).to_bytes().iter().map(|b| f32::from(*b as i8)).collect()))
        .collect();
    // The same from the average position: what is particular to each.
    let centred: Vec<Vec<f32>> = {
        let w = folded.first().map_or(0, Vec::len);
        let mean: Vec<f32> = (0..w).map(|d| folded.iter().map(|c| c[d]).sum::<f32>() / n as f32).collect();
        folded.iter().map(|c| normalised(c.iter().zip(&mean).map(|(x, m)| x - m).collect())).collect()
    };
    println!(
        "{n} puzzle positions with a motif, coded in {:.1} s ({} values each)",
        t.elapsed().as_secs_f64(),
        maia.code_width()
    );
    let shares = |i: usize, j: usize| !items[i].motifs.is_disjoint(&items[j].motifs);
    let same_phase = |i: usize, j: usize| items[i].phase.is_some() && items[i].phase == items[j].phase;
    let dot = |a: &[f32], b: &[f32]| a.iter().zip(b).map(|(x, y)| x * y).sum::<f32>();
    // Nearest neighbours by cosine for one representation.
    let neighbours = |rep: &[Vec<f32>]| -> Vec<Vec<(usize, f32)>> {
        (0..n)
            .map(|i| {
                let mut sims: Vec<(usize, f32)> =
                    (0..n).filter(|&j| j != i).map(|j| (j, dot(&rep[i], &rep[j]))).collect();
                sims.sort_by(|a, b| b.1.total_cmp(&a.1));
                sims.truncate(k);
                sims
            })
            .collect()
    };
    let report = |name: &str, nn: &[Vec<(usize, f32)>]| {
        let (mut m, mut ph, mut c) = (0usize, 0usize, 0usize);
        for (i, list) in nn.iter().enumerate() {
            for &(j, _) in list {
                m += usize::from(shares(i, j));
                ph += usize::from(same_phase(i, j));
                c += 1;
            }
        }
        println!(
            "{name:<22} motif shared {:>5.1}% · same phase {:>5.1}%",
            100.0 * m as f64 / c as f64,
            100.0 * ph as f64 / c as f64
        );
    };
    let code_nn = neighbours(&codes);
    let folded_nn = neighbours(&folded);
    let centred_nn = neighbours(&centred);
    let board_nn = neighbours(&boards);
    let mut r = Rng::new(11);
    let random: Vec<Vec<(usize, f32)>> =
        (0..n).map(|i| (0..k).map(|_| ((i + 1 + (r.next_u64() as usize % (n - 1))) % n, 0.0)).collect()).collect();
    println!("nearest {k} of each, by cosine similarity:");
    report("network codes", &code_nn);
    report("  folded for the app", &folded_nn);
    report("  and centred", &centred_nn);
    report("board one-hot", &board_nn);
    report("random pairs", &random);
    // What folding costs: the change in similarity.
    let mut off: Vec<f32> =
        (0..n).map(|i| (dot(&codes[i], &codes[(i + 1) % n]) - dot(&folded[i], &folded[(i + 1) % n])).abs()).collect();
    off.sort_by(f32::total_cmp);
    println!("folding moves a similarity by {:.3} (median), {:.3} (95%)", off[n / 2], off[n * 95 / 100]);
    // Motif agreement of the nearest neighbour by its similarity.
    for (name, nn) in [("network codes", &code_nn), ("folded", &folded_nn), ("folded and centred", &centred_nn)] {
        println!("nearest neighbour by similarity, {name}:");
        let mut firsts: Vec<(f32, bool)> = nn.iter().enumerate().map(|(i, l)| (l[0].1, shares(i, l[0].0))).collect();
        firsts.sort_by(|a, b| a.0.total_cmp(&b.0));
        for q in 0..5 {
            let part = &firsts[q * firsts.len() / 5..(q + 1) * firsts.len() / 5];
            let hit = part.iter().filter(|x| x.1).count() as f64 / part.len().max(1) as f64;
            println!(
                "  {:.3}–{:.3}: motif shared {:>5.1}%",
                part.first().map_or(0.0, |x| x.0),
                part.last().map_or(0.0, |x| x.0),
                100.0 * hit
            );
        }
    }
    // Choosing practice as the app does: of 24 puzzles that share a motif
    // with a position, are the closest three more like it than any three?
    // Judged on everything the puzzles are tagged with but length and rating.
    let alike = |i: usize, j: usize| {
        let (a, b) = (&items[i].tags, &items[j].tags);
        a.intersection(b).count() as f64 / a.union(b).count().max(1) as f64
    };
    let mut gain = [(0.0f64, 0.0f64); 3];
    let (mut any, mut asked) = (0.0f64, 0usize);
    for i in 0..n {
        let mut pool: Vec<usize> = (0..n).filter(|&j| j != i && shares(i, j)).collect();
        r.shuffle(&mut pool);
        pool.truncate(24);
        if pool.len() < 24 {
            continue;
        }
        asked += 1;
        let mean = pool.iter().map(|&j| alike(i, j)).sum::<f64>() / 24.0;
        any += mean;
        for (g, rep) in gain.iter_mut().zip([&boards, &folded, &centred]) {
            let mut by: Vec<(f32, usize)> = pool.iter().map(|&j| (dot(&rep[i], &rep[j]), j)).collect();
            by.sort_by(|a, b| b.0.total_cmp(&a.0));
            let v = by[..3].iter().map(|&(_, j)| alike(i, j)).sum::<f64>() / 3.0 - mean;
            g.0 += v;
            g.1 += v * v;
        }
    }
    let m = asked.max(1) as f64;
    println!("of 24 that share a motif, tags in common with ({asked} positions):");
    println!("  any of them         {:.3}", any / m);
    for ((sum, sq), name) in gain.iter().zip(["board one-hot", "folded", "folded and centred"]) {
        let mean = sum / m;
        println!(
            "  the closest 3 by {name}: {:.3} ({mean:+.3} ± {:.3})",
            any / m + mean,
            ((sq / m - mean * mean).max(0.0) / m).sqrt()
        );
    }
    Ok(())
}

/// Facts about a position the network might represent, computed exactly
/// from the side to move's view.
const CONCEPTS: [&str; 8] = [
    "in check",
    "a check is available",
    "mate in one is available",
    "an enemy piece hangs",
    "one of ours hangs",
    "ahead in material (2+)",
    "we have a passed pawn",
    "the solution captures",
];

fn hangs(pos: &Chess, side: Color) -> bool {
    let b = pos.board();
    (b.by_color(side) & !b.kings())
        .into_iter()
        .any(|sq| b.attacks_to(sq, !side, b.occupied()).any() && !b.attacks_to(sq, side, b.occupied()).any())
}

fn passed(pos: &Chess, side: Color) -> bool {
    let b = pos.board();
    let theirs = b.pawns() & b.by_color(!side);
    (b.pawns() & b.by_color(side)).into_iter().any(|sq| {
        let (f, r) = (sq.file() as i32, sq.rank() as i32);
        !theirs.into_iter().any(|t| {
            let (tf, tr) = (t.file() as i32, t.rank() as i32);
            (tf - f).abs() <= 1 && if side == Color::White { tr > r } else { tr < r }
        })
    })
}

fn concepts(pos: &Chess, solution: shakmaty::Move) -> [bool; 8] {
    let us = pos.turn();
    let legal = pos.legal_moves();
    let after = |m: &shakmaty::Move| {
        let mut p = pos.clone();
        p.play_unchecked(*m);
        p
    };
    let material = |c: Color| -> i32 {
        let b = pos.board();
        let v = |r: shakmaty::Role| match r {
            shakmaty::Role::Pawn => 1,
            shakmaty::Role::Knight | shakmaty::Role::Bishop => 3,
            shakmaty::Role::Rook => 5,
            shakmaty::Role::Queen => 9,
            shakmaty::Role::King => 0,
        };
        b.by_color(c).into_iter().filter_map(|sq| b.role_at(sq)).map(v).sum()
    };
    [
        pos.is_check(),
        legal.iter().any(|m| after(m).is_check()),
        legal.iter().any(|m| after(m).is_checkmate()),
        hangs(pos, !us),
        hangs(pos, us),
        material(us) - material(!us) >= 2,
        passed(pos, us),
        solution.is_capture(),
    ]
}

/// Standardises columns in place (by the training rows' mean and spread).
fn standardise(x: &mut [Vec<f32>], train: &[usize]) {
    let d = x.first().map_or(0, Vec::len);
    for j in 0..d {
        let mean = train.iter().map(|&i| x[i][j]).sum::<f32>() / train.len() as f32;
        let var = train.iter().map(|&i| (x[i][j] - mean).powi(2)).sum::<f32>() / train.len() as f32;
        let sd = var.sqrt().max(1e-4);
        x.iter_mut().for_each(|row| row[j] = (row[j] - mean) / sd);
    }
}

/// L2-penalised logistic regression by full-batch gradient descent with
/// momentum; returns weights (bias last).
fn logistic(x: &[Vec<f32>], y: &[bool], rows: &[usize], lambda: f32) -> Vec<f32> {
    let d = x[0].len();
    let (mut w, mut v) = (vec![0.0f32; d + 1], vec![0.0f32; d + 1]);
    for _ in 0..400 {
        let mut g = vec![0.0f32; d + 1];
        for &i in rows {
            let z: f32 = x[i].iter().zip(&w).map(|(a, b)| a * b).sum::<f32>() + w[d];
            let e = 1.0 / (1.0 + (-z).exp()) - f32::from(u8::from(y[i]));
            x[i].iter().zip(g.iter_mut()).for_each(|(a, gi)| *gi += e * a);
            g[d] += e;
        }
        let n = rows.len() as f32;
        for j in 0..=d {
            let reg = if j < d { lambda * w[j] } else { 0.0 };
            v[j] = 0.9 * v[j] - 0.05 * (g[j] / n + reg);
            w[j] += v[j];
        }
    }
    w
}

fn score(x: &[f32], w: &[f32]) -> f32 {
    x.iter().zip(w).map(|(a, b)| a * b).sum::<f32>() + w[w.len() - 1]
}

/// Held-out AUC of a logistic probe, its penalty picked on a slice of the
/// training rows.
fn probe_auc(x: &[Vec<f32>], y: &[bool], train: &[usize], test: &[usize]) -> f32 {
    let cut = train.len() * 4 / 5;
    let (fit, val) = train.split_at(cut);
    let auc = |w: &[f32], rows: &[usize]| {
        let scores: Vec<f32> = rows.iter().map(|&i| score(&x[i], w)).collect();
        let ys: Vec<bool> = rows.iter().map(|&i| y[i]).collect();
        mind::personal::auc(&scores, &ys)
    };
    let lambda = [0.001f32, 0.01, 0.1, 1.0]
        .into_iter()
        .map(|l| (l, auc(&logistic(x, y, fit, l), val)))
        .max_by(|a, b| a.1.total_cmp(&b.1))
        .map_or(0.01, |(l, _)| l);
    auc(&logistic(x, y, train, lambda), test)
}

/// Softmax over squares: score(sq) = w · h[sq] + b[sq]. Returns held-out
/// top-1 accuracy. `h` is [n][64][d].
fn square_probe(h: &[Vec<Vec<f32>>], target: &[usize], train: &[usize], test: &[usize], lambda: f32) -> f32 {
    let d = h[0][0].len();
    let (mut w, mut b) = (vec![0.0f32; d], vec![0.0f32; 64]);
    let (mut vw, mut vb) = (vec![0.0f32; d], vec![0.0f32; 64]);
    let logits = |w: &[f32], b: &[f32], i: usize| -> Vec<f32> {
        (0..64).map(|s| h[i][s].iter().zip(w).map(|(a, c)| a * c).sum::<f32>() + b[s]).collect()
    };
    for _ in 0..300 {
        let (mut gw, mut gb) = (vec![0.0f32; d], vec![0.0f32; 64]);
        for &i in train {
            let l = logits(&w, &b, i);
            let m = l.iter().copied().fold(f32::MIN, f32::max);
            let e: Vec<f32> = l.iter().map(|x| (x - m).exp()).collect();
            let z: f32 = e.iter().sum();
            for s in 0..64 {
                let p = e[s] / z - f32::from(u8::from(s == target[i]));
                gb[s] += p;
                h[i][s].iter().zip(gw.iter_mut()).for_each(|(a, g)| *g += p * a);
            }
        }
        let n = train.len() as f32;
        for j in 0..d {
            vw[j] = 0.9 * vw[j] - 0.05 * (gw[j] / n + lambda * w[j]);
            w[j] += vw[j];
        }
        for s in 0..64 {
            vb[s] = 0.9 * vb[s] - 0.05 * gb[s] / n;
            b[s] += vb[s];
        }
    }
    let hits = test
        .iter()
        .filter(|&&i| {
            let l = logits(&w, &b, i);
            (0..64).max_by(|&a, &c| l[a].total_cmp(&l[c])) == Some(target[i])
        })
        .count();
    hits as f32 / test.len().max(1) as f32
}

/// Experiments for concept probes and the look-ahead probe (E4): on puzzle
/// positions (the solver to move), can a linear probe on the network's
/// states read exact facts about the position better than one on the
/// board itself; and can a probe on the per-square states read where the
/// solver's second move will land (two plies ahead), as Jenner et al. (2024)
/// found in Leela?
pub fn probe_concepts(args: &Args) -> Result<(), String> {
    use std::collections::HashSet;

    use coach_core::{
        pack::{Pack, PuzzleFilter},
        util::Rng,
    };
    let model = args.path(1, "model file")?;
    let pack_path = args.path(2, "puzzle pack")?;
    let want: usize = args.num("positions", 3000)?;
    let threads = args.num("threads", 2)?;
    let tier = tiers::identify(&model).map_err(|e| e.to_string())?;
    let pack = Pack::open(&pack_path).map_err(|e| e.to_string())?;
    let mut rng = Rng::new(7);
    let mut seen = HashSet::new();
    // (position, solution, the solver's second move if any)
    let mut items: Vec<(Chess, shakmaty::Move, Option<shakmaty::Move>)> = Vec::new();
    let mut tries = 0;
    while items.len() < want && tries < want {
        tries += 1;
        let batch = pack.sample(&PuzzleFilter::rating(400, 3200), 40, &seen, &mut rng).map_err(|e| e.to_string())?;
        for p in batch {
            if !seen.insert(p.id.clone()) || items.len() >= want {
                continue;
            }
            let Ok(mut pos) =
                p.fen.parse::<shakmaty::fen::Fen>().map_err(|e| e.to_string()).and_then(|f| {
                    f.into_position::<Chess>(shakmaty::CastlingMode::Standard).map_err(|e| e.to_string())
                })
            else {
                continue;
            };
            let mut line = Vec::new();
            let mut cur = pos.clone();
            for u in &p.moves {
                let Some(m) = u.parse::<shakmaty::uci::UciMove>().ok().and_then(|u| u.to_move(&cur).ok()) else {
                    break;
                };
                line.push(m);
                cur.play_unchecked(m);
            }
            if line.len() < 2 {
                continue;
            }
            pos.play_unchecked(line[0]);
            items.push((pos, line[1], line.get(3).copied()));
        }
    }
    let n = items.len();
    let t = Instant::now();
    // Each position's code from `node`, and the network's first choice.
    type Read = (Vec<Vec<f32>>, Vec<Option<shakmaty::Move>>);
    let run = |node: &str| -> Result<Read, String> {
        let maia = Maia::load_with_code(&model, tier, threads, node).map_err(|e| e.to_string())?;
        let (mut codes, mut firsts) = (Vec::with_capacity(n), Vec::with_capacity(n));
        for chunk in items.chunks(mind::maia::MAX_BATCH) {
            let qs: Vec<Query<'_>> =
                chunk.iter().map(|(p, _, _)| Query { position: p, elo_self: 1500.0, elo_oppo: 1500.0 }).collect();
            for p in maia.predict_with_code(&qs).map_err(|e| e.to_string())? {
                firsts.push(p.moves.first().map(|m| m.0));
                codes.push(p.code);
            }
        }
        Ok((codes, firsts))
    };
    let (pooled, firsts) = run("/model/last_ln/LayerNormalization")?;
    let (squares, _) = run(mind::maia::CODE_NODE)?;
    let width = squares[0].len() / 64;
    println!(
        "{n} puzzle positions, read in {:.1} s ({} pooled, 64 × {width} per square)",
        t.elapsed().as_secs_f64(),
        pooled[0].len()
    );

    let mut order: Vec<usize> = (0..n).collect();
    let mut r = Rng::new(3);
    for i in (1..n).rev() {
        order.swap(i, (r.next_u64() as usize) % (i + 1));
    }
    let (train, test) = order.split_at(n * 3 / 4);
    let labels: Vec<[bool; 8]> = items.iter().map(|(p, m, _)| concepts(p, *m)).collect();
    let mut x_pool = pooled.clone();
    standardise(&mut x_pool, train);
    let mut x_mean: Vec<Vec<f32>> = squares
        .iter()
        .map(|v| (0..width).map(|j| (0..64).map(|s| v[s * width + j]).sum::<f32>() / 64.0).collect())
        .collect();
    standardise(&mut x_mean, train);
    let mut x_board: Vec<Vec<f32>> = items.iter().map(|(p, _, _)| board_code(p)).collect();
    standardise(&mut x_board, train);
    println!("concept probes, held-out AUC (rate of the concept in brackets):");
    println!("{:<28} {:>8} {:>8} {:>8}", "", "pooled", "squares", "board");
    for (k, name) in CONCEPTS.iter().enumerate() {
        let y: Vec<bool> = labels.iter().map(|l| l[k]).collect();
        let rate = y.iter().filter(|&&b| b).count() as f32 / n as f32;
        if !(0.03..=0.97).contains(&rate) {
            println!("{name:<28} too rare or too common ({:.0}%)", rate * 100.0);
            continue;
        }
        println!(
            "{:<28} {:>8.3} {:>8.3} {:>8.3}",
            format!("{name} ({:.0}%)", rate * 100.0),
            probe_auc(&x_pool, &y, train, test),
            probe_auc(&x_mean, &y, train, test),
            probe_auc(&x_board, &y, train, test)
        );
    }

    // E4: where the solver's second move lands, from the per-square states.
    let frame = |p: &Chess, sq: shakmaty::Square| if p.turn() == Color::White { sq as usize } else { sq as usize ^ 56 };
    let ahead: Vec<usize> = (0..n).filter(|&i| items[i].2.is_some()).collect();
    let target: Vec<usize> = (0..n).map(|i| items[i].2.map_or(0, |m| frame(&items[i].0, m.to()))).collect();
    let now_target: Vec<usize> = (0..n).map(|i| frame(&items[i].0, items[i].1.to())).collect();
    let tr: Vec<usize> = train.iter().copied().filter(|i| items[*i].2.is_some()).collect();
    let te: Vec<usize> = test.iter().copied().filter(|i| items[*i].2.is_some()).collect();
    let per_square = |v: &[f32]| -> Vec<Vec<f32>> { (0..64).map(|s| v[s * width..(s + 1) * width].to_vec()).collect() };
    let mut h: Vec<Vec<Vec<f32>>> = squares.iter().map(|v| per_square(v)).collect();
    // Standardise each feature over training squares.
    for j in 0..width {
        let vals: Vec<f32> = tr.iter().flat_map(|&i| (0..64).map(move |s| (i, s))).map(|(i, s)| h[i][s][j]).collect();
        let mean = vals.iter().sum::<f32>() / vals.len().max(1) as f32;
        let sd = (vals.iter().map(|x| (x - mean).powi(2)).sum::<f32>() / vals.len().max(1) as f32).sqrt().max(1e-4);
        h.iter_mut().for_each(|pos| pos.iter_mut().for_each(|sq| sq[j] = (sq[j] - mean) / sd));
    }
    let board_sq: Vec<Vec<Vec<f32>>> = items
        .iter()
        .map(|(p, _, _)| {
            let b = board_code(p);
            (0..64).map(|s| (0..12).map(|k| b[k * 64 + s]).collect()).collect()
        })
        .collect();
    println!("look-ahead (E4), on {} held-out puzzles with a second solver move, top-1 square:", te.len());
    let policy = te.iter().filter(|&&i| firsts[i].is_some_and(|m| frame(&items[i].0, m.to()) == now_target[i])).count();
    println!(
        "  the solution's square, the network's own first choice: {:.1}%",
        100.0 * policy as f32 / te.len().max(1) as f32
    );
    println!(
        "  the solution's square, per-square states: {:.1}%",
        100.0 * square_probe(&h, &now_target, &tr, &te, 0.01)
    );
    println!("  two plies ahead, per-square states:       {:.1}%", 100.0 * square_probe(&h, &target, &tr, &te, 0.01));
    println!(
        "  two plies ahead, pieces on squares:        {:.1}%",
        100.0 * square_probe(&board_sq, &target, &tr, &te, 0.01)
    );
    let same = ahead.iter().filter(|&&i| target[i] == now_target[i]).count();
    println!(
        "  (the second move lands where the first did in {:.1}% of them)",
        100.0 * same as f32 / ahead.len().max(1) as f32
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn movetext_keeps_the_main_line_only() {
        let t = tokens("1. e4 {best by test} e5 2. Nf3!? (2. f4 exf4) Nc6 $1 3. Bb5 a6?? 4.O-O 1/2-1/2");
        assert_eq!(t, ["e4", "e5", "Nf3", "Nc6", "Bb5", "a6", "O-O"]);
        let g = read_pgn("[White \"A\"]\n[Black \"B\"]\n\n1. d4 d5 *\n\n[White \"C\"]\n[Black \"D\"]\n\n1. c4 *\n");
        assert_eq!(g.len(), 2);
        assert_eq!((g[1].white.as_str(), g[1].sans.clone()), ("C", vec!["c4".to_string()]));
    }
}
