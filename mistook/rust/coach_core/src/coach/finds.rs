//! Records, and finds: rare things in the player's own games, told once
//! they have happened and never listed in advance.

use shakmaty::{Chess, Move, Position, Role};

use super::*;
use crate::{
    badges::GAME_MOVES,
    chess,
    store::{FindRow, RecordRow},
};

pub(super) const SCANNED_KEY: &str = "finds.scanned";
const FRESH_RECORDS_KEY: &str = "records.fresh";
/// Games before a better one is news.
const RECORD_GAMES: usize = 5;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Find {
    pub id: String,
    pub title: String,
    pub text: String,
    pub at_ms: i64,
    pub game: String,
    pub ply: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Record {
    pub id: String,
    pub title: String,
    pub value: String,
    pub detail: String,
    pub game: Option<String>,
}

const FINDS: &[(&str, &str, &str)] = &[
    ("underpromotion", "An underpromotion", "You promoted to less than a queen, and nothing else was as good."),
    ("smothered_mate", "A smothered mate", "Your knight gave mate to a king shut in by its own pieces."),
    ("pawn_mate", "Mate by a pawn", "The smallest piece had the last word."),
    ("king_mate", "Mate by a king move", "Your king stepped aside, and the piece behind it gave mate."),
    ("castling_mate", "Mate by castling", "Your king went to safety, and theirs had none left."),
    ("en_passant_mate", "Mate by en passant", "A pawn took in passing, and that was mate."),
    ("brilliant", "A brilliant move", "You gave something up, and it was the best move on the board."),
    ("narrow_escape", "A narrow escape", "You were all but lost, and did not lose."),
    ("near_perfect", "Close to perfect", "A whole game with an accuracy of 97% or more."),
];

/// What the last move of a won game was, when it is worth telling.
fn mate_find(before: &Chess, m: Move) -> Option<&'static str> {
    let mut after = before.clone();
    after.play_unchecked(m);
    if !after.is_checkmate() {
        return None;
    }
    match m {
        Move::Castle { .. } => Some("castling_mate"),
        Move::EnPassant { .. } => Some("en_passant_mate"),
        _ => match m.role() {
            Role::King => Some("king_mate"),
            Role::Pawn if m.promotion().is_none() => Some("pawn_mate"),
            Role::Knight => {
                let king = after.board().king_of(after.turn())?;
                let around = shakmaty::attacks::king_attacks(king);
                let own = after.board().by_color(after.turn());
                (around & !own).is_empty().then_some("smothered_mate")
            }
            _ => None,
        },
    }
}

impl Coach {
    /// Looks through the games learned since the last time.
    pub(super) fn scan_finds(&mut self, clock: Clock) -> Result<()> {
        let from: i64 = self.store.get_json(SCANNED_KEY)?.unwrap_or(0);
        let known: HashSet<String> = self.store.finds()?.into_iter().map(|f| f.id).collect();
        let mut found: HashMap<&str, (String, u32)> = HashMap::new();
        for c in self.store.find_candidates(from)? {
            let Some(before) = chess::parse_fen(&c.fen).ok() else { continue };
            let Ok(m) = chess::legal_move(&before, &c.played) else { continue };
            let good = c.ep_loss <= 0.02;
            let mut tell = |id| {
                found.entry(id).or_insert_with(|| (c.game.clone(), c.ply));
            };
            if m.promotion().is_some_and(|r| r != Role::Queen)
                && good
                && c.best.as_deref().is_none_or(|b| b == c.played)
            {
                tell("underpromotion");
            }
            if c.class == "brilliant" {
                tell("brilliant");
            }
            if c.last
                && let Some(id) = mate_find(&before, m)
            {
                tell(id);
            }
        }
        let mut latest = from;
        for g in self.store.game_extras()?.into_iter().filter(|g| g.at_ms >= from) {
            latest = latest.max(g.at_ms);
            if g.counts && g.worst_ep.is_some_and(|e| e <= 0.05) && g.result.is_some_and(|r| r >= 0.5) {
                found.entry("narrow_escape").or_insert_with(|| (g.game.clone(), 0));
            }
            if g.counts && g.accuracy.is_some_and(|a| a >= 97.0) {
                found.entry("near_perfect").or_insert_with(|| (g.game.clone(), 0));
            }
        }
        for (id, (game, ply)) in found {
            if !known.contains(id) {
                self.store.add_find(&FindRow { id: id.into(), game, ply, at_ms: clock.now_ms })?;
            }
        }
        self.store.set_json(SCANNED_KEY, &latest)
    }

