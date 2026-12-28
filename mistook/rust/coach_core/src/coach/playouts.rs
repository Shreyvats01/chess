//! Play-outs: positions from the player's own games to play on from, against
//! a bot at their level. A win that got away, or a game that was still open
//! when it was lost, from the move where it turned.
//!
//! Nothing has to be found when a game comes in: the turning points are read
//! from the moves on record, so older games have theirs too. One becomes a
//! card ("playout:<game>:<ply>") when it is first opened. From then on it is
//! on the usual spaced schedule, and is served in blocks of its own.

use super::*;
use crate::{
    planner::{PlayoutPick, ProgramDay},
    store::TurnRow,
};

/// A game this much won, and the least that keeps it so.
const WON: f64 = 0.8;
/// Between this and won a game is open. Under what holds it, it is lost.
const OPEN: f64 = 0.3;
const HELD: f64 = 0.25;
/// What a move costs that turns a game (see `Store::turning_points`).
const TURN: f64 = 0.15;
/// Moves to keep it for.
const MOVES: u32 = 12;
/// The aim for one move.
const MOVE_MS: u64 = 25_000;
/// New ones the list shows, from the latest games.
const LISTED: usize = 30;
/// At most one new play-out in this many days.
const NEW_DAYS: i64 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PlayoutGoal {
    /// Win what was won: mate, or winning still after the last move.
    Win,
    /// Hold what was lost from here.
    Hold,
}

impl PlayoutGoal {
    pub fn skill(self) -> &'static str {
        match self {
            PlayoutGoal::Win => "conversion",
            PlayoutGoal::Hold => "defence",
        }
    }

    fn of_skill(skill: Option<&str>) -> Self {
        if skill == Some("defence") { PlayoutGoal::Hold } else { PlayoutGoal::Win }
    }

    fn keep(self) -> f64 {
        match self {
            PlayoutGoal::Win => WON,
            PlayoutGoal::Hold => HELD,
        }
    }

    pub(super) fn why(self) -> &'static str {
        match self {
            PlayoutGoal::Win => {
                "You were winning here, and the win got away. Play it again from the move where it turned."
            }
            PlayoutGoal::Hold => "This game was still open here, and one move lost it. Play it again from that move.",
        }
    }
}

/// One position to play out, with how it went before.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlayoutView {
    /// "playout:<game>:<ply>"
    pub id: String,
    pub goal: PlayoutGoal,
    /// The position before the move that turned the game. The player is the
    /// side to move.
    pub fen: String,
    pub ply: u32,
    /// The move that was played there.
    pub played: String,
    pub game: String,
    pub opponent: Option<String>,
    pub at_ms: i64,
    /// The least expected points to keep, for how many moves, and what one
    /// move may cost at most.
    pub keep: f64,
    pub moves: u32,
    pub slip: f64,
    pub skill: String,
    pub skill_name: String,
    pub attempts: u32,
    /// The last attempt went well.
    pub passed: bool,
    /// Played before and due again.
    pub due: bool,
}

fn reference(game: &str, ply: u32) -> String {
    format!("playout:{game}:{ply}")
}

/// "playout:<game>:<ply>", back into its parts. The id of a game may have
/// colons of its own.
fn parts(reference: &str) -> Option<(&str, u32)> {
    let (game, ply) = reference.strip_prefix("playout:")?.rsplit_once(':')?;
    Some((game, ply.parse().ok()?))
}

/// Whether there is something to play out: not when the best move mates.
fn worth_playing(t: &TurnRow) -> bool {
    let Ok(start) = chess::parse_fen(&t.fen) else { return false };
    let Some(best) = t.best.as_deref().and_then(|b| chess::legal_move(&start, b).ok()) else { return true };
    let mut after = start;
    after.play_unchecked(best);
    !after.is_checkmate()
}

