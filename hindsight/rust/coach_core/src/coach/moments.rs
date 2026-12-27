//! Recording each game's moments for the mistake memory ([`crate::mistakes`]).

use super::*;
use crate::{
    mistakes::{self, Facts, LINE_PLIES, READING_VERSION, Reading},
    store::{MomentGameRow, MomentRow},
};

/// The newest moments kept: about two thousand games.
const KEEP_MOMENTS: usize = 20_000;
/// The reading rules the stored moments were read with.
const READING_KEY: &str = "moments.reading";

fn read(m: &MomentRow) -> Reading {
    mistakes::read(&Facts {
        fen: &m.fen,
        prev: m.prev_fen.as_deref().zip(m.prev_move.as_deref()),
        played: &m.played,
        best: &m.best,
        best_line: &m.best_line,
        punish_line: &m.punish_line,
        ep_before: m.ep_before,
        ep_loss: m.ep_loss,
        gap: m.gap,
        found: m.kind == "found",
    })
    .unwrap_or_default()
}

impl Coach {
    /// Records a game's moments once, under when it was played. Returns
    /// whether they were new.
    pub(super) fn record_moments(&mut self, g: &GameDigest, clock: Clock) -> Result<bool> {
        self.refresh_readings()?;
        let phase = |p: &str| g.moves.iter().filter(|m| m.phase == p).count() as u32;
        let game = MomentGameRow {
            game: g.id.clone(),
            at_ms: g.played_ms.unwrap_or(clock.now_ms),
            base_ms: g.base_ms,
            think_ms: g.usual_think_ms,
            moves: [phase("opening"), phase("middlegame"), phase("endgame")],
        };
        let rows: Vec<MomentRow> = g
            .moments
            .iter()
            .map(|m| {
                let head = |line: &[String]| line.iter().take(LINE_PLIES).cloned().collect::<Vec<_>>();
                let mut row = MomentRow {
                    game: g.id.clone(),
                    ply: m.ply,
                    kind: m.kind.clone(),
                    fen: m.fen.clone(),
                    prev_fen: m.prev_fen.clone(),
                    prev_move: m.prev_move.clone(),
                    played: m.played.clone(),
                    best: m.best.clone(),
                    best_line: head(&m.best_line),
                    punish_line: head(&m.punish_line),
                    ep_before: m.ep_before,
                    ep_loss: m.ep_loss,
                    gap: m.only_move_gap,
                    phase: m.phase.clone(),
                    clock_ms: m.clock_ms,
                    think_ms: m.think_ms,
                    reading: Reading::default(),
                    p_best: None,
                };
                row.reading = read(&row);
                row
            })
            .collect();
        self.games_changed();
        self.store.tx(|s| s.add_moments(&game, &rows, KEEP_MOMENTS))
    }

    /// Records the moments of a game learned before the record existed. A
    /// find is only kept if the game was credited with it then: what help
    /// the player had is no longer known. Without a date, the game counts
    /// from when it was learned.
    pub(super) fn backfill_moments(&mut self, g: &GameDigest, clock: Clock) -> Result<bool> {
        let credited: HashSet<u32> =
            self.store.events(Some(&g.id))?.iter().filter(|e| e.kind == "found").map(|e| e.ply).collect();
        let known = self.store.game_added(&g.id)?;
        let mut g = g.clone();
        if known.is_some() {
            g.moments.retain(|m| m.kind != "found" || m.extra || credited.contains(&m.ply));
        }
        self.record_moments(&g, known.map_or(clock, |ms| Clock { now_ms: ms, ..clock }))
    }

