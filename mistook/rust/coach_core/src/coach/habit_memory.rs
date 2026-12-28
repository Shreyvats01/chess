//! The mistake memory's side of the coach: which habits the player has,
//! what a game did to them, and training one of them.

use super::*;
use crate::mistakes::{
    MOTIFS, Motif,
    habit::{self, GameHabit, Habit, HabitKind, HabitMoment, HabitStatus, Habits},
};
use crate::planner::ProgramDay;

/// Habits the player asked to forget, and when.
const FORGOTTEN_KEY: &str = "habits.forgotten";
const OFF_KEY: &str = "habits.off";
/// When each habit was last trained.
const TRAINED_KEY: &str = "habits.trained";
/// A habit trained this recently rests: spacing works better than cramming.
const REST_MS: i64 = 20 * 3_600_000;
/// How long a fixed habit is news.
const NEWS_MS: i64 = 3 * DAY_MS;
/// Every third review of a habit goes back to the player's own positions.
const OWN_EVERY: u32 = 3;

fn card_ref(key: &str) -> String {
    format!("habit:{key}")
}

/// Why a habit is worth training now, with its numbers.
fn why(h: &Habit) -> String {
    let mut s = if h.status == HabitStatus::Returned { "This one came back. ".to_string() } else { String::new() };
    s.push_str(&h.summary);
    if h.cost >= 0.01 {
        s.push_str(&format!(" It costs you about {:.2} points a game.", h.cost));
    }
    s
}

/// What a habit is: its label without "You ", which all of them start with.
fn does(h: &Habit) -> &str {
    h.label.trim_start_matches("You ")
}

impl Coach {
    /// Habits the player asked to forget, and when.
    pub(super) fn forgotten(&self) -> Result<HashMap<String, i64>> {
        Ok(self.store.get_json(FORGOTTEN_KEY)?.unwrap_or_default())
    }

    /// What was worked out from the games is worked out again.
    pub(super) fn games_changed(&mut self) {
        self.habits = None;
        self.past = None;
    }

    /// Every habit, worked out again only when a game has been added.
    pub fn habits(&mut self) -> Result<Habits> {
        if self.habits.is_none() {
            self.refresh_readings()?;
            let forgotten = self.forgotten()?;
            self.habits = Some(habit::derive(&self.store.moment_games()?, &self.store.moments(None)?, &forgotten));
        }
        Ok(self.habits.clone().unwrap_or_default())
    }

    /// What one game did to the player's habits.
    pub fn game_habits(&mut self, game: &str) -> Result<Vec<GameHabit>> {
        self.refresh_readings()?;
        let forgotten = self.forgotten()?;
        // Only what came before the game matters to it.
        let mut games = self.store.moment_games()?;
        let Some(n) = games.iter().position(|g| g.game == game) else { return Ok(Vec::new()) };
        games.truncate(n + 1);
        Ok(habit::derive_game(&games, &self.store.moments(None)?, &forgotten, game))
    }

    /// A habit that was just fixed, for Today.
    pub(super) fn habit_fixed(&mut self, clock: Clock) -> Result<Option<String>> {
        if !self.habits_enabled()? {
            return Ok(None);
        }
        let fixed = |h: &&Habit| h.status == HabitStatus::Fixed && clock.now_ms - h.status_ms < NEWS_MS;
        Ok(self.habits()?.habits.iter().find(fixed).map(|h| format!("Well done: you no longer {}.", does(h))))
    }

    /// The habit that costs the most, for Today.
    pub(super) fn habit_line(&mut self) -> Result<Option<String>> {
        if !self.habits_enabled()? {
            return Ok(None);
        }
        let habits = self.habits()?.habits;
        let Some(h) = habits.first().filter(|h| h.priority() >= 0.02) else { return Ok(None) };
        Ok(Some(match h.status {
            HabitStatus::Returned => format!("An old habit is back: you {}. Let's work on it.", does(h)),
            _ => format!("{}. {} Let's work on it.", h.label, h.summary),
        }))
    }

    /// Whether habits are trained in the daily session and by review. They
    /// are followed either way.
    pub fn habits_enabled(&self) -> Result<bool> {
        Ok(!self.store.get_json::<bool>(OFF_KEY)?.unwrap_or(false))
    }

    pub fn set_habits_enabled(&mut self, on: bool) -> Result<()> {
        self.store.tx(|s| {
            s.suspend_habits(!on)?;
            s.set_json(OFF_KEY, &!on)
        })
    }

