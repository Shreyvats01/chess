//! Planned sessions and lessons, block by block.

use super::*;
use crate::{
    endgames::{self, EndgameDef},
    planner::EndgamePick,
    store::Waiting,
};

/// At most one new endgame in this many days.
const NEW_ENDGAME_DAYS: i64 = 3;
/// Eight moves each: anything less is a slip or a trial.
const MIN_GAME_PLIES: u32 = 16;

/// The local day on which a kind of block was last put off.
fn put_off_key(kind: BlockKind) -> String {
    format!("put_off.{kind:?}")
}

/// Puts the cards about a plan's goals before the others.
fn goals_first(cards: &mut [CardRow], goals: &[String]) {
    cards.sort_by_key(|c| !c.skill.as_ref().is_some_and(|s| goals.contains(s)));
}

/// How puzzles of a plan's closing check are kept.
pub(super) const CHECK_MODE: &str = "check";

/// When a lesson was last gone through to its end, for the first time or not.
pub(super) fn lesson_key(skill: &str) -> String {
    format!("lesson.done.{skill}")
}

impl Coach {
    /// Today's plan, about what the quests named.
    pub(super) fn plan_inputs_and_plan(&mut self, budget: u32, clock: Clock) -> Result<Plan> {
        self.with_inputs(budget, clock, |inputs, rng| planner::plan(inputs, rng))
    }

