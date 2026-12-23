//! The mistake memory: repeated mistakes as habits.
//!
//! A card is one position and a skill is a whole area; a habit sits between
//! them ("you miss forks", "you leave pieces hanging"). This module holds
//! the pure parts: which idea a moment turned on, and why a mistake
//! happened. Everything is worked out from the recorded moments, so it can
//! be rebuilt at any time, in the order the games were played.
//!
//! A moment can count twice, for two different things:
//!
//! - **A chance**: only one move worked (the best move is at least
//!   [`CHANCE_GAP`] ahead of the next). The player took it or missed it.
//!   Being a chance depends on the position alone, never on what was
//!   played, so chances taken and missed are counted alike.
//! - **Something allowed**: the move was worse than even the second-best
//!   one, and the reply punishes it with a known idea.
//!
//! The loss splits the same way: up to the gap for the missed chance, the
//! rest for what was allowed.

pub mod habit;

use serde::{Deserialize, Serialize};
use shakmaty::{Chess, Position, Role};

use crate::{Result, chess, tagger};

/// Expected points between the best and second-best moves that make a
/// position a chance: only one move works.
pub const CHANCE_GAP: f64 = 0.15;
/// Expected points lost beyond the second-best move for the move to count
/// as having allowed something.
const ALLOWED_MIN: f64 = 0.05;
/// Below this, a position whose only good move holds it is a defence.
const DEFENCE_MAX_EP: f64 = 0.6;
/// Plies of an engine line that are read.
pub const LINE_PLIES: usize = 6;
/// Bumped when the rules that read a moment change, so stored readings are
/// made again.
pub const READING_VERSION: u32 = 1;

/// An idea a habit can be about, with its words.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Motif {
    pub id: &'static str,
    /// Tagger themes that mean it; also the puzzles that train it.
    pub themes: &'static [&'static str],
    /// "forks"
    pub noun: &'static str,
    /// The habit of missing it, and of allowing it ("" when that is not
    /// something a player does).
    pub missed: &'static str,
    pub allowed: &'static str,
    /// What to do about allowing it.
    pub guard: &'static str,
    /// What gives it away on the board, for telling ideas apart.
    pub cue: &'static str,
    /// The skill it belongs to.
    pub skill: &'static str,
    /// Ideas easily confused with it, for mixed practice.
    pub near: &'static [&'static str],
}

impl Motif {
    /// The habit's name: "You miss forks" or "You walk into forks".
    pub fn label(&self, kind: habit::HabitKind) -> &'static str {
        if kind == habit::HabitKind::Missed { self.missed } else { self.allowed }
    }
}

