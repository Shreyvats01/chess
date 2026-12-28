//! The badges as the app shows them, and the news of new steps.

use super::{quests::month_view, *};
use crate::{
    badges::{self, BadgeDef, Proof, Rank},
    store::GameExtra,
};

/// Set once the player has seen what their history had already earned.
const STARTED_KEY: &str = "badges.started";
const HIDDEN_KEY: &str = "badges.hidden";
/// When the player last saw what was new.
const SEEN_KEY: &str = "badges.seen_ms";

/// One badge, as far as the player has come.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BadgeView {
    pub id: String,
    pub name: String,
    pub what: String,
    /// What counts and what does not.
    pub rule: String,
    pub value: u32,
    /// Steps earned, and where that stands. None before the first.
    pub step: u32,
    pub rank: Option<Rank>,
    /// What the next step takes, and how much is missing. None at the end.
    pub next: Option<u32>,
    pub left: u32,
    /// What the badge says of the player, empty before the first step.
    pub said: String,
    /// "10 more to Bishop."
    pub to_next: String,
    pub earned: Vec<BadgeStep>,
    /// What each step takes: up to the King, or to the next crown.
    pub ladder: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BadgeStep {
    pub step: u32,
    pub at_ms: i64,
    pub value: u32,
}

/// A badge that took one or more steps.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BadgeNews {
    pub id: String,
    pub name: String,
    pub step: u32,
    pub rank: Rank,
    /// It reached a new piece, rather than a step within one.
    pub new_piece: bool,
    pub value: u32,
    pub said: String,
    pub to_next: String,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Moments {
    /// The first time: all of it was earned before there were badges.
    pub first: bool,
    /// New pieces first.
    pub news: Vec<BadgeNews>,
    /// Months whose badge was earned.
    pub months: Vec<MonthView>,
    pub finds: Vec<Find>,
    /// Records that were beaten.
    pub records: Vec<Record>,
    /// The level reached since the last time.
    pub level: Option<LevelNews>,
    /// The length of the streak, when it has just become one worth marking.
    pub streak: Option<u32>,
}

/// One of the games, puzzles or positions that earned a step.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ProofItem {
    pub kind: Proof,
    pub id: String,
    pub title: String,
    pub detail: String,
    pub at_ms: Option<i64>,
    pub fen: Option<String>,
    /// The game it is from, to open.
    pub game: Option<String>,
}

impl Moments {
    pub fn is_empty(&self) -> bool {
        self.news.is_empty()
            && self.months.is_empty()
            && self.finds.is_empty()
            && self.records.is_empty()
            && self.level.is_none()
            && self.streak.is_none()
    }
}

fn to_next(def: &BadgeDef, step: u32, value: u32) -> String {
    let Some(need) = def.threshold(step + 1) else { return "The top of this one.".into() };
    let goal = match badges::rank(step + 1) {
        Some(r) if r.crowns == 1 => "your first crown".to_string(),
        Some(r) if r.crowns > 1 => "the next crown".to_string(),
        Some(r) if badges::new_piece(step + 1) => r.piece.name().to_string(),
        _ => "the next step".to_string(),
    };
    if def.id == "ladder" {
        format!("Beat {need} for {goal}.")
    } else {
        format!("{} more to {goal}.", need.saturating_sub(value).max(1))
    }
}

impl Coach {
    /// Adds what the player has earned since the last time, from their
    /// whole history.
    fn award(&mut self) -> Result<Vec<(String, i64)>> {
        let kept: Vec<(String, i64)> =
            self.habits()?.habits.iter().filter_map(|h| Some((h.key.clone(), h.kept_ms?))).collect();
        self.store.tx(|s| badges::award(s, &kept))?;
        Ok(kept)
    }