impl Coach {
    fn playout_view(&self, id: String, goal: PlayoutGoal, fen: String, played: String) -> Result<Option<PlayoutView>> {
        let Some((game, ply)) = parts(&id).map(|(g, p)| (g.to_string(), p)) else { return Ok(None) };
        let row = self.store.game(&game)?;
        Ok(Some(PlayoutView {
            id,
            goal,
            fen,
            ply,
            played,
            game,
            opponent: row.as_ref().and_then(|g| g.opponent.clone()).filter(|o| !o.is_empty()),
            at_ms: row.map_or(0, |g| g.played_ms.unwrap_or(g.added_ms)),
            keep: goal.keep(),
            moves: MOVES,
            slip: TURN,
            skill: goal.skill().into(),
            skill_name: skills::skill(goal.skill()).map_or("", |s| s.name).into(),
            attempts: 0,
            passed: false,
            due: false,
        }))
    }

    /// Positions to play out: those that are due, the most overdue first,
    /// then new ones, from the latest games first, then the rest.
    pub fn playouts(&self, clock: Clock) -> Result<Vec<PlayoutView>> {
        let mut cards = self.store.cards_of(CardKind::Playout)?;
        cards.sort_by_key(|c| c.due_ms);
        let grades = self.store.last_grades(CardKind::Playout)?;
        let mut out = Vec::new();
        for c in &cards {
            let goal = PlayoutGoal::of_skill(c.skill.as_deref());
            let view = self.playout_view(
                c.reference.clone(),
                goal,
                c.fen.clone(),
                c.moves.first().cloned().unwrap_or_default(),
            )?;
            out.extend(view.map(|v| PlayoutView {
                attempts: c.reps,
                passed: grades.get(&c.id).is_some_and(|g| *g > Grade::Again as u32),
                due: c.reps > 0 && c.due_ms <= clock.now_ms,
                ..v
            }));
        }
        let known: HashSet<&str> = cards.iter().map(|c| c.reference.as_str()).collect();
        let turns = self.store.turning_points(WON, OPEN, HELD)?;
        let new = turns
            .iter()
            .filter(|t| !known.contains(reference(&t.game, t.ply).as_str()) && worth_playing(t))
            .take(LISTED);
        for t in new {
            let goal = if t.ep_before >= WON { PlayoutGoal::Win } else { PlayoutGoal::Hold };
            out.extend(self.playout_view(reference(&t.game, t.ply), goal, t.fen.clone(), t.played.clone())?);
        }
        out.sort_by_key(|p| (!p.due, p.attempts > 0));
        Ok(out)
    }

    /// The one to play next: the most overdue, or every few days a new one,
    /// and any day when the plan's week still wants one. Of the new ones,
    /// those about the plan's goal go first. With it, how many days ago the
    /// last one was played.
    pub(super) fn next_playout(
        &self,
        day: Option<&ProgramDay>,
        clock: Clock,
    ) -> Result<(Option<PlayoutPick>, Option<i64>)> {
        let (wait, last) =
            self.wait(BlockKind::Playout, self.store.waiting(CardKind::Playout, clock.now_ms)?, clock)?;
        let all = self.playouts(clock)?;
        let soon = last.is_some_and(|d| d < if day.is_some_and(|d| d.playout) { 1 } else { NEW_DAYS });
        let goal = day.and_then(|d| d.main.as_deref());
        let new = || {
            let mut new = all.iter().filter(|p| p.attempts == 0);
            new.clone().find(|p| Some(p.skill.as_str()) == goal).or_else(|| new.next()).filter(|_| !soon)
        };
        let next = all.first().filter(|p| p.due).or_else(new).map(|p| PlayoutPick {
            id: p.id.clone(),
            skill: p.skill.clone(),
            new: !p.due,
            wait: if p.due { wait } else { last.unwrap_or(NEW_DAYS) },
            why: p.goal.why().into(),
        });
        Ok((next, last))
    }

