//! Déjà vu: the player's own past mistakes that look like a position, by
//! what the coach brain sees in both ([`crate::recall`]).
//!
//! Two positions are only ever compared when both turn on the same idea,
//! worked out from the engine's lines. The codes decide which of the
//! player's mistakes with that idea is the most alike, never what the idea
//! is: on real puzzles, even the closest codes share one only two times in
//! three.

use super::*;
use crate::{
    mistakes::{
        Facts, Motif,
        habit::{self, HabitKind, HabitStatus},
    },
    recall::{self, Code},
    store::{CodedMistake, MindReading, UnreadMoment},
};

/// The newest moments the brain reads, and the most codes kept (6 MB).
const KEEP_READ: usize = 3_000;
/// Puzzles compared before a habit is practised. Of 24 with the same idea,
/// the three closest have a fifth more tags in common with a position than
/// any three (`coach-tools probe-codes`, real puzzles).
const CANDIDATES: usize = 24;
/// Of the player's own mistakes, the latest that puzzles are compared to.
const COMPARED_TO: usize = 3;
/// How far from the player's level a compared puzzle may be, as they do
/// better or worse in the session.
const LEVEL: f64 = 200.0;

/// What the coach brain has to look at to put a habit's practice in order.
#[derive(Debug, Clone, PartialEq)]
pub struct NearTask {
    pub session: i64,
    pub key: String,
    /// The player's own mistakes, as the one to find the move sees them.
    pub own: Vec<String>,
    /// Puzzles with the same idea, likewise: id and position.
    pub puzzles: Vec<(String, String)>,
}

/// A habit's practice in order, and the session it was put in order for.
pub(super) struct Near {
    session: i64,
    key: String,
    puzzles: Vec<String>,
}

/// A past mistake of the player's that looks like a position.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Lookalike {
    /// The idea both turn on: "missed:fork".
    pub key: String,
    pub game: String,
    pub ply: u32,
    pub at_ms: i64,
    pub opponent: Option<String>,
    /// Before the player's move.
    pub fen: String,
    pub played: String,
    pub best: String,
    /// 1 for the same position.
    pub similarity: f64,
}

impl Coach {
    /// The latest moments the coach brain has yet to read, or read when the
    /// player was rated quite differently.
    pub fn unread_moments(&self, model: &str, elo: u32, limit: usize) -> Result<Vec<UnreadMoment>> {
        self.store.unread_moments(model, elo, limit, KEEP_READ)
    }

    /// The player's overall rating by their training and games.
    pub fn rating(&self) -> Result<f64> {
        Ok(self.store.skills()?.get(OVERALL).map(|r| r.glicko).unwrap_or_default().rating)
    }

    /// Records what the coach brain read.
    pub fn add_mind_readings(&mut self, model: &str, elo: u32, rows: &[MindReading]) -> Result<()> {
        // What is beyond the player's level no longer counts as a chance.
        self.games_changed();
        self.store.tx(|s| s.add_mind_readings(model, elo, rows, KEEP_READ))
    }

    fn past_mistakes(&self, key: &str, model: &str) -> Result<Vec<CodedMistake>> {
        let Some((kind, motif)) = habit::parse_key(key) else { return Ok(Vec::new()) };
        let since = self.forgotten()?.get(key).copied().unwrap_or(i64::MIN);
        let mut all = self.store.coded_mistakes(model, motif.id, kind == HabitKind::Allowed)?;
        all.retain(|m| m.at_ms > since);
        Ok(all)
    }