    /// The finds so far, newest first.
    pub fn finds(&self) -> Result<Vec<Find>> {
        let mut all: Vec<Find> = self
            .store
            .finds()?
            .into_iter()
            .filter_map(|f| {
                let (_, title, text) = FINDS.iter().find(|(id, _, _)| *id == f.id)?;
                Some(Find {
                    id: f.id,
                    title: (*title).into(),
                    text: (*text).into(),
                    at_ms: f.at_ms,
                    game: f.game,
                    ply: f.ply,
                })
            })
            .collect();
        all.sort_by_key(|f| std::cmp::Reverse(f.at_ms));
        Ok(all)
    }

    /// The best the player has done, as it stands.
    pub fn records(&self, clock: Clock) -> Result<Vec<Record>> {
        let mut out = Vec::new();
        for r in self.record_rows(clock)? {
            let named = |g: &Option<String>| -> Result<String> {
                let game = g.as_deref().map(|id| self.store.game(id)).transpose()?.flatten();
                Ok(game.and_then(|g| g.opponent).map_or(String::new(), |o| format!("Against {o}")))
            };
            let n = r.value.round() as i64;
            let (title, value, detail) = match r.id.as_str() {
                "accuracy" => ("Best game", format!("{:.1}%", r.value), named(&r.game)?),
                "beaten" => ("Strongest opponent beaten", n.to_string(), named(&r.game)?),
                "clean_run" => ("Games in a row without a blunder", n.to_string(), String::new()),
                "streak" => ("Longest streak", format!("{n} days"), String::new()),
                "week" => ("Best week", format!("{n} XP"), String::new()),
                "rush" => ("Puzzle Rush", n.to_string(), String::new()),
                _ => continue,
            };
            out.push(Record { id: r.id, title: title.into(), value, detail, game: r.game });
        }
        Ok(out)
    }