/// Every motif, the most telling first: a moment is read as the first one
/// its line shows.
pub const MOTIFS: &[Motif] = &[
    Motif {
        id: "back_rank",
        themes: &["backRankMate"],
        noun: "back-rank mates",
        missed: "You miss back-rank mates",
        allowed: "You leave your back rank open",
        guard: "Give your king an escape square before your rooks leave the back rank.",
        cue: "The king had no escape square on its back rank.",
        skill: "back_rank",
        near: &["mate_in_one", "mate"],
    },
    Motif {
        id: "mate_in_one",
        themes: &["mateIn1"],
        noun: "mates in one",
        missed: "You miss mates in one",
        allowed: "You allow mate in one",
        guard: "Before each move, look at every check your opponent would have.",
        cue: "Every square around the king was covered, so one check was enough.",
        skill: "mates",
        near: &["back_rank", "mate"],
    },
    Motif {
        id: "mate",
        themes: &["mateIn2", "mateIn3", "mateIn4", "mateIn5", "mate"],
        noun: "forced mates",
        missed: "You miss forced mates",
        allowed: "You walk into forced mates",
        guard: "When their pieces gather near your king, follow each check to its end.",
        cue: "The king was short of safe squares, and each check left it fewer.",
        skill: "mates",
        near: &["king_attack", "back_rank"],
    },
    Motif {
        id: "loose",
        themes: &["hangingPiece"],
        noun: "free pieces",
        missed: "You miss free pieces",
        allowed: "You leave pieces hanging",
        guard: "Before each move, check that every piece of yours is defended.",
        cue: "A piece had no defender.",
        skill: "loose_pieces",
        near: &["trapped", "defender"],
    },
    Motif {
        id: "fork",
        themes: &["fork"],
        noun: "forks",
        missed: "You miss forks",
        allowed: "You walk into forks",
        guard: "Look for squares where one of their pieces would hit two of yours.",
        cue: "Two pieces stood where a single piece could hit both.",
        skill: "forks",
        near: &["discovered", "skewer"],
    },
    Motif {
        id: "discovered",
        themes: &["discoveredAttack", "discoveredCheck", "doubleCheck"],
        noun: "discovered attacks",
        missed: "You miss discovered attacks",
        allowed: "You walk into discovered attacks",
        guard: "Watch the lines behind their pieces: what opens if one moves away?",
        cue: "One piece was blocking the line of another behind it.",
        skill: "discovered",
        near: &["fork", "pin"],
    },
    Motif {
        id: "skewer",
        themes: &["skewer", "xRayAttack"],
        noun: "skewers",
        missed: "You miss skewers",
        allowed: "You walk into skewers",
        guard: "Avoid lining your king or queen up with another piece on an open line.",
        cue: "Two pieces stood on one line, the more valuable one in front.",
        skill: "pins",
        near: &["pin", "fork"],
    },
    Motif {
        id: "pin",
        themes: &["pin"],
        noun: "pins",
        missed: "You miss pins",
        allowed: "You get pinned",
        guard: "Break a pin before they can pile up on the pinned piece.",
        cue: "A piece could not move without exposing a better one behind it.",
        skill: "pins",
        near: &["skewer", "discovered"],
    },
    Motif {
        id: "trapped",
        themes: &["trappedPiece"],
        noun: "trapped pieces",
        missed: "You miss chances to trap a piece",
        allowed: "You get your pieces trapped",
        guard: "Before a piece goes deep into their half, check that it can come back.",
        cue: "A piece had almost no safe squares left.",
        skill: "loose_pieces",
        near: &["loose", "fork"],
    },
    Motif {
        id: "defender",
        themes: &["capturingDefender", "deflection", "attraction", "interference"],
        noun: "ways to remove a defender",
        missed: "You miss ways to remove a defender",
        allowed: "You rely on defenders that can be removed",
        guard: "Ask what each defender holds. One that holds two things can be overloaded.",
        cue: "One piece was holding something together by itself.",
        skill: "defenders",
        near: &["loose", "discovered"],
    },
    Motif {
        id: "in_between",
        themes: &["intermezzo"],
        noun: "in-between moves",
        missed: "You miss in-between moves",
        allowed: "You get surprised by in-between moves",
        guard: "Before you start an exchange, look for a check or threat they can slip in.",
        cue: "There was a stronger threat than taking back at once.",
        skill: "quiet_moves",
        near: &["quiet", "discovered"],
    },
    Motif {
        id: "passed_pawn",
        themes: &["promotion", "underPromotion", "advancedPawn"],
        noun: "passed pawns",
        missed: "You miss chances to push a passed pawn",
        allowed: "You let passed pawns run",
        guard: "Stop a passed pawn early, with a piece in front of it.",
        cue: "A pawn was close to queening, with little in its way.",
        skill: "pawns",
        near: &["pawn_endgame", "quiet"],
    },
    Motif {
        id: "king_attack",
        themes: &["attackingF2F7", "exposedKing", "kingsideAttack", "queensideAttack"],
        noun: "attacks on the king",
        missed: "You miss chances to attack the king",
        allowed: "You let attacks on your king build up",
        guard: "Count attackers and defenders around your king, and trade off an attacker.",
        cue: "The king's shelter was open, with few defenders near it.",
        skill: "king_attack",
        near: &["mate", "quiet"],
    },
    Motif {
        id: "defence",
        themes: &["defensiveMove"],
        noun: "only defences",
        missed: "You miss the only defence",
        allowed: "",
        guard: "",
        cue: "There was a threat to answer, and only one good way to do it.",
        skill: "defence",
        near: &["loose", "quiet"],
    },
    Motif {
        id: "pawn_endgame",
        themes: &["pawnEndgame"],
        noun: "key moves in pawn endgames",
        missed: "You miss the key move in pawn endgames",
        allowed: "You go wrong in pawn endgames",
        guard: "Count the race and look for the opposition before you push.",
        cue: "With only kings and pawns left, a single tempo decided it.",
        skill: "pawn_endgames",
        near: &["passed_pawn"],
    },
    Motif {
        id: "rook_endgame",
        themes: &["rookEndgame", "queenRookEndgame"],
        noun: "key moves in rook endgames",
        missed: "You miss the key move in rook endgames",
        allowed: "You go wrong in rook endgames",
        guard: "Keep your rook active: behind passed pawns, cutting off their king.",
        cue: "With rooks and pawns left, the more active rook decided it.",
        skill: "rook_endgames",
        near: &["passed_pawn", "pawn_endgame"],
    },
    Motif {
        id: "minor_endgame",
        themes: &["bishopEndgame", "knightEndgame"],
        noun: "key moves in bishop and knight endgames",
        missed: "You miss the key move in bishop and knight endgames",
        allowed: "You go wrong in bishop and knight endgames",
        guard: "Put your pawns where their minor piece cannot attack them.",
        cue: "With minor pieces and pawns left, the better-placed piece decided it.",
        skill: "minor_endgames",
        near: &["passed_pawn", "pawn_endgame"],
    },
    Motif {
        id: "queen_endgame",
        themes: &["queenEndgame"],
        noun: "key moves in queen endgames",
        missed: "You miss the key move in queen endgames",
        allowed: "You go wrong in queen endgames",
        guard: "Keep your king sheltered from checks before you push a pawn.",
        cue: "With queens and pawns left, king safety decided it.",
        skill: "queen_endgames",
        near: &["passed_pawn"],
    },
    Motif {
        id: "quiet",
        themes: &["quietMove"],
        noun: "quiet moves",
        missed: "You miss strong quiet moves",
        allowed: "",
        guard: "",
        cue: "Nothing forcing worked, but one calm move created a threat with no answer.",
        skill: "quiet_moves",
        near: &["defence", "defender"],
    },
];