    /// Hands what the planner looks at to `f`.
    pub(super) fn with_inputs<R>(
        &mut self,
        budget: u32,
        clock: Clock,
        f: impl FnOnce(&mut planner::Inputs<'_>, &mut Rng) -> R,
    ) -> Result<R> {
        let skills = self.store.skills()?;
        let overall = skills.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let lessons = self.store.lessons()?;
        let arms = self.store.arms()?;
        let program = self.program_day(clock)?;
        let habit = self.pick_habit(program.as_ref(), clock)?;
        let lines = self.store.waiting(CardKind::Opening, clock.now_ms)?;
        let (lines_wait, lines_last) = self.wait(BlockKind::Opening, lines, clock)?;
        let endgames = self.store.waiting(CardKind::Endgame, clock.now_ms)?;
        let (endgame_wait, endgame_last) = self.wait(BlockKind::Endgame, endgames, clock)?;
        let (playout, playout_last) = self.next_playout(program.as_ref(), clock)?;
        let cards = self.store.count_due(clock.now_ms)?;
        let mut inputs = planner::Inputs {
            budget_min: if program.as_ref().is_some_and(|d| d.easy) { budget.min(planner::EASY_MIN) } else { budget },
            now_ms: clock.now_ms,
            overall,
            skills: &skills,
            due_cards: cards - lines.due.min(cards),
            due_lines: lines.due,
            lines_wait,
            endgame: self.pick_endgame(
                overall.rating,
                endgames.due,
                endgame_wait,
                endgame_last,
                program.as_ref().is_some_and(|d| d.endgame),
                clock,
            )?,
            playout,
            side_yesterday: [lines_last, endgame_last, playout_last].contains(&Some(1)),
            game_wait: self.game_wait(clock)?,
            new_mistakes: self.store.new_mistake_cards(50)?.len() as u32,
            lessons: &lessons,
            arms: &arms,
            has_puzzles: self.has_puzzles(),
            placement_done: self.placement_done()?,
            games: self.store.games(10_000)?.len() as u32,
            // A habit of that skill has a block of its own.
            focus: self.quest_focus(clock)?.filter(|f| habit.as_ref().is_none_or(|h| h.skill != *f)),
            habit,
            program,
        };
        Ok(f(&mut inputs, &mut self.rng))
    }

    /// Days a kind of block has waited (since it came due, or since it was
    /// last done or put off, whichever is less), and days since the latter.
    pub(super) fn wait(&self, kind: BlockKind, w: Waiting, clock: Clock) -> Result<(i64, Option<i64>)> {
        let today = clock.local_day();
        let day = |ms: i64| Clock { now_ms: ms, ..clock }.local_day();
        let last = w.last_ms.map(day).max(self.store.get_json(&put_off_key(kind))?);
        let from = w.since_ms.map(day).max(last).unwrap_or(today);
        Ok(((today - from).max(0), last.map(|d| today - d)))
    }

    /// The endgame to play next, for a quest.
    pub(super) fn next_endgame(&self, clock: Clock) -> Result<Option<String>> {
        let endgames = self.store.waiting(CardKind::Endgame, clock.now_ms)?;
        let rating = self.overall(clock)?.glicko.rating;
        let (wait, last) = self.wait(BlockKind::Endgame, endgames, clock)?;
        Ok(self.pick_endgame(rating, endgames.due, wait, last, false, clock)?.map(|p| p.id))
    }

    /// The endgame most overdue, or every few days one that is new and
    /// about right for the player: any day when the plan's week `wants` one.
    fn pick_endgame(
        &self,
        rating: f64,
        due: u32,
        wait: i64,
        last: Option<i64>,
        wants: bool,
        clock: Clock,
    ) -> Result<Option<EndgamePick>> {
        let pick = |d: &EndgameDef, new, wait| EndgamePick { id: d.id.clone(), new, wait };
        if due > 0 {
            for card in self.store.due_of(CardKind::Endgame, clock.now_ms, 20)? {
                if let Some(d) = card.reference.strip_prefix("endgame:").and_then(endgames::get) {
                    return Ok(Some(pick(d, false, wait)));
                }
            }
        }
        if last.is_some_and(|d| d < if wants { 1 } else { NEW_ENDGAME_DAYS }) {
            return Ok(None);
        }
        for d in endgames::catalogue() {
            let near = (rating - 500.0..=rating + 300.0).contains(&f64::from(d.rating));
            if near && self.store.card_by_ref(&format!("endgame:{}", d.id))?.is_none_or(|c| c.reps == 0) {
                return Ok(Some(pick(d, true, last.unwrap_or(NEW_ENDGAME_DAYS))));
            }
        }
        Ok(None)
    }

    /// Days since the player's last game, here or imported, or since they
    /// put one off.
    pub(super) fn game_wait(&self, clock: Clock) -> Result<Option<i64>> {
        let last = self.store.last_game_ms()?.max(self.store.get_json("game_played_ms")?);
        let w = Waiting { last_ms: last, ..Waiting::default() };
        Ok(self.wait(BlockKind::Game, w, clock)?.1)
    }

    /// The block of today's session that `d`, done outside it, was for.
    pub(super) fn open_block(&self, d: &Drill, clock: Clock) -> Result<Option<(i64, BlockKind)>> {
        let Some(id) = self.store.session_for_day(clock.local_day())? else { return Ok(None) };
        let (plan, done) = self.load_plan(id)?;
        if done {
            return Ok(None);
        }
        let item = d.puzzle.as_ref().and_then(|p| p.id.strip_prefix("endgame:"));
        let open = plan.blocks.iter().find(|b| {
            !b.finished()
                && match b.kind {
                    BlockKind::Endgame => d.kind == DrillKind::Endgame && b.item.as_deref() == item,
                    BlockKind::Game => d.kind == DrillKind::Game,
                    // One position is as good as another.
                    BlockKind::Playout => d.kind == DrillKind::Playout,
                    _ => false,
                }
        });
        Ok(open.map(|b| (id, b.kind)))
    }

    /// A game against the coach has ended, wherever it was started. It
    /// counts for today's session; what it teaches comes with its review.
    /// Too short a game is none.
    pub fn game_played(&mut self, plies: u32, ms: u32, clock: Clock) -> Result<Option<Feedback>> {
        if plies < MIN_GAME_PLIES {
            return Ok(None);
        }
        self.store.begin()?;
        let d = Drill { id: "game".into(), kind: DrillKind::Game, ..Drill::default() };
        let done = self
            .store
            .set_json("game_played_ms", &clock.now_ms)
            .and_then(|()| self.record_inner(&d, DrillResult { success: true, ms, hints: 0 }, "game", clock));
        match done {
            Ok(fb) => {
                self.store.commit()?;
                Ok(Some(fb))
            }
            Err(e) => {
                self.store.rollback();
                Err(e)
            }
        }
    }

    /// "Not today": drops what is left of the session's current block, if it
    /// is one that can wait. It comes back when its turn does.
    pub fn put_off(&mut self, session: i64, clock: Clock) -> Result<SessionView> {
        let (mut plan, done) = self.load_plan(session)?;
        if let Some(bi) = plan.current().filter(|&bi| !done && plan.blocks[bi].kind.can_wait()) {
            let b = &mut plan.blocks[bi];
            b.count = b.done;
            self.store.set_json(&put_off_key(b.kind), &clock.local_day())?;
            self.store.save_session(session, &serde_json::to_string(&plan)?, false, plan.xp)?;
        }
        Ok(self.session_view(session, &plan, done))
    }

    /// Starts a new session for today with `budget_min` minutes.
    pub fn start_session(&mut self, budget_min: Option<u32>, clock: Clock) -> Result<SessionView> {
        self.settle_program(clock)?;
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
                // What was left was put off or had nothing to offer. What was
                // done before that is a session like any other.
                let done = plan.done() > 0;
                let xp = self.finish_session(id, &mut plan)?;
                if done {
                    self.earn(xp, self.store.plan_day(id)?, clock, &mut Feedback::default())?;
                }
                return Ok(None);
            };
            match self.drill_for_block(&mut plan, bi, clock)? {
                Some(mut d) => {
                    d.session = Some(id);
                    d.block = Some(plan.blocks[bi].kind);
                    d.why = plan.blocks[bi].why.clone();
                    d.step = plan.done() + 1;
                    d.steps = plan.total();
                    if d.block == Some(BlockKind::Check) {
                        self.modes.insert(d.id.clone(), CHECK_MODE.into());
                    }
                    plan.served.push(d.id.clone());
                    self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
                    self.pending.insert(d.id.clone(), d.clone());
                    return Ok(Some(d));
                }
                None => {
                    // Nothing left for this block (no cards, no puzzles): skip it.
                    let b = &mut plan.blocks[bi];
                    b.count = b.done;
                    if let (BlockKind::Lesson, Some(skill)) = (b.kind, b.skill.clone()) {
                        // There are no positions about it: reading it was all
                        // there is.
                        let solved = b.solved;
                        self.finish_lesson(&skill, solved, clock)?;
                    }
                }
            }
        }
    }

    pub(super) fn drill_for_block(&mut self, plan: &mut Plan, bi: usize, clock: Clock) -> Result<Option<Drill>> {
        let block = plan.blocks[bi].clone();
        let served = plan.served.clone();
        let skill = block.skill.as_deref().and_then(skills::skill);
        match block.kind {
            BlockKind::Endgame => {
                let Some(id) = &block.item else { return Ok(None) };
                let card = self.store.card_by_ref(&format!("endgame:{id}"))?;
                // Played meanwhile, outside the session.
                if card.is_some_and(|c| c.last_ms.is_some_and(|ms| ms >= plan.started_ms)) {
                    return Ok(None);
                }
                self.endgame_drill(id, clock).map(Some)
            }
            BlockKind::Playout => {
                let Some(id) = &block.item else { return Ok(None) };
                match self.playout_drill(id, clock) {
                    Ok(d) => Ok(Some(d)),
                    // Its moves are no longer on record.
                    Err(Error::NotFound(_)) => Ok(None),
                    Err(e) => Err(e),
                }
            }
            BlockKind::Opening => {
                let due = self.store.due_of(CardKind::Opening, clock.now_ms, 50)?;
                Ok(due
                    .iter()
                    .find(|c| !served.contains(&format!("card:{}", c.id)))
                    .map(|c| self.card_drill(c, String::new())))
            }
            BlockKind::Game => Ok(Some(Drill {
                id: format!("game:{}", clock.now_ms),
                kind: DrillKind::Game,
                base_min: block.base_min,
                ..Drill::default()
            })),
            BlockKind::Review => {
                let mut due = self.store.due_cards(clock.now_ms, 200)?;
                if block.done.is_multiple_of(2) {
                    goals_first(&mut due, &plan.goals);
                }
                for c in due.into_iter().filter(|c| c.kind != CardKind::Opening) {
                    if !served.contains(&format!("card:{}", c.id))
                        && let Some(d) = self.serve_card(&c, String::new(), &served, clock)?
                    {
                        return Ok(Some(d));
                    }
                }
                Ok(None)
            }
            BlockKind::OwnMistakes => {
                let mut cards = self.store.new_mistake_cards(50)?;
                if block.done == 0 {
                    goals_first(&mut cards, &plan.goals);
                }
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
                        unit: Some(unit),
                        skill: Some(def.id.to_string()),
                        skill_name: Some(def.name.to_string()),
                        ..Drill::default()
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
            BlockKind::Habit => self.habit_drill(plan, bi, clock),
            BlockKind::Check => {
                // Like those of the plan's first days, one for one.
                let (r, def) = match self.check_like(clock)? {
                    Some((r, themes)) => {
                        let of = skills::skills_for_themes(themes.iter().map(String::as_str));
                        (f64::from(r), of.into_iter().find(|s| s.has_drills()))
                    }
                    None => (planner::pitch(&self.skill_rating(None, clock)?, planner::TARGET, 0.0), None),
                };
                Ok(self.find_puzzle(r, def, None, &served)?.map(|p| self.puzzle_drill(p, def, String::new(), true)))
            }
            BlockKind::Placement => {
                const SPREAD: [&str; 10] = [
                    "forks",
                    "mates",
                    "loose_pieces",
                    "pins",
                    "back_rank",
                    "discovered",
                    "defenders",
                    "pawns",
                    "king_attack",
                    "calculation",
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
                // The skill whose turn it is, or the next that has puzzles.
                let n = block.mix.len();
                let turn = (0..n).map(|i| skills::skill(&block.mix[(block.done as usize + i) % n]));
                for pick in turn.chain([None]) {
                    let g = self.skill_rating(pick, clock)?;
                    let r = self.pitch_for(&g, pick, block.target, plan.offset, clock)?;
                    if let Some(p) = self.find_puzzle(r, pick, None, &served)? {
                        return Ok(Some(self.puzzle_drill(p, pick, String::new(), true)));
                    }
                }
                Ok(None)
            }
        }
    }

    pub(super) fn advance_session(
        &mut self,
        id: i64,
        d: &Drill,
        r: DrillResult,
        clock: Clock,
        fb: &mut Feedback,
    ) -> Result<()> {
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
            if r.success && (rated || d.kind == DrillKind::Moment) {
                b.solved += 1;
            }
        }
        if rated && d.rated {
            plan.adapt(r.success, r.success && r.hints == 0 && u64::from(r.ms) < QUICK_MS);
        }
        plan.xp += fb.xp;
        let mut more = 0;
        let b = plan.blocks[bi].clone();
        if b.kind == BlockKind::Lesson
            && let Some(skill) = &b.skill
        {
            let examples_done = b.done > lessons::EXAMPLES;
            let practice_done = b.done >= b.count;
            let practice_solved = b.solved;
            if practice_done {
                self.finish_lesson(skill, practice_solved, clock)?;
                more = habits::XP_LESSON_STEP;
            } else if examples_done {
                self.lesson_step(skill, lessons::STEP_EXAMPLES, 0, clock.now_ms)?;
            }
        }
        if b.kind == BlockKind::Habit && b.finished() {
            self.finish_habit_block(&b, clock)?;
        }
        if b.kind == BlockKind::Placement && b.finished() {
            self.store.set_json("placement_done", &true)?;
        }
        plan.xp += more;
        if plan.is_finished() {
            more += self.finish_session(id, &mut plan)?;
            fb.session_done = true;
        } else {
            self.store.save_session(id, &serde_json::to_string(&plan)?, false, plan.xp)?;
        }
        if more > 0 || fb.session_done {
            fb.xp += more;
            let day = if fb.session_done { self.store.plan_day(id)? } else { None };
            self.earn(more, day, clock, fb)?;
        }
        fb.session_xp = plan.xp;
        Ok(())
    }

    fn finish_lesson(&self, skill: &str, solved: u32, clock: Clock) -> Result<()> {
        self.lesson_step(skill, lessons::STEP_PRACTICE, solved.min(3), clock.now_ms)?;
        self.store.set_json(&lesson_key(skill), &clock.now_ms)
    }

    /// Closes a session, and returns the XP for it.
    fn finish_session(&mut self, id: i64, plan: &mut Plan) -> Result<i64> {
        // Bandit reward: rating gained per minute in the focus blocks.
        if let (Some(focus), Some(activity)) = (plan.focus.clone(), plan.activity.clone()) {
            let rows = self.store.skills()?;
            let blocks: Vec<&Block> = plan
                .blocks
                .iter()
                .filter(|b| {
                    matches!(b.kind, BlockKind::Focus | BlockKind::Lesson) && b.skill.as_deref() == Some(focus.as_str())
                })
                .collect();
            let before = blocks.iter().find_map(|b| b.rating_before);
            let minutes = blocks.iter().map(|b| b.ms).sum::<i64>() as f64 / 60_000.0;
            if let (Some(before), Some(row)) = (before, rows.get(&focus))
                && minutes > 0.5
            {
                let reward = ((row.glicko.rating - before) / minutes / 10.0).clamp(-3.0, 3.0);
                let mut arms = self.store.arms()?;
                let arm = arms.entry(activity.clone()).or_default();
                arm.add(reward);
                self.store.save_arm(&activity, arm)?;
            }
        }
        // One where nothing was done is closed, not finished.
        let xp = if plan.done() > 0 { habits::XP_SESSION_DONE } else { 0 };
        plan.xp += xp;
        self.store.save_session(id, &serde_json::to_string(plan)?, true, plan.xp)?;
        Ok(xp)
    }
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use crate::builder::{self, CoreOptions, Quality, SourceInfo};
    use crate::synth::{self, SynthOptions};

    pub(in crate::coach) fn at(day: i64) -> Clock {
        Clock::new(1_765_000_000_000 + day * DAY_MS, 0)
    }

    /// A coach with a small puzzle library, past the placement.
    pub(in crate::coach) fn coach(name: &str) -> Coach {
        let dir = std::env::temp_dir().join(format!("coach-sessions-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (csv, out) = (dir.join("p.csv"), dir.join("core.sqlite"));
        std::fs::write(&csv, synth::rows(&SynthOptions { rows: 6000, seed: 5, invalid_share: 0.0 })).unwrap();
        let opts = CoreOptions {
            quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 },
            per_theme_band: 50,
            per_band: 200,
            ..CoreOptions::default()
        };
        builder::build_core(&csv, &out, &opts, &SourceInfo::default()).unwrap();
        let mut c = Coach::in_memory(4).unwrap();
        c.set_packs(Some(&out), None).unwrap();
        c.set_level(Level::Casual, at(0)).unwrap();
        c.store.set_json("placement_done", &true).unwrap();
        c
    }

    /// A game with a move of the player's in the opening that cost points,
    /// a different one for each `n`.
    fn leak(n: i64) -> GameDigest {
        const PAWNS: [&str; 6] = ["a2a3", "h2h3", "a2a4", "h2h4", "g2g3", "b2b3"];
        let after = [
            "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2",
            "rnbqkbnr/pp1ppppp/8/2p5/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2",
        ];
        let (reply, fen) = [("e7e5", after[0]), ("c7c5", after[1])][(n / 6 % 2) as usize];
        let ply = |ply, fen: &str, uci: &str, mine| OpeningPly {
            ply,
            fen: fen.into(),
            uci: uci.into(),
            san: uci.into(),
            mine,
            ..OpeningPly::default()
        };
        GameDigest {
            id: format!("leak-{n}"),
            site: "test".into(),
            side: "white".into(),
            played_ms: Some(at(-30).now_ms),
            plies: 40,
            opening_plies: vec![
                ply(1, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "e2e4", true),
                ply(2, "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1", reply, false),
                OpeningPly {
                    ep_loss: Some(0.07),
                    best: Some("g1f3".into()),
                    ..ply(3, fen, PAWNS[(n % 6) as usize], true)
                },
            ],
            ..GameDigest::default()
        }
    }

    #[test]
    fn a_pack_without_positions_about_something_ends_neither_lesson_nor_mix() {
        let mut c = coach("missing");
        // No such puzzles: a pack where nothing is won in an endgame.
        let dir = std::env::temp_dir().join(format!("coach-sessions-missing2-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (csv, out) = (dir.join("p.csv"), dir.join("core.sqlite"));
        std::fs::write(
            &csv,
            synth::rows(&SynthOptions { rows: 1500, seed: 5, invalid_share: 0.0 }).replace("crushing", "advantage"),
        )
        .unwrap();
        let opts =
            CoreOptions { quality: Quality { min_popularity: 0, min_plays: 0, max_rd: 200 }, ..CoreOptions::default() };
        builder::build_core(&csv, &out, &opts, &SourceInfo::default()).unwrap();
        c.set_packs(Some(&out), None).unwrap();
        let s = c.start_lesson("conversion", at(0)).unwrap();
        let d = c.session_next(s.id, at(0)).unwrap().unwrap();
        c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, at(0)).unwrap();
        assert!(c.session_next(s.id, at(0)).unwrap().is_none());
        assert!(lessons::is_complete(c.store.lessons().unwrap()["conversion"].step));

        let mut plan = planner::lesson_plan("forks", 1500.0, 0).unwrap();
        plan.blocks[0] = Block {
            kind: BlockKind::Mix,
            skill: None,
            mix: vec!["conversion".into(), "forks".into()],
            count: 4,
            ..plan.blocks[0].clone()
        };
        let drill = c.drill_for_block(&mut plan, 0, at(0)).unwrap().unwrap();
        assert_eq!(drill.skill.as_deref(), Some("forks"));
        plan.blocks[0].mix = vec!["conversion".into()];
        assert!(c.drill_for_block(&mut plan, 0, at(0)).unwrap().is_some_and(|d| d.skill.is_none()));
    }

    fn kinds(s: &SessionView) -> Vec<BlockKind> {
        s.blocks.iter().map(|b| b.kind).collect()
    }

    /// Does everything before the game, and returns that.
    fn until_the_game(c: &mut Coach, session: i64) -> Drill {
        loop {
            let d = c.session_next(session, at(0)).unwrap().unwrap();
            if d.kind == DrillKind::Game {
                return d;
            }
            c.record(&d.id, DrillResult { success: true, ms: 9_000, hints: 0 }, at(0)).unwrap();
        }
    }

    /// Done when (CU3): over 30 days every kind of due work is served within
    /// three days, and no session runs over the planner's limit.
    #[test]
    fn nothing_due_waits_longer_than_three_days() {
        for budget in [5, 10, 20] {
            let mut c = coach(&format!("wait{budget}"));
            let mut rng = Rng::new(u64::from(budget));
            // Two endgames and an opening already on the go.
            for id in ["kqk-centre", "krk-centre"] {
                let d = c.endgame_drill(id, at(-3)).unwrap();
                c.record(&d.id, DrillResult { success: false, ms: 60_000, hints: 0 }, at(-3)).unwrap();
            }
            let mut waited: HashMap<BlockKind, i64> = HashMap::new();
            let mut served: HashMap<BlockKind, u32> = HashMap::new();
            let mut most: HashMap<BlockKind, i64> = HashMap::new();
            for day in 0..30 {
                let now = at(day);
                if day % 4 == 0 {
                    c.record_opening(&leak(day / 4), now).unwrap();
                }
                if day % 7 == 0 {
                    c.ingest_game(&playouts::tests::thrown_away(&format!("won-{day}"), day), now).unwrap();
                }
                let due = |c: &Coach, k| c.store.waiting(k, now.now_ms).unwrap().due > 0;
                let tactics = c.store.due_cards(now.now_ms, 500).unwrap().iter().any(|x| x.kind != CardKind::Opening);
                let mut open = vec![
                    (BlockKind::Review, tactics),
                    (BlockKind::Endgame, due(&c, CardKind::Endgame)),
                    (BlockKind::Opening, due(&c, CardKind::Opening)),
                    (BlockKind::Playout, due(&c, CardKind::Playout)),
                ];
                if budget >= 20 {
                    open.push((BlockKind::Game, true));
                }
                let s = c.start_session(Some(budget), now).unwrap();
                let (plan, _) = c.load_plan(s.id).unwrap();
                // As before, a five-minute session may hold one six-minute lesson.
                let lesson = budget < 10 && kinds(&s).contains(&BlockKind::Lesson);
                assert!(
                    lesson || plan.minutes() <= f64::from(budget) * 1.25,
                    "day {day}: {} of {budget} minutes, {:?}",
                    plan.minutes(),
                    kinds(&s)
                );
                for (kind, waits) in open {
                    let w = waited.entry(kind).or_default();
                    if kinds(&s).contains(&kind) {
                        *w = 0;
                        *served.entry(kind).or_default() += 1;
                    } else if waits {
                        *w += 1;
                        let m = most.entry(kind).or_default();
                        *m = (*m).max(*w);
                    } else {
                        *w = 0;
                    }
                }
                let mut n = 0;
                while let Some(d) = c.session_next(s.id, now).unwrap() {
                    let success = rng.f64() < 0.7;
                    c.record(&d.id, DrillResult { success, ms: 20_000, hints: 0 }, now).unwrap();
                    if d.kind == DrillKind::Game {
                        c.store.set_json("game_played_ms", &now.now_ms).unwrap();
                    }
                    n += 1;
                    assert!(n < 100);
                }
                assert!(c.session(s.id).unwrap().done);
            }
            assert!(most.values().all(|&d| d <= 3), "{budget} minutes: waited {most:?}, served {served:?}");
            let sides = [BlockKind::Endgame, BlockKind::Opening, BlockKind::Playout];
            assert!(sides.iter().all(|k| served[k] >= 5), "{budget} minutes: served {served:?}");
        }
    }

    #[test]
    fn an_endgame_or_a_game_counts_wherever_it_is_played() {
        let mut c = coach("outside");
        let s = c.start_session(Some(20), at(0)).unwrap();
        assert_eq!(kinds(&s), [BlockKind::Endgame, BlockKind::Lesson, BlockKind::Game], "{:?}", s.blocks);
        // A new one, about right for 1300.
        assert_eq!(s.blocks[0].title, "Endgame · Queen mate from the centre");
        let d = c.session_next(s.id, at(0)).unwrap().unwrap();
        assert_eq!((d.kind, d.block), (DrillKind::Endgame, Some(BlockKind::Endgame)));
        // From the list of endgames: another one does not count, this one does.
        for (id, done) in [("kpk-front", 0), ("kqk-centre", 1)] {
            let d = c.endgame_drill(id, at(0)).unwrap();
            c.record(&d.id, DrillResult { success: true, ms: 60_000, hints: 0 }, at(0)).unwrap();
            assert_eq!(c.session(s.id).unwrap().blocks[0].done, done, "{id}");
        }
        let d = until_the_game(&mut c, s.id);
        assert_eq!((d.kind, d.base_min), (DrillKind::Game, Some(10)));
        assert_eq!(c.game_played(9, 30_000, at(0)).unwrap(), None, "too short");
        assert!(!c.session(s.id).unwrap().done);
        let before = c.today(at(0)).unwrap().xp_today;
        let fb = c.game_played(60, 700_000, at(0)).unwrap().unwrap();
        assert!(fb.session_done);
        assert!(c.session(s.id).unwrap().done);
        assert_eq!(c.today(at(0)).unwrap().xp_today, before + habits::XP_SESSION_DONE);
        // Not tomorrow again, but the day after.
        for (day, game) in [(1, false), (2, true)] {
            let s = c.start_session(Some(20), at(day)).unwrap();
            assert_eq!(kinds(&s).contains(&BlockKind::Game), game, "day {day}");
        }
        // With no session open, a game is just a game.
        assert!(!c.game_played(60, 700_000, at(9)).unwrap().unwrap().session_done);
    }

    #[test]
    fn what_can_wait_can_be_put_off() {
        let mut c = coach("later");
        c.record_opening(&leak(0), at(0)).unwrap();
        let s = c.start_session(Some(20), at(0)).unwrap();
        assert_eq!(kinds(&s), [BlockKind::Opening, BlockKind::Lesson, BlockKind::Game]);
        let s = c.put_off(s.id, at(0)).unwrap();
        assert_eq!(s.blocks[0].count, 0);
        // Puzzles cannot be: nothing changes.
        assert_eq!(c.put_off(s.id, at(0)).unwrap().blocks, s.blocks);
        until_the_game(&mut c, s.id);
        c.put_off(s.id, at(0)).unwrap();
        assert_eq!(c.session_next(s.id, at(0)).unwrap(), None);
        assert!(c.session(s.id).unwrap().done);
        // Asked again tomorrow it is still too soon, then its turn comes.
        for (day, game) in [(1, false), (2, true)] {
            let s = c.start_session(Some(20), at(day)).unwrap();
            assert_eq!(kinds(&s).contains(&BlockKind::Game), game, "day {day}");
        }
    }

    #[test]
    fn a_session_from_before_still_opens() {
        let mut c = coach("old");
        let old = r#"{"budget_min":10,"blocks":[{"kind":"Mix","skill":null,"mix":["forks"],"count":1,"done":0,"solved":0,"ms":0,"target":0.75,"why":"w","rating_before":null,"habit":null,"steps":[]}],"offset":0.0,"miss_run":0,"win_run":0,"served":[],"started_ms":0,"xp":0,"focus":null,"activity":null}"#;
        let id = c.store.add_session(at(0).local_day(), at(0).now_ms, old, "daily").unwrap();
        assert_eq!(c.session_next(id, at(0)).unwrap().unwrap().kind, DrillKind::Puzzle);
    }
}
