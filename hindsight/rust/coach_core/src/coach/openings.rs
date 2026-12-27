//! The opening repertoire: the first moves of the player's games, both
//! sides', merged by position into a tree. A move of the player's that
//! costs points becomes a card ("opening:<side>:<position>"); playing it
//! again in a later game brings that card due again.

use super::*;
use crate::store::{OpeningGameRow, RepertoireEntry};

/// Plies of each game the repertoire keeps (twelve moves each).
pub const OPENING_PLIES: u32 = 24;
/// A move of the player's that loses at least this much is a leak. Smaller
/// than a game mistake (0.08): openings are where small, repeated losses
/// add up.
const LEAK_LOSS: f64 = 0.05;
/// An opening is judged by the latest games with it, so that one that was
/// learned since is not held against the player for ever.
const JUDGED_GAMES: usize = 20;
/// Fewer games than this say nothing.
const MIN_JUDGED: usize = 5;
/// How far results have to be from what was to be expected, in standard
/// deviations, to be called losing or doing well: about one chance in ten
/// each. Lower than the slip patterns', as trying another opening costs
/// little.
const Z_LOSING: f64 = 1.28;
/// Nor is an opening losing that scores nearly half, however well the
/// player does with the others.
const MAX_LOSING: f64 = 0.45;
/// Without ratings, what to expect is taken from the player's other
/// openings, within these bounds: one that always wins makes no other a bad
/// one, and when all of them lose, that is not as it should be.
const EXPECTED: (f64, f64) = (0.4, 0.6);
/// The least games in which it must be known how the opening ended, to say
/// whether the opening or what came after it is to blame.
const MIN_KNOWN: usize = 3;
/// Games shown for an opening.
const SHOWN_GAMES: usize = 10;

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
    /// A costly move of the player's: what kind of mistake it was, and the
    /// engine's line after it, the opponent's reply first.
    pub kind: Option<String>,
    pub reply: Vec<String>,
    /// The latest game it was played in, and at which ply.
    pub game: Option<String>,
    pub ply: Option<u32>,
}

/// What the latest games with an opening say about it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum OpeningVerdict {
    /// Too few games to tell.
    #[default]
    New,
    /// About what was to be expected.
    Fine,
    /// More than was to be expected.
    Good,
    /// Losing, and the player leaves the opening worse.
    LostInOpening,
    /// Losing, though the player leaves the opening level: the games turn
    /// later.
    LostLater,
    /// Losing, and it is not known where.
    Losing,
}

/// One game of an opening.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OpeningGame {
    pub id: String,
    /// With its variation: "Sicilian Defense: Najdorf Variation".
    pub name: String,
    pub opponent: Option<String>,
    pub result: f64,
    pub at_ms: i64,
    /// What the player could expect to score as the opening ended.
    pub after: Option<f64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OpeningVariation {
    /// The opening's full name.
    pub name: String,
    pub games: u32,
    pub points: f64,
}

/// The player's results with one opening, as one side.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct OpeningRecord {
    pub side: String,
    /// Without the variation: "Sicilian Defense".
    pub name: String,
    pub games: u32,
    pub wins: u32,
    pub draws: u32,
    pub losses: u32,
    pub accuracy: Option<f64>,
    /// The latest games, on which the verdict rests: how many, the points
    /// made, and the points to be expected from the ratings, or from the
    /// player's other games as this side.
    pub judged: u32,
    pub points: f64,
    pub expected: f64,
    /// In those games, on average: what the player could expect to score as
    /// the opening ended, and what their moves in it had cost.
    pub after: Option<f64>,
    pub cost: Option<f64>,
    pub verdict: OpeningVerdict,
    /// The most played first.
    pub variations: Vec<OpeningVariation>,
    /// The latest first.
    pub latest: Vec<OpeningGame>,
}

/// "Sicilian Defense" of "Sicilian Defense: Najdorf Variation".
pub(crate) fn family(opening: &str) -> &str {
    opening.split(':').next().unwrap_or(opening).trim()
}

/// The score to be expected against a rating.
fn elo(own: i32, opponent: i32) -> f64 {
    1.0 / (1.0 + 10f64.powf(f64::from(opponent - own) / 400.0))
}