    /// For the mistake at `ply` of `game`: of the player's earlier ones with
    /// the same idea, the one that looks most like it. One for a chance
    /// missed, one for something allowed.
    pub fn lookalikes(&self, game: &str, ply: u32) -> Result<Vec<Lookalike>> {
        let Some((model, code)) = self.store.moment_code(None, game, ply)? else { return Ok(Vec::new()) };
        let rows = self.store.moments(Some(game))?;
        let Some(m) = rows.iter().filter(|m| m.ply == ply && m.kind != "found").max_by_key(|m| m.kind == "mistake")
        else {
            return Ok(Vec::new());
        };
        let mut out = Vec::new();
        for (kind, idea) in [(HabitKind::Missed, &m.reading.chance), (HabitKind::Allowed, &m.reading.allowed)] {
            let Some(idea) = idea else { continue };
            let key = habit::key(kind, idea);
            let mut past = self.past_mistakes(&key, &model)?;
            // In the order they were played; only what came before.
            if let Some(here) = past.iter().position(|p| p.game == game && p.ply == ply) {
                past.truncate(here);
            }
            out.extend(closest(&key, past, &code));
        }
        Ok(out)
    }

    /// Whether the position holds a chance of a kind the player has missed
    /// before, and still misses: its key. `best_line` is the engine's, and
    /// `gap` what the second-best move gives up.
    pub fn known_chance(
        &mut self,
        fen: &str,
        prev: Option<(&str, &str)>,
        best_line: &[String],
        ep_before: f64,
        gap: f64,
    ) -> Result<Option<String>> {
        let Some(best) = best_line.first() else { return Ok(None) };
        if !self.habits_enabled()? {
            return Ok(None);
        }
        let facts = Facts {
            fen,
            prev,
            played: best,
            best,
            best_line,
            punish_line: &[],
            ep_before,
            ep_loss: 0.0,
            gap,
            found: true,
        };
        let Some(idea) = mistakes::read(&facts)?.chance else { return Ok(None) };
        let key = habit::key(HabitKind::Missed, &idea);
        let fixed = self.habits()?.habits.iter().any(|h| h.key == key && h.status == HabitStatus::Fixed);
        Ok((!fixed && self.store.has_coded_mistake(&idea)?).then_some(key))
    }

    /// What to compare for the habit practised in a session, if there is
    /// one left to practise and it has not been done.
    pub fn near_task(&mut self, session: i64, clock: Clock) -> Result<Option<NearTask>> {
        self.refresh_seen(clock)?;
        let (plan, done) = self.load_plan(session)?;
        let block = plan
            .blocks
            .iter()
            .filter(|_| !done)
            .find(|b| b.habit.is_some() && b.steps.iter().skip(b.done as usize).any(|s| *s == HabitStep::Near));
        let Some((block, key)) = block.and_then(|b| Some((b, b.habit.clone()?))) else { return Ok(None) };
        if self.near.as_ref().is_some_and(|n| n.session == session && n.key == key) {
            return Ok(None);
        }
        let Some((kind, motif)) = habit::parse_key(&key) else { return Ok(None) };
        let own: Vec<String> = self
            .habits()?
            .habits
            .into_iter()
            .find(|h| h.key == key)
            .map(|h| h.moments)
            .unwrap_or_default()
            .iter()
            .filter_map(|m| if kind == HabitKind::Missed { Some(m.fen.clone()) } else { after(&m.fen, &m.played) })
            .take(COMPARED_TO)
            .collect();
        let def = skills::skill(motif.skill);
        let rating = self.pitch_for(&self.skill_rating(def, clock)?, def, block.target, plan.offset, clock)?;
        let mut filter = PuzzleFilter::rating((rating - LEVEL) as i32, (rating + LEVEL) as i32);
        filter.any = motif.themes.iter().map(|t| t.to_string()).collect();
        let puzzles: Vec<(String, String)> = self
            .query_many(&filter, CANDIDATES, &plan.served)?
            .into_iter()
            .filter_map(|p| Some((p.id, after(&p.fen, p.moves.first()?)?)))
            .collect();
        Ok((!own.is_empty() && puzzles.len() > 1).then_some(NearTask { session, key, own, puzzles }))
    }

