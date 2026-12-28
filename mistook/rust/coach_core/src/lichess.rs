//! Rows of the Lichess puzzle database (database.lichess.org, CC0):
//!
//! `PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags`
//!
//! The FEN is the position *before* the opponent's move; `Moves[0]` is that
//! move and the solution starts at `Moves[1]`. Later columns, if Lichess
//! adds any, are ignored.

use shakmaty::{Chess, Position, uci::UciMove};

use crate::{Error, Result, chess};

#[derive(Debug, Clone)]
pub struct LichessPuzzle {
    pub id: String,
    pub start: Chess,
    pub moves: Vec<UciMove>,
    pub rating: i32,
    pub rd: i32,
    pub popularity: i32,
    pub plays: u32,
    pub themes: Vec<String>,
    /// The opening family (first OpeningTags entry), if any.
    pub opening: Option<String>,
}

impl LichessPuzzle {
    pub fn solver_moves(&self) -> usize {
        self.moves.len() / 2
    }
}

/// Fields of a row without validating the chess (cheap pre-filtering).
#[derive(Debug, Clone, Copy)]
pub struct RawRow<'a> {
    pub id: &'a str,
    pub fen: &'a str,
    pub moves: &'a str,
    pub rating: i32,
    pub rd: i32,
    pub popularity: i32,
    pub plays: u32,
    pub themes: &'a str,
    pub opening_tags: &'a str,
}

/// The header line of the CSV.
pub const HEADER: &str = "PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags";

fn bad(id: &str, reason: impl Into<String>) -> Error {
    Error::Puzzle { id: id.to_string(), reason: reason.into() }
}

/// Splits a CSV line. `Ok(None)` for the header and blank lines.
pub fn split_row(line: &str) -> Result<Option<RawRow<'_>>> {
    let line = line.trim_end_matches(['\r', '\n']);
    if line.is_empty() || line.starts_with("PuzzleId,") {
        return Ok(None);
    }
    let mut f = line.split(',');
    let mut next = |name: &str| f.next().ok_or_else(|| bad(line.get(..5).unwrap_or(line), format!("missing {name}")));
    let id = next("PuzzleId")?;
    let fen = next("FEN")?;
    let moves = next("Moves")?;
    let rating = next("Rating")?;
    let rd = next("RatingDeviation")?;
    let popularity = next("Popularity")?;
    let plays = next("NbPlays")?;
    let themes = next("Themes")?;
    let _game_url = next("GameUrl")?;
    let opening_tags = f.next().unwrap_or("");
    let num = |s: &str, name: &str| s.trim().parse::<i64>().map_err(|_| bad(id, format!("bad {name} '{s}'")));
    Ok(Some(RawRow {
        id,
        fen,
        moves,
        rating: num(rating, "Rating")? as i32,
        rd: num(rd, "RatingDeviation")? as i32,
        popularity: num(popularity, "Popularity")? as i32,
        plays: num(plays, "NbPlays")?.max(0) as u32,
        themes,
        opening_tags,
    }))
}

/// Parses the chess of a row and checks the whole line is legal.
pub fn validate(row: &RawRow<'_>) -> Result<LichessPuzzle> {
    let start = chess::parse_fen(row.fen).map_err(|e| bad(row.id, e.to_string()))?;
    let mut moves = Vec::new();
    let mut pos = start.clone();
    for u in row.moves.split_whitespace() {
        let uci = chess::parse_uci(u).map_err(|e| bad(row.id, e.to_string()))?;
        let m = uci.to_move(&pos).map_err(|_| bad(row.id, format!("illegal move {u}")))?;
        pos = pos.play(m).map_err(|_| bad(row.id, format!("illegal move {u}")))?;
        moves.push(uci);
    }
    if moves.len() < 2 {
        return Err(bad(row.id, "needs the opponent's move and a solution"));
    }
    if moves.len() % 2 != 0 {
        return Err(bad(row.id, "the solution must end with the solver's move"));
    }
    Ok(LichessPuzzle {
        id: row.id.to_string(),
        start,
        moves,
        rating: row.rating,
        rd: row.rd,
        popularity: row.popularity,
        plays: row.plays,
        themes: row.themes.split_whitespace().map(str::to_string).collect(),
        opening: row.opening_tags.split_whitespace().next().map(str::to_string),
    })
}

pub fn parse_line(line: &str) -> Result<Option<LichessPuzzle>> {
    match split_row(line)? {
        None => Ok(None),
        Some(row) => validate(&row).map(Some),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ROW: &str = "00sHx,q3k1nr/1pp1nQpp/3p4/1P2p3/4P3/B1PP1b2/B5PP/5K2 b k - 0 17,e8d7 a2e6 d7d8 f7f8,1760,80,83,72,mate mateIn2 middlegame short,https://lichess.org/yyznGmXs/black#34,Italian_Game Italian_Game_Classical_Variation";

    #[test]
    fn parses_a_lichess_row() {
        assert!(
            parse_line("PuzzleId,FEN,Moves,Rating,RatingDeviation,Popularity,NbPlays,Themes,GameUrl,OpeningTags")
                .unwrap()
                .is_none()
        );
        let p = parse_line(ROW).unwrap().unwrap();
        assert_eq!(p.id, "00sHx");
        assert_eq!(p.moves.len(), 4);
        assert_eq!(p.solver_moves(), 2);
        assert_eq!(p.rating, 1760);
        assert_eq!(p.themes, vec!["mate", "mateIn2", "middlegame", "short"]);
        assert_eq!(p.opening.as_deref(), Some("Italian_Game"));
    }

    #[test]
    fn rejects_illegal_lines() {
        let broken = ROW.replace("e8d7 a2e6", "e8d7 a2a7");
        assert!(parse_line(&broken).is_err());
        let short = ROW.replace("e8d7 a2e6 d7d8 f7f8", "e8d7");
        assert!(parse_line(&short).is_err());
    }
}
