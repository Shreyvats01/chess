//! Planned sessions and lessons, block by block.

use super::*;

impl Coach {
    pub(super) fn plan_inputs_and_plan(&mut self, budget: u32, clock: Clock) -> Result<Plan> {
        let skills = self.store.skills()?;
        let overall = skills.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let lessons = self.store.lessons()?;
        let arms = self.store.arms()?;
        let inputs = planner::Inputs {
            budget_min: budget,
            now_ms: clock.now_ms,
            overall,
            skills: &skills,
            due_cards: self.store.count_due(clock.now_ms)?,
            new_mistakes: self.store.new_mistake_cards(50)?.len() as u32,
            lessons: &lessons,
            arms: &arms,
            has_puzzles: self.has_puzzles(),
            placement_done: self.placement_done()?,
            games: self.store.games(10_000)?.len() as u32,
        };
        Ok(planner::plan(&inputs, &mut self.rng))
    }

    /// Starts a new session for today with `budget_min` minutes.
    pub fn start_session(&mut self, budget_min: Option<u32>, clock: Clock) -> Result<SessionView> {
        let budget = match budget_min {
            Some(b) => {
                self.set_budget_min(b)?;
                b
            }
            None => self.budget_min()?,
        };
        let plan = self.plan_inputs_and_plan(budget, clock)?;
        let id = self.store.add_session(clock.local_day(), clock.now_ms, &serde_json::to_string(&plan)?, "daily")?;
        Ok(self.session_view(id, &plan, false))
    }

    /// A lesson from the skill path, run as its own short session: the
    /// concept, two worked examples, then practice. Drive it with
    /// [`Coach::session_next`].
    pub fn start_lesson(&mut self, skill: &str, clock: Clock) -> Result<SessionView> {
        let def = skills::skill(skill).ok_or_else(|| Error::NotFound(skill.into()))?;
        let rating = self.skill_rating(Some(def), clock)?.rating;
        let plan = planner::lesson_plan(def.id, rating, clock.now_ms).ok_or_else(|| Error::NotFound(skill.into()))?;
        let id = self.store.add_session(clock.local_day(), clock.now_ms, &serde_json::to_string(&plan)?, "lesson")?;
        Ok(self.session_view(id, &plan, false))
    }

    pub(super) fn load_plan(&self, id: i64) -> Result<(Plan, bool)> {
        let (_, json, done, _) = self.store.session(id)?.ok_or_else(|| Error::NotFound(format!("session {id}")))?;
        Ok((serde_json::from_str(&json)?, done))
    }

    pub(super) fn session_view(&self, id: i64, plan: &Plan, done: bool) -> SessionView {
        SessionView {
            id,
            budget_min: plan.budget_min,
            blocks: plan
                .blocks
                .iter()
                .map(|b| BlockView {
                    kind: b.kind,
                    title: block_title(b),
                    why: b.why.clone(),
                    skill_name: b.skill.as_deref().and_then(skills::skill).map(|s| s.name.to_string()),
                    count: b.count,
                    done: b.done,
                    solved: b.solved,
                })
                .collect(),
            done,
            xp: plan.xp,
            step: plan.done(),
            steps: plan.total(),
        }
    }

    pub fn session(&self, id: i64) -> Result<SessionView> {
        let (plan, done) = self.load_plan(id)?;
        Ok(self.session_view(id, &plan, done))
    }

    /// The next drill of a session, or None when it is finished.
    pub fn session_next(&mut self, id: i64, clock: Clock) -> Result<Option<Drill>> {
        self.refresh_seen(clock)?;
        let (mut plan, done) = self.load_plan(id)?;
        if done {
            return Ok(None);
        }
        loop {
            let Some(bi) = plan.current() else {
                self.finish_session(id, &mut plan, clock)?;
                return Ok(None);
            };
            match self.drill_for_block(&mut plan, bi, clock)? {
                Some(mut d) => {
                    d.session = Some(id);
                    d.block = Some(plan.blocks[bi].kind);
                    d.why = plan.blocks[bi].why.clone();
                    d.step = plan.done() + 1;
                    d.steps = plan.total();
                    plan.served.push(d.id.clone());
                    self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
                    self.pending.insert(d.id.clone(), d.clone());
                    return Ok(Some(d));
                }
                None => {
                    // Nothing left for this block (no cards, no puzzles): skip it.
                    let b = &mut plan.blocks[bi];
                    b.count = b.done;
                }
            }
        }
    }

