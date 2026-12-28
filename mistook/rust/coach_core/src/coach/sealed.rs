//! The sealed move: a surprise in an envelope, earned with two of a day's
//! quests.
//!
//! In an adjourned game a player sealed the next move in an envelope, to be
//! opened when play went on. Here it holds one of two things: a famous move
//! to find, or one of the player's own best moves to find again. What is in
//! it is not known before it is opened, and known at once after. It pays
//! nothing, cannot be bought, and one that was earned waits until it is
//! opened.

use super::*;
use crate::store::SealedRow;

/// Quests of a day that earn its envelope. A day with fewer asks for all.
const QUESTS: u32 = 2;
/// How much better than any other a move of the player's was, to be worth
/// showing again, and how old it is by then: long enough to be a surprise.
const OWN_GAP: f64 = 0.15;
const OWN_AGE_DAYS: i64 = 5;
/// How often it is one of the player's own, when there is one.
const OWN_SHARE: f64 = 0.4;

/// Whether a move takes the piece that has just moved. That is often the only
/// good move, and seldom one to be proud of.
fn takes_back(last: Option<&str>, best: &str) -> bool {
    let to = |uci: &str| uci.get(2..4).map(str::to_owned);
    last.is_some_and(|l| to(l).is_some() && to(l) == to(best))
}

const CLASSICS: &str = include_str!("../../data/classics.json");

/// A famous move. The games are from public databases, and every position
/// was checked with an engine: the move is the best there, or as good.
#[derive(Debug, Clone, PartialEq, Deserialize)]
struct Classic {
    id: String,
    title: String,
    white: String,
    black: String,
    place: String,
    year: i32,
    /// 1 to 3, the easier ones first.
    level: u32,
    fen: String,
    /// The move that led to it, and the one to find.
    last: String,
    #[serde(rename = "move")]
    best: String,
    /// What came of it.
    story: String,
}

fn classics() -> &'static [Classic] {
    static ALL: std::sync::OnceLock<Vec<Classic>> = std::sync::OnceLock::new();
    ALL.get_or_init(|| serde_json::from_str(CLASSICS).expect("classics.json"))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SealedKind {
    Classic,
    /// From one of the player's own games.
    Own,
}

/// What was in an envelope.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SealedMove {
    /// The day it was earned, which names it.
    pub day: i64,
    pub kind: SealedKind,
    pub title: String,
    /// Who played it, where and when.
    pub detail: String,
    /// What came of it, to be told after.
    pub story: String,
    pub fen: String,
    pub last_move: Option<String>,
    pub best: String,
    /// The player's own game, to open, and the move's place in it.
    pub game: Option<String>,
    pub ply: Option<u32>,
    /// Whether it was found at the first try. None before the first one.
    pub found: Option<bool>,
}

/// The envelope of today, as far as it is earned.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Envelope {
    /// Quests done of those it takes.
    pub done: u32,
    pub need: u32,
    /// Envelopes that were earned and not opened yet.
    pub waiting: u32,
    /// Today's was opened.
    pub opened: bool,
}

/// The famous moves the player has met.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Album {
    /// The newest first.
    pub moves: Vec<SealedMove>,
    pub classics: u32,
    pub total: u32,
}

impl Coach {
    /// Seals an envelope for each of the last days whose quests earned one.
    fn settle_envelopes(&self, today: i64) -> Result<()> {
        for day in today - 2..=today {
            let quests = self.store.quests(day)?;
            let done = quests.iter().filter(|q| q.done_ms.is_some()).count() as u32;
            if done > 0 && done >= QUESTS.min(quests.len() as u32) {
                self.store.seal(day)?;
            }
        }
        Ok(())
    }

    /// Where today's envelope is. None on a day without quests that has none
    /// waiting either.
    pub(super) fn envelope(&self, clock: Clock) -> Result<Option<Envelope>> {
        let today = clock.local_day();
        self.settle_envelopes(today)?;
        let quests = self.store.quests(today)?;
        let rows = self.store.sealed()?;
        let waiting = rows.iter().filter(|r| r.opened_ms.is_none()).count() as u32;
        if quests.is_empty() && waiting == 0 {
            return Ok(None);
        }
        let need = QUESTS.min(quests.len() as u32);
        let done = quests.iter().filter(|q| q.done_ms.is_some()).count() as u32;
        let opened = rows.iter().any(|r| r.day == today && r.opened_ms.is_some());
        Ok(Some(Envelope { done: done.min(need), need, waiting, opened }))
    }