    /// Keeps the order the comparison gives: first the puzzle that looks
    /// most like any of the player's own. `own` and `puzzles` are the codes
    /// of the task's.
    pub fn rank_near(&mut self, task: NearTask, own: &[Code], puzzles: &[Code]) {
        let mut ranked: Vec<(f32, String)> = task
            .puzzles
            .into_iter()
            .zip(puzzles)
            .map(|((id, _), code)| (own.iter().map(|o| o.similarity(code)).fold(f32::MIN, f32::max), id))
            .collect();
        ranked.sort_by(|a, b| b.0.total_cmp(&a.0));
        self.near = Some(Near {
            session: task.session,
            key: task.key,
            puzzles: ranked.into_iter().map(|(_, id)| id).collect(),
        });
    }

    /// The closest of the compared puzzles not yet used, if they were
    /// compared and it still suits the player's level.
    pub(super) fn near_puzzle(
        &mut self,
        key: &str,
        motif: &'static Motif,
        (target, offset): (f64, f64),
        served: &[String],
        clock: Clock,
    ) -> Result<Option<Drill>> {
        let Some(near) = self.near.as_ref().filter(|n| n.key == key) else { return Ok(None) };
        let left: Vec<String> =
            near.puzzles.iter().filter(|id| !served.contains(id) && !self.seen.contains(*id)).cloned().collect();
        let def = skills::skill(motif.skill);
        let rating = self.pitch_for(&self.skill_rating(def, clock)?, def, target, offset, clock)?;
        for id in left {
            if let Some(p) = self.puzzle_by_id(&id)?
                && (f64::from(p.rating) - rating).abs() <= LEVEL
            {
                return Ok(Some(self.puzzle_drill(p, def, String::new(), true)));
            }
        }
        Ok(None)
    }

    /// The past mistake with the idea `key` that a position with this code
    /// looks like, if any does.
    pub fn deja_vu(&self, key: &str, model: &str, code: &Code) -> Result<Option<Lookalike>> {
        let found = closest(key, self.past_mistakes(key, model)?, code);
        Ok(found.filter(|l| l.similarity >= recall::alike(model)))
    }
}

/// The position after a move, or `None` if either cannot be read.
fn after(fen: &str, uci: &str) -> Option<String> {
    let (line, _) = chess::play_line(&chess::parse_fen(fen).ok()?, std::slice::from_ref(&uci.to_string())).ok()?;
    line.last().map(chess::fen_of)
}

