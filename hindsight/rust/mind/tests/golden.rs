//! The runtime reproduces ONNX Runtime's outputs on the same (fp32-widened)
//! graph, and the Rust encoding gives the same legal-move probabilities as
//! the Python one. Reference files come from `hindsight/ml/golden_maia3.py`.
//!
//! The models are not in the repository: set MAIA3_DIR to a folder holding
//! maia3-5m.fp16.onnx and maia3-23m.fp16.onnx (CI downloads them). Without
//! it the tests say so and pass, as the bridge tests do without a library.

use std::path::PathBuf;

use mind::{HumanModel, Maia, Query, tiers};
use serde_json::Value;
use shakmaty::{CastlingMode, Chess, Position, fen::Fen};

fn check(tier: &'static mind::Tier, golden: &str) {
    let Some(dir) = std::env::var_os("MAIA3_DIR") else {
        eprintln!("MAIA3_DIR is not set: skipping the {} golden test", tier.id);
        return;
    };
    let path = PathBuf::from(dir).join(tier.file);
    assert_eq!(tiers::identify(&path).unwrap(), tier);
    let maia = Maia::load(&path, tier, 2).unwrap();
    let golden: Value = serde_json::from_str(golden).unwrap();
    let cases = golden["cases"].as_array().unwrap();
    assert_eq!(cases.len(), 120);
    let positions: Vec<Chess> = cases
        .iter()
        .map(|c| c["fen"].as_str().unwrap().parse::<Fen>().unwrap().into_position(CastlingMode::Standard).unwrap())
        .collect();
    let queries: Vec<Query<'_>> = cases
        .iter()
        .zip(&positions)
        .map(|(c, p)| Query {
            position: p,
            elo_self: c["elo_self"].as_f64().unwrap() as f32,
            elo_oppo: c["elo_oppo"].as_f64().unwrap() as f32,
        })
        .collect();
    let mut worst = 0.0f32;
    for (chunk, cs) in queries.chunks(mind::maia::MAX_BATCH).zip(cases.chunks(mind::maia::MAX_BATCH)) {
        let (policy, value, _) = maia.logits(chunk, false).unwrap();
        for (k, c) in cs.iter().enumerate() {
            for e in c["top"].as_array().unwrap() {
                let (i, want) = (e[0].as_u64().unwrap() as usize, e[1].as_f64().unwrap() as f32);
                worst = worst.max((policy[k * 4352 + i] - want).abs());
            }
            for (j, v) in c["value"].as_array().unwrap().iter().enumerate() {
                worst = worst.max((value[k * 3 + j] - v.as_f64().unwrap() as f32).abs());
            }
        }
    }
    assert!(worst < 5e-3, "{}: worst logit difference {worst}", tier.id);
    let preds = maia.predict(&queries).unwrap();
    for ((c, p), pos) in cases.iter().zip(&preds).zip(&positions) {
        assert_eq!(p.moves.len(), pos.legal_moves().len());
        for (k, e) in c["legal"].as_array().unwrap().iter().enumerate() {
            let (uci, want) = (e[0].as_str().unwrap(), e[1].as_f64().unwrap() as f32);
            let got = p.moves.iter().find(|(m, _)| m.to_uci(CastlingMode::Standard).to_string() == uci).unwrap().1;
            assert!((got - want).abs() < 2e-3, "{} {} {uci}: {got} vs {want}", tier.id, c["fen"]);
            if k == 0 && want - c["legal"][1][1].as_f64().unwrap() as f32 > 0.01 {
                assert_eq!(p.moves[0].0.to_uci(CastlingMode::Standard).to_string(), uci);
            }
        }
        let w = p.value;
        assert!((w.win + w.draw + w.loss - 1.0).abs() < 1e-4);
    }
}

#[test]
fn light_model_matches_the_reference() {
    check(&tiers::LIGHT, include_str!("golden/maia3-5m.json"));
}

#[test]
fn full_model_matches_the_reference() {
    check(&tiers::FULL, include_str!("golden/maia3-23m.json"));
}