    /// The drill for play-out `id`: pass it back to [`Coach::record`].
    pub fn playout_drill(&mut self, id: &str, clock: Clock) -> Result<Drill> {
        let view = self.playouts(clock)?.into_iter().find(|p| p.id == id).ok_or_else(|| Error::NotFound(id.into()))?;
        // The bot plays at the player's level, and so does the position.
        let rating = self.overall(clock)?.glicko.rating.clamp(400.0, 3000.0) as i32;
        let (card, _) = self.store.add_card(&CardRow {
            id: 0,
            kind: CardKind::Playout,
            reference: id.into(),
            fen: view.fen.clone(),
            moves: vec![view.played],
            accepted: Vec::new(),
            themes: Vec::new(),
            skill: Some(view.skill.clone()),
            rating,
            note: view.goal.why().into(),
            game: Some(view.game),
            memory: None,
            due_ms: clock.now_ms,
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: clock.now_ms,
        })?;
        let d = Drill {
            id: format!("{id}:{}", clock.now_ms),
            kind: DrillKind::Playout,
            puzzle: Some(Puzzle { id: id.into(), fen: view.fen, rating, rd: PUZZLE_RD as i32, ..Puzzle::default() }),
            card_id: Some(card),
            skill: Some(view.skill),
            skill_name: Some(view.skill_name),
            why: view.goal.why().into(),
            rated: true,
            ..Drill::default()
        };
        self.pending.insert(d.id.clone(), d.clone());
        self.modes.insert(d.id.clone(), "playout".into());
        Ok(d)
    }

    /// Schedules a play-out's card and moves its skill.
    pub(super) fn apply_playout(&mut self, d: &Drill, r: DrillResult, fb: &mut Feedback, clock: Clock) -> Result<()> {
        let id = d.card_id.ok_or_else(|| Error::NotFound(d.id.clone()))?;
        let mut card = self.store.card(id)?.ok_or_else(|| Error::NotFound(format!("card {id}")))?;
        let grade = Grade::for_attempt(r.success, r.hints, u64::from(r.ms), MOVE_MS * u64::from(MOVES));
        let due = card.due_ms <= clock.now_ms;
        fb.next_review_days = Some(self.review_card(&mut card, grade, u64::from(r.ms), clock)?);
        fb.xp = habits::xp_for_playing(grade, due, r.ms);
        let rating = d.puzzle.as_ref().map_or(card.rating, |p| p.rating);
        if let Some(def) = card.skill.as_deref().and_then(skills::skill) {
            fb.skills = self.update_skills(
                &[def.id],
                f64::from(rating),
                PUZZLE_RD,
                model::puzzle_score(r.success, r.hints),
                clock,
            )?;
        }
        Ok(())
    }

    /// Whether the player has played positions out to win them. That says
    /// how well they convert, and puzzles no longer do.
    pub(super) fn plays_out(&self) -> Result<bool> {
        Ok(self
            .store
            .cards_of(CardKind::Playout)?
            .iter()
            .any(|c| c.reps > 0 && c.skill.as_deref() == Some(PlayoutGoal::Win.skill())))
    }
}

#[cfg(test)]
pub(super) mod tests {
    use super::super::sessions::tests::{at, coach};
    use super::*;

    const START: &str = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

    /// A game with the player's moves as (expected points, loss).
    fn game(id: &str, day: i64, result: Option<f64>, moves: &[(f64, f64)]) -> GameDigest {
        GameDigest {
            id: id.into(),
            site: "test".into(),
            side: "white".into(),
            opponent: Some("Rival".into()),
            played_ms: Some(at(day).now_ms),
            result,
            plies: 60,
            moves: moves
                .iter()
                .enumerate()
                .map(|(i, (ep_before, ep_loss))| MoveFact {
                    ply: 41 + 2 * i as u32,
                    fen: START.into(),
                    played: "a2a3".into(),
                    best: Some("e2e4".into()),
                    ep_before: *ep_before,
                    ep_loss: *ep_loss,
                    class: "good".into(),
                    phase: "middlegame".into(),
                    clock_ms: None,
                })
                .collect(),
            ..GameDigest::default()
        }
    }

