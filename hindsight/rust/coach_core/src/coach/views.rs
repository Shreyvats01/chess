//! Streaks and the Today, Progress and path views.

use super::*;

/// The day a streak was last brought back.
const REPAIRED_KEY: &str = "streak.repaired";

impl Coach {
    pub(super) fn settle_days(&self, clock: Clock) -> Result<()> {
        let today = clock.local_day();
        let Some(last) = self.store.get_json::<i64>("settled_day")? else {
            return self.store.set_json("settled_day", &(today - 1));
        };
        if last >= today - 1 {
            return Ok(());
        }
        let days = self.store.daily_range(last - 400, today)?;
        let freezes: u32 = self.store.get_json("freezes")?.unwrap_or(0);
        let (frozen, left) = habits::settle(&days, last, today, freezes);
        for d in frozen {
            let mut row = self.store.daily(d)?;
            row.freeze_used = true;
            self.store.save_daily(&row)?;
        }
        self.store.set_json("freezes", &left)?;
        self.store.set_json("settled_day", &(today - 1))?;
        Ok(())
    }

    /// A streak that broke in the last days, and what brings it back.
    fn repair(&self, day: i64) -> Result<Option<(Vec<i64>, Repair)>> {
        let last: Option<i64> = self.store.get_json(REPAIRED_KEY)?;
        if last.is_some_and(|d| day - d < habits::REPAIR_EVERY) {
            return Ok(None);
        }
        let need = 2 * self.goal_xp()?;
        let left = (need - self.store.daily(day)?.xp).max(0);
        let broken = habits::broken(&self.store.daily_range(day - 1000, day)?, day);
        Ok(broken.map(|(missed, days)| (missed, Repair { days, xp_left: left })))
    }

    /// Brings a broken streak back after a day of twice the goal.
    pub(super) fn settle_repair(&self, day: i64) -> Result<()> {
        if self.store.daily(day)?.xp < 2 * self.goal_xp()? {
            return Ok(());
        }
        if let Some((missed, r)) = self.repair(day)?
            && r.xp_left == 0
        {
            for d in missed {
                let row = DailyRow { freeze_used: true, ..self.store.daily(d)? };
                self.store.save_daily(&row)?;
            }
            self.store.set_json(REPAIRED_KEY, &day)?;
        }
        Ok(())
    }

    pub fn streak(&self, clock: Clock) -> Result<Streak> {
        let today = clock.local_day();
        Ok(habits::streak(&self.store.daily_range(today - 1000, today)?, today))
    }

    pub(super) fn weekly(&self, clock: Clock) -> Result<Weekly> {
        let today = clock.local_day();
        let days: Vec<DailyRow> = self.store.daily_range(today - 6, today)?;
        let mut w = Weekly {
            xp: days.iter().map(|d| d.xp).sum(),
            active_days: days.iter().filter(|d| d.xp > 0).count() as u32,
            puzzles: days.iter().map(|d| d.puzzles).sum(),
            solved: days.iter().map(|d| d.solved).sum(),
            reviews: days.iter().map(|d| d.reviews).sum(),
            minutes: days.iter().map(|d| d.ms).sum::<i64>() as f64 / 60_000.0,
            ..Weekly::default()
        };
        let now = self.store.skills()?;
        let then = self.store.skills_as_of(today - 7)?;
        if let (Some(n), Some(t)) = (now.get(OVERALL), then.get(OVERALL)) {
            w.rating_change = n.glicko.rating - t.0;
        }
        w.most_improved = skills::SKILLS
            .iter()
            .filter_map(|s| {
                let n = now.get(s.id)?;
                let before = then.get(s.id).map_or(n.glicko.rating, |t| t.0);
                Some(SkillChange { skill: s.id.into(), name: s.name.into(), before, after: n.glicko.rating })
            })
            .filter(|c| c.after - c.before >= 10.0)
            .max_by(|a, b| (a.after - a.before).total_cmp(&(b.after - b.before)));
        Ok(w)
    }

    pub(super) fn coach_line(&mut self, t: &Today, costs: &[Cost], clock: Clock) -> Result<String> {
        if !t.has_puzzles && t.games == 0 {
            return Ok("Analyse a game or get the puzzle library to start training.".into());
        }
        if t.has_puzzles && !t.placement_done {
            return Ok("Welcome! Start with ten puzzles so I can find your level.".into());
        }
        if t.goal_met {
            return Ok("Goal done for today. Anything more is a bonus.".into());
        }
        if let Some(line) = self.program_line(clock)? {
            return Ok(line);
        }
        if let Some(line) = self.habit_fixed(clock)? {
            return Ok(line);
        }
        if let Some(line) = self.week_line()? {
            return Ok(line);
        }
        if let Some(line) = self.habit_line()? {
            return Ok(line);
        }
        if let Some(c) = costs.first().filter(|c| c.points >= 0.02) {
            let what = crate::program::goal_noun(&format!("skill:{}", c.skill));
            return Ok(format!(
                "{} cost you the most lately: about {:.2} points a game. Let's work on it.",
                program::capital(&what),
                c.points
            ));
        }
        if t.streak.current > 0 && t.badges_shown {
            let left = (t.goal_xp - t.xp_today).max(0);
            return Ok(format!("Keep your {}-day streak going: {left} XP to go today.", t.streak.current));
        }
        if t.due_cards > 0 {
            return Ok(format!("{} positions are ready for review.", t.due_cards));
        }
        Ok("A few minutes a day adds up. Let's train.".into())
    }

