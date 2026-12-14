//! Endgame drills: the catalogue with the player's progress, and the drill
//! for one. Each drill the player has tried is a card ("endgame:<id>") on
//! the usual spaced schedule; it is served from the Endgames list.

use super::*;
use crate::endgames::{self, EndgameDef, EndgameGoal, EndgameJudge};

/// One endgame drill with the player's progress on it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EndgameView {
    pub id: String,
    pub group: String,
    pub title: String,
    pub goal: EndgameGoal,
    pub fen: String,
    pub judge: EndgameJudge,
    pub par: Option<u32>,
    pub limit: Option<u32>,
    pub hold: Option<u32>,
    pub skill: String,
    pub skill_name: String,
    pub rating: i32,
    pub idea: String,
    pub about: String,
    /// Best result so far: 0 (not yet done) to 3 stars.
    pub stars: u32,
    pub attempts: u32,
    /// Tried before and due again.
    pub due: bool,
}

fn stars_key(id: &str) -> String {
    format!("endgame.stars.{id}")
}

fn reference(id: &str) -> String {
    format!("endgame:{id}")
}

impl Coach {
    /// Every endgame drill, in catalogue order, with progress.
    pub fn endgames(&self, clock: Clock) -> Result<Vec<EndgameView>> {
        let mut out = Vec::new();
        for d in endgames::catalogue() {
            let card = self.store.card_by_ref(&reference(&d.id))?;
            let stars = self.profile(&stars_key(&d.id))?.and_then(|s| s.parse().ok()).unwrap_or(0);
            out.push(EndgameView {
                id: d.id.clone(),
                group: d.group.clone(),
                title: d.title.clone(),
                goal: d.goal,
                fen: d.fen.clone(),
                judge: d.judge,
                par: d.par,
                limit: d.limit,
                hold: d.hold,
                skill: d.skill.clone(),
                skill_name: skills::skill(&d.skill).map_or(d.skill.as_str(), |s| s.name).to_string(),
                rating: d.rating,
                idea: d.idea.clone(),
                about: d.about.clone(),
                stars,
                attempts: card.as_ref().map_or(0, |c| c.reps),
                due: card.is_some_and(|c| c.reps > 0 && c.due_ms <= clock.now_ms),
            });
        }
        Ok(out)
    }

    /// The drill for endgame `id`: pass it back to [`Coach::record`] with
    /// `hints` as three minus the stars earned.
    pub fn endgame_drill(&mut self, id: &str, clock: Clock) -> Result<Drill> {
        let def = endgames::get(id).ok_or_else(|| Error::NotFound(format!("endgame {id}")))?;
        let card = match self.store.card_by_ref(&reference(id))? {
            Some(c) => c,
            None => {
                let row = CardRow {
                    id: 0,
                    kind: CardKind::Endgame,
                    reference: reference(id),
                    fen: def.fen.clone(),
                    moves: Vec::new(),
                    accepted: Vec::new(),
                    themes: Vec::new(),
                    skill: Some(def.skill.clone()),
                    rating: def.rating,
                    note: def.about.clone(),
                    game: None,
                    memory: None,
                    due_ms: clock.now_ms,
                    last_ms: None,
                    reps: 0,
                    lapses: 0,
                    created_ms: clock.now_ms,
                };
                let (card_id, _) = self.store.add_card(&row)?;
                CardRow { id: card_id, ..row }
            }
        };
        let skill = skills::skill(&def.skill);
        let d = Drill {
            id: format!("endgame:{}:{}", id, clock.now_ms),
            kind: DrillKind::Endgame,
            puzzle: Some(Puzzle {
                id: reference(id),
                fen: def.fen.clone(),
                moves: Vec::new(),
                rating: def.rating,
                rd: MOMENT_RD as i32,
                popularity: 0,
                plays: 0,
                themes: Vec::new(),
                opening: None,
            }),
            card_id: Some(card.id),
            accepted: Vec::new(),
            note: Some(def.about.clone()),
            unit: None,
            skill: skill.map(|s| s.id.to_string()),
            skill_name: skill.map(|s| s.name.to_string()),
            idea: def.idea.clone(),
            why: def.title.clone(),
            session: None,
            block: None,
            rated: true,
            step: 0,
            steps: 0,
        };
        self.pending.insert(d.id.clone(), d.clone());
        self.modes.insert(d.id.clone(), "endgame".into());
        Ok(d)
    }