    /// Drops a habit: its mistakes so far no longer count, and its review
    /// card goes. New ones can make it a habit again.
    pub fn forget_habit(&mut self, key: &str, clock: Clock) -> Result<()> {
        habit::parse_key(key).ok_or_else(|| Error::NotFound(key.into()))?;
        let mut forgotten = self.forgotten()?;
        forgotten.insert(key.to_string(), clock.now_ms);
        self.store.tx(|s| {
            s.set_json(FORGOTTEN_KEY, &forgotten)?;
            s.remove_card(&card_ref(key))
        })?;
        self.games_changed();
        Ok(())
    }

    /// Forgets every recorded moment and habit. Games, ratings and the
    /// other cards stay.
    pub fn reset_habits(&mut self) -> Result<()> {
        self.store.tx(|s| {
            s.clear_moments()?;
            for m in MOTIFS {
                for kind in [HabitKind::Missed, HabitKind::Allowed] {
                    s.remove_card(&card_ref(&habit::key(kind, m.id)))?;
                }
            }
            s.set_json(FORGOTTEN_KEY, &HashMap::<String, i64>::new())?;
            s.set_json(TRAINED_KEY, &HashMap::<String, i64>::new())
        })?;
        self.games_changed();
        Ok(())
    }

    /// Called once a new game is recorded: a habit that came back is
    /// reviewed at once.
    pub(super) fn habits_after_game(&mut self, game: &str, clock: Clock) -> Result<()> {
        self.games_changed();
        for g in self.game_habits(game)? {
            if g.became == Some(HabitStatus::Returned) {
                self.store.bring_due(&card_ref(&g.key), clock.now_ms)?;
            }
        }
        Ok(())
    }

    /// The habit to train today: the likely savings of each, with some luck
    /// so that more than one gets its turn, and rest between turns. A plan
    /// may want none today, or its own goal's first.
    pub(super) fn pick_habit(&mut self, day: Option<&ProgramDay>, clock: Clock) -> Result<Option<planner::HabitPick>> {
        if !self.habits_enabled()? || day.is_some_and(|d| !d.wants_habit()) {
            return Ok(None);
        }
        let goal = |key: &str| day.map_or(1.0, |d| d.habit_weight(key));
        let trained: HashMap<String, i64> = self.store.get_json(TRAINED_KEY)?.unwrap_or_default();
        let mut best: Option<(f64, Habit)> = None;
        for h in self.habits()?.habits {
            if h.status == HabitStatus::Fixed || h.priority() <= 0.0 {
                continue;
            }
            let rested = trained.get(&h.key).map_or(i64::MAX, |t| clock.now_ms - t);
            if rested < REST_MS {
                continue;
            }
            let spacing = (rested as f64 / (3 * DAY_MS) as f64).clamp(0.3, 1.0);
            let weight = goal(&h.key) * h.priority() * spacing * (0.4 * self.rng.normal()).exp();
            if weight <= 0.0 {
                continue;
            }
            if best.as_ref().is_none_or(|(w, _)| weight > *w) {
                best = Some((weight, h));
            }
        }
        Ok(best.map(|(_, h)| planner::HabitPick { why: why(&h), skill: h.skill, label: h.label, key: h.key }))
    }

    /// A session on one habit: the player's own moment, what gave it away,
    /// then new positions with the same idea. Drive it with
    /// [`Coach::session_next`].
    pub fn start_habit(&mut self, key: &str, clock: Clock) -> Result<SessionView> {
        let h = self.habits()?.habits.into_iter().find(|h| h.key == key).ok_or_else(|| Error::NotFound(key.into()))?;
        let pick = planner::HabitPick { why: why(&h), skill: h.skill, label: h.label, key: h.key };
        let plan = planner::habit_plan(&pick, self.has_puzzles(), clock.now_ms);
        let id = self.store.add_session(clock.local_day(), clock.now_ms, &serde_json::to_string(&plan)?, "habit")?;
        Ok(self.session_view(id, &plan, false))
    }

