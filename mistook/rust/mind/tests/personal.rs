//! The style residual on the real network: games played by Maia-3 itself,
//! where "you" are Maia at 1500 with a planted habit (captures and checks
//! more often than players of 1500). The residual must find the habit and
//! pass its held-out test; with no habit it must stay off. Runs when
//! MAIA3_DIR holds the model files (tool/fetch_maia3.sh).

use std::path::PathBuf;

use mind::fingerprint::Phase;
use mind::personal::{Case, Recent, fit_style, history_features, move_features};
use mind::{HumanModel, Maia, Query, tiers};
use shakmaty::{CastlingMode, Chess, Color, Move, Position};

fn model() -> Option<Maia> {
    let dir = PathBuf::from(std::env::var_os("MAIA3_DIR")?);
    let tier = tiers::by_id("maia3-5m").unwrap();
    Some(Maia::load(&dir.join(tier.file), tier, 2).unwrap())
}

struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> f32 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((self.0 >> 40) as f32) / (1u64 << 24) as f32
    }
}

fn sample(moves: &[(Move, f32)], r: f32) -> Move {
    let total: f32 = moves.iter().map(|m| m.1).sum();
    let mut x = r * total;
    for &(m, p) in moves {
        x -= p;
        if x < 0.0 {
            return m;
        }
    }
    moves[moves.len() - 1].0
}

/// Your moves (White) in `games` games of `plies` plies, newest game first,
/// each scored by the network at 1500; `habit` tilts which move you play
/// (a log-odds change for each move).
fn play(maia: &Maia, games: usize, plies: usize, habit: &dyn Fn(&Chess, Move, &Recent) -> f32, seed: u64) -> Vec<Case> {
    let mut rng = Lcg(seed);
    let mut cases = Vec::new();
    for g in 0..games {
        let mut pos = Chess::default();
        let mut mine = Vec::new();
        let mut ucis: Vec<String> = Vec::new();
        for _ in 0..plies {
            if pos.legal_moves().is_empty() {
                break;
            }
            let q = Query { position: &pos, elo_self: 1500.0, elo_oppo: 1500.0 };
            let prediction = maia.predict(&[q]).unwrap().pop().unwrap();
            let m = if pos.turn() == Color::White {
                let recent = Recent::from_uci(&ucis);
                let tilted: Vec<(Move, f32)> =
                    prediction.moves.iter().map(|&(m, p)| (m, p * habit(&pos, m, &recent).exp())).collect();
                let m = sample(&tilted, rng.next());
                mine.push(Case {
                    game: format!("g{g}"),
                    position: pos.clone(),
                    played: m,
                    phase: Phase::Opening,
                    low_clock: false,
                    recent,
                    prediction,
                    loss: 0.0,
                });
                m
            } else {
                sample(&prediction.moves, rng.next())
            };
            ucis.push(m.to_uci(CastlingMode::Standard).to_string());
            pos.play_unchecked(m);
        }
        cases.push(mine);
    }
    cases.into_iter().rev().flatten().collect()
}

#[test]
fn the_style_residual_finds_a_planted_habit_on_the_real_network() {
    let Some(maia) = model() else { return };
    // Captures and checks e^1.2 times likelier than at 1500.
    let cases = play(
        &maia,
        40,
        30,
        &|p, m, _| {
            let f = move_features(p, m);
            1.2 * (f[0] + f[2])
        },
        1,
    );
    let (style, report) = fit_style(&cases).expect("enough moves");
    eprintln!("habit: {report:?}");
    // What knowing the habit exactly would gain on the same held-out moves.
    let mut w = vec![0.0f32; mind::personal::STYLE_WEIGHTS];
    w[0] = 1.2;
    w[2] = 1.2;
    let oracle = mind::personal::Style { weights: w };
    let test = &cases[..report.test as usize];
    let ll = |s: Option<&mind::personal::Style>| -> f32 {
        test.iter()
            .map(|c| {
                let mut m = c.prediction.moves.clone();
                if let Some(s) = s {
                    s.apply(&c.position, false, &c.recent, &mut m);
                }
                m.iter().find(|x| x.0 == c.played).map_or(-20.0, |x| x.1.ln())
            })
            .sum::<f32>()
            / test.len() as f32
    };
    eprintln!(
        "held-out ll: network {:.4}, fitted {:.4}, the planted habit itself {:.4}",
        ll(None),
        ll(Some(&style)),
        ll(Some(&oracle))
    );
    assert!(report.active, "{report:?}");
    let names: Vec<&str> = report.traits.iter().filter(|t| t.1 > 0.0).map(|t| t.0.as_str()).collect();
    assert!(names.contains(&"capture") || names.contains(&"check"), "{report:?}");
    assert_eq!(style.weights.len(), mind::personal::STYLE_WEIGHTS);

    let plain = play(&maia, 40, 30, &|_, _, _| 0.0, 2);
    let (_, report) = fit_style(&plain).expect("enough moves");
    eprintln!("no habit: {report:?}");
    assert!(!report.active, "nothing personal to learn, yet it switched on: {report:?}");
}

#[test]
fn the_history_terms_find_a_planted_habit_on_the_real_network() {
    let Some(maia) = model() else { return };
    // Moves the piece the opponent's last move attacks e^1.5 times likelier.
    let cases = play(&maia, 40, 30, &|p, m, r| 1.5 * history_features(p, m, r)[2], 3);
    let (_, report) = fit_style(&cases).expect("enough moves");
    eprintln!("history habit: {report:?}");
    assert!(report.active, "{report:?}");
    assert!(report.traits.iter().any(|t| t.0 == "answers the last move's threat" && t.1 > 0.5), "{report:?}");
    let h = report.history.expect("held-out moves with known history");
    assert!(h.with_ll > h.without_ll, "{h:?}");
}
