//! The opening repertoire: the first moves of the player's games, both
//! sides', merged by position into a tree. A move of the player's that
//! costs points becomes a card ("opening:<side>:<position>"); playing it
//! again in a later game brings that card due again.

use super::*;
use crate::store::RepertoireEntry;

/// Plies of each game the repertoire keeps (twelve moves each).
pub const OPENING_PLIES: u32 = 24;
/// A move of the player's that loses at least this much is a leak. Smaller
/// than a game mistake (0.08): openings are where small, repeated losses
/// add up.
const LEAK_LOSS: f64 = 0.05;

/// One move of the repertoire, with its totals over the player's games.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RepertoireMove {
    /// The position before the move: a FEN without the move counters.
    pub fen: String,
    pub uci: String,
    pub san: String,
    /// The player's move (else the opponent's).
    pub mine: bool,
    pub games: u32,
    /// The player's moves: expected points lost on average.
    pub avg_loss: f64,
    pub book: bool,
    /// The player's moves: the engine's choice here.
    pub best: Option<String>,
    /// The player's moves: other moves about as good as `best`.
    pub accepted: Vec<String>,
    /// A move of the player's that costs points on average.
    pub leak: bool,
    pub last_ms: i64,
}

/// A FEN without its move counters, so transpositions meet.
pub fn position_key(fen: &str) -> String {
    fen.split_whitespace().take(4).collect::<Vec<_>>().join(" ")
}

fn reference(side: &str, key: &str) -> String {
    format!("opening:{side}:{key}")
}

impl Coach {
    /// The repertoire for `side` ("white" or "black"): every move seen, by
    /// position.
    pub fn opening_tree(&self, side: &str) -> Result<Vec<RepertoireMove>> {
        Ok(self
            .store
            .repertoire(side)?
            .into_iter()
            .map(|r| {
                let avg_loss = if r.games == 0 { 0.0 } else { r.loss_sum / f64::from(r.games) };
                let leak = r.mine && !r.book && avg_loss >= LEAK_LOSS && r.best.as_ref().is_some_and(|b| *b != r.uci);
                RepertoireMove {
                    fen: r.fen,
                    uci: r.uci,
                    san: r.san,
                    mine: r.mine,
                    games: r.games,
                    avg_loss,
                    book: r.book,
                    best: r.best,
                    accepted: r.accepted,
                    leak,
                    last_ms: r.last_ms,
                }
            })
            .collect())
    }

    /// The card for a costly move of `side`'s at `fen`, as a drill, if
    /// there is one. Record it with [`Coach::record`] as usual.
    pub fn opening_drill(&mut self, side: &str, fen: &str) -> Result<Option<Drill>> {
        let Some(card) = self.store.card_by_ref(&reference(side, &position_key(fen)))? else {
            return Ok(None);
        };
        let why = if side.ends_with("-line") {
            "A move from the lines you chose."
        } else {
            "A move from your openings that cost you points."
        };
        let d = self.card_drill(&card, why.into());
        self.pending.insert(d.id.clone(), d.clone());
        Ok(Some(d))
    }

    /// Makes a card ("opening:<side>-line:<position>") of a move missed in
    /// a line the player chose: after `previous` at `fen`, one of `moves`,
    /// the main one first. A card that exists comes due again.
    pub fn line_missed(&mut self, side: &str, fen: &str, previous: &str, moves: &[String], clock: Clock) -> Result<()> {
        let (positions, _) = chess::play_line(&chess::parse_fen(fen)?, &[previous.to_string()])?;
        let at = &positions[1];
        let Some((best, others)) = moves.split_first() else { return Err(Error::Move("(none)".into())) };
        for m in moves {
            chess::legal_move(at, m)?;
        }
        let reference = reference(&format!("{side}-line"), &position_key(&chess::fen_of(at)));
        let rating = self.store.skills()?.get(OVERALL).map_or(1500.0, |r| r.glicko.rating);
        let card = CardRow {
            id: 0,
            kind: CardKind::Opening,
            reference: reference.clone(),
            fen: fen.into(),
            moves: vec![previous.into(), best.clone()],
            accepted: others.to_vec(),
            themes: Vec::new(),
            skill: Some("opening".into()),
            rating: rating.round() as i32,
            note: "From the lines you chose. How does yours go on?".into(),
            game: None,
            memory: None,
            due_ms: clock.now_ms,
            last_ms: None,
            reps: 0,
            lapses: 0,
            created_ms: clock.now_ms,
        };
        self.store.tx(|s| {
            let (_, created) = s.add_card(&card)?;
            if !created {
                s.bring_due(&reference, clock.now_ms)?;
            }
            Ok(())
        })
    }