    /// The next drill of a habit block. A step with nothing to show (no own
    /// position left, no puzzle) is left out.
    pub(super) fn habit_drill(&mut self, plan: &mut Plan, bi: usize, clock: Clock) -> Result<Option<Drill>> {
        let key = plan.blocks[bi].habit.clone().unwrap_or_default();
        let Some((kind, motif)) = habit::parse_key(&key) else { return Ok(None) };
        loop {
            let block = &plan.blocks[bi];
            let Some(step) = block.steps.get(block.done as usize).copied() else { return Ok(None) };
            let served = plan.served.clone();
            let (target, offset) = (block.target, plan.offset);
            let drill = match step {
                HabitStep::Own => {
                    let d = self.own_moment(&key, &served)?;
                    self.last_puzzle = d.as_ref().and_then(|d| d.puzzle.clone());
                    d
                }
                HabitStep::Why => served.last().and_then(|id| self.habit_question(motif, kind, id)),
                HabitStep::Near => match self.near_puzzle(&key, motif, (target, offset), &served, clock)? {
                    Some(d) => Some(d),
                    None => self.motif_puzzle(motif, target, offset, &served, clock)?,
                },
                HabitStep::Other => {
                    let mut near: Vec<&str> = motif.near.to_vec();
                    self.rng.shuffle(&mut near);
                    let other = near.first().and_then(|id| mistakes::motif(id));
                    match other {
                        Some(o) => self.motif_puzzle(o, target, offset, &served, clock)?,
                        None => None,
                    }
                }
            };
            if let Some(d) = drill {
                return Ok(Some(d));
            }
            let b = &mut plan.blocks[bi];
            b.steps.remove(b.done as usize);
            b.count = b.steps.len() as u32;
        }
    }

    /// One of the habit's own positions, the latest not yet served. For
    /// something missed: find the move. For something allowed: play the
    /// opponent's side and find what the move let them do.
    fn own_moment(&mut self, key: &str, served: &[String]) -> Result<Option<Drill>> {
        let moments: Vec<HabitMoment> =
            self.habits()?.habits.into_iter().find(|h| h.key == key).map(|h| h.moments).unwrap_or_default();
        for m in moments {
            if let Some(d) = self.moment_drill(key, &m)?
                && !served.contains(&d.id)
            {
                return Ok(Some(d));
            }
        }
        Ok(None)
    }

    fn moment_drill(&self, key: &str, h: &HabitMoment) -> Result<Option<Drill>> {
        let Some((kind, motif)) = habit::parse_key(key) else { return Ok(None) };
        if kind == HabitKind::Missed
            && let Some(card) = self.store.active_card(&format!("game:{}:{}", h.game, h.ply))?
        {
            return Ok(Some(self.card_drill(&card, String::new())));
        }
        let rows = self.store.moments(Some(&h.game))?;
        let Some(m) = rows.into_iter().find(|m| m.ply == h.ply && m.kind != "found" && m.played == h.played) else {
            return Ok(None);
        };
        let Ok(start) = chess::parse_fen(&m.fen) else { return Ok(None) };
        let (fen, moves, note) = match kind {
            HabitKind::Missed => {
                let (Some(pf), Some(pm)) = (m.prev_fen, m.prev_move) else { return Ok(None) };
                let line = if m.best_line.is_empty() { vec![m.best] } else { m.best_line };
                let cut = chess::gain_prefix(&start, &line).max(1);
                let mut moves = vec![pm];
                moves.extend_from_slice(&line[..cut]);
                (pf, moves, "You missed this one in your game. What was there?".to_string())
            }
            HabitKind::Allowed => {
                let Ok(played) = chess::legal_move(&start, &m.played) else { return Ok(None) };
                let san = chess::san_line(&start, std::slice::from_ref(&m.played))?.pop().unwrap_or_default();
                let mut after = start.clone();
                shakmaty::Position::play_unchecked(&mut after, played);
                let cut = chess::gain_prefix(&after, &m.punish_line);
                if cut == 0 {
                    return Ok(None);
                }
                let mut moves = vec![m.played];
                moves.extend_from_slice(&m.punish_line[..cut]);
                let verb = if h.caught { "wanted to play" } else { "played" };
                (m.fen, moves, format!("You {verb} {san} here. Take the other side: what did it allow?"))
            }
        };
        Ok(Some(Drill {
            id: format!("moment:{}:{}:{}", h.game, h.ply, kind.as_str()),
            kind: DrillKind::Moment,
            idea: themes::idea_hint(&[motif.themes[0]]).to_string(),
            puzzle: Some(Puzzle {
                id: format!("moment:{}:{}", h.game, h.ply),
                fen,
                moves,
                rating: 0,
                rd: 0,
                popularity: 0,
                plays: 0,
                themes: vec![motif.themes[0].to_string()],
                opening: None,
            }),
            note: Some(note),
            skill: Some(motif.skill.to_string()),
            skill_name: skills::skill(motif.skill).map(|s| s.name.to_string()),
            ..Drill::default()
        }))
    }