    /// Schedules an endgame card and keeps the best stars.
    pub(super) fn apply_endgame(&mut self, d: &Drill, r: DrillResult, fb: &mut Feedback, clock: Clock) -> Result<()> {
        let id = d.card_id.ok_or_else(|| Error::NotFound(d.id.clone()))?;
        let mut card = self.store.card(id)?.ok_or_else(|| Error::NotFound(format!("card {id}")))?;
        let def: Option<&EndgameDef> = card.reference.strip_prefix("endgame:").and_then(endgames::get);
        let moves = def.and_then(|d| d.par.or(d.limit).or(d.hold)).unwrap_or(10);
        let target = 20_000 * u64::from(moves);
        let grade = Grade::for_attempt(r.success, r.hints, u64::from(r.ms), target);
        let s = self.memory.review(card.memory.zip(card.last_ms), grade, clock.now_ms)?;
        if grade == Grade::Again && card.reps > 0 {
            card.lapses += 1;
        }
        card.memory = Some(s.memory);
        card.due_ms = s.due_ms;
        card.last_ms = Some(clock.now_ms);
        card.reps += 1;
        self.store.update_card_schedule(&card)?;
        self.store.log_review(id, clock.now_ms, grade as u32, u64::from(r.ms))?;
        fb.next_review_days = Some(s.interval_days);
        fb.xp = habits::xp_for_review(grade);
        if let Some(def) = card.skill.as_deref().and_then(skills::skill) {
            let score = model::puzzle_score(r.success, r.hints);
            fb.skills = self.update_skills(&[def.id], f64::from(card.rating), PUZZLE_RD, score, clock)?;
        }
        if r.success {
            let key = d.puzzle.as_ref().map(|p| p.id.trim_start_matches("endgame:").to_string()).unwrap_or_default();
            let stars = 3u32.saturating_sub(r.hints).max(1);
            let best = self.profile(&stars_key(&key))?.and_then(|s| s.parse::<u32>().ok()).unwrap_or(0);
            if stars > best {
                self.set_profile(&stars_key(&key), &stars.to_string())?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endgames_are_drilled_scheduled_and_starred() {
        let mut coach = Coach::in_memory(9).unwrap();
        let day0 = Clock::new(1_765_000_000_000, 0);
        let list = coach.endgames(day0).unwrap();
        assert_eq!(list.len(), endgames::catalogue().len());
        assert!(list.iter().all(|e| e.stars == 0 && e.attempts == 0 && !e.due));

        let d = coach.endgame_drill("krk-centre", day0).unwrap();
        assert_eq!(d.kind, DrillKind::Endgame);
        assert_eq!(d.skill.as_deref(), Some("rook_endgames"));
        // An endgame card is not served in reviews.
        assert_eq!(coach.store.count_due(day0.now_ms).unwrap(), 0);

        let fb = coach.record(&d.id, DrillResult { success: true, ms: 120_000, hints: 1 }, day0).unwrap();
        assert!(fb.next_review_days.unwrap() >= 1.0);
        assert!(fb.skills.iter().any(|s| s.skill == "rook_endgames"));
        let e = coach.endgames(day0).unwrap().into_iter().find(|e| e.id == "krk-centre").unwrap();
        assert_eq!((e.stars, e.attempts, e.due), (2, 1, false));

        // A worse result later keeps the best stars; the drill comes due.
        let later = day0.plus_days(60);
        let d = coach.endgame_drill("krk-centre", later).unwrap();
        coach.record(&d.id, DrillResult { success: false, ms: 60_000, hints: 0 }, later).unwrap();
        let e = coach.endgames(later.plus_days(30)).unwrap().into_iter().find(|e| e.id == "krk-centre").unwrap();
        assert_eq!((e.stars, e.attempts, e.due), (2, 2, true));
        assert!(coach.endgame_drill("nope", later).is_err());
    }
}
