//! Blunder checks: a position and a move that looks natural. Is it safe, or
//! which of two moves is? From the player's own games, where the review
//! measured what each move cost, and from puzzles, whose first move is a
//! blunder by construction and whose answer is sound.

use super::*;

/// What a wrong move must cost at least, and a safe one at most, in
/// expected points.
const MARGIN: f64 = 0.15;
const SAFE: f64 = 0.02;

/// One question. `second` is set for "which of these two?".
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct CheckView {
    pub fen: String,
    /// The move asked about (UCI), or the first of the two.
    pub first: String,
    pub second: Option<String>,
    /// `first` is the sound one.
    pub safe: bool,
    /// The sound move to show once it is answered, if there is one.
    pub best: Option<String>,
    /// What the wrong move costs, in expected points.
    pub loss: f64,
    /// The game it is from, if it is the player's own.
    pub game: Option<String>,
    pub opponent: Option<String>,
}

/// How the player has done at them.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CheckRecord {
    pub right: u32,
    pub total: u32,
    /// The most right in one round against the clock.
    pub best: u32,
}

impl Coach {
    /// Up to `n` questions, about half of them with a sound move.
    pub fn checks(&mut self, n: u32, clock: Clock) -> Result<Vec<CheckView>> {
        let n = n.clamp(1, 20) as usize;
        let mut wrong = self.store.check_moves(MARGIN, f64::MAX, 120)?;
        let mut sound = self.store.check_moves(f64::MIN, SAFE, 120)?;
        self.rng.shuffle(&mut wrong);
        self.rng.shuffle(&mut sound);
        // Half from puzzles, so that the answer is not always in memory.
        let mut out: Vec<CheckView> = Vec::new();
        for (i, m) in wrong.into_iter().take(n / 2).enumerate() {
            let pair = i % 2 == 0;
            let safe = pair && self.rng.next_u64() & 1 == 0;
            let best = m.best.clone().unwrap_or_default();
            out.push(CheckView {
                first: if safe { best.clone() } else { m.first.clone() },
                second: pair.then(|| if safe { m.first.clone() } else { best.clone() }),
                safe,
                ..m
            });
        }
        out.extend(sound.into_iter().take(n / 4).map(|m| CheckView { safe: true, loss: 0.0, ..m }));
        let rating = self.overall(clock)?.glicko.rating - 200.0;
        let mut served = Vec::new();
        let mut safe_puzzle = false;
        while out.len() < n {
            let Some(p) = self.find_puzzle(rating, None, None, &served)? else { break };
            served.push(p.id.clone());
            let (Some(blunder), Some(answer)) = (p.moves.first(), p.moves.get(1)) else { continue };
            safe_puzzle = !safe_puzzle;
            if safe_puzzle {
                let start = crate::chess::parse_fen(&p.fen)?;
                let (positions, _) = crate::chess::play_line(&start, std::slice::from_ref(blunder))?;
                let Some(after) = positions.last() else { continue };
                out.push(CheckView {
                    fen: crate::chess::fen_of(after),
                    first: answer.clone(),
                    safe: true,
                    best: Some(answer.clone()),
                    ..CheckView::default()
                });
            } else {
                out.push(CheckView {
                    fen: p.fen.clone(),
                    first: blunder.clone(),
                    loss: MARGIN,
                    ..CheckView::default()
                });
            }
        }
        self.rng.shuffle(&mut out);
        Ok(out)
    }

    pub fn check_record(&self) -> Result<CheckRecord> {
        Ok(self.store.get_json("checks")?.unwrap_or_default())
    }

    /// A round is over: `right` of `total`, in `ms`.
    pub fn checks_done(&mut self, right: u32, total: u32, ms: u32, timed: bool, clock: Clock) -> Result<Feedback> {
        let total = total.clamp(1, 20);
        let right = right.min(total);
        self.store.begin()?;
        let done = (|| {
            let mut r = self.check_record()?;
            r.right += right;
            r.total += total;
            if timed {
                r.best = r.best.max(right);
            }
            self.store.set_json("checks", &r)?;
            self.record_questions("check", right, total, ms, clock)
        })();
        match done {
            Ok(fb) => {
                self.store.commit()?;
                Ok(fb)
            }
            Err(e) => {
                self.store.rollback();
                Err(e)
            }
        }
    }