    /// Everything the Today tab shows.
    pub fn today(&mut self, clock: Clock) -> Result<Today> {
        self.settle_program(clock)?;
        self.settle_days(clock)?;
        let day = clock.local_day();
        let daily = self.store.daily(day)?;
        let skills_rows = self.store.skills()?;
        let overall = skills_rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let session = match self.store.session_for_day(day)? {
            Some(id) => Some(self.session(id)?),
            None => None,
        };
        // Yesterday's double day counts, even when the app was not opened since.
        self.settle_repair(day - 1)?;
        self.settle_repair(day)?;
        let mut t = Today {
            coach_line: String::new(),
            repair: self.repair(day)?.map(|(_, r)| r),
            days_met: self.store.days_met()?,
            badges_shown: self.badges_shown()?,
            streak: self.streak(clock)?,
            freezes: self.store.get_json("freezes")?.unwrap_or(0),
            xp_today: daily.xp,
            goal_xp: self.goal_xp()?,
            goal_met: daily.goal_met,
            due_cards: self.store.count_due(clock.now_ms)?,
            new_mistakes: self.store.new_mistake_cards(100)?.len() as u32,
            budget_min: self.budget_min()?,
            session,
            has_puzzles: self.has_puzzles(),
            placement_done: self.placement_done()?,
            games: self.store.games(100_000)?.len() as u32,
            rating: overall.rating,
            rating_rd: overall.rd,
            weekly: self.weekly(clock)?,
        };
        let costs = self.costs()?;
        t.coach_line = self.coach_line(&t, &costs, clock)?;
        Ok(t)
    }

    pub(super) fn costs(&self) -> Result<Vec<Cost>> {
        let rows = self.store.skills()?;
        let mut costs: Vec<Cost> = skills::SKILLS
            .iter()
            .filter_map(|s| rows.get(s.id).filter(|r| r.impact_games >= 3).map(|r| (s, r)))
            .map(|(s, r)| Cost { skill: s.id.into(), name: s.name.into(), points: r.impact })
            .filter(|c| c.points > 0.005)
            .collect();
        costs.sort_by(|a, b| b.points.total_cmp(&a.points));
        Ok(costs)
    }

    // ----------------------------------------------------- progress --

    pub fn progress(&self, clock: Clock) -> Result<Progress> {
        let today = clock.local_day();
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let then = self.store.skills_as_of(today - 30)?;
        let lessons = self.store.lessons()?;
        let mut skills_view: Vec<SkillView> = skills::SKILLS
            .iter()
            .map(|s| {
                let row = model::skill_or_new(&rows, s.id, &overall, clock.now_ms);
                SkillView {
                    id: s.id.into(),
                    name: s.name.into(),
                    blurb: s.blurb.into(),
                    group: group_name(s.group).into(),
                    rating: row.glicko.rating,
                    rd: row.glicko.rd,
                    provisional: row.glicko.rd > 110.0 || row.n < 5,
                    evidence: row.n,
                    points_per_game: row.impact,
                    games: row.impact_games,
                    priority: model::priority(&row, &overall),
                    change_30d: then.get(s.id).map_or(0.0, |t| row.glicko.rating - t.0),
                    lesson_step: lessons.get(s.id).map_or(0, |l| l.step),
                }
            })
            .collect();
        skills_view.sort_by(|a, b| b.priority.total_cmp(&a.priority));

        let games = self.store.games(500)?;
        let n = games.len() as f64;
        let mut summary = GamesSummary { games: games.len() as u32, ..GamesSummary::default() };
        if !games.is_empty() {
            let acc: Vec<f64> = games.iter().filter_map(|g| g.accuracy).collect();
            summary.accuracy = (!acc.is_empty()).then(|| acc.iter().sum::<f64>() / acc.len() as f64);
            summary.recent_accuracy =
                games.iter().take(20).filter_map(|g| g.accuracy).collect::<Vec<_>>().into_iter().rev().collect();
            summary.mistakes_per_game = games.iter().map(|g| f64::from(g.mistakes)).sum::<f64>() / n;
            summary.blunders_per_game = games.iter().map(|g| f64::from(g.blunders)).sum::<f64>() / n;
            summary.accuracy_by_phase = (0..3)
                .map(|i| {
                    let v: Vec<f64> = games.iter().filter_map(|g| g.accuracy_by_phase[i]).collect();
                    (!v.is_empty()).then(|| v.iter().sum::<f64>() / v.len() as f64)
                })
                .collect();
            let events = self.store.events(None)?;
            let mistakes: Vec<&EventRow> = events.iter().filter(|e| e.kind == "mistake").collect();
            let total: f64 = mistakes.iter().map(|e| e.ep_loss).sum();
            let tt: Vec<&&EventRow> = mistakes.iter().filter(|e| e.skills.iter().any(|s| s == "time")).collect();
            summary.time_trouble_mistakes = tt.len() as u32;
            summary.time_trouble_share =
                if total > 0.0 { tt.iter().map(|e| e.ep_loss).sum::<f64>() / total } else { 0.0 };
        }

        let mut by_opening: HashMap<String, (u32, f64, Vec<f64>)> = HashMap::new();
        for g in &games {
            let (Some(o), Some(r)) = (&g.opening, g.result) else { continue };
            let family = o.split(':').next().unwrap_or(o).trim().to_string();
            let e = by_opening.entry(family).or_default();
            e.0 += 1;
            e.1 += r;
            if let Some(a) = g.accuracy {
                e.2.push(a);
            }
        }
        let mut openings: Vec<OpeningView> = by_opening
            .into_iter()
            .map(|(name, (games, score, acc))| OpeningView {
                name,
                games,
                score: score / f64::from(games),
                accuracy: (!acc.is_empty()).then(|| acc.iter().sum::<f64>() / acc.len() as f64),
            })
            .collect();
        openings.sort_by(|a, b| b.games.cmp(&a.games).then(a.name.cmp(&b.name)));

        let recent = self.store.attempts_since(clock.now_ms - 30 * DAY_MS)?;
        let strengths = self.strengths(clock)?;
        Ok(Progress {
            rating: overall.rating,
            rating_rd: overall.rd,
            rating_history: self
                .store
                .skill_history(OVERALL, today - 180)?
                .into_iter()
                .map(|(d, r, _, _)| (d, r))
                .collect(),
            skills: skills_view,
            costs: self.costs()?,
            games: summary,
            openings,
            knowledge: self.knowledge()?.report(),
            knowledge_off: self.knowledge_off()?,
            puzzles: u32::try_from(self.store.attempt_count()?).unwrap_or(u32::MAX),
            puzzles_30d: recent.len() as u32,
            puzzles_solved_30d: recent.iter().filter(|a| a.success).count() as u32,
            cards: self.store.count_cards()?,
            due_cards: self.store.count_due(clock.now_ms)?,
            reviews: u32::try_from(self.store.review_count()?).unwrap_or(u32::MAX),
            slips: self.slips()?,
            suggested_bot: strength::suggested_bot(
                strengths.iter().find(|s| s.rd.is_some()),
                rows.get(OVERALL).map(|r| r.glicko.rating),
                crate::badges::PUZZLES_ABOVE,
            ),
            strength: strengths,
        })
    }

