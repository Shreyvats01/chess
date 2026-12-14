//! Maia-3 on tract.
//!
//! The published files hold fp16 weights and compute in fp16. Most phone and
//! desktop CPUs have no fast fp16 arithmetic, so tract would emulate it: 444 ms
//! a position for the 5M model on x86. The graph is widened to fp32 when it is
//! loaded instead: 15 ms (5M) and 44 ms (23M) a position, single-threaded, and
//! closer to the exact network (the golden tests compare with ONNX Runtime run
//! on the same widened graph, within 0.005 on every logit).

use std::{path::Path, sync::Arc};

use serde::Serialize;
use shakmaty::{Chess, Move, Position};
use tract_linalg::multithread::{Executor, multithread_tract_scope};
use tract_onnx::prelude::*;
use tract_onnx::tract_core::transform::get_transform;

use crate::encode::{self, MOVES, TOKENS};
use crate::{MindError, Result, Tier};

/// Positions per forward pass. Larger batches gain little on a phone and
/// cost memory for activations.
pub const MAX_BATCH: usize = 16;

/// A position and the two ratings the network is asked to play at: the side
/// to move's and its opponent's. Ratings are clipped to 0..5000 by the network.
#[derive(Debug, Clone, Copy)]
pub struct Query<'a> {
    pub position: &'a Chess,
    pub elo_self: f32,
    pub elo_oppo: f32,
}