    /// Reads the stored moments again when the rules have changed since.
    pub(super) fn refresh_readings(&self) -> Result<()> {
        if self.store.get_json::<u32>(READING_KEY)? == Some(READING_VERSION) {
            return Ok(());
        }
        let rows = self.store.moments(None)?;
        self.store.tx(|s| {
            for mut m in rows {
                let new = read(&m);
                if new != m.reading {
                    m.reading = new;
                    s.save_reading(&m)?;
                }
            }
            s.set_json(READING_KEY, &READING_VERSION)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn digest() -> GameDigest {
        let fork = |ply: u32, kind: &str, extra: bool| Moment {
            ply,
            fen: "r3k3/8/8/3N4/8/8/8/4K3 w - - 1 2".into(),
            played: if kind == "found" { "d5c7" } else { "e1e2" }.into(),
            best: "d5c7".into(),
            best_line: ["d5c7", "e8d7", "c7a8", "d7c8", "a8b6", "c8b7", "b6d5"].map(String::from).to_vec(),
            ep_before: 0.9,
            ep_loss: if kind == "found" { 0.0 } else { 0.4 },
            only_move_gap: 0.4,
            class: "blunder".into(),
            phase: "endgame".into(),
            think_ms: Some(900),
            kind: kind.into(),
            extra,
            ..Moment::default()
        };
        GameDigest {
            id: "g".into(),
            side: "white".into(),
            plies: 60,
            played_ms: Some(42),
            usual_think_ms: Some(5_000),
            moments: vec![fork(21, "mistake", false), fork(31, "found", false), fork(41, "found", true)],
            moves: (0..5)
                .map(|i| MoveFact { ply: 2 * i + 1, phase: "endgame".into(), ..MoveFact::default() })
                .collect(),
            ..GameDigest::default()
        }
    }

    #[test]
    fn a_learned_game_leaves_its_moments_once() {
        let clock = Clock { now_ms: 5_000, utc_offset_min: 0 };
        let mut c = Coach::in_memory(7).unwrap();
        let r = c.ingest_game(&digest(), clock).unwrap();
        // The found moment past the limit is kept only for counting chances.
        assert_eq!((r.mistakes, r.found), (1, 1));
        assert_eq!(c.store.events(None).unwrap().len(), 2);
        let m = c.store.moments(None).unwrap();
        assert_eq!(m.len(), 3);
        assert!(m.iter().all(|m| m.reading.chance.as_deref() == Some("fork") && m.best_line.len() == LINE_PLIES));
        let g = &c.store.moment_games().unwrap()[0];
        assert_eq!((g.at_ms, g.think_ms, g.moves), (42, Some(5_000), [0, 0, 5]));
        assert!(!c.record_moments(&digest(), clock).unwrap());
        c.ingest_game(&digest(), clock).unwrap();
        assert_eq!(c.store.moments(None).unwrap().len(), 3);
    }

    #[test]
    fn a_game_learned_before_the_record_existed_is_filled_in() {
        let clock = Clock { now_ms: 5_000, utc_offset_min: 0 };
        let mut c = Coach::in_memory(7).unwrap();
        let xp = c.store.daily(clock.local_day()).unwrap().xp;
        c.backfill_game(&digest(), clock).unwrap();
        c.backfill_game(&digest(), clock).unwrap();
        assert_eq!(c.store.moments(None).unwrap().len(), 3);
        assert_eq!(c.store.daily(clock.local_day()).unwrap().xp, xp, "filling in history earns nothing");
        assert!(c.store.events(None).unwrap().is_empty() && c.store.skills().unwrap().is_empty());
    }

    #[test]
    fn filling_in_trusts_only_finds_credited_at_the_time() {
        let learned = Clock { now_ms: 5_000, utc_offset_min: 0 };
        let mut c = Coach::in_memory(7).unwrap();
        // Learned with one find credited; the other had help then.
        let mut g = GameDigest { played_ms: None, ..digest() };
        g.moments.remove(2);
        c.ingest_game(&g, learned).unwrap();
        c.store.clear_moments().unwrap();
        let helped = Moment { ply: 51, extra: false, ..g.moments[1].clone() };
        g.moments.push(helped);
        g.moments.push(Moment { ply: 53, extra: true, ..g.moments[1].clone() });
        c.backfill_game(&g, learned.plus_days(9)).unwrap();
        let plies: Vec<u32> = c.store.moments(None).unwrap().iter().map(|m| m.ply).collect();
        assert_eq!(plies, [21, 31, 53]);
        assert_eq!(c.store.moment_games().unwrap()[0].at_ms, 5_000, "from when it was learned");
    }

    #[test]
    fn readings_are_made_again_when_the_rules_change() {
        let clock = Clock { now_ms: 5_000, utc_offset_min: 0 };
        let mut c = Coach::in_memory(7).unwrap();
        c.backfill_game(&digest(), clock).unwrap();
        let mut m = c.store.moments(None).unwrap().remove(0);
        let right = m.reading.clone();
        m.reading = Reading::default();
        c.store.save_reading(&m).unwrap();
        c.refresh_readings().unwrap();
        assert_eq!(c.store.moments(None).unwrap()[0].reading, Reading::default(), "same rules: left alone");
        c.store.set_json(READING_KEY, &0u32).unwrap();
        c.refresh_readings().unwrap();
        assert_eq!(c.store.moments(None).unwrap()[0].reading, right);
    }
}