    pub(super) fn drill_for_block(&mut self, plan: &mut Plan, bi: usize, clock: Clock) -> Result<Option<Drill>> {
        let block = plan.blocks[bi].clone();
        let served = plan.served.clone();
        let skill = block.skill.as_deref().and_then(skills::skill);
        match block.kind {
            BlockKind::Review => {
                let cards = self.store.due_cards(clock.now_ms, 50)?;
                Ok(cards
                    .iter()
                    .find(|c| !served.contains(&format!("card:{}", c.id)))
                    .map(|c| self.card_drill(c, String::new())))
            }
            BlockKind::OwnMistakes => {
                let cards = self.store.new_mistake_cards(50)?;
                Ok(cards
                    .iter()
                    .find(|c| !served.contains(&format!("card:{}", c.id)))
                    .map(|c| self.card_drill(c, String::new())))
            }
            BlockKind::Lesson => {
                let def = skill.expect("lesson skill");
                let unit = lessons::unit(def.id).expect("unit").clone();
                if block.done == 0 {
                    return Ok(Some(Drill {
                        id: format!("concept:{}", def.id),
                        kind: DrillKind::Concept,
                        puzzle: None,
                        card_id: None,
                        accepted: Vec::new(),
                        note: None,
                        unit: Some(unit),
                        skill: Some(def.id.to_string()),
                        skill_name: Some(def.name.to_string()),
                        idea: String::new(),
                        why: String::new(),
                        session: None,
                        block: None,
                        rated: false,
                        step: 0,
                        steps: 0,
                    }));
                }
                let g = self.skill_rating(Some(def), clock)?;
                if block.done <= lessons::EXAMPLES {
                    let r = planner::pitch(&g, 0.85, plan.offset);
                    let mut f = PuzzleFilter::rating((r - 400.0) as i32, (r + 100.0) as i32);
                    f.any = def.drill_any.iter().map(|t| t.to_string()).collect();
                    f.all = def.drill_all.iter().map(|t| t.to_string()).collect();
                    let mut examples = Vec::new();
                    for pack in [&self.core, &self.full].into_iter().flatten() {
                        examples = pack.examples(&f, 10)?;
                        if !examples.is_empty() {
                            break;
                        }
                    }
                    if let Some(p) = examples.into_iter().find(|p| !served.contains(&p.id)) {
                        let mut d = self.puzzle_drill(p, Some(def), String::new(), false);
                        d.kind = DrillKind::Example;
                        d.unit = Some(unit);
                        return Ok(Some(d));
                    }
                }
                let r = self.pitch_for(&g, Some(def), block.target, plan.offset, clock)?;
                Ok(self.find_puzzle(r, Some(def), None, &served)?.map(|p| {
                    let mut d = self.puzzle_drill(p, Some(def), String::new(), true);
                    d.unit = Some(unit);
                    d
                }))
            }
            BlockKind::Placement => {
                const SPREAD: [&str; 10] = [
                    "forks", "mates", "loose_pieces", "pins", "back_rank", "discovered", "defenders", "pawns",
                    "king_attack", "calculation",
                ];
                let def = skills::skill(SPREAD[block.done as usize % SPREAD.len()]);
                let g = self.skill_rating(None, clock)?;
                let r = planner::pitch(&g, block.target, 0.0);
                Ok(self.find_puzzle(r, def, None, &served)?.map(|p| self.puzzle_drill(p, def, String::new(), true)))
            }
            BlockKind::Warmup => {
                let g = self.skill_rating(None, clock)?;
                let r = self.pitch_for(&g, None, block.target, 0.0, clock)?;
                Ok(self.find_puzzle(r, None, None, &served)?.map(|p| self.puzzle_drill(p, None, String::new(), true)))
            }
            BlockKind::Focus => {
                let g = self.skill_rating(skill, clock)?;
                let r = self.pitch_for(&g, skill, block.target, plan.offset, clock)?;
                Ok(self.find_puzzle(r, skill, None, &served)?.map(|p| self.puzzle_drill(p, skill, String::new(), true)))
            }
            BlockKind::Mix => {
                let pick = if block.mix.is_empty() {
                    None
                } else {
                    skills::skill(&block.mix[block.done as usize % block.mix.len()])
                };
                let g = self.skill_rating(pick, clock)?;
                let r = self.pitch_for(&g, pick, block.target, plan.offset, clock)?;
                Ok(self.find_puzzle(r, pick, None, &served)?.map(|p| self.puzzle_drill(p, pick, String::new(), true)))
            }
        }
    }