    /// How strong the player is in games, on each scale they have games on:
    /// against the bots first.
    pub fn strengths(&self, clock: Clock) -> Result<Vec<Strength>> {
        Ok(strength::scales(&self.store.rated_games()?, clock.now_ms))
    }

    /// The skill path, most useful unit first.
    pub fn path(&self, clock: Clock) -> Result<Vec<PathUnit>> {
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let lessons_rows = self.store.lessons()?;
        let ranked = model::ranked(&rows, &overall, clock.now_ms);
        let has_games = rows.values().any(|r| r.impact_games > 0);
        let mut out: Vec<(f64, PathUnit)> = lessons::units()
            .iter()
            .map(|u| {
                let def = skills::skill(&u.skill).expect("unit skill");
                let l = lessons_rows.get(&u.skill).copied().unwrap_or_default();
                let prio = ranked.iter().find(|(d, _, _)| d.id == def.id).map_or(0.0, |(_, _, p)| *p);
                let row = model::skill_or_new(&rows, def.id, &overall, clock.now_ms);
                let key = if has_games { prio / f64::from(u.tier).sqrt() } else { 1.0 / f64::from(u.tier) + prio };
                (
                    key,
                    PathUnit {
                        unit: u.clone(),
                        skill_name: def.name.into(),
                        step: l.step,
                        stars: l.stars,
                        complete: lessons::is_complete(l.step),
                        recommended: false,
                        rating: row.glicko.rating,
                    },
                )
            })
            .collect();
        out.sort_by(|a, b| a.1.complete.cmp(&b.1.complete).then(b.0.total_cmp(&a.0)));
        let mut units: Vec<PathUnit> = out.into_iter().map(|(_, u)| u).collect();
        if let Some(first) = units.iter_mut().find(|u| !u.complete) {
            first.recommended = true;
        }
        Ok(units)
    }

    /// A lesson outside a session: the concept, then examples and practice
    /// through [`TrainMode::Skill`].
    pub fn lesson_concept(&mut self, skill: &str) -> Result<Drill> {
        let def = skills::skill(skill).ok_or_else(|| Error::NotFound(skill.into()))?;
        let unit = lessons::unit(skill).ok_or_else(|| Error::NotFound(skill.into()))?.clone();
        let d = Drill {
            id: format!("concept:{skill}"),
            kind: DrillKind::Concept,
            unit: Some(unit),
            skill: Some(def.id.into()),
            skill_name: Some(def.name.into()),
            why: def.blurb.into(),
            ..Drill::default()
        };
        self.pending.insert(d.id.clone(), d.clone());
        Ok(d)
    }
}
