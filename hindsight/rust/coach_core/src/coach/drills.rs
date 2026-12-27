//! Choosing puzzles and cards, and recording what happened.

use super::*;

/// Where the knowledge memory and its switch are kept.
const KNOWLEDGE_KEY: &str = "knowledge";
const KNOWLEDGE_OFF_KEY: &str = "knowledge.off";

impl Coach {
    pub(super) fn query(&mut self, filter: &PuzzleFilter, exclude: &HashSet<String>) -> Result<Option<Puzzle>> {
        for pack in [&self.full, &self.core].into_iter().flatten() {
            if let Some(p) = pack.sample(filter, 1, exclude, &mut self.rng)?.pop() {
                return Ok(Some(p));
            }
        }
        Ok(None)
    }

    /// Up to `n` puzzles, none the player has seen lately or in `served`.
    pub(super) fn query_many(&mut self, filter: &PuzzleFilter, n: usize, served: &[String]) -> Result<Vec<Puzzle>> {
        let mut exclude = self.seen.clone();
        exclude.extend(served.iter().cloned());
        for pack in [&self.full, &self.core].into_iter().flatten() {
            let found = pack.sample(filter, n, &exclude, &mut self.rng)?;
            if !found.is_empty() {
                return Ok(found);
            }
        }
        Ok(Vec::new())
    }

    pub(super) fn puzzle_by_id(&self, id: &str) -> Result<Option<Puzzle>> {
        for pack in [&self.full, &self.core].into_iter().flatten() {
            if let Some(p) = pack.find(id)? {
                return Ok(Some(p));
            }
        }
        Ok(None)
    }

    /// A puzzle near `rating` for `skill` (or any theme), widening the
    /// window until something is found.
    pub(super) fn find_puzzle(
        &mut self,
        rating: f64,
        skill: Option<&SkillDef>,
        theme: Option<&str>,
        extra_exclude: &[String],
    ) -> Result<Option<Puzzle>> {
        let (any, all) = match (skill, theme) {
            (s, Some(t)) => (vec![t], s.map_or(&[][..], |s| s.drill_all)),
            (Some(s), None) => (s.drill_any.to_vec(), s.drill_all),
            (None, None) => (Vec::new(), &[][..]),
        };
        self.find_themed(rating, &any, all, extra_exclude)
    }

    /// The same, for puzzles with any of `any` and all of `all`.
    pub(super) fn find_themed(
        &mut self,
        rating: f64,
        any: &[&str],
        all: &[&str],
        extra_exclude: &[String],
    ) -> Result<Option<Puzzle>> {
        let mut exclude = self.seen.clone();
        exclude.extend(extra_exclude.iter().cloned());
        let base = |lo: f64, hi: f64| {
            let mut f = PuzzleFilter::rating(lo as i32, hi as i32);
            f.any = any.iter().map(|t| t.to_string()).collect();
            f.all = all.iter().map(|t| t.to_string()).collect();
            f
        };
        for width in [60.0, 150.0, 300.0, 600.0, 3000.0] {
            if let Some(p) = self.query(&base(rating - width, rating + width), &exclude)? {
                return Ok(Some(p));
            }
        }
        // Everything near was seen: allow repeats rather than nothing.
        for width in [150.0, 3000.0] {
            let f = base(rating - width, rating + width);
            if let Some(p) = self.query(&f, &extra_exclude.iter().cloned().collect())? {
                return Ok(Some(p));
            }
        }
        Ok(None)
    }