    /// A won game that was lost.
    pub(in crate::coach) fn thrown_away(id: &str, day: i64) -> GameDigest {
        game(id, day, Some(0.0), &[(0.6, 0.0), (0.9, 0.2), (0.85, 0.4), (0.4, 0.1)])
    }

    fn play(c: &mut Coach, id: &str, success: bool, clock: Clock) -> Feedback {
        let d = c.playout_drill(id, clock).unwrap();
        c.record(&d.id, DrillResult { success, ms: 200_000, hints: 0 }, clock).unwrap()
    }

    #[test]
    fn a_game_is_played_on_from_where_it_turned() {
        let mut c = coach("turned");
        let games = [
            // The last time the win got away, not the first.
            thrown_away("lost:from:a:win", 0),
            game("drawn", 1, Some(0.5), &[(0.95, 0.45), (0.5, 0.0)]),
            game("open", 2, Some(0.0), &[(0.45, 0.3), (0.7, 0.6), (0.05, 0.0)]),
            // Won in the end, not ended, still in the game after the slip,
            // lost already, and open again after it.
            game("won", 3, Some(1.0), &[(0.9, 0.3), (0.9, 0.0)]),
            game("unfinished", 4, None, &[(0.9, 0.3)]),
            game("slip", 5, Some(0.0), &[(0.55, 0.2), (0.35, 0.1)]),
            game("worse", 6, Some(0.0), &[(0.25, 0.2)]),
            game("again", 7, Some(0.0), &[(0.45, 0.3), (0.5, 0.05), (0.25, 0.1)]),
        ];
        for g in &games {
            c.ingest_game(g, at(7)).unwrap();
        }
        let all = c.playouts(at(7)).unwrap();
        let said: Vec<_> = all.iter().map(|p| (p.id.as_str(), p.goal, p.game.as_str(), p.ply)).collect();
        assert_eq!(
            said,
            [
                ("playout:open:43", PlayoutGoal::Hold, "open", 43),
                ("playout:drawn:41", PlayoutGoal::Win, "drawn", 41),
                ("playout:lost:from:a:win:45", PlayoutGoal::Win, "lost:from:a:win", 45),
            ]
        );
        let p = &all[1];
        assert_eq!((p.fen.as_str(), p.played.as_str(), p.opponent.as_deref()), (START, "a2a3", Some("Rival")));
        assert_eq!((p.keep, p.moves, p.skill.as_str(), p.attempts, p.due), (0.8, 12, "conversion", 0, false));
        assert!(c.playout_drill("playout:won:41", at(7)).is_err());
    }

    #[test]
    fn a_mate_in_one_is_no_play_out() {
        let mut c = coach("mate");
        let mut g = thrown_away("mate", 0);
        g.moves[2].fen = "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1".into();
        g.moves[2].best = Some("d1d8".into());
        c.ingest_game(&g, at(0)).unwrap();
        assert!(c.playouts(at(0)).unwrap().is_empty());
    }