    /// Every badge, with its ladder and how far the player is.
    pub fn badges(&mut self) -> Result<Vec<BadgeView>> {
        let kept = self.award()?;
        let mut earned: HashMap<String, Vec<BadgeStep>> = HashMap::new();
        for s in self.store.steps()? {
            earned.entry(s.badge).or_default().push(BadgeStep { step: s.step, at_ms: s.at_ms, value: s.value });
        }
        badges::badges()
            .iter()
            .map(|def| {
                let earned = earned.remove(&def.id).unwrap_or_default();
                let step = earned.last().map_or(0, |s| s.step);
                // What was earned stays, whatever became of the evidence.
                let now = badges::evidence(&self.store, &def.id, &kept)?.last().map_or(0, |e| e.value);
                let value = now.max(def.threshold(step).unwrap_or(0));
                let next = def.threshold(step + 1);
                Ok(BadgeView {
                    id: def.id.clone(),
                    name: def.name.clone(),
                    what: def.what.clone(),
                    rule: def.rule.clone(),
                    value,
                    step,
                    rank: badges::rank(step),
                    next,
                    left: next.map_or(0, |n| n.saturating_sub(value)),
                    said: if step == 0 { String::new() } else { def.said(value) },
                    to_next: to_next(def, step, value),
                    earned,
                    ladder: (1..=badges::KING_STEPS.max(step + 1)).map_while(|s| def.threshold(s)).collect(),
                })
            })
            .collect()
    }

    /// What was earned and has not been shown yet: news for the end of a
    /// session or a game. Each badge is told once, at its highest step.
    pub fn moments(&mut self, clock: Clock) -> Result<Moments> {
        self.award()?;
        self.settle_quests(clock)?;
        self.month(clock)?;
        self.store.begin()?;
        match self.scan_finds(clock).and_then(|()| self.settle_records(clock)) {
            Ok(()) => self.store.commit()?,
            Err(e) => {
                self.store.rollback();
                return Err(e);
            }
        }
        let first = self.store.get(STARTED_KEY)?.is_none();
        let seen: i64 = self.store.get_json(SEEN_KEY)?.unwrap_or(0);
        let mut fresh: HashMap<String, Vec<badges::StepRow>> = HashMap::new();
        for s in self.store.steps()?.into_iter().filter(|s| !s.seen) {
            fresh.entry(s.badge.clone()).or_default().push(s);
        }
        let mut news: Vec<BadgeNews> = badges::badges()
            .iter()
            .filter_map(|def| {
                let steps = fresh.remove(&def.id)?;
                let top = steps.last()?;
                Some(BadgeNews {
                    id: def.id.clone(),
                    name: def.name.clone(),
                    step: top.step,
                    rank: badges::rank(top.step)?,
                    new_piece: steps.iter().any(|s| badges::new_piece(s.step)),
                    value: top.value,
                    said: def.said(top.value),
                    to_next: to_next(def, top.step, top.value),
                })
            })
            .collect();
        news.sort_by_key(|n| (!n.new_piece, std::cmp::Reverse(n.step)));
        let months = self.store.month_badges()?;
        let out = Moments {
            first,
            news,
            months: months.iter().filter(|m| m.earned_ms.is_some_and(|at| at > seen)).map(month_view).collect(),
            finds: self.finds()?.into_iter().filter(|f| f.at_ms > seen).collect(),
            records: self.fresh_records(clock)?,
            level: self.level_news(clock)?,
            streak: self.milestone_news(clock)?,
        };
        if first && out.is_empty() {
            // A new player: the first step will be news like any other.
            self.see_moments(clock)?;
        }
        Ok(out)
    }

    /// A game that would count once it is reviewed to the end.
    pub fn review_open(&self, game: &str) -> Result<bool> {
        let g = self.store.game_extras()?.into_iter().find(|g| g.game == game);
        Ok(g.is_some_and(|g| g.reviewed_ms.is_none() && g.own_moves >= badges::GAME_MOVES))
    }

    /// Whether the app shows quests, badges and streaks at all.
    pub fn badges_shown(&self) -> Result<bool> {
        Ok(!self.store.get_json::<bool>(HIDDEN_KEY)?.unwrap_or(false))
    }

    /// Hiding them changes nothing about what they count.
    pub fn show_badges(&mut self, on: bool) -> Result<()> {
        self.store.set_json(HIDDEN_KEY, &!on)
    }

    /// The player has seen all of it.
    pub fn see_moments(&mut self, clock: Clock) -> Result<()> {
        self.store.tx(|s| {
            s.see_steps()?;
            s.set_json(SEEN_KEY, &clock.now_ms)?;
            s.set(STARTED_KEY, "1")
        })?;
        self.see_days(clock)?;
        self.see_records()
    }