/// "You miss forks" inside a sentence: "you miss forks".
pub fn uncapital(s: &str) -> String {
    let mut c = s.chars();
    c.next().map_or_else(String::new, |f| f.to_lowercase().chain(c).collect())
}

pub fn motif(id: &str) -> Option<&'static Motif> {
    MOTIFS.iter().find(|m| m.id == id)
}

/// The motif of a line's themes: the first one listed that it shows.
pub fn motif_of<S: AsRef<str>>(themes: &[S]) -> Option<&'static Motif> {
    MOTIFS.iter().find(|m| m.themes.iter().any(|k| themes.iter().any(|t| t.as_ref() == *k)))
}

/// What a moment is made of, before it is read.
#[derive(Debug, Clone, Copy)]
pub struct Facts<'a> {
    pub fen: &'a str,
    /// The position before the opponent's last move, and that move.
    pub prev: Option<(&'a str, &'a str)>,
    pub played: &'a str,
    pub best: &'a str,
    pub best_line: &'a [String],
    pub punish_line: &'a [String],
    pub ep_before: f64,
    pub ep_loss: f64,
    pub gap: f64,
    /// The player got it right.
    pub found: bool,
}

/// What a moment turned on.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Reading {
    /// The idea of the only good move, when there was just one.
    pub chance: Option<String>,
    /// The piece that plays it ("knight"); for a free piece, the piece won.
    pub chance_piece: Option<String>,
    /// The idea that punished the move, when it was worse than the
    /// second-best one.
    pub allowed: Option<String>,
    pub allowed_piece: Option<String>,
    /// The cost lands on the very next move, not later in the line.
    pub at_once: bool,
}

fn role_name(r: Role) -> &'static str {
    match r {
        Role::Pawn => "pawn",
        Role::Knight => "knight",
        Role::Bishop => "bishop",
        Role::Rook => "rook",
        Role::Queen => "queen",
        Role::King => "king",
    }
}

/// The themes of an engine line, read up to where its gain lands.
fn themes_of(start: &Chess, line: &[String], prev: Option<(&Chess, &str)>) -> Vec<&'static str> {
    let cut = chess::gain_prefix(start, &line[..line.len().min(LINE_PLIES)]);
    tagger::tag(start, &line[..cut], prev).unwrap_or_default()
}

/// The piece a motif is about: the one won for a free piece, otherwise the
/// one that makes the first move.
fn piece_of(start: &Chess, first: &str, m: &Motif) -> Option<String> {
    let mv = chess::legal_move(start, first).ok()?;
    let role = if m.id == "loose" { mv.capture()? } else { mv.role() };
    Some(role_name(role).to_string())
}

/// Whether the first move of a line wins something, or mates, by itself.
fn pays_at_once(start: &Chess, first: &str) -> bool {
    let Ok(mv) = chess::legal_move(start, first) else { return false };
    let mut after = start.clone();
    after.play_unchecked(mv);
    if after.is_checkmate() {
        return true;
    }
    mv.is_capture() && chess::see(start.board(), mv.to(), start.turn(), mv.from()) > 0
}