    /// Opens the envelope that has waited longest. None when none waits.
    pub fn open_envelope(&mut self, clock: Clock) -> Result<Option<SealedMove>> {
        self.settle_quests(clock)?;
        self.settle_envelopes(clock.local_day())?;
        let rows = self.store.sealed()?;
        let Some(row) = rows.iter().find(|r| r.opened_ms.is_none()) else { return Ok(None) };
        let (kind, key) = self.fill_envelope(row.day, &rows, clock)?;
        let row = SealedRow { kind: Some(kind), key: Some(key), opened_ms: Some(clock.now_ms), ..row.clone() };
        self.store.save_sealed(&row)?;
        self.sealed_view(&row)
    }

    /// The player's first try at a sealed move. Later ones change nothing.
    pub fn answer_envelope(&mut self, day: i64, found: bool) -> Result<()> {
        if let Some(row) = self.store.sealed()?.into_iter().find(|r| r.day == day && r.found.is_none()) {
            self.store.save_sealed(&SealedRow { found: Some(found), ..row })?;
        }
        Ok(())
    }

    /// What goes into the envelope of a day: something not seen before, for
    /// as long as there is any.
    fn fill_envelope(&self, day: i64, rows: &[SealedRow], clock: Clock) -> Result<(String, String)> {
        let mut rng = Rng::new(day as u64);
        let seen: HashSet<&str> = rows.iter().filter_map(|r| r.key.as_deref()).collect();
        let old = clock.now_ms - OWN_AGE_DAYS * DAY_MS;
        let own = self
            .store
            .moments(None)?
            .into_iter()
            .filter(|m| m.kind == "found" && m.gap >= OWN_GAP && m.played == m.best)
            .filter(|m| !takes_back(m.prev_move.as_deref(), &m.best))
            .map(|m| (format!("{}:{}", m.game, m.ply), m))
            .filter(|(key, _)| !seen.contains(key.as_str()))
            .filter_map(|(key, m)| {
                let g = self.store.game(&m.game).ok()??;
                (g.played_ms.unwrap_or(g.added_ms) <= old).then_some((key, m.gap))
            })
            .max_by(|a, b| a.1.total_cmp(&b.1));
        let fresh: Vec<&Classic> = classics().iter().filter(|c| !seen.contains(c.id.as_str())).collect();
        if let Some((key, _)) = own.filter(|_| fresh.is_empty() || rng.f64() < OWN_SHARE) {
            return Ok(("own".into(), key));
        }
        // The easier ones first. With all of them seen, any again.
        let level = fresh.iter().map(|c| c.level).min();
        let pick: Vec<&Classic> = match level {
            Some(l) => fresh.into_iter().filter(|c| c.level == l).collect(),
            None => classics().iter().collect(),
        };
        let i = rng.range_i64(0, pick.len() as i64 - 1) as usize;
        Ok(("classic".into(), pick[i].id.clone()))
    }

    /// An opened envelope. None when what was in it is no longer there.
    fn sealed_view(&self, row: &SealedRow) -> Result<Option<SealedMove>> {
        let (Some(kind), Some(key)) = (row.kind.as_deref(), row.key.as_deref()) else { return Ok(None) };
        if kind == "classic" {
            return Ok(classics().iter().find(|c| c.id == key).map(|c| SealedMove {
                day: row.day,
                kind: SealedKind::Classic,
                title: c.title.clone(),
                detail: format!("{} against {}, {} {}", c.white, c.black, c.place, c.year),
                story: c.story.clone(),
                fen: c.fen.clone(),
                last_move: Some(c.last.clone()),
                best: c.best.clone(),
                game: None,
                ply: None,
                found: row.found,
            }));
        }
        let Some((game, ply)) = key.rsplit_once(':').and_then(|(g, p)| Some((g, p.parse::<u32>().ok()?))) else {
            return Ok(None);
        };
        let Some(m) = self.store.moments(Some(game))?.into_iter().find(|m| m.ply == ply && m.kind == "found") else {
            return Ok(None);
        };
        let opponent = self.store.game(game)?.and_then(|g| g.opponent);
        Ok(Some(SealedMove {
            day: row.day,
            kind: SealedKind::Own,
            title: "A move of your own".into(),
            detail: opponent.map_or_else(|| "From one of your games".into(), |o| format!("From your game against {o}")),
            story: "You found it at the board, and nothing else was nearly as good.".into(),
            fen: m.fen,
            last_move: m.prev_move,
            best: m.best,
            game: Some(game.into()),
            ply: Some(ply),
            found: row.found,
        }))
    }