    /// Records a round of questions, `right` of `total`, as one.
    fn record_questions(&mut self, id: &str, right: u32, total: u32, ms: u32, clock: Clock) -> Result<Feedback> {
        let d = Drill { id: id.into(), kind: DrillKind::Question, ..Drill::default() };
        let mut sum = Feedback::default();
        for i in 0..total {
            let fb = self.record_inner(&d, DrillResult { success: i < right, ms: ms / total, hints: 0 }, id, clock)?;
            sum = Feedback { xp: sum.xp + fb.xp, goal_met_now: sum.goal_met_now || fb.goal_met_now, ..fb };
        }
        Ok(sum)
    }

    /// The ids of the strategy lessons that were finished.
    pub fn strategy_finished(&self) -> Result<Vec<String>> {
        Ok(self.store.get_json("strategy")?.unwrap_or_default())
    }

    /// The strategy lesson `id` is finished, `right` of `total` answers at
    /// the first try. Only the first time counts as practice.
    pub fn strategy_done(&mut self, id: &str, right: u32, total: u32, ms: u32, clock: Clock) -> Result<Feedback> {
        let total = total.clamp(1, 20);
        let mut done = self.strategy_finished()?;
        if done.iter().any(|d| d == id) {
            return Ok(Feedback::default());
        }
        done.push(id.to_string());
        self.store.begin()?;
        let fb = self
            .store
            .set_json("strategy", &done)
            .and_then(|()| self.record_questions("strategy", right.min(total), total, ms, clock));
        match fb {
            Ok(fb) => {
                self.store.commit()?;
                Ok(fb)
            }
            Err(e) => {
                self.store.rollback();
                Err(e)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FEN: &str = "rn1q1k1r/1pp1bpp1/5n2/p3pb1p/P2PP3/1PN5/2P1N1PP/R1BQKB1R b KQ - 0 11";

    fn fact(ply: u32, played: &str, ep_loss: f64) -> MoveFact {
        MoveFact {
            ply,
            fen: FEN.into(),
            played: played.into(),
            best: Some("f6e4".into()),
            ep_before: 0.6,
            ep_loss,
            class: "good".into(),
            phase: "opening".into(),
            clock_ms: None,
        }
    }

    #[test]
    fn questions_come_from_moves_that_were_measured() {
        let mut c = Coach::in_memory(3).unwrap();
        let now = Clock::new(1_765_000_000_000, 0);
        assert!(c.checks(8, now).unwrap().is_empty());
        let moves = vec![fact(1, "g7g6", 0.5), fact(3, "f5g6", 0.3), fact(5, "f6e4", 0.0), fact(7, "e5d4", 0.08)];
        c.ingest_game(
            &GameDigest {
                id: "g".into(),
                side: "black".into(),
                result: Some(0.0),
                plies: 40,
                moves,
                ..GameDigest::default()
            },
            now,
        )
        .unwrap();
        let all = c.checks(8, now).unwrap();
        // The move that cost a little is neither right nor wrong.
        assert_eq!((all.len(), all.iter().filter(|q| q.second.is_some()).count()), (3, 1));
        for q in &all {
            assert!([Some(&q.first), q.second.as_ref()].into_iter().flatten().all(|m| m != "e5d4"));
            let sound = q.first == "f6e4";
            assert_eq!(q.safe, sound, "{q:?}");
            assert!(q.second.is_none() || (q.second.as_deref() == Some("f6e4")) != sound);
            assert_eq!(q.loss >= MARGIN, !(sound && q.second.is_none()));
        }
    }

    #[test]
    fn a_round_is_counted_once_and_earns_for_right_answers() {
        let mut c = Coach::in_memory(3).unwrap();
        let now = Clock::new(1_765_000_000_000, 0);
        let fb = c.checks_done(4, 5, 60_000, true, now).unwrap();
        assert_eq!(fb.xp, 4 * habits::XP_QUESTION);
        c.checks_done(2, 8, 60_000, false, now).unwrap();
        assert_eq!(c.check_record().unwrap(), CheckRecord { right: 6, total: 13, best: 4 });
    }

    #[test]
    fn a_strategy_lesson_counts_once() {
        let mut c = Coach::in_memory(3).unwrap();
        let now = Clock::new(1_765_000_000_000, 0);
        assert!(c.strategy_done("space", 1, 2, 60_000, now).unwrap().xp > 0);
        assert_eq!(c.strategy_done("space", 2, 2, 60_000, now).unwrap().xp, 0);
        c.strategy_done("plan", 2, 2, 60_000, now).unwrap();
        assert_eq!(c.strategy_finished().unwrap(), ["space", "plan"]);
        assert_eq!(c.check_record().unwrap().total, 0, "not a blunder check");
    }
}