    pub(super) fn skill_rating(&self, skill: Option<&SkillDef>, clock: Clock) -> Result<Glicko> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        Ok(match skill {
            Some(s) => model::skill_or_new(&rows, s.id, &overall, clock.now_ms).glicko,
            None => overall,
        })
    }

    /// The knowledge memory: its record, or a fresh one.
    pub(super) fn knowledge(&self) -> Result<Knowledge> {
        Ok(self.store.get_json(KNOWLEDGE_KEY)?.unwrap_or_default())
    }

    /// Whether the player switched the knowledge memory off.
    pub(super) fn knowledge_off(&self) -> Result<bool> {
        Ok(self.store.get_json(KNOWLEDGE_OFF_KEY)?.unwrap_or(false))
    }

    /// Lets the knowledge memory pitch puzzles (once it passes its test),
    /// or not. It keeps learning either way.
    pub fn set_knowledge_enabled(&mut self, on: bool) -> Result<()> {
        self.store.set_json(KNOWLEDGE_OFF_KEY, &!on)
    }

    /// Forgets what the knowledge memory learned and its test record.
    pub fn reset_knowledge(&mut self) -> Result<()> {
        self.store.set_json(KNOWLEDGE_KEY, &Knowledge::default())
    }

    /// What the knowledge memory reads when a puzzle for `skill` (or any)
    /// is served now: days since the skill was practised, rated puzzles
    /// today, and how the last one went.
    pub(super) fn knowledge_context(&self, skill: Option<&SkillDef>, base: f64, clock: Clock) -> Result<Context> {
        let rows = self.store.skills()?;
        let updated = rows.get(skill.map_or(OVERALL, |s| s.id)).map(|r| r.updated_ms);
        let day_start = clock.local_day() * DAY_MS - i64::from(clock.utc_offset_min) * 60_000;
        let today: Vec<AttemptRow> =
            self.store.attempts_since(day_start)?.into_iter().filter(|a| a.mode != "rush").collect();
        Ok(Context {
            base,
            idle_days: updated.map_or(0.0, |u| ((clock.now_ms - u).max(0) as f64) / DAY_MS as f64),
            today: today.len() as u32,
            last: today.iter().max_by_key(|a| a.at_ms).map(|a| a.success && a.hints == 0),
        })
    }

    /// The puzzle rating to aim for, for expected score `target` against
    /// rating `g`: corrected by the knowledge memory when it is in use.
    pub(super) fn pitch_for(
        &self,
        g: &Glicko,
        skill: Option<&SkillDef>,
        target: f64,
        offset: f64,
        clock: Clock,
    ) -> Result<f64> {
        if !self.knowledge_off()? {
            let k = self.knowledge()?;
            if k.active()
                && let Some(base) = k.base_for(&self.knowledge_context(skill, 0.0, clock)?, target)
            {
                return Ok(planner::pitch(g, base, offset));
            }
        }
        Ok(planner::pitch(g, target, offset))
    }

    pub(super) fn puzzle_drill(&self, p: Puzzle, skill: Option<&SkillDef>, why: String, rated: bool) -> Drill {
        Drill {
            id: p.id.clone(),
            kind: DrillKind::Puzzle,
            idea: themes::idea_hint(&p.themes).to_string(),
            puzzle: Some(p),
            skill: skill.map(|s| s.id.to_string()),
            skill_name: skill.map(|s| s.name.to_string()),
            why,
            rated,
            ..Drill::default()
        }
    }

    pub(super) fn card_drill(&self, c: &CardRow, why: String) -> Drill {
        let skill = c.skill.as_deref().and_then(skills::skill);
        Drill {
            id: format!("card:{}", c.id),
            kind: DrillKind::Card,
            idea: themes::idea_hint(&c.themes).to_string(),
            puzzle: Some(Puzzle {
                id: c.reference.clone(),
                fen: c.fen.clone(),
                moves: c.moves.clone(),
                rating: c.rating,
                rd: MOMENT_RD as i32,
                popularity: 0,
                plays: 0,
                themes: c.themes.clone(),
                opening: None,
            }),
            card_id: Some(c.id),
            accepted: c.accepted.clone(),
            note: (!c.note.is_empty()).then(|| c.note.clone()),
            skill: skill.map(|s| s.id.to_string()),
            skill_name: skill.map(|s| s.name.to_string()),
            why,
            rated: true,
            ..Drill::default()
        }
    }

    /// The drill a due card asks for: its own position, or a new one for a
    /// habit. None when a habit has nothing to show.
    pub(super) fn serve_card(
        &mut self,
        c: &CardRow,
        why: String,
        served: &[String],
        clock: Clock,
    ) -> Result<Option<Drill>> {
        if c.kind != CardKind::Habit {
            return Ok(Some(self.card_drill(c, why)));
        }
        Ok(self.habit_card_drill(c, served, clock)?.map(|d| Drill { why, ..d }))
    }

    /// Schedules a card after a review. Returns the days until the next.
    pub(super) fn review_card(&mut self, card: &mut CardRow, grade: Grade, ms: u64, clock: Clock) -> Result<f32> {
        let due = card.due_ms <= clock.now_ms;
        let s = self.memory.review(card.memory.zip(card.last_ms), grade, clock.now_ms)?;
        if grade == Grade::Again && card.reps > 0 {
            card.lapses += 1;
        }
        card.memory = Some(s.memory);
        card.due_ms = s.due_ms;
        card.last_ms = Some(clock.now_ms);
        card.reps += 1;
        self.store.update_card_schedule(card)?;
        self.store.log_review(card.id, clock.now_ms, grade as u32, ms, due)?;
        Ok(s.interval_days)
    }

    /// The next puzzle for a training mode outside the daily session.
    pub fn next(&mut self, mode: &TrainMode, clock: Clock) -> Result<Option<Drill>> {
        self.refresh_seen(clock)?;
        let drill = match mode {
            TrainMode::Review => {
                let mut cards = self.store.due_cards(clock.now_ms, 5)?;
                cards.extend(self.store.new_mistake_cards(1)?);
                let mut drill = None;
                for c in cards {
                    drill = self.serve_card(&c, "Due for review.".into(), &[], clock)?;
                    if drill.is_some() {
                        break;
                    }
                }
                drill
            }
            TrainMode::Rush(i) => {
                let rating = 600.0 + 90.0 * f64::from(*i);
                let p = self.find_puzzle(rating, None, None, &[])?;
                p.map(|p| self.puzzle_drill(p, None, format!("Puzzle {} of the run.", i + 1), false))
            }
            TrainMode::Adaptive => {
                let g = self.skill_rating(None, clock)?;
                let r = self.pitch_for(&g, None, planner::TARGET, 0.0, clock)?;
                let p = self.find_puzzle(r, None, None, &[])?;
                p.map(|p| self.puzzle_drill(p, None, "At your level.".into(), true))
            }
            TrainMode::Skill(id) => {
                let def = skills::skill(id).ok_or_else(|| Error::NotFound(id.clone()))?;
                let g = self.skill_rating(Some(def), clock)?;
                let r = self.pitch_for(&g, Some(def), planner::TARGET, 0.0, clock)?;
                let p = self.find_puzzle(r, Some(def), None, &[])?;
                p.map(|p| self.puzzle_drill(p, Some(def), format!("{}: at your level.", def.name), true))
            }
            TrainMode::Theme(key) => {
                let def = skills::SKILLS.iter().find(|s| s.evidence.contains(&key.as_str()));
                let g = self.skill_rating(def, clock)?;
                let name = themes::text(key).map_or(key.as_str(), |t| t.name);
                let r = self.pitch_for(&g, def, planner::TARGET, 0.0, clock)?;
                let p = self.find_puzzle(r, None, Some(key), &[])?;
                p.map(|p| self.puzzle_drill(p, def, format!("{name}: at your level."), true))
            }
        };
        Ok(drill.map(|mut d| {
            d.rated = d.rated && !matches!(mode, TrainMode::Rush(_));
            self.pending.insert(d.id.clone(), d.clone());
            self.modes.insert(d.id.clone(), mode.tag().to_string());
            d
        }))
    }

    /// Records the result of a drill served by [`Coach::next`] or
    /// [`Coach::session_next`].
    pub fn record(&mut self, drill_id: &str, result: DrillResult, clock: Clock) -> Result<Feedback> {
        let drill = self.pending.remove(drill_id).ok_or_else(|| Error::NotFound(drill_id.to_string()))?;
        let mode = self.modes.remove(drill_id).unwrap_or_else(|| "session".into());
        self.store.begin()?;
        match self.record_inner(&drill, result, &mode, clock) {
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

    pub(super) fn record_inner(
        &mut self,
        drill: &Drill,
        result: DrillResult,
        mode: &str,
        clock: Clock,
    ) -> Result<Feedback> {
        let mut fb = self.apply_result(drill, result, mode, clock)?;
        if let Some(sid) = drill.session {
            self.advance_session(sid, drill, result, clock, &mut fb)?;
        } else if matches!(drill.kind, DrillKind::Endgame | DrillKind::Playout | DrillKind::Game)
            && let Some((sid, block)) = self.open_block(drill, clock)?
        {
            // Done outside the session, it still counts for today's.
            let d = Drill { block: Some(block), ..drill.clone() };
            self.advance_session(sid, &d, result, clock, &mut fb)?;
        }
        Ok(fb)
    }

    pub(super) fn apply_result(&mut self, d: &Drill, r: DrillResult, mode: &str, clock: Clock) -> Result<Feedback> {
        let now = clock.now_ms;
        let day = clock.local_day();
        let mut fb = Feedback::default();
        let mut daily = self.store.daily(day)?;
        let was_met = daily.goal_met;
        let longest = if d.kind == DrillKind::Game { 60 } else { 10 };
        daily.ms += i64::from(r.ms.min(longest * 60_000));

        match d.kind {
            DrillKind::Concept => {
                fb.xp = habits::XP_LESSON_STEP;
                if let Some(s) = &d.skill {
                    self.lesson_step(s, lessons::STEP_CONCEPT, 0, now)?;
                }
            }
            DrillKind::Example => {
                fb.xp = 5;
            }
            DrillKind::Endgame => {
                self.apply_endgame(d, r, &mut fb, clock)?;
                daily.reviews += 1;
            }
            DrillKind::Playout => {
                self.apply_playout(d, r, &mut fb, clock)?;
                daily.reviews += 1;
            }
            DrillKind::Card => {
                let id = d.card_id.expect("card drill");
                let mut card = self.store.card(id)?.ok_or_else(|| Error::NotFound(format!("card {id}")))?;
                let moves = d.puzzle.as_ref().map_or(card.moves.len(), |p| p.moves.len());
                let target = 30_000 + 15_000 * (moves as u64 / 2).saturating_sub(1);
                let grade = Grade::for_attempt(r.success, r.hints, u64::from(r.ms), target);
                fb.next_review_days = Some(self.review_card(&mut card, grade, u64::from(r.ms), clock)?);
                if card.lapses >= LEECH_LAPSES && matches!(card.kind, CardKind::Mistake | CardKind::Puzzle) {
                    self.store.suspend_card(id)?;
                    fb.next_review_days = None;
                    fb.retired = true;
                }
                fb.xp = habits::xp_for_review(grade);
                daily.reviews += 1;
                // A habit's card has no position of its own: the one served counts.
                let served = d.puzzle.as_ref().filter(|p| card.kind == CardKind::Habit && p.rating > 0);
                let rating = if card.kind == CardKind::Habit { served.map(|p| p.rating) } else { Some(card.rating) };
                if let (Some(def), Some(rating)) = (card.skill.as_deref().and_then(skills::skill), rating) {
                    let score = model::puzzle_score(r.success, r.hints);
                    let rd = if card.kind == CardKind::Mistake { MOMENT_RD } else { PUZZLE_RD };
                    fb.skills = self.update_skills(&[def.id], f64::from(rating), rd, score, clock)?;
                }
                if let Some(p) = served {
                    let level = self.skill_rating(card.skill.as_deref().and_then(skills::skill), clock)?.rating;
                    // Seen, so that it is not served again as new.
                    let overall = self.overall(clock)?.glicko.rating;
                    self.seen.insert(p.id.clone());
                    self.store.add_attempt(&AttemptRow {
                        pid: p.id.clone(),
                        at_ms: now,
                        day,
                        rating: p.rating,
                        themes: p.themes.clone(),
                        success: r.success,
                        ms: u64::from(r.ms),
                        hints: r.hints,
                        mode: "habit".into(),
                        before: overall,
                        after: overall,
                        level: Some(level),
                    })?;
                }
            }
            DrillKind::Moment => {
                let grade = Grade::for_attempt(r.success, r.hints, u64::from(r.ms), 30_000);
                fb.xp = habits::xp_for_review(grade);
                daily.reviews += 1;
            }
            // The game itself is rewarded when the coach has learned from it.
            DrillKind::Game => {}
            DrillKind::Question => {
                fb.xp = if r.success { habits::XP_QUESTION } else { 0 };
            }
            DrillKind::Puzzle => {
                let p = d.puzzle.as_ref().expect("puzzle drill");
                self.seen.insert(p.id.clone());
                let skill = d.skill.as_deref().and_then(skills::skill);
                let level = self.skill_rating(skill, clock)?;
                if d.rated {
                    // The knowledge memory predicts first (judged in shadow
                    // against the ratings), then learns.
                    let base = level.expected(f64::from(p.rating), f64::from(p.rd.max(45)));
                    let ctx = self.knowledge_context(skill, base, clock)?;
                    let mut k = self.knowledge()?;
                    k.observe(&ctx, r.success && r.hints == 0);
                    self.store.set_json(KNOWLEDGE_KEY, &k)?;
                }
                let mut overall = self.overall(clock)?;
                let before = overall.glicko.rating;
                let score = model::puzzle_score(r.success, r.hints);
                if d.rated {
                    model::apply(&mut overall, f64::from(p.rating), f64::from(p.rd.max(45)), score, now);
                    self.store.save_skill(&overall, day)?;
                    let mut ids: Vec<&str> =
                        skills::skills_for_themes(p.themes.iter().map(String::as_str)).iter().map(|s| s.id).collect();
                    if let Some(s) = d.skill.as_deref().and_then(skills::skill)
                        && !ids.contains(&s.id)
                        // Winning won games says more about this than puzzles.
                        && !(s.id == PlayoutGoal::Win.skill() && self.plays_out()?)
                    {
                        ids.push(s.id);
                    }
                    fb.skills = self.update_skills(&ids, f64::from(p.rating), f64::from(p.rd.max(45)), score, clock)?;
                    fb.rating_before = Some(before);
                    fb.rating_after = Some(overall.glicko.rating);
                }
                self.store.add_attempt(&AttemptRow {
                    pid: p.id.clone(),
                    at_ms: now,
                    day,
                    rating: p.rating,
                    themes: p.themes.clone(),
                    success: r.success,
                    ms: u64::from(r.ms),
                    hints: r.hints,
                    mode: mode.to_string(),
                    before,
                    after: overall.glicko.rating,
                    level: Some(level.rating),
                })?;
                daily.puzzles += 1;
                if r.success {
                    daily.solved += 1;
                }
                fb.xp = habits::xp_for_puzzle(r.success, r.hints);
                if !r.success || r.hints >= 3 {
                    fb.next_review_days = self.add_failed_puzzle_card(p, d.skill.as_deref(), clock)?;
                }
            }
        }

        daily.xp += fb.xp;
        let goal = self.goal_xp()?;
        if !was_met && daily.xp >= goal {
            daily.goal_met = true;
            fb.goal_met_now = true;
        }
        self.store.save_daily(&daily)?;
        self.settle_repair(day)?;
        if fb.goal_met_now {
            let s = self.streak(clock)?;
            if s.current > 0 && s.current % habits::FREEZE_EVERY == 0 {
                let f: u32 = self.store.get_json("freezes")?.unwrap_or(0);
                self.store.set_json("freezes", &(f + 1).min(habits::MAX_FREEZES))?;
            }
        }
        fb.streak = self.streak(clock)?;
        Ok(fb)
    }

    pub(super) fn update_skills(
        &mut self,
        ids: &[&str],
        rating: f64,
        rd: f64,
        score: f64,
        clock: Clock,
    ) -> Result<Vec<SkillChange>> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let mut out = Vec::new();
        for id in ids {
            let mut row = model::skill_or_new(&rows, id, &overall, clock.now_ms);
            let before = row.glicko.rating;
            model::apply(&mut row, rating, rd, score, clock.now_ms);
            self.store.save_skill(&row, clock.local_day())?;
            out.push(SkillChange {
                skill: id.to_string(),
                name: skills::skill(id).map_or(*id, |s| s.name).to_string(),
                before,
                after: row.glicko.rating,
            });
        }
        Ok(out)
    }

    /// Keeps a failed puzzle for spaced review. Returns the days until it
    /// comes back, or None when it was already kept.
    pub(super) fn add_failed_puzzle_card(
        &mut self,
        p: &Puzzle,
        skill: Option<&str>,
        clock: Clock,
    ) -> Result<Option<f32>> {
        let skill = skill.map(str::to_string).or_else(|| {
            skills::skills_for_themes(p.themes.iter().map(String::as_str)).first().map(|s| s.id.to_string())
        });
        let first = self.memory.review(None, Grade::Again, clock.now_ms)?;
        let tomorrow = (clock.local_day() + 1) * DAY_MS - i64::from(clock.utc_offset_min) * 60_000 + 4 * 3_600_000;
        let card = CardRow {
            id: 0,
            kind: CardKind::Puzzle,
            reference: format!("puzzle:{}", p.id),
            fen: p.fen.clone(),
            moves: p.moves.clone(),
            accepted: Vec::new(),
            themes: p.themes.clone(),
            skill,
            rating: p.rating,
            note: String::new(),
            game: None,
            memory: None,
            due_ms: first.due_ms.max(tomorrow),
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: clock.now_ms,
        };
        let (id, fresh) = self.store.add_card(&card)?;
        if fresh {
            let mut c = card;
            c.id = id;
            c.memory = Some(first.memory);
            c.last_ms = Some(clock.now_ms);
            c.reps = 1;
            self.store.update_card_schedule(&c)?;
            self.store.log_review(id, clock.now_ms, Grade::Again as u32, 0, false)?;
            #[allow(clippy::cast_possible_truncation, clippy::cast_precision_loss)]
            return Ok(Some((c.due_ms - clock.now_ms) as f32 / DAY_MS as f32));
        }
        Ok(None)
    }

    pub(super) fn lesson_step(&self, skill: &str, step: u32, stars: u32, now: i64) -> Result<()> {
        let mut all = self.store.lessons()?;
        let row = all.remove(skill).unwrap_or_default();
        if step > row.step || stars > row.stars {
            self.store.save_lesson(
                skill,
                &LessonRow { step: row.step.max(step), stars: row.stars.max(stars), updated_ms: now },
            )?;
        }
        Ok(())
    }
}