    #[test]
    fn it_comes_back_when_due_and_says_how_wins_are_converted() {
        let mut c = coach("results");
        c.ingest_game(&thrown_away("g", 0), at(0)).unwrap();
        let rating = |c: &Coach| c.store.skills().unwrap().get("conversion").map(|s| (s.n, s.glicko.rating));
        let puzzle = |c: &mut Coach| {
            let def = skills::skill("conversion");
            let p = c.find_puzzle(1200.0, def, None, &[]).unwrap().unwrap();
            let d = c.puzzle_drill(p, def, String::new(), true);
            c.pending.insert(d.id.clone(), d.clone());
            c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, at(0)).unwrap();
        };
        let id = "playout:g:45";
        // Looked at and left: still new.
        c.playout_drill(id, at(0)).unwrap();
        assert_eq!(c.playouts(at(0)).unwrap().iter().map(|p| (p.attempts, p.due)).collect::<Vec<_>>(), [(0, false)]);
        puzzle(&mut c);
        assert_eq!(rating(&c).unwrap().0, 1, "until a position was played out, puzzles count");
        let fb = play(&mut c, id, false, at(0));
        assert!(fb.skills[0].skill == "conversion" && fb.skills[0].after < fb.skills[0].before && fb.xp > 0);
        let after = rating(&c);
        puzzle(&mut c);
        assert_eq!(rating(&c), after, "from then on they do not");
        let v = &c.playouts(at(0)).unwrap()[0];
        assert!(v.attempts == 1 && !v.passed && !v.due);
        assert!(c.next_playout(None, at(0)).unwrap().0.is_none());
        // Due again: not among the tactics, and still there without the moves.
        assert_eq!(c.next_playout(None, at(5)).unwrap().0.map(|p| (p.id, p.new)), Some((id.into(), false)));
        assert!(c.store.due_cards(at(5).now_ms, 50).unwrap().iter().all(|x| x.kind != CardKind::Playout));
        c.store.add_facts("newer", None, &game("newer", 9, Some(1.0), &[(0.5, 0.0)]).moves, at(9).now_ms, 1).unwrap();
        assert!(play(&mut c, id, true, at(9)).next_review_days.unwrap() > 1.0);
        assert!(c.playouts(at(9)).unwrap()[0].passed);
    }

    #[test]
    fn a_new_one_every_few_days_and_any_day_the_plan_wants_one() {
        let mut c = coach("turns");
        for i in 0..4 {
            c.ingest_game(&thrown_away(&format!("w{i}"), i), at(4)).unwrap();
        }
        c.ingest_game(&game("open", 5, Some(0.0), &[(0.45, 0.4)]), at(5)).unwrap();
        let next = |c: &Coach, day: Option<&ProgramDay>, d| c.next_playout(day, at(d)).unwrap().0.map(|p| p.id);
        assert_eq!(next(&c, None, 5).as_deref(), Some("playout:open:41"));
        let day = ProgramDay { main: Some("conversion".into()), playout: true, ..ProgramDay::default() };
        assert_eq!(next(&c, Some(&day), 5).as_deref(), Some("playout:w3:45"), "about the goal first");
        play(&mut c, "playout:w3:45", true, at(5));
        assert_eq!((next(&c, None, 6), next(&c, Some(&day), 5)), (None, None));
        assert_eq!(next(&c, Some(&day), 6).as_deref(), Some("playout:w2:45"));
        assert!(next(&c, None, 8).is_some());
    }

    #[test]
    fn any_position_played_out_counts_for_the_session() {
        let mut c = coach("session");
        for i in 0..2 {
            c.ingest_game(&thrown_away(&format!("w{i}"), i), at(2)).unwrap();
        }
        // The endgames and openings of the day are out of the way.
        c.store.set_json("put_off.Endgame", &at(2).local_day()).unwrap();
        let s = c.start_session(Some(10), at(2)).unwrap();
        let block = |s: &SessionView| {
            s.blocks.iter().find(|b| b.kind == BlockKind::Playout).map(|b| (b.title.clone(), b.done, b.count))
        };
        assert_eq!(block(&s), Some(("Play it out".into(), 0, 1)), "{:?}", s.blocks);
        play(&mut c, "playout:w0:45", true, at(2));
        assert_eq!(block(&c.session(s.id).unwrap()).unwrap().1, 1);
        let served: Vec<DrillKind> = std::iter::from_fn(|| {
            let d = c.session_next(s.id, at(2)).unwrap()?;
            c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, at(2)).unwrap();
            Some(d.kind)
        })
        .collect();
        assert!(!served.is_empty() && !served.contains(&DrillKind::Playout));
    }
}
