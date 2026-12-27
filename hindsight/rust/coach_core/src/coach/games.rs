//! Learning from reviewed games.

use super::*;

impl Coach {
    /// Learns from a reviewed game: tags each moment, updates the skills
    /// and their costs, and turns mistakes into cards.
    pub fn ingest_game(&mut self, g: &GameDigest, clock: Clock) -> Result<IngestReport> {
        let mut report = IngestReport { already_known: self.store.has_game(&g.id)?, ..IngestReport::default() };
        if report.already_known {
            return Ok(report);
        }
        let rows = self.store.skills()?;
        let overall = rows.get(OVERALL).map(|r| r.glicko).unwrap_or_default();
        let player = overall.rating;
        let mut losses: HashMap<&'static str, f64> = HashMap::new();
        let mut touched: HashMap<&'static str, (SkillRow, f64)> = HashMap::new();
        let mut events = Vec::new();
        let mut cards = Vec::new();
        let mut card_positions: Vec<String> = Vec::new();

        for m in g.moments.iter().filter(|m| !m.extra) {
            let Ok(start) = chess::parse_fen(&m.fen) else { continue };
            let prev = match (&m.prev_fen, &m.prev_move) {
                (Some(f), Some(mv)) => chess::parse_fen(f).ok().map(|p| (p, mv.clone())),
                _ => None,
            };
            let best_line: Vec<String> = m.best_line.iter().take(6).cloned().collect();
            // Only up to where the line's gain lands: what follows is another story.
            let point = &best_line[..chess::gain_prefix(&start, &best_line)];
            let missed = tagger::tag(&start, point, prev.as_ref().map(|(p, mv)| (p, mv.as_str()))).unwrap_or_default();
            let allowed = chess::legal_move(&start, &m.played)
                .ok()
                .map(|mv| {
                    let mut after = start.clone();
                    after.play_unchecked(mv);
                    let punish: Vec<String> = m.punish_line.iter().take(6).cloned().collect();
                    let point = &punish[..chess::gain_prefix(&after, &punish)];
                    tagger::tag(&after, point, Some((&start, m.played.as_str()))).unwrap_or_default()
                })
                .unwrap_or_default();
            let ids = moment_skills(m, &missed, &allowed, g.base_ms);
            let forcing = chess::legal_move(&start, &m.best).is_ok_and(|mv| {
                let mut after = start.clone();
                after.play_unchecked(mv);
                mv.is_capture() || after.is_check()
            });
            let features = MomentFeatures {
                forcing,
                depth: best_line.len().div_ceil(2) as u32,
                only_move_gap: m.only_move_gap,
            };
            let difficulty = model::moment_difficulty(player, &features);
            let score = if m.kind == "found" { 1.0 } else { 0.0 };
            for id in &ids {
                let entry = touched
                    .entry(id)
                    .or_insert_with(|| {
                        let row = model::skill_or_new(&rows, id, &overall, clock.now_ms);
                        let before = row.glicko.rating;
                        (row, before)
                    });
                model::apply(&mut entry.0, difficulty, MOMENT_RD, score, clock.now_ms);
                if m.kind == "mistake" {
                    *losses.entry(id).or_default() += m.ep_loss / ids.len() as f64;
                }
            }
            match m.kind.as_str() {
                "mistake" => report.mistakes += 1,
                "found" => report.found += 1,
                _ => {} // caught by the blunder check: evidence, but not played
            }
            let theme_list: Vec<String> = missed.iter().map(|t| t.to_string()).collect();
            events.push(EventRow {
                game: g.id.clone(),
                ply: m.ply,
                kind: m.kind.clone(),
                fen: m.fen.clone(),
                played: m.played.clone(),
                best: m.best.clone(),
                ep_loss: m.ep_loss,
                class: m.class.clone(),
                phase: m.phase.clone(),
                motif: m.motif.clone(),
                themes: theme_list.clone(),
                skills: ids.iter().map(|s| s.to_string()).collect(),
                clock_ms: m.clock_ms,
                at_ms: clock.now_ms,
            });
            if (m.kind == "mistake" || m.kind == "caught") && m.ep_loss >= CARD_MIN_LOSS
                && let (Some(pf), Some(pm)) = (&m.prev_fen, &m.prev_move) {
                    let solver = if m.only_move_gap >= ONLY_MOVE_GAP && forcing { 3 } else { 1 };
                    let take = best_line.len().min(2 * solver - 1);
                    let take = if take.is_multiple_of(2) { take - 1 } else { take };
                    let mut moves = vec![pm.clone()];
                    moves.extend(best_line.iter().take(take.max(1)).cloned());
                    if best_line.is_empty() {
                        moves.push(m.best.clone());
                    }
                    let mut card_themes = theme_list.clone();
                    if let Some(skill_theme) = ids.first().and_then(|s| skills::skill(s)).and_then(|s| s.drill_any.first())
                        && card_themes.is_empty() {
                            card_themes.push(skill_theme.to_string());
                        }
                    // The position without its move counters.
                    card_positions.push(m.fen.split(' ').take(4).collect::<Vec<_>>().join(" "));
                    cards.push(CardRow {
                        id: 0,
                        kind: CardKind::Mistake,
                        reference: format!("game:{}:{}", g.id, m.ply),
                        fen: pf.clone(),
                        moves,
                        accepted: m.accepted.clone(),
                        themes: card_themes,
                        skill: ids.first().map(|s| s.to_string()),
                        rating: difficulty.round() as i32,
                        note: m.note.clone(),
                        game: Some(g.id.clone()),
                        memory: None,
                        due_ms: clock.now_ms,
                        last_ms: None,
                        reps: 0,
                        lapses: 0,
                        created_ms: clock.now_ms,
                    });
                }
        }

        let day = clock.local_day();
        let extra = self.game_extra(g, player, clock)?;
        let game_row = GameRow {
            id: g.id.clone(),
            site: g.site.clone(),
            played_ms: g.played_ms,
            added_ms: clock.now_ms,
            side: g.side.clone(),
            result: g.result,
            accuracy: g.accuracy,
            opponent: g.opponent.clone(),
            opponent_rating: g.opponent_rating,
            opening: g.opening.clone(),
            time_control: g.time_control.clone(),
            plies: g.plies,
            mistakes: g.moments.iter().filter(|m| m.kind == "mistake" && m.class != "blunder").count() as u32,
            blunders: g.moments.iter().filter(|m| m.kind == "mistake" && m.class == "blunder").count() as u32,
            ep_lost: g.moments.iter().filter(|m| m.kind == "mistake").map(|m| m.ep_loss).sum(),
            accuracy_by_phase: [g.accuracy_opening, g.accuracy_middlegame, g.accuracy_endgame],
        };
        // The same mistake as in another game: that card comes back now,
        // rather than a second one for the same position.
        let mut fresh = Vec::new();
        for (c, position) in cards.into_iter().zip(&card_positions) {
            match self.store.same_mistake(position, c.moves.get(1).map_or("", String::as_str))? {
                Some(known) => {
                    self.store.bring_due(&known, clock.now_ms)?;
                }
                None => fresh.push(c),
            }
        }
        let cards = fresh;
        self.store.tx(|s| {
            s.add_game(&game_row)?;
            s.add_game_extra(&extra)?;
            for e in &events {
                s.add_event(e)?;
            }
            for c in &cards {
                if s.add_card(c)?.1 {
                    report.cards_created += 1;
                }
            }
            // Impact: every skill gets this game's loss (most get zero).
            let mut all = s.skills()?;
            for def in skills::SKILLS {
                let mut row = match touched.get(def.id) {
                    Some((r, _)) => r.clone(),
                    None => match all.remove(def.id) {
                        Some(r) => r,
                        None => continue, // no evidence yet: nothing to average
                    },
                };
                model::update_impact(&mut row, losses.get(def.id).copied().unwrap_or(0.0));
                s.save_skill(&row, day)?;
            }
            Ok(())
        })?;
        self.games_changed();
        let mut changes: Vec<SkillChange> = touched
            .iter()
            .map(|(id, (row, before))| SkillChange {
                skill: id.to_string(),
                name: skills::skill(id).map_or(*id, |s| s.name).to_string(),
                before: *before,
                after: row.glicko.rating,
            })
            .collect();
        changes.sort_by(|a, b| a.skill.cmp(&b.skill));
        report.skills = changes;
        let mut costs: Vec<Cost> = losses
            .into_iter()
            .filter(|(_, l)| *l > 0.0)
            .map(|(id, l)| Cost { skill: id.to_string(), name: skills::skill(id).map_or(id, |s| s.name).to_string(), points: l })
            .collect();
        costs.sort_by(|a, b| b.points.total_cmp(&a.points));
        report.costs = costs;
        report.opening_leaks = self.record_opening(g, clock)?;
        self.record_facts(g, clock)?;
        if self.record_moments(g, clock)? {
            self.habits_after_game(&g.id, clock)?;
        }

        let mut daily = self.store.daily(day)?;
        daily.xp += habits::XP_GAME_LEARNED;
        report.xp = habits::XP_GAME_LEARNED;
        if !daily.goal_met && daily.xp >= self.goal_xp()? {
            daily.goal_met = true;
        }
        self.store.save_daily(&daily)?;
        Ok(report)
    }

    /// The player's own mistakes that are due, or their opening moves.
    pub fn due_drills(&mut self, openings: bool, clock: Clock) -> Result<Vec<Drill>> {
        let (kind, why) = if openings { (CardKind::Opening, "From your openings.") } else { (CardKind::Mistake, "From your own games.") };
        let cards = self.store.due_of(kind, clock.now_ms, 10)?;
        let drills: Vec<Drill> = cards.iter().map(|c| self.card_drill(c, why.into())).collect();
        for d in &drills {
            self.pending.insert(d.id.clone(), d.clone());
        }
        Ok(drills)
    }

    /// Cards made from a game (for "Learn from this game").
    pub fn game_drills(&mut self, game: &str) -> Result<Vec<Drill>> {
        let cards = self.store.cards_for_game(game)?;
        let drills: Vec<Drill> = cards.iter().map(|c| self.card_drill(c, "From this game.".into())).collect();
        for d in &drills {
            self.pending.insert(d.id.clone(), d.clone());
        }
        Ok(drills)
    }
}