    /// The games, puzzles or positions that earned a step.
    pub fn badge_proof(&mut self, id: &str, step: u32) -> Result<Vec<ProofItem>> {
        let def = badges::badge(id).ok_or_else(|| Error::NotFound(format!("badge {id}")))?;
        let row = self.store.steps()?.into_iter().find(|s| s.badge == id && s.step == step);
        let row = row.ok_or_else(|| Error::NotFound(format!("step {step} of {id}")))?;
        let mut out = Vec::new();
        for item in row.proof.iter().rev() {
            let blank = ProofItem {
                kind: def.proof,
                id: item.clone(),
                title: String::new(),
                detail: String::new(),
                at_ms: None,
                fen: None,
                game: None,
            };
            // What is no longer there is left out.
            let found = match def.proof {
                Proof::Game => self.store.game(item)?.map(|g| {
                    let rating = g
                        .opponent_rating
                        .map(|r| r.to_string())
                        .filter(|r| !g.opponent.as_ref().is_some_and(|o| o.ends_with(r)));
                    let name = [g.opponent.clone(), rating].into_iter().flatten().collect::<Vec<_>>().join(" ");
                    ProofItem {
                        title: if name.is_empty() { "A game".into() } else { name },
                        detail: match g.result {
                            Some(1.0) => "Won",
                            Some(0.0) => "Lost",
                            Some(_) => "Drawn",
                            None => "",
                        }
                        .into(),
                        at_ms: Some(g.played_ms.unwrap_or(g.added_ms)),
                        game: Some(item.clone()),
                        ..blank
                    }
                }),
                Proof::Puzzle => match self.store.first_attempt(item)? {
                    Some(a) => Some(ProofItem {
                        title: a
                            .themes
                            .iter()
                            .find_map(|t| themes::text(t))
                            .map_or_else(|| "A puzzle".into(), |t| t.name.to_string()),
                        detail: format!("Rated {}", a.rating),
                        at_ms: Some(a.at_ms),
                        fen: self.puzzle_by_id(item)?.map(|p| p.fen),
                        ..blank
                    }),
                    None => None,
                },
                Proof::Card => match item.parse().ok().map(|n| self.store.card(n)).transpose()?.flatten() {
                    Some(c) => Some(ProofItem {
                        title: match c.kind {
                            CardKind::Opening => "From your openings",
                            CardKind::Endgame => "An endgame",
                            CardKind::Playout => "Played out again",
                            CardKind::Mistake => "From your game",
                            _ => "A puzzle you once missed",
                        }
                        .into(),
                        detail: c.note,
                        fen: Some(c.fen),
                        game: c.game,
                        ..blank
                    }),
                    None => None,
                },
                Proof::Habit => mistakes::habit::parse_key(item)
                    .map(|(kind, m)| ProofItem { title: m.label(kind).to_string(), ..blank }),
                Proof::Endgame => crate::endgames::get(item).map(|e| ProofItem {
                    title: e.title.clone(),
                    fen: Some(e.fen.clone()),
                    ..blank
                }),
                Proof::Lesson => lessons::unit(item).map(|u| ProofItem { title: u.title.clone(), ..blank }),
                Proof::Day => item.parse::<i64>().ok().map(|d| ProofItem {
                    title: "Goal met".into(),
                    at_ms: Some(badges::noon(d)),
                    ..blank
                }),
                Proof::Week => self.week_proof(item, blank)?,
            };
            out.extend(found);
        }
        Ok(out)
    }

    /// "Week 3: Apply", with the days it took.
    fn week_proof(&self, item: &str, blank: ProofItem) -> Result<Option<ProofItem>> {
        let Some((program, week)) =
            item.split_once(':').and_then(|(p, w)| Some((p.parse().ok()?, w.parse::<u32>().ok()?)))
        else {
            return Ok(None);
        };
        Ok(self.store.program_weeks(program)?.into_iter().find(|w| w.week == week).map(|w| ProofItem {
            title: format!("Week {week}: {}", w.purpose),
            detail: format!("{} days of training", w.trained),
            at_ms: Some(badges::noon(w.first_day)),
            ..blank
        }))
    }

    /// The player went through a game's review to the end. None when that
    /// was known, or the coach has not learned the game.
    pub fn mark_reviewed(&mut self, game: &str, clock: Clock) -> Result<Option<Feedback>> {
        if !self.store.mark_reviewed(game, clock.now_ms)? {
            return Ok(None);
        }
        let long = self.store.game_extra_moves(game)?.is_some_and(|n| n >= badges::GAME_MOVES);
        let mut fb = Feedback { xp: if long { habits::XP_GAME_REVIEWED } else { 0 }, ..Feedback::default() };
        self.earn(fb.xp, None, clock, &mut fb)?;
        Ok(Some(fb))
    }

