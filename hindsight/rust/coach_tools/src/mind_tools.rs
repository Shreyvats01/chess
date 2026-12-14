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
    let tier = tiers::identify(path).map_err(|e| e.to_string())?;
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
    let maia = load(&path, threads)?;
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
            let (name, value) = (parts.next().unwrap_or(""), parts.next().unwrap_or("").trim_end_matches(']').trim_matches('"'));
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
                    samples.push(Sample { position: pos.clone(), played: m, phase: phase(&pos, ply), low_clock: false });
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