/// Reads a moment: the chance it offered, and what the move allowed.
pub fn read(f: &Facts<'_>) -> Result<Reading> {
    let start = chess::parse_fen(f.fen)?;
    let prev = f.prev.and_then(|(fen, uci)| chess::parse_fen(fen).ok().map(|p| (p, uci)));
    let mut out = Reading::default();
    let one = [f.best.to_string()];
    let best_line = if f.best_line.is_empty() { &one[..] } else { f.best_line };

    if f.gap >= CHANCE_GAP {
        let recapture = prev.as_ref().is_some_and(|(p, uci)| {
            let (Ok(theirs), Ok(ours)) = (chess::legal_move(p, uci), chess::legal_move(&start, f.best)) else { return false };
            theirs.is_capture() && ours.is_capture() && theirs.to() == ours.to()
        });
        // Taking back is no chance: everyone sees it.
        if !recapture {
            let themes = themes_of(&start, best_line, prev.as_ref().map(|(p, u)| (p, *u)));
            let mut m = motif_of(&themes);
            // With no tactic in the line, a move that alone holds the
            // position is a defence, whatever else the line shows.
            let tactic = m.is_some_and(|m| MOTIFS.iter().position(|x| x.id == m.id) < MOTIFS.iter().position(|x| x.id == "king_attack"));
            if !tactic && f.ep_before <= DEFENCE_MAX_EP {
                m = motif("defence");
            }
            out.chance_piece = m.and_then(|m| piece_of(&start, f.best, m));
            out.chance = m.map(|m| m.id.to_string());
        }
    }
    if f.found {
        out.at_once = pays_at_once(&start, f.best);
        return Ok(out);
    }
    if f.ep_loss - f.gap >= ALLOWED_MIN
        && let Some(reply) = f.punish_line.first()
        && let Ok(mv) = chess::legal_move(&start, f.played)
    {
        let mut after = start.clone();
        after.play_unchecked(mv);
        let themes = themes_of(&after, f.punish_line, Some((&start, f.played)));
        if let Some(m) = motif_of(&themes).filter(|m| !m.allowed.is_empty()) {
            out.allowed_piece = piece_of(&after, reply, m);
            out.allowed = Some(m.id.to_string());
        }
        out.at_once = pays_at_once(&after, reply);
    }
    if out.allowed.is_none() {
        out.at_once = pays_at_once(&start, f.best);
    }
    Ok(out)
}

/// Whether a move was played short of time: with less than a tenth of the
/// base time left, or less than 30 seconds, whichever is more. `None` when
/// the clock is unknown.
pub fn low_clock(clock_ms: Option<i64>, base_ms: Option<i64>) -> Option<bool> {
    match (clock_ms, base_ms) {
        (Some(c), Some(b)) if b > 0 => Some(c < (b / 10).max(30_000)),
        _ => None,
    }
}