    /// What a new game was, for the badges, as far as it can be told now.
    pub(super) fn game_extra(&self, g: &GameDigest, puzzles: f64, clock: Clock) -> Result<GameExtra> {
        let own_moves = (g.plies + u32::from(g.side == "white")) / 2;
        let bot = g.mode.as_deref() == Some("bot");
        let fair = !bot || {
            let strength =
                self.strengths(clock)?.into_iter().find(|s| s.rd.is_some() && s.needs == 0).map(|s| s.rating);
            badges::fair_bot(
                g.bot_strength.or(g.opponent_rating),
                g.unaided,
                strength,
                self.store.best_bot_beaten()?,
                puzzles,
            )
        };
        let ep = g.moves.iter().map(|m| m.ep_before);
        Ok(GameExtra {
            game: g.id.clone(),
            mode: g.mode.clone().unwrap_or_else(|| "own".into()),
            unaided: g.unaided,
            own_moves,
            best_ep: ep.clone().reduce(f64::max),
            worst_ep: ep.reduce(f64::min),
            counts: fair && own_moves >= badges::GAME_MOVES,
            bot_strength: g.bot_strength,
            own_rating: g.own_rating,
            ..GameExtra::default()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bot_counts_for_how_strong_it_plays() {
        let mut c = Coach::in_memory(1).unwrap();
        let win = |id: &str, name: i32, strength: i32| GameDigest {
            id: id.into(),
            side: "white".into(),
            result: Some(1.0),
            opponent: Some(format!("Human {name}")),
            opponent_rating: Some(name),
            bot_strength: Some(strength),
            plies: 60,
            mode: Some("bot".into()),
            unaided: Some(true),
            ..GameDigest::default()
        };
        c.ingest_game(&win("a", 2600, 1720), at(0)).unwrap();
        let ladder = |c: &mut Coach| c.badges().unwrap().into_iter().find(|b| b.id == "ladder").unwrap().value;
        assert_eq!(ladder(&mut c), 1720);
        // Ten games in, the player's own strength decides what is fair.
        for i in 0..12 {
            let lost = GameDigest { result: Some(0.0), ..win(&format!("l{i}"), 1000, 1000) };
            c.ingest_game(&lost, at(1)).unwrap();
        }
        let s = c.strengths(at(1)).unwrap().remove(0);
        assert!((s.games, s.needs) == (13, 0) && s.rating < 1100.0, "{s:?}");
        c.ingest_game(&win("weak", 800, 850), at(2)).unwrap();
        assert!(c.store.game_extras().unwrap().iter().find(|g| g.game == "weak").unwrap().counts);
    }

    fn at(day: i64) -> Clock {
        Clock::new(1_765_000_000_000 + day * DAY_MS, 0)
    }

    fn game(id: &str, result: f64, eps: [f64; 2]) -> GameDigest {
        GameDigest {
            id: id.into(),
            side: "white".into(),
            result: Some(result),
            opponent: Some("Anna".into()),
            opponent_rating: Some(1450),
            plies: 60,
            moves: eps
                .iter()
                .enumerate()
                .map(|(i, e)| MoveFact { ply: 21 + 2 * i as u32, ep_before: *e, ..MoveFact::default() })
                .collect(),
            ..GameDigest::default()
        }
    }

    fn view(c: &mut Coach, id: &str) -> BadgeView {
        c.badges().unwrap().into_iter().find(|b| b.id == id).unwrap()
    }

    #[test]
    fn games_earn_steps_with_their_proof() {
        let mut c = Coach::in_memory(1).unwrap();
        assert_eq!(c.moments(at(0)).unwrap(), Moments { first: true, ..Moments::default() });
        c.ingest_game(&game("a", 1.0, [0.5, 0.9]), at(0)).unwrap();
        c.ingest_game(&game("b", 0.5, [0.1, 0.85]), at(1)).unwrap();
        c.ingest_game(&GameDigest { plies: 30, ..game("short", 1.0, [0.5, 0.9]) }, at(2)).unwrap();
        let closer = view(&mut c, "closer");
        assert_eq!((closer.value, closer.step, closer.next, closer.left), (1, 1, Some(2), 1));
        assert_eq!(closer.said, "You won a game you were winning.");
        assert_eq!(closer.to_next, "1 more to the next step.");
        assert_eq!(closer.ladder.len(), 18);
        assert_eq!(view(&mut c, "escape_artist").value, 1);
        // Two clean games of enough moves, the short one left out.
        let clean = view(&mut c, "clean_game");
        assert_eq!((clean.value, clean.step), (2, 2));
        assert_eq!(clean.earned.iter().map(|s| s.at_ms).collect::<Vec<_>>(), [at(0).now_ms, at(1).now_ms]);
        let proof = c.badge_proof("clean_game", 2).unwrap();
        assert_eq!(
            (proof.len(), proof[0].title.as_str(), proof[0].detail.as_str(), proof[0].game.as_deref()),
            (1, "Anna 1450", "Drawn", Some("b"))
        );

        let m = c.moments(at(2)).unwrap();
        assert!(!m.first && m.news.iter().all(|n| n.new_piece && n.rank.piece == badges::Piece::Pawn), "{m:?}");
        assert_eq!(
            m.news.iter().map(|n| (n.id.as_str(), n.step)).collect::<Vec<_>>(),
            [("clean_game", 2), ("closer", 1), ("escape_artist", 1)]
        );
        assert_eq!(c.moments(at(2)).unwrap(), m, "until they have seen it");
        c.see_moments(at(2)).unwrap();
        assert_eq!(c.moments(at(3)).unwrap(), Moments::default());
        assert!(c.badge_proof("clean_game", 3).is_err() && c.badge_proof("nope", 1).is_err());
    }

    #[test]
    fn bots_count_without_help_and_near_your_strength() {
        let mut c = Coach::in_memory(1).unwrap();
        c.set_level(Level::Casual, at(0)).unwrap();
        let bot = |id: &str, rating, unaided| GameDigest {
            mode: Some("bot".into()),
            unaided,
            opponent: Some(format!("Coach bot {rating}")),
            opponent_rating: Some(rating),
            ..game(id, 1.0, [0.5, 0.9])
        };
        c.ingest_game(&bot("helped", 1300, Some(false)), at(0)).unwrap();
        c.ingest_game(&bot("unknown", 1300, None), at(0)).unwrap();
        c.ingest_game(&bot("weak", 500, Some(true)), at(0)).unwrap();
        assert_eq!(view(&mut c, "closer").value, 0);
        // A weak one is still the strongest beaten.
        assert_eq!((view(&mut c, "ladder").value, view(&mut c, "ladder").step), (500, 1));
        c.ingest_game(&bot("fair", 1300, Some(true)), at(1)).unwrap();
        c.ingest_game(&GameDigest { plies: 24, ..bot("quick", 1500, Some(true)) }, at(1)).unwrap();
        assert_eq!(view(&mut c, "closer").value, 1);
        let ladder = view(&mut c, "ladder");
        assert_eq!((ladder.value, ladder.step, ladder.to_next.as_str()), (1500, 11, "Beat 1600 for the next step."));
        assert_eq!(c.badge_proof("ladder", 11).unwrap()[0].title, "Coach bot 1500");
        // Now 1300 is just near enough, and 1200 no longer is.
        c.ingest_game(&bot("near", 1300, Some(true)), at(2)).unwrap();
        c.ingest_game(&bot("below", 1200, Some(true)), at(2)).unwrap();
        assert_eq!(view(&mut c, "closer").value, 2);
    }

    #[test]
    fn a_step_stays_when_what_earned_it_is_gone() {
        let mut c = Coach::in_memory(1).unwrap();
        c.set_profile("endgame.stars.krk-centre", "3").unwrap();
        c.endgame_drill("krk-centre", at(0)).unwrap();
        let v = view(&mut c, "endgame_technique");
        assert_eq!((v.value, v.step, v.to_next.as_str()), (3, 1, "1 more to the next step."));
        c.set_profile("endgame.stars.krk-centre", "0").unwrap();
        let v = view(&mut c, "endgame_technique");
        assert_eq!((v.value, v.step, v.left), (2, 1, 2));
    }

    #[test]
    fn reviews_count_once_and_only_for_known_games() {
        let mut c = Coach::in_memory(1).unwrap();
        assert_eq!(c.mark_reviewed("a", at(0)).unwrap(), None);
        c.ingest_game(&game("a", 0.0, [0.5, 0.4]), at(0)).unwrap();
        assert_eq!(c.mark_reviewed("a", at(0)).unwrap().unwrap().xp, habits::XP_GAME_REVIEWED);
        assert_eq!(c.mark_reviewed("a", at(1)).unwrap(), None);
        let v = view(&mut c, "reviewer");
        assert_eq!((v.value, v.said.as_str()), (1, "You reviewed a game to the end."));
    }
}