/// Results with each opening, the most played first. `after` has, by game,
/// what the player could expect as the opening ended and what it had cost.
/// `games` are all of one side's, the latest first.
pub fn opening_records(
    side: &str,
    games: &[OpeningGameRow],
    after: &HashMap<String, (f64, f64)>,
) -> Vec<OpeningRecord> {
    let mut by: HashMap<&str, Vec<&OpeningGameRow>> = HashMap::new();
    for g in games {
        by.entry(family(&g.opening)).or_default().push(g);
    }
    // Points and games against bots and against people, for openings to be
    // compared with the others.
    let mut totals = [(0.0, 0.0); 2];
    for g in games {
        let t = &mut totals[usize::from(g.bot)];
        *t = (t.0 + g.result, t.1 + 1.0);
    }
    let mut out: Vec<OpeningRecord> = by
        .iter()
        .map(|(name, all)| {
            let judged = &all[..all.len().min(JUDGED_GAMES)];
            let elsewhere = |bot: bool| {
                let (points, n) = totals[usize::from(bot)];
                let mine: Vec<f64> = all.iter().filter(|g| g.bot == bot).map(|g| g.result).collect();
                // Two draws more, so that a handful of games decides little.
                ((points - mine.iter().sum::<f64>() + 1.0) / (n - mine.len() as f64 + 2.0))
                    .clamp(EXPECTED.0, EXPECTED.1)
            };
            let base = [elsewhere(false), elsewhere(true)];
            let (mut points, mut expected, mut variance) = (0.0, 0.0, 0.0);
            for g in judged {
                let e = g.ratings.map_or(base[usize::from(g.bot)], |(own, opp)| elo(own, opp));
                points += g.result;
                expected += e;
                variance += e * (1.0 - e);
            }
            let known: Vec<(f64, f64)> = judged.iter().filter_map(|g| after.get(&g.id).copied()).collect();
            let mean = |f: fn(&(f64, f64)) -> f64| {
                (!known.is_empty()).then(|| known.iter().map(f).sum::<f64>() / known.len() as f64)
            };
            let left = mean(|k| k.0);
            let lost = judged.iter().filter(|g| g.result == 0.0).count();
            let z = if variance > 0.0 { (points - expected) / variance.sqrt() } else { 0.0 };
            let verdict = if judged.len() < MIN_JUDGED {
                OpeningVerdict::New
            } else if z <= -Z_LOSING && lost >= 3 && points / (judged.len() as f64) < MAX_LOSING {
                // White starts with a little more than half.
                let level = if side == "white" { 0.48 } else { 0.45 };
                match left {
                    Some(ep) if known.len() >= MIN_KNOWN && ep < level => OpeningVerdict::LostInOpening,
                    Some(_) if known.len() >= MIN_KNOWN => OpeningVerdict::LostLater,
                    _ => OpeningVerdict::Losing,
                }
            } else if z >= Z_LOSING {
                OpeningVerdict::Good
            } else {
                OpeningVerdict::Fine
            };
            let accuracy: Vec<f64> = all.iter().filter_map(|g| g.accuracy).collect();
            let mut variations: Vec<OpeningVariation> = Vec::new();
            for g in all {
                match variations.iter_mut().find(|v| v.name == g.opening) {
                    Some(v) => (v.games, v.points) = (v.games + 1, v.points + g.result),
                    None => variations.push(OpeningVariation { name: g.opening.clone(), games: 1, points: g.result }),
                }
            }
            variations.sort_by(|a, b| b.games.cmp(&a.games).then(a.name.cmp(&b.name)));
            let count = |r: f64| all.iter().filter(|g| g.result == r).count() as u32;
            OpeningRecord {
                side: side.into(),
                name: (*name).into(),
                games: all.len() as u32,
                wins: count(1.0),
                draws: count(0.5),
                losses: count(0.0),
                accuracy: (!accuracy.is_empty()).then(|| accuracy.iter().sum::<f64>() / accuracy.len() as f64),
                judged: judged.len() as u32,
                points,
                expected,
                after: left,
                cost: mean(|k| k.1),
                verdict,
                variations,
                latest: all
                    .iter()
                    .take(SHOWN_GAMES)
                    .map(|g| OpeningGame {
                        id: g.id.clone(),
                        name: g.opening.clone(),
                        opponent: g.opponent.clone(),
                        result: g.result,
                        at_ms: g.at_ms,
                        after: after.get(&g.id).map(|a| a.0),
                    })
                    .collect(),
            }
        })
        .collect();
    out.sort_by(|a, b| b.games.cmp(&a.games).then(a.name.cmp(&b.name)));
    out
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
                    kind: r.kind,
                    reply: r.reply,
                    game: r.game,
                    ply: r.ply,
                }
            })
            .collect())
    }

    /// How the player does with each opening they play as `side`, the most
    /// played first, and whether one keeps losing.
    pub fn opening_records(&self, side: &str, clock: Clock) -> Result<Vec<OpeningRecord>> {
        let mut games = self.store.opening_games(side)?;
        // Against bots, the player's rating is the one worked out here.
        if let Some(own) = self.strengths(clock)?.iter().find(|s| s.id == "bots" && s.needs == 0) {
            for g in games.iter_mut().filter(|g| g.bot) {
                g.ratings = g.bot_level.map(|bot| (own.rating.round() as i32, bot));
            }
        }
        Ok(opening_records(side, &games, &self.store.after_openings(side)?))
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
                kind: if p.mine { p.kind.clone() } else { None },
                reply: if p.mine { p.reply.clone() } else { Vec::new() },
                ply: p.ply,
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
                // Counted already, perhaps before mistakes had a kind.
                s.explain_repertoire(&g.id, &g.side, &entries)?;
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

    #[test]
    fn a_costly_move_keeps_its_kind_and_older_games_are_explained_later() {
        let mut coach = Coach::in_memory(5).unwrap();
        let day0 = Clock::new(1_765_000_000_000, 0);
        coach.ingest_game(&italian("old", 0.06), day0).unwrap();
        let bc4 = |c: &Coach| c.opening_tree("white").unwrap().into_iter().find(|m| m.uci == "f1c4").unwrap();
        assert_eq!((bc4(&coach).kind, bc4(&coach).game.as_deref()), (None, Some("old")));

        let mut told = italian("old", 0.06);
        told.opening_plies[4].kind = Some("centre".into());
        told.opening_plies[4].reply = vec!["g8f6".into()];
        assert_eq!(coach.backfill_game(&told, day0).unwrap(), 0);
        let m = bc4(&coach);
        assert_eq!((m.kind.as_deref(), m.reply.as_slice(), m.games), (Some("centre"), &["g8f6".to_string()][..], 1));

        // The next game brings its own, and is the one to look at.
        let mut next = italian("new", 0.1);
        next.opening_plies[4].kind = Some("development".into());
        coach.ingest_game(&next, day0).unwrap();
        let m = bc4(&coach);
        assert_eq!(
            (m.kind.as_deref(), m.game.as_deref(), m.ply, m.games),
            (Some("development"), Some("new"), Some(5), 2)
        );
        assert_eq!(m.reply, ["g8f6"], "a game without a line takes none away");
    }

    fn game(id: usize, opening: &str, result: f64) -> OpeningGameRow {
        OpeningGameRow {
            id: id.to_string(),
            at_ms: 1_000 - id as i64,
            opening: opening.into(),
            result,
            ..OpeningGameRow::default()
        }
    }

    /// `results` with one opening, among 20 level games with another.
    fn records(results: &[f64], after: Option<f64>, ratings: Option<(i32, i32)>) -> OpeningRecord {
        let mut games: Vec<OpeningGameRow> = results
            .iter()
            .enumerate()
            .map(|(i, r)| OpeningGameRow { ratings, ..game(i, "Pirc Defense: Classical Variation", *r) })
            .collect();
        games.extend((100..120).map(|i| game(i, "Caro-Kann Defense", if i % 2 == 0 { 1.0 } else { 0.0 })));
        let known = after
            .map(|ep| results.iter().enumerate().map(|(i, _)| (i.to_string(), (ep, 0.1))).collect())
            .unwrap_or_default();
        let all = opening_records("black", &games, &known);
        let caro = all.iter().find(|r| r.name == "Caro-Kann Defense").unwrap();
        assert_eq!(caro.verdict, OpeningVerdict::Fine, "half the points are half the points");
        all.into_iter().find(|r| r.name == "Pirc Defense").unwrap()
    }

    #[test]
    fn an_opening_that_keeps_losing_is_found_and_where_it_goes_wrong() {
        use OpeningVerdict::*;
        let bad = [0.0, 0.0, 0.0, 0.5, 0.0, 0.0];
        let r = records(&bad, Some(0.35), None);
        assert_eq!((r.verdict, r.games, r.wins, r.draws, r.losses), (LostInOpening, 6, 0, 1, 5));
        assert!((r.expected - 3.0).abs() < 0.01 && r.points == 0.5 && (r.after.unwrap() - 0.35).abs() < 1e-9);
        assert_eq!(records(&bad, Some(0.5), None).verdict, LostLater);
        assert_eq!(records(&bad, None, None).verdict, Losing);
        // Four games are too few, and a bad day is not a pattern.
        assert_eq!(records(&bad[..4], Some(0.35), None).verdict, New);
        assert_eq!(records(&[0.0, 0.0, 0.0, 1.0, 1.0], Some(0.35), None).verdict, Fine);
        assert_eq!(records(&[1.0; 5], Some(0.5), None).verdict, Good);
    }

    #[test]
    fn when_every_opening_loses_each_one_is_told() {
        let games: Vec<OpeningGameRow> = ["Pirc Defense", "Dutch Defense", "Benoni Defense"]
            .iter()
            .enumerate()
            .flat_map(|(o, name)| (0..8).map(move |i| game(10 * o + i, name, if i == 3 { 1.0 } else { 0.0 })))
            .collect();
        for r in opening_records("black", &games, &HashMap::new()) {
            assert_eq!(r.verdict, OpeningVerdict::Losing, "{}", r.name);
        }
    }

    #[test]
    fn losing_to_much_stronger_players_is_not_the_openings_fault() {
        let bad = [0.0, 0.0, 0.0, 0.5, 0.0, 0.0];
        let r = records(&bad, Some(0.35), Some((1200, 1700)));
        assert_eq!(r.verdict, OpeningVerdict::Fine);
        assert!(r.expected < 0.4);
    }

    #[test]
    fn only_the_latest_games_are_judged() {
        let mut results = vec![1.0; 12];
        results.extend([0.5; 8]);
        results.extend([0.0; 30]);
        let r = records(&results, Some(0.4), None);
        assert_eq!((r.verdict, r.judged, r.games, r.losses, r.points), (OpeningVerdict::Good, 20, 50, 30, 16.0));
        assert_eq!((r.latest.len(), r.latest[0].id.as_str()), (10, "0"));
    }

    #[test]
    fn records_come_from_the_games_the_coach_learned() {
        let mut coach = Coach::in_memory(5).unwrap();
        let day0 = Clock::new(1_765_000_000_000, 0);
        let fact = |ply: u32, phase: &str, ep_before: f64, ep_loss: f64| MoveFact {
            ply,
            fen: "k7/8/8/8/8/8/8/K7 w - - 0 1".into(),
            played: "a1a2".into(),
            ep_before,
            ep_loss,
            class: "good".into(),
            phase: phase.into(),
            ..MoveFact::default()
        };
        for (i, name) in ["Italian Game: Two Knights Defense", "Italian Game", "Italian Game"].iter().enumerate() {
            let mut g = italian(&format!("g{i}"), 0.06);
            g.opening = Some((*name).into());
            g.result = Some(if i == 0 { 1.0 } else { 0.0 });
            g.moves = vec![
                fact(5, "opening", 0.5, 0.06),
                fact(7, "opening", 0.45, 0.1),
                fact(9, "middlegame", 0.3, 0.0),
                fact(11, "middlegame", 0.9, 0.2),
            ];
            coach.ingest_game(&g, day0).unwrap();
        }
        let all = coach.opening_records("white", day0).unwrap();
        assert_eq!(all.len(), 1);
        let r = &all[0];
        assert_eq!(
            (r.name.as_str(), r.games, r.wins, r.losses, r.verdict),
            ("Italian Game", 3, 1, 2, OpeningVerdict::New)
        );
        assert_eq!((r.variations[0].name.as_str(), r.variations[0].games), ("Italian Game", 2));
        assert_eq!(r.after, Some(0.3), "as the middlegame began");
        assert!((r.cost.unwrap() - 0.16).abs() < 1e-9);
        assert!(coach.opening_records("black", day0).unwrap().is_empty());
    }
}