    /// Adds a game's opening to the repertoire, once per game, and makes
    /// cards of the player's costly moves (or brings back the cards of
    /// moves played again). Returns how many cards were made or brought
    /// back. [`Coach::ingest_game`] calls it; the app also calls it for
    /// games learned before the repertoire existed.
    pub fn record_opening(&mut self, g: &GameDigest, clock: Clock) -> Result<u32> {
        if g.opening_plies.is_empty() {
            return Ok(0);
        }
        let rating = self.store.skills()?.get(OVERALL).map_or(1500.0, |r| r.glicko.rating);
        let plies: Vec<&OpeningPly> = g.opening_plies.iter().filter(|p| (1..=OPENING_PLIES).contains(&p.ply)).collect();
        let entries: Vec<RepertoireEntry> = plies
            .iter()
            .map(|p| RepertoireEntry {
                fen: position_key(&p.fen),
                uci: p.uci.clone(),
                san: p.san.clone(),
                mine: p.mine,
                loss: if p.mine { p.ep_loss.unwrap_or(0.0).max(0.0) } else { 0.0 },
                book: p.book,
                best: if p.mine { p.best.clone() } else { None },
                accepted: if p.mine { p.accepted.clone() } else { Vec::new() },
            })
            .collect();
        // Moves already made into cards as game mistakes.
        let carded: HashSet<u32> =
            g.moments.iter().filter(|m| m.kind == "mistake" && m.ep_loss >= CARD_MIN_LOSS).map(|m| m.ply).collect();
        let mut cards = Vec::new();
        for p in &plies {
            let loss = p.ep_loss.unwrap_or(0.0);
            let Some(best) = p.best.as_ref() else { continue };
            if !p.mine || p.book || loss < LEAK_LOSS || *best == p.uci || carded.contains(&p.ply) {
                continue;
            }
            // Like a puzzle, the card starts with the opponent's move.
            let Some(prev) = plies.iter().find(|q| q.ply + 1 == p.ply) else { continue };
            let Ok(at) = chess::parse_fen(&p.fen) else { continue };
            if chess::legal_move(&at, best).is_err() {
                continue;
            }
            cards.push(CardRow {
                id: 0,
                kind: CardKind::Opening,
                reference: reference(&g.side, &position_key(&p.fen)),
                fen: prev.fen.clone(),
                moves: vec![prev.uci.clone(), best.clone()],
                accepted: p.accepted.clone(),
                themes: Vec::new(),
                skill: Some("opening".into()),
                rating: rating.round() as i32,
                note: format!(
                    "In your games you played {} here, which cost about {:.0}% of your expected score. Find the stronger move.",
                    p.san,
                    loss * 100.0
                ),
                game: Some(g.id.clone()),
                memory: None,
                due_ms: clock.now_ms,
                last_ms: None,
                reps: 0,
                lapses: 0,
                created_ms: clock.now_ms,
            });
        }
        self.store.tx(|s| {
            if !s.add_repertoire(&g.id, &g.side, &entries, clock.now_ms)? {
                return Ok(0);
            }
            let mut n = 0;
            for c in &cards {
                let (_, created) = s.add_card(c)?;
                if created || s.bring_due(&c.reference, clock.now_ms)? {
                    n += 1;
                }
            }
            Ok(n)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ply(ply: u32, fen: &str, uci: &str, san: &str, mine: bool) -> OpeningPly {
        OpeningPly { ply, fen: fen.into(), uci: uci.into(), san: san.into(), mine, ..OpeningPly::default() }
    }

    #[test]
    fn a_move_missed_in_a_chosen_line_becomes_one_card() {
        let mut c = Coach::in_memory(3).unwrap();
        let now = Clock::new(1_765_000_000_000, 0);
        let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
        for _ in 0..2 {
            c.line_missed("black", start, "e2e4", &["c7c6".into(), "e7e5".into()], now).unwrap();
        }
        assert_eq!(c.store.count_due(now.now_ms).unwrap(), 1);
        let e4 = "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1";
        assert!(c.opening_drill("black", e4).unwrap().is_none(), "not a costly move of a game");
        let d = c.opening_drill("black-line", e4).unwrap().unwrap();
        assert_eq!(
            (d.why.as_str(), d.accepted.as_slice()),
            ("A move from the lines you chose.", &["e7e5".to_string()][..])
        );
        assert!(c.line_missed("black", start, "e2e4", &["e2e4".into()], now).is_err());
    }

    /// 1.e4 e5 2.Nf3 Nc6 3.Bc4, with 3.Bc4 costing `loss` (Bb5 best).
    fn italian(id: &str, loss: f64) -> GameDigest {
        let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
        let e4 = "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1";
        let e5 = "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2";
        let nf3 = "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 2";
        let nc6 = "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3";
        let mut bc4 = ply(5, nc6, "f1c4", "Bc4", true);
        bc4.ep_loss = Some(loss);
        bc4.best = Some("f1b5".into());
        bc4.accepted = vec!["d2d4".into()];
        let mut first = ply(1, start, "e2e4", "e4", true);
        first.book = true;
        first.ep_loss = Some(0.0);
        first.best = Some("e2e4".into());
        let mut knight = ply(3, e5, "g1f3", "Nf3", true);
        knight.book = true;
        knight.ep_loss = Some(0.0);
        GameDigest {
            id: id.into(),
            site: "test".into(),
            side: "white".into(),
            plies: 40,
            opening_plies: vec![first, ply(2, e4, "e7e5", "e5", false), knight, ply(4, nf3, "b8c6", "Nc6", false), bc4],
            ..GameDigest::default()
        }
    }

    #[test]
    fn the_repertoire_merges_games_and_costly_moves_become_cards() {
        let mut coach = Coach::in_memory(5).unwrap();
        let day0 = Clock::new(1_765_000_000_000, 0);
        let report = coach.ingest_game(&italian("g1", 0.06), day0).unwrap();
        assert_eq!(report.opening_leaks, 1);

        let tree = coach.opening_tree("white").unwrap();
        assert_eq!(tree.len(), 5);
        let bc4 = tree.iter().find(|m| m.uci == "f1c4").unwrap();
        assert!(bc4.leak && bc4.mine && !bc4.book);
        assert_eq!((bc4.games, bc4.best.as_deref()), (1, Some("f1b5")));
        assert!(!tree.iter().find(|m| m.uci == "e7e5").unwrap().mine);
        assert!(coach.opening_tree("black").unwrap().is_empty());

        // The card starts from the opponent's move, like a puzzle.
        let d = coach
            .opening_drill("white", "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 9 9")
            .unwrap()
            .unwrap();
        let pz = d.puzzle.as_ref().unwrap();
        assert_eq!(pz.moves, ["b8c6", "f1b5"]);
        assert_eq!(d.accepted, ["d2d4"]);
        assert_eq!(d.skill.as_deref(), Some("opening"));
        assert!(d.note.as_deref().unwrap().contains("Bc4"));
        // Opening cards are reviewed with the others.
        assert_eq!(coach.store.count_due(day0.now_ms).unwrap(), 1);
        coach.record(&d.id, DrillResult { success: true, ms: 8_000, hints: 0 }, day0).unwrap();
        assert_eq!(coach.store.count_due(day0.now_ms).unwrap(), 0);

        // The same game again changes nothing; another game merges, and the
        // repeated move brings its card back.
        assert_eq!(coach.record_opening(&italian("g1", 0.06), day0).unwrap(), 0);
        let later = day0.plus_days(1);
        let again = coach.ingest_game(&italian("g2", 0.08), later).unwrap();
        assert_eq!(again.opening_leaks, 1);
        assert_eq!(coach.store.count_due(later.now_ms).unwrap(), 1);
        let tree = coach.opening_tree("white").unwrap();
        let bc4 = tree.iter().find(|m| m.uci == "f1c4").unwrap();
        assert_eq!(bc4.games, 2);
        assert!((bc4.avg_loss - 0.07).abs() < 1e-9);
        assert_eq!(tree.iter().find(|m| m.uci == "e2e4").unwrap().games, 2);
    }

    #[test]
    fn small_losses_book_moves_and_game_mistakes_make_no_opening_card() {
        let mut coach = Coach::in_memory(6).unwrap();
        let day0 = Clock::new(1_765_000_000_000, 0);
        assert_eq!(coach.ingest_game(&italian("small", 0.02), day0).unwrap().opening_leaks, 0);
        let mut booked = italian("book", 0.2);
        booked.opening_plies[4].book = true;
        assert_eq!(coach.record_opening(&booked, day0).unwrap(), 0);
        // A big loss is a game mistake, and already a card of its own.
        let mut big = italian("big", 0.2);
        big.moments.push(Moment {
            ply: 5,
            fen: big.opening_plies[4].fen.clone(),
            prev_fen: Some(big.opening_plies[3].fen.clone()),
            prev_move: Some("b8c6".into()),
            played: "f1c4".into(),
            best: "f1b5".into(),
            best_line: vec!["f1b5".into()],
            ep_loss: 0.2,
            class: "mistake".into(),
            phase: "opening".into(),
            kind: "mistake".into(),
            ..Moment::default()
        });
        let report = coach.ingest_game(&big, day0).unwrap();
        assert_eq!((report.opening_leaks, report.cards_created), (0, 1));
        assert!(coach.opening_drill("white", &big.opening_plies[4].fen).unwrap().is_none());
    }
}