    /// Every envelope that was opened, and how many of the famous moves were
    /// in them.
    pub fn album(&self) -> Result<Album> {
        let mut rows = self.store.sealed()?;
        rows.retain(|r| r.opened_ms.is_some());
        rows.sort_by_key(|r| std::cmp::Reverse((r.opened_ms, r.day)));
        let mut met = HashSet::new();
        let mut moves = Vec::new();
        for r in &rows {
            // One that came twice is shown once.
            if r.key.as_ref().is_some_and(|k| met.insert(k.clone())) {
                moves.extend(self.sealed_view(r)?);
            }
        }
        let classics_met = moves.iter().filter(|m| m.kind == SealedKind::Classic).count() as u32;
        Ok(Album { moves, classics: classics_met, total: classics().len() as u32 })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::QuestRow;

    fn at(day: i64) -> Clock {
        Clock::new(day * DAY_MS + 12 * 3_600_000, 0)
    }

    fn quest(c: &Coach, day: i64, slot: u32, done: bool) {
        let done_ms = done.then(|| at(day).now_ms);
        let q = QuestRow { day, slot, kind: "Review".into(), key: "g".into(), target: 1, progress: 0, done_ms };
        c.store.save_quest(&q).unwrap();
    }

    #[test]
    fn the_album_is_sound() {
        let mut ids = HashSet::new();
        for c in classics() {
            assert!(ids.insert(&c.id), "{} twice", c.id);
            let pos = chess::parse_fen(&c.fen).unwrap_or_else(|e| panic!("{}: {e}", c.id));
            assert!(chess::legal_move(&pos, &c.best).is_ok(), "{}: {}", c.id, c.best);
            // The last move ended where one of the other side's pieces stands.
            let to = c.last.get(2..4).unwrap().parse::<shakmaty::Square>().unwrap();
            let castled = ["e1g1", "e1c1", "e8g8", "e8c8"].contains(&c.last.as_str());
            assert!(castled || pos.board().color_at(to) == Some(!pos.turn()), "{}: {}", c.id, c.last);
            assert!((1..=3).contains(&c.level) && !c.story.contains('!') && c.story.len() < 170, "{}", c.id);
        }
        assert!(classics().iter().filter(|c| c.level == 1).count() >= 4, "a first week that can be solved");
    }

    #[test]
    fn two_quests_earn_one_and_it_waits() {
        let mut c = Coach::in_memory(1).unwrap();
        assert_eq!(c.envelope(at(100)).unwrap(), None);
        for (slot, done) in [(0, true), (1, false), (2, false)] {
            quest(&c, 100, slot, done);
        }
        let e = c.envelope(at(100)).unwrap().unwrap();
        assert_eq!((e.done, e.need, e.waiting, e.opened), (1, 2, 0, false));
        assert_eq!(c.open_envelope(at(100)).unwrap(), None);
        quest(&c, 100, 2, true);
        assert_eq!(c.envelope(at(100)).unwrap().unwrap().waiting, 1);
        // Not opened that day, it is still there weeks later.
        assert_eq!(c.envelope(at(130)).unwrap().unwrap().waiting, 1);
        let m = c.open_envelope(at(130)).unwrap().unwrap();
        assert_eq!((m.day, m.kind, m.found), (100, SealedKind::Classic, None));
        assert_eq!(c.open_envelope(at(130)).unwrap(), None);
        // The first try is the one that counts.
        c.answer_envelope(100, false).unwrap();
        c.answer_envelope(100, true).unwrap();
        let a = c.album().unwrap();
        assert_eq!((a.moves[0].found, a.classics, a.total), (Some(false), 1, classics().len() as u32));
    }

    #[test]
    fn taking_back_is_no_move_to_seal() {
        assert!(takes_back(Some("d1d4"), "d8d4"));
        assert!(takes_back(Some("b7a8q"), "a1a8"));
        assert!(!takes_back(Some("d1d4"), "d8d5"));
        assert!(!takes_back(None, "d8d4"));
    }

    #[test]
    fn each_is_new_while_there_are_any_and_the_easier_come_first() {
        let mut c = Coach::in_memory(1).unwrap();
        let mut levels = Vec::new();
        let mut met = HashSet::new();
        for day in 0..classics().len() as i64 + 3 {
            quest(&c, day, 0, true);
            let m = c.open_envelope(at(day)).unwrap().unwrap();
            if met.insert(m.title.clone()) {
                levels.push(classics().iter().find(|x| x.title == m.title).unwrap().level);
            }
        }
        assert_eq!(met.len(), classics().len());
        assert!(levels.is_sorted());
        assert_eq!(c.album().unwrap().moves.len(), classics().len(), "one that came twice is there once");
    }
}