/// Win, draw and loss chances for the side to move.
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct Wdl {
    pub win: f32,
    pub draw: f32,
    pub loss: f32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Prediction {
    /// Every legal move with its probability, most likely first. Sums to 1
    /// (empty when the game is over).
    pub moves: Vec<(Move, f32)>,
    pub value: Wdl,
}

impl Prediction {
    /// Probability of `m`, or 0 for a move that is not legal here.
    pub fn prob(&self, m: Move) -> f32 {
        self.moves.iter().find(|(x, _)| *x == m).map_or(0.0, |(_, p)| *p)
    }

    /// 1-based rank of `m` among the legal moves.
    pub fn rank(&self, m: Move) -> Option<usize> {
        self.moves.iter().position(|(x, _)| *x == m).map(|i| i + 1)
    }
}

/// How people play: the one thing the personal models ask of the network.
pub trait HumanModel: Send + Sync {
    fn predict(&self, batch: &[Query<'_>]) -> Result<Vec<Prediction>>;
}

type Plan = Arc<TypedRunnableModel>;

pub struct Maia {
    plan: Plan,
    executor: Executor,
    tier: &'static Tier,
}

fn model_err(e: impl std::fmt::Display) -> MindError {
    MindError::Model(e.to_string())
}

impl Maia {
    /// Loads and prepares the model in `path`, which must already have been
    /// identified as `tier` (see [`crate::tiers::identify`]). `threads` is the
    /// number of threads a forward pass may use; 1 runs on the caller's thread.
    pub fn load(path: &Path, tier: &'static Tier, threads: usize) -> Result<Self> {
        let onnx = tract_onnx::onnx()
            // The file's own shape annotations name the batch `batch_size`;
            // ours is set below.
            .with_ignore_value_info(true)
            .with_ignore_output_shapes(true);
        let model = onnx.model_for_path(path).map_err(model_err)?;
        let names = |outlets: &[OutletId]| -> Vec<String> {
            outlets.iter().map(|o| model.node(o.node).name.clone()).collect()
        };
        let (inputs, outputs) = (names(model.input_outlets().map_err(model_err)?), names(model.output_outlets().map_err(model_err)?));
        if inputs != ["tokens", "elo_self", "elo_oppo"] {
            return Err(MindError::Model(format!("unexpected inputs {inputs:?}")));
        }
        if outputs.len() != 2 {
            return Err(MindError::Model(format!("unexpected outputs {outputs:?}")));
        }
        let batch: TDim = model.symbols.sym("B").into();
        let mut typed = model
            .with_input_fact(0, f32::fact(&[batch.clone(), 64.into(), 12.into()]).into())
            .and_then(|m| m.with_input_fact(1, f32::fact(std::slice::from_ref(&batch)).into()))
            .and_then(|m| m.with_input_fact(2, f32::fact(&[batch]).into()))
            .and_then(|m| m.with_output_fact(0, InferenceFact::default()))
            .and_then(|m| m.with_output_fact(1, InferenceFact::default()))
            .and_then(|m| m.into_typed())
            .map_err(model_err)?;
        let widen = get_transform("f16_to_f32")
            .map_err(model_err)?
            .ok_or_else(|| MindError::Model("tract has no f16_to_f32 transform".into()))?;
        widen.transform(&mut typed).map_err(model_err)?;
        let plan = typed.into_optimized().and_then(|m| m.into_runnable()).map_err(model_err)?;
        let executor = if threads > 1 {
            match rayon::ThreadPoolBuilder::new()
                .num_threads(threads)
                .thread_name(|i| format!("mind-{i}"))
                .build()
            {
                Ok(pool) => Executor::MultiThread(Arc::new(pool)),
                Err(_) => Executor::SingleThread,
            }
        } else {
            Executor::SingleThread
        };
        Ok(Maia { plan, executor, tier })
    }

    pub fn tier(&self) -> &'static Tier {
        self.tier
    }

    /// Raw outputs for up to [`MAX_BATCH`] queries: policy logits
    /// (`batch × 4352`) and value logits (`batch × 3`, loss, draw, win).
    pub fn logits(&self, batch: &[Query<'_>]) -> Result<(Vec<f32>, Vec<f32>)> {
        let n = batch.len();
        let mut x = vec![0.0f32; n * TOKENS];
        for (q, chunk) in batch.iter().zip(x.as_chunks_mut::<TOKENS>().0) {
            encode::tokens(q.position, chunk);
        }
        let tokens = Tensor::from_shape(&[n, 64, 12], &x).map_err(model_err)?;
        let me: Vec<f32> = batch.iter().map(|q| q.elo_self).collect();
        let them: Vec<f32> = batch.iter().map(|q| q.elo_oppo).collect();
        let me = Tensor::from_shape(&[n], &me).map_err(model_err)?;
        let them = Tensor::from_shape(&[n], &them).map_err(model_err)?;
        let out = multithread_tract_scope(self.executor.clone(), || {
            self.plan.run(tvec!(tokens.into(), me.into(), them.into()))
        })
        .map_err(model_err)?;
        let take = |i: usize, width: usize| -> Result<Vec<f32>> {
            let t = out.get(i).ok_or_else(|| MindError::Model(format!("missing output {i}")))?;
            let v = t.to_plain_array_view::<f32>().map_err(model_err)?;
            if v.len() != n * width {
                return Err(MindError::Model(format!("output {i} has {} values, expected {}", v.len(), n * width)));
            }
            Ok(v.iter().copied().collect())
        };
        Ok((take(0, MOVES)?, take(1, 3)?))
    }
}

impl HumanModel for Maia {
    fn predict(&self, batch: &[Query<'_>]) -> Result<Vec<Prediction>> {
        let mut out = Vec::with_capacity(batch.len());
        for chunk in batch.chunks(MAX_BATCH) {
            let (policy, value) = self.logits(chunk)?;
            for (k, q) in chunk.iter().enumerate() {
                out.push(Prediction {
                    moves: legal_softmax(q.position, &policy[k * MOVES..(k + 1) * MOVES]),
                    value: wdl(&value[k * 3..k * 3 + 3]),
                });
            }
        }
        Ok(out)
    }
}

/// Probabilities over the legal moves only. The network was trained with
/// illegal moves masked out, so its raw logits put real mass on them.
pub fn legal_softmax(pos: &Chess, logits: &[f32]) -> Vec<(Move, f32)> {
    let turn = pos.turn();
    let mut scored: Vec<(Move, f64)> = pos
        .legal_moves()
        .iter()
        .filter_map(|&m| {
            let i = encode::move_index(turn, m)?;
            logits.get(i).map(|&z| (m, f64::from(z)))
        })
        .collect();
    let max = scored.iter().map(|s| s.1).fold(f64::NEG_INFINITY, f64::max);
    let mut sum = 0.0;
    for s in &mut scored {
        s.1 = (s.1 - max).exp();
        sum += s.1;
    }
    let mut moves: Vec<(Move, f32)> = scored.into_iter().map(|(m, e)| (m, (e / sum) as f32)).collect();
    moves.sort_by(|a, b| b.1.total_cmp(&a.1));
    moves
}

fn wdl(v: &[f32]) -> Wdl {
    // The value head's order is loss, draw, win for the side to move.
    let max = v.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let e: Vec<f32> = v.iter().map(|z| (z - max).exp()).collect();
    let s: f32 = e.iter().sum();
    Wdl { loss: e[0] / s, draw: e[1] / s, win: e[2] / s }
}

#[cfg(test)]
mod tests {
    use super::*;
    use shakmaty::{CastlingMode, fen::Fen};

    #[test]
    fn softmax_is_over_legal_moves_only() {
        let p: Chess = "4k3/8/8/8/8/8/8/4K2R w K - 0 1".parse::<Fen>().unwrap().into_position(CastlingMode::Standard).unwrap();
        let mut logits = vec![0.0f32; MOVES];
        // A huge logit on an illegal move (a1a8: from 0, to 56) must not take any mass.
        logits[56] = 50.0;
        // e1g1, castling, is favoured.
        logits[4 * 64 + 6] = 3.0;
        let moves = legal_softmax(&p, &logits);
        assert_eq!(moves.len(), p.legal_moves().len());
        let total: f32 = moves.iter().map(|m| m.1).sum();
        assert!((total - 1.0).abs() < 1e-5);
        assert_eq!(moves[0].0.to_uci(CastlingMode::Standard).to_string(), "e1g1");
    }

    #[test]
    fn value_is_win_draw_loss_for_the_side_to_move() {
        let w = wdl(&[-2.0, 0.0, 2.0]);
        assert!(w.win > w.draw && w.draw > w.loss);
        assert!((w.win + w.draw + w.loss - 1.0).abs() < 1e-6);
    }
}