/// How a moment's loss divides: the part for the missed chance, and the
/// part for what the move allowed.
pub fn split_loss(ep_loss: f64, gap: f64) -> (f64, f64) {
    let loss = ep_loss.max(0.0);
    let missed = loss.min(gap.max(0.0));
    (missed, loss - missed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{skills, themes};

    fn line(s: &str) -> Vec<String> {
        s.split_whitespace().map(String::from).collect()
    }

    /// A moment at `fen` where `played` lost `loss` and the best move is
    /// `gap` ahead of the next.
    fn moment(fen: &str, played: &str, best: &str, punish: &str, ep: f64, loss: f64, gap: f64) -> Reading {
        let (b, p) = (line(best), line(punish));
        read(&Facts {
            fen,
            prev: None,
            played,
            best: &b[0],
            best_line: &b,
            punish_line: &p,
            ep_before: ep,
            ep_loss: loss,
            gap,
            found: played == b[0],
        })
        .unwrap()
    }

    #[test]
    fn the_catalogue_is_sound() {
        let mut seen = std::collections::HashSet::new();
        for m in MOTIFS {
            assert!(seen.insert(m.id), "{} twice", m.id);
            assert!(skills::skill(m.skill).is_some(), "{}: skill {}", m.id, m.skill);
            assert!(!m.missed.is_empty() && !m.noun.is_empty());
            assert!(m.cue.ends_with('.') && MOTIFS.iter().filter(|o| o.cue == m.cue).count() == 1, "{}", m.id);
            assert_eq!(m.allowed.is_empty(), m.guard.is_empty(), "{}", m.id);
            for t in m.themes {
                assert!(themes::text(t).is_some(), "{}: theme {t}", m.id);
            }
            for n in m.near {
                assert!(motif(n).is_some() && *n != m.id, "{}: near {n}", m.id);
            }
        }
    }

    const FORK: &str = "r3k3/8/8/3N4/8/8/8/4K3 w - - 0 1";

    #[test]
    fn a_chance_is_the_same_taken_or_missed() {
        let missed = moment(FORK, "e1e2", "d5c7 e8d7 c7a8", "a8a2", 0.9, 0.4, 0.38);
        let taken = moment(FORK, "d5c7", "d5c7 e8d7 c7a8", "", 0.9, 0.0, 0.38);
        assert_eq!(missed.chance.as_deref(), Some("fork"));
        assert_eq!(missed.chance_piece.as_deref(), Some("knight"));
        assert_eq!((missed.chance, missed.chance_piece), (taken.chance, taken.chance_piece));
        // The loss is all in the chance: nothing was allowed.
        assert_eq!(missed.allowed, None);
        // When several moves work, it is no chance.
        assert_eq!(moment(FORK, "e1e2", "d5c7 e8d7 c7a8", "a8a2", 0.9, 0.1, 0.1).chance, None);
    }

    #[test]
    fn a_free_piece_is_seen_in_a_long_line() {
        // Rd1xd5 wins the queen; the engine's line goes on.
        let r = moment(
            "4k3/p7/8/3q4/8/8/P7/3RK3 w - - 0 1",
            "e1e2",
            "d1d5 a7a6 d5d4 a6a5 d4d5 e8e7",
            "d5d1 e2d1",
            0.95,
            0.5,
            0.45,
        );
        assert_eq!(r.chance.as_deref(), Some("loose"));
        assert_eq!(r.chance_piece.as_deref(), Some("queen"));
        assert!(r.at_once);
    }

    #[test]
    fn what_a_move_allows_is_read_from_the_reply() {
        // Qd1-d5 puts the queen where the rook takes it for nothing.
        let r = moment(
            "3r2k1/8/8/8/8/8/5PPP/3Q2K1 w - - 0 1",
            "d1d5",
            "d1d8",
            "d8d5",
            0.9,
            0.85,
            0.1,
        );
        assert_eq!(r.chance, None);
        assert_eq!(r.allowed.as_deref(), Some("loose"));
        assert_eq!(r.allowed_piece.as_deref(), Some("queen"));
        assert!(r.at_once);
        // The back rank is open to a mate; with it covered, it is not that.
        let r = moment("3r2k1/8/8/8/8/8/5PPP/3R2K1 w - - 0 1", "d1a1", "d1d8", "d8d1 a1d1", 0.9, 0.3, 0.0);
        assert_eq!(r.allowed.as_deref(), Some("rook_endgame"));
        let r = moment("3r2k1/8/8/8/8/8/R4PPP/6K1 w - - 0 1", "a2b2", "h2h3", "d8d1", 0.5, 0.5, 0.0);
        assert_eq!(r.allowed.as_deref(), Some("back_rank"));
    }

    #[test]
    fn taking_back_is_no_chance_and_holding_on_is_a_defence() {
        // Black has just taken on d5: exd5 is the only good move, and plain.
        let b = line("e4d5");
        let prev_fen = "3rk3/8/8/3N4/4P3/8/8/4K3 b - - 0 1";
        let fen = "4k3/8/8/3r4/4P3/8/8/4K3 w - - 0 2";
        let f = Facts {
            fen,
            prev: Some((prev_fen, "d8d5")),
            played: "e4e5",
            best: "e4d5",
            best_line: &b,
            punish_line: &[],
            ep_before: 0.8,
            ep_loss: 0.6,
            gap: 0.5,
            found: false,
        };
        assert_eq!(read(&f).unwrap().chance, None);
        // The same capture with no exchange before it is a free piece.
        assert_eq!(read(&Facts { prev: None, ..f }).unwrap().chance.as_deref(), Some("loose"));

        // Only Kg1-h1 holds; the line wins nothing.
        let r = moment("6k1/8/8/8/8/6q1/8/6K1 w - - 0 1", "g1f1", "g1h1 g3f2", "g3h2", 0.3, 0.3, 0.3);
        assert_eq!(r.chance.as_deref(), Some("defence"));
    }

    #[test]
    fn the_loss_splits_without_remainder() {
        for (loss, gap) in [(0.4, 0.3), (0.2, 0.3), (0.3, 0.0), (0.0, 0.4), (-0.01, 0.2)] {
            let (missed, allowed) = split_loss(loss, gap);
            assert!(missed >= 0.0 && allowed >= 0.0);
            assert!((missed + allowed - f64::max(loss, 0.0)).abs() < 1e-12);
        }
        assert_eq!(split_loss(0.5, 0.2), (0.2, 0.3));
    }
}