fn closest(key: &str, past: Vec<CodedMistake>, code: &Code) -> Option<Lookalike> {
    let (m, similarity) = past
        .into_iter()
        .map(|m| {
            let s = m.code.similarity(code);
            (m, s)
        })
        .max_by(|a, b| a.1.total_cmp(&b.1))?;
    Some(Lookalike {
        key: key.to_string(),
        game: m.game,
        ply: m.ply,
        at_ms: m.at_ms,
        opponent: m.opponent,
        fen: m.fen,
        played: m.played,
        best: m.best,
        similarity: f64::from(similarity),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const FORK: &str = "r3k3/8/8/3N4/8/8/8/4K3 w - - 1 2";

    fn line() -> Vec<String> {
        ["d5c7", "e8d7", "c7a8"].map(String::from).to_vec()
    }

    /// `n` games a day apart, a fork missed at ply 21 of each.
    fn coach(n: i64) -> Coach {
        let mut c = Coach::in_memory(1).unwrap();
        for i in 0..n {
            let m = Moment {
                ply: 21,
                fen: FORK.into(),
                played: "e1e2".into(),
                best: "d5c7".into(),
                best_line: line(),
                ep_before: 0.9,
                ep_loss: 0.4,
                only_move_gap: 0.4,
                class: "blunder".into(),
                phase: "endgame".into(),
                kind: "mistake".into(),
                ..Moment::default()
            };
            let g = GameDigest {
                id: format!("g{i}"),
                side: "white".into(),
                plies: 60,
                played_ms: Some(i * DAY_MS),
                opponent: Some(format!("Opponent {i}")),
                moments: vec![m],
                ..GameDigest::default()
            };
            c.ingest_game(&g, Clock::new(n * DAY_MS, 0)).unwrap();
        }
        c
    }

    fn code(x: f32) -> Code {
        Code::fold(&(0..4096).map(|i| ((i * 37) % 11) as f32 + x * ((i * 53) % 13) as f32).collect::<Vec<_>>())
    }

    fn read_all(c: &mut Coach, p_best: f64, f: impl Fn(&str) -> f32) {
        let rows: Vec<MindReading> = c
            .unread_moments("maia3-5m", 1500, 100)
            .unwrap()
            .into_iter()
            .map(|u| MindReading { code: Some(code(f(&u.game))), game: u.game, ply: u.ply, p_best: Some(p_best) })
            .collect();
        c.add_mind_readings("maia3-5m", 1500, &rows).unwrap();
    }

    #[test]
    fn a_mistake_is_linked_to_the_earlier_one_most_like_it() {
        let mut c = coach(4);
        assert!(c.lookalikes("g3", 21).unwrap().is_empty(), "not read yet");
        read_all(&mut c, 0.4, |g| match g {
            "g0" => 1.0,
            "g1" => 0.1,
            "g2" => 0.9,
            _ => 0.0,
        });
        let l = c.lookalikes("g3", 21).unwrap();
        assert_eq!(
            l.iter().map(|l| (l.key.as_str(), l.game.as_str(), l.ply)).collect::<Vec<_>>(),
            [("missed:fork", "g1", 21)]
        );
        assert_eq!((l[0].opponent.as_deref(), l[0].best.as_str()), (Some("Opponent 1"), "d5c7"));
        assert!(c.lookalikes("g0", 21).unwrap().is_empty(), "nothing came before the first");
        assert_eq!(c.lookalikes("g2", 21).unwrap()[0].game, "g0", "later ones do not count");
        assert!(c.lookalikes("g3", 1).unwrap().is_empty() && c.lookalikes("none", 21).unwrap().is_empty());
    }

    #[test]
    fn in_a_game_only_the_same_idea_and_a_close_look_count() {
        let mut c = coach(4);
        let known = |c: &mut Coach, gap| c.known_chance(FORK, None, &line(), 0.9, gap).unwrap();
        assert_eq!(known(&mut c, 0.4), None, "no codes to compare with");
        read_all(&mut c, 0.4, |_| 0.0);
        assert_eq!(known(&mut c, 0.4).as_deref(), Some("missed:fork"));
        assert_eq!(known(&mut c, 0.05), None, "other moves do as well");
        assert_eq!(
            c.known_chance("4k3/8/8/8/8/8/4P3/4K3 w - - 0 1", None, &["e2e4".into()], 0.9, 0.4).unwrap(),
            None,
            "another idea"
        );
        assert!(c.deja_vu("missed:fork", "maia3-5m", &code(0.0)).unwrap().is_some_and(|l| l.similarity > 0.99));
        let far = Code::fold(&(0..4096).map(|i| ((i * 91) % 17) as f32).collect::<Vec<_>>());
        assert_eq!(c.deja_vu("missed:fork", "maia3-5m", &far).unwrap(), None);
        assert_eq!(c.deja_vu("missed:fork", "maia3-23m", &code(0.0)).unwrap(), None, "codes of another model");
        // Switched off, or forgotten: nothing is brought up.
        c.set_habits_enabled(false).unwrap();
        assert_eq!(known(&mut c, 0.4), None);
        c.set_habits_enabled(true).unwrap();
        c.forget_habit("missed:fork", Clock::new(9 * DAY_MS, 0)).unwrap();
        assert_eq!(c.deja_vu("missed:fork", "maia3-5m", &code(0.0)).unwrap(), None);
    }

    #[test]
    fn reading_the_games_updates_the_habits() {
        let mut c = coach(6);
        assert_eq!(c.habits().unwrap().habits[0].key, "missed:fork");
        read_all(&mut c, 0.05, |_| 0.0);
        assert!(c.habits().unwrap().habits.iter().all(|h| h.key != "missed:fork"), "hardly anyone finds it");
    }
}