    pub(super) fn advance_session(&mut self, id: i64, d: &Drill, r: DrillResult, clock: Clock, fb: &mut Feedback) -> Result<()> {
        let (mut plan, done) = self.load_plan(id)?;
        if done {
            return Ok(());
        }
        let Some(bi) = plan.blocks.iter().position(|b| Some(b.kind) == d.block && !b.finished()) else {
            return Ok(());
        };
        let rated = matches!(d.kind, DrillKind::Puzzle | DrillKind::Card);
        {
            let b = &mut plan.blocks[bi];
            b.done += 1;
            b.ms += i64::from(r.ms);
            if r.success && rated {
                b.solved += 1;
            }
        }
        if rated && d.rated {
            plan.adapt(r.success, r.success && r.hints == 0 && u64::from(r.ms) < QUICK_MS);
        }
        plan.xp += fb.xp;
        let b = plan.blocks[bi].clone();
        if b.kind == BlockKind::Lesson
            && let Some(skill) = &b.skill {
                let examples_done = b.done > lessons::EXAMPLES;
                let practice_done = b.done >= b.count;
                let practice_solved = b.solved;
                if practice_done {
                    self.lesson_step(skill, lessons::STEP_PRACTICE, practice_solved.min(3), clock.now_ms)?;
                    fb.xp += habits::XP_LESSON_STEP;
                } else if examples_done {
                    self.lesson_step(skill, lessons::STEP_EXAMPLES, 0, clock.now_ms)?;
                }
            }
        if b.kind == BlockKind::Placement && b.finished() {
            self.store.set_json("placement_done", &true)?;
        }
        if plan.is_finished() {
            self.finish_session(id, &mut plan, clock)?;
            fb.session_done = true;
            fb.xp += habits::XP_SESSION_DONE;
            let mut daily = self.store.daily(clock.local_day())?;
            daily.xp += habits::XP_SESSION_DONE;
            if !daily.goal_met && daily.xp >= self.goal_xp()? {
                daily.goal_met = true;
                fb.goal_met_now = true;
            }
            self.store.save_daily(&daily)?;
            fb.streak = self.streak(clock)?;
        } else {
            self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
        }
        fb.session_xp = plan.xp;
        Ok(())
    }

    pub(super) fn finish_session(&mut self, id: i64, plan: &mut Plan, clock: Clock) -> Result<()> {
        // Bandit reward: rating gained per minute in the focus blocks.
        if let (Some(focus), Some(activity)) = (plan.focus.clone(), plan.activity.clone()) {
            let rows = self.store.skills()?;
            let blocks: Vec<&Block> = plan
                .blocks
                .iter()
                .filter(|b| matches!(b.kind, BlockKind::Focus | BlockKind::Lesson) && b.skill.as_deref() == Some(focus.as_str()))
                .collect();
            let before = blocks.iter().find_map(|b| b.rating_before);
            let minutes = blocks.iter().map(|b| b.ms).sum::<i64>() as f64 / 60_000.0;
            if let (Some(before), Some(row)) = (before, rows.get(&focus))
                && minutes > 0.5 {
                    let reward = ((row.glicko.rating - before) / minutes / 10.0).clamp(-3.0, 3.0);
                    let mut arms = self.store.arms()?;
                    let arm = arms.entry(activity.clone()).or_default();
                    arm.add(reward);
                    self.store.save_arm(&activity, arm)?;
                }
        }
        plan.xp += habits::XP_SESSION_DONE;
        self.store.save_session(id, &serde_json::to_string(plan)?, true, plan.xp)?;
        let _ = clock;
        Ok(())
    }
}