    /// "What gave it away?", asked about the position just solved.
    fn habit_question(&mut self, motif: &'static Motif, kind: HabitKind, after: &str) -> Option<Drill> {
        // Only about a position the player has just been through.
        if !(after.starts_with("moment:") || after.starts_with("card:")) {
            return None;
        }
        let puzzle = self.last_puzzle.clone()?;
        let mut others: Vec<&Motif> = motif.near.iter().filter_map(|id| mistakes::motif(id)).collect();
        let mut rest: Vec<&Motif> = MOTIFS.iter().filter(|m| m.id != motif.id && !motif.near.contains(&m.id)).collect();
        self.rng.shuffle(&mut rest);
        others.extend(rest);
        // Never offer another idea the position also shows.
        others.retain(|m| !m.themes.iter().any(|t| puzzle.themes.iter().any(|p| p == t)));
        let mut options: Vec<&'static str> = others.into_iter().take(2).map(|m| m.cue).collect();
        options.push(motif.cue);
        self.rng.shuffle(&mut options);
        let answer = options.iter().position(|o| *o == motif.cue)? as u32;
        let explain = match kind {
            HabitKind::Allowed => motif.guard.to_string(),
            HabitKind::Missed => format!("When you see that in a game, look for {}.", motif.noun),
        };
        Some(Drill {
            id: format!("question:{}", self.rng.next_u64()),
            kind: DrillKind::Question,
            question: Some(Question {
                prompt: "What gave it away?".into(),
                options: options.into_iter().map(String::from).collect(),
                answer,
                explain,
            }),
            puzzle: Some(puzzle),
            ..Drill::default()
        })
    }

    /// A library puzzle with the motif, at the player's level for it.
    fn motif_puzzle(
        &mut self,
        m: &'static Motif,
        target: f64,
        offset: f64,
        served: &[String],
        clock: Clock,
    ) -> Result<Option<Drill>> {
        let def = skills::skill(m.skill);
        let g = self.skill_rating(def, clock)?;
        let r = self.pitch_for(&g, def, target, offset, clock)?;
        let p = self.find_themed(r, m.themes, &[], served)?;
        Ok(p.map(|p| self.puzzle_drill(p, def, String::new(), true)))
    }

    /// Reviewing a habit serves a different position each time: what comes
    /// back is the idea, not the board.
    pub(super) fn habit_card_drill(&mut self, c: &CardRow, served: &[String], clock: Clock) -> Result<Option<Drill>> {
        let key = c.reference.trim_start_matches("habit:").to_string();
        let Some((kind, motif)) = habit::parse_key(&key) else { return Ok(None) };
        let own_turn = c.reps % OWN_EVERY == OWN_EVERY - 1;
        let mut drill = if own_turn { self.own_moment(&key, served)? } else { None };
        if drill.is_none() {
            drill = self.motif_puzzle(motif, planner::TARGET, 0.0, served, clock)?;
        }
        if drill.is_none() && !own_turn {
            drill = self.own_moment(&key, served)?;
        }
        Ok(drill.map(|d| Drill {
            id: format!("card:{}", c.id),
            kind: DrillKind::Card,
            card_id: Some(c.id),
            note: d.note.or_else(|| {
                Some(format!("An old habit: {}. A new position each time.", mistakes::uncapital(motif.label(kind))))
            }),
            ..d
        }))
    }

    /// Schedules the habit after a block on it: the first review comes when
    /// the idea would start to fade.
    pub(super) fn finish_habit_block(&mut self, b: &planner::Block, clock: Clock) -> Result<()> {
        let Some(key) = b.habit.as_deref() else { return Ok(()) };
        let Some((_, motif)) = habit::parse_key(key) else { return Ok(()) };
        let mut trained: HashMap<String, i64> = self.store.get_json(TRAINED_KEY)?.unwrap_or_default();
        trained.insert(key.to_string(), clock.now_ms);
        self.store.set_json(TRAINED_KEY, &trained)?;
        let asked = b.steps.iter().filter(|s| **s != HabitStep::Why).count() as u32;
        if asked == 0 {
            return Ok(());
        }
        let grade = match f64::from(b.solved) / f64::from(asked) {
            s if s >= 0.75 => Grade::Good,
            s if s >= 0.5 => Grade::Hard,
            _ => Grade::Again,
        };
        let (id, _) = self.store.add_card(&CardRow {
            id: 0,
            kind: CardKind::Habit,
            reference: card_ref(key),
            fen: String::new(),
            moves: Vec::new(),
            accepted: Vec::new(),
            themes: motif.themes.iter().map(|t| t.to_string()).collect(),
            skill: Some(motif.skill.to_string()),
            rating: 0,
            note: String::new(),
            game: None,
            memory: None,
            due_ms: clock.now_ms,
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: clock.now_ms,
        })?;
        if let Some(mut card) = self.store.card(id)? {
            self.review_card(&mut card, grade, b.ms.max(0) as u64, clock)?;
        }
        Ok(())
    }
}