    fn record_rows(&self, clock: Clock) -> Result<Vec<RecordRow>> {
        let mut out = Vec::new();
        let mut add = |id: &str, value: f64, least: f64, game: Option<String>| {
            if value >= least {
                out.push(RecordRow { id: id.into(), value, game, at_ms: clock.now_ms });
            }
        };
        let games = self.store.game_extras()?;
        let fair =
            || games.iter().filter(|g| g.own_moves >= GAME_MOVES && (g.mode == "own" || g.unaided == Some(true)));
        if let Some(g) = fair()
            .filter(|g| g.accuracy.is_some())
            .max_by(|a, b| a.accuracy.unwrap_or(0.0).total_cmp(&b.accuracy.unwrap_or(0.0)))
        {
            add("accuracy", g.accuracy.unwrap_or(0.0), 1.0, Some(g.game.clone()));
        }
        // The first to be beaten at that rating.
        let beaten =
            games.iter().rev().filter(|g| g.mode == "own" && g.result == Some(1.0) && g.opponent_rating.is_some());
        if let Some(g) = beaten.max_by_key(|g| g.opponent_rating) {
            add("beaten", f64::from(g.opponent_rating.unwrap_or(0)), 1.0, Some(g.game.clone()));
        }
        let (mut run, mut best) = (0, 0);
        for g in fair() {
            run = if g.blunders == 0 { run + 1 } else { 0 };
            best = best.max(run);
        }
        add("clean_run", f64::from(best), 2.0, None);
        add("streak", f64::from(self.streak(clock)?.best), 2.0, None);
        // The first week has none to be better than.
        let race = self.race(clock)?;
        add("week", race.best.map_or(0, |b| b.max(race.xp)) as f64, 1.0, None);
        let rush = self.profile("rush_best")?.and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0);
        add("rush", rush, 1.0, None);
        Ok(out)
    }

    /// Keeps the records, and notes those that were beaten. A streak and a
    /// week grow every day and Rush says so itself, so none of these is news.
    pub(super) fn settle_records(&mut self, clock: Clock) -> Result<()> {
        let known: HashMap<String, RecordRow> =
            self.store.record_rows()?.into_iter().map(|r| (r.id.clone(), r)).collect();
        let enough = self.store.game_extras()?.len() > RECORD_GAMES;
        let mut fresh: Vec<String> = self.store.get_json(FRESH_RECORDS_KEY)?.unwrap_or_default();
        for r in self.record_rows(clock)? {
            let old = known.get(&r.id);
            if old.is_some_and(|o| o.value >= r.value) {
                continue;
            }
            if old.is_some() && enough && ["accuracy", "beaten"].contains(&r.id.as_str()) && !fresh.contains(&r.id) {
                fresh.push(r.id.clone());
            }
            self.store.save_record(&r)?;
        }
        self.store.set_json(FRESH_RECORDS_KEY, &fresh)
    }

    /// The records beaten since the player last looked.
    pub(super) fn fresh_records(&self, clock: Clock) -> Result<Vec<Record>> {
        let fresh: Vec<String> = self.store.get_json(FRESH_RECORDS_KEY)?.unwrap_or_default();
        Ok(if fresh.is_empty() {
            Vec::new()
        } else {
            self.records(clock)?.into_iter().filter(|r| fresh.contains(&r.id)).collect()
        })
    }

    pub(super) fn see_records(&self) -> Result<()> {
        self.store.set_json(FRESH_RECORDS_KEY, &Vec::<String>::new())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(day: i64) -> Clock {
        Clock::new(1_765_000_000_000 + day * DAY_MS, 0)
    }

    /// A won game that ends with `played`.
    fn won(id: &str, fen: &str, played: &str, class: &str) -> GameDigest {
        GameDigest {
            id: id.into(),
            side: "white".into(),
            result: Some(1.0),
            accuracy: Some(80.0),
            opponent: Some("Anna".into()),
            opponent_rating: Some(1450),
            plies: 61,
            moves: vec![MoveFact {
                ply: 61,
                fen: fen.into(),
                played: played.into(),
                best: Some(played.into()),
                class: class.into(),
                ep_before: 0.9,
                ..MoveFact::default()
            }],
            ..GameDigest::default()
        }
    }

    fn ids(m: &Moments) -> Vec<&str> {
        let mut v: Vec<&str> = m.finds.iter().map(|f| f.id.as_str()).collect();
        v.sort_unstable();
        v
    }

    #[test]
    fn rare_mates_are_told_apart() {
        for (fen, uci, id) in [
            ("6rk/6pp/8/6N1/8/8/8/K7 w - - 0 1", "g5f7", Some("smothered_mate")),
            // The rook holds g8 and g7: a knight's mate, but not smothered.
            ("7k/7p/8/6N1/8/8/8/K5R1 w - - 0 1", "g5f7", None),
            ("k7/P7/KP6/8/8/8/8/8 w - - 0 1", "b6b7", Some("pawn_mate")),
            // The king steps out of its rook's way.
            ("k7/8/K7/8/5B2/8/8/R7 w - - 0 1", "a6b6", Some("king_mate")),
            ("8/8/8/8/7R/3k4/1P3P2/R3K1N1 w Q - 0 1", "e1c1", Some("castling_mate")),
            ("8/k7/8/Pp6/2N2B2/8/6B1/R3K3 w - b6 0 1", "a5b6", Some("en_passant_mate")),
            ("6k1/5ppp/8/8/8/8/8/K3R3 w - - 0 1", "e1e8", None),
            ("6k1/8/8/8/8/8/8/K3R3 w - - 0 1", "e1e2", None),
        ] {
            let pos = chess::parse_fen(fen).unwrap();
            assert_eq!(mate_find(&pos, chess::legal_move(&pos, uci).unwrap()), id, "{fen} {uci}");
        }
    }

    #[test]
    fn a_find_is_told_once_and_only_for_the_players_own_play() {
        let mut c = Coach::in_memory(1).unwrap();
        c.moments(at(0)).unwrap();
        let smothered = "6rk/6pp/8/6N1/8/8/8/K7 w - - 0 1";
        // With help it is not theirs.
        let bot = |id: &str, unaided| GameDigest {
            mode: Some("bot".into()),
            unaided: Some(unaided),
            ..won(id, smothered, "g5f7", "best")
        };
        c.ingest_game(&bot("helped", false), at(1)).unwrap();
        assert!(c.moments(at(1)).unwrap().finds.is_empty());
        c.ingest_game(&bot("alone", true), at(2)).unwrap();
        let m = c.moments(at(2)).unwrap();
        assert_eq!(ids(&m), ["smothered_mate"]);
        assert_eq!((m.finds[0].game.as_str(), m.finds[0].ply), ("alone", 61));
        c.see_moments(at(2)).unwrap();
        c.ingest_game(&won("again", smothered, "g5f7", "brilliant"), at(3)).unwrap();
        // A rook, where a queen would have been stalemate.
        c.ingest_game(&won("rook", "8/5P1k/8/6K1/8/8/8/8 w - - 0 1", "f7f8r", "best"), at(3)).unwrap();
        assert_eq!(ids(&c.moments(at(3)).unwrap()), ["brilliant", "underpromotion"]);
        assert_eq!(c.finds().unwrap().len(), 3);
    }

    #[test]
    fn moves_filled_in_later_are_looked_through() {
        let mut c = Coach::in_memory(1).unwrap();
        let g = won("old", "6rk/6pp/8/6N1/8/8/8/K7 w - - 0 1", "g5f7", "best");
        // Learned before the coach kept each move.
        c.ingest_game(&GameDigest { moves: Vec::new(), ..g.clone() }, at(0)).unwrap();
        c.ingest_game(&won("later", "6k1/8/8/8/8/8/8/K3R3 w - - 0 1", "e1e2", "best"), at(1)).unwrap();
        assert!(c.moments(at(1)).unwrap().finds.is_empty());
        c.backfill_game(&g, at(2)).unwrap();
        assert_eq!(ids(&c.moments(at(2)).unwrap()), ["smothered_mate"]);
    }

    #[test]
    fn a_saved_game_and_a_near_perfect_one_are_finds() {
        let mut c = Coach::in_memory(1).unwrap();
        c.moments(at(0)).unwrap();
        let mut g = won("saved", "6k1/8/8/8/8/8/8/K3R3 w - - 0 1", "e1e2", "best");
        g.moves[0].ep_before = 0.04;
        g.result = Some(0.5);
        c.ingest_game(&g, at(1)).unwrap();
        c.ingest_game(
            &GameDigest { accuracy: Some(97.4), ..won("clean", "6k1/8/8/8/8/8/8/K3R3 w - - 0 1", "e1e2", "best") },
            at(2),
        )
        .unwrap();
        assert_eq!(ids(&c.moments(at(2)).unwrap()), ["narrow_escape", "near_perfect"]);
    }

    #[test]
    fn a_first_week_is_no_best_week() {
        let c = Coach::in_memory(1).unwrap();
        let best = |c: &Coach, day| {
            let all = c.records(at(day)).unwrap();
            all.into_iter().find(|r| r.id == "week").map(|r| r.value)
        };
        c.earn(40, None, at(0), &mut Feedback::default()).unwrap();
        assert_eq!(best(&c, 0), None);
        assert_eq!(best(&c, 7), Some("40 XP".into()));
        c.earn(60, None, at(7), &mut Feedback::default()).unwrap();
        assert_eq!(best(&c, 7), Some("60 XP".into()));
    }

    #[test]
    fn records_are_news_only_when_there_was_one_to_beat() {
        let mut c = Coach::in_memory(1).unwrap();
        let play = |c: &mut Coach, day: i64, accuracy, rating| {
            let g = won(&format!("g{day}"), "6k1/8/8/8/8/8/8/K3R3 w - - 0 1", "e1e2", "best");
            c.ingest_game(&GameDigest { accuracy: Some(accuracy), opponent_rating: Some(rating), ..g }, at(day))
                .unwrap();
            let m = c.moments(at(day)).unwrap();
            c.see_moments(at(day)).unwrap();
            m.records
        };
        for day in 0..5 {
            assert!(play(&mut c, day, 80.0 + day as f64, 1400).is_empty(), "too early to tell");
        }
        assert!(play(&mut c, 5, 70.0, 1400).is_empty());
        let r = play(&mut c, 6, 91.24, 1500);
        assert_eq!(
            r.iter().map(|r| (r.id.as_str(), r.value.as_str())).collect::<Vec<_>>(),
            [("accuracy", "91.2%"), ("beaten", "1500")]
        );
        assert_eq!((r[0].detail.as_str(), r[0].game.as_deref()), ("Against Anna", Some("g6")));
        assert!(play(&mut c, 7, 90.0, 1500).is_empty());
        let all = c.records(at(7)).unwrap();
        assert_eq!(all.iter().map(|r| r.id.as_str()).collect::<Vec<_>>(), ["accuracy", "beaten", "clean_run"]);
        assert_eq!(all[2].value, "8");
    }
}
