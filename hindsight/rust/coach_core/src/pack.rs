//! Puzzle packs: read-only SQLite files of puzzles, sorted by rating.
//!
//! Positions and moves are packed (shakmaty's stable encodings), themes are
//! a 128-bit set, and `rating_index` maps each rating to the first row with
//! it, so a rating window is a contiguous id range. Sampling starts at a
//! random id inside the window and scans with the theme filter in SQL.

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
};

use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use serde::{Deserialize, Serialize};

use crate::{
    Result, chess,
    themes::{self, ThemeSet},
    util::Rng,
};

pub const FORMAT_VERSION: &str = "1";

/// A puzzle as the app sees it. `fen` is before the opponent's set-up move
/// (`moves[0]`); the solver plays `moves[1]`, `moves[3]`, …
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Puzzle {
    pub id: String,
    pub fen: String,
    pub moves: Vec<String>,
    pub rating: i32,
    pub rd: i32,
    pub popularity: i32,
    pub plays: u32,
    pub themes: Vec<String>,
    pub opening: Option<String>,
}

impl Puzzle {
    pub fn solver_moves(&self) -> usize {
        self.moves.len() / 2
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PuzzleFilter {
    pub min_rating: i32,
    pub max_rating: i32,
    /// At least one of these themes (empty: no constraint).
    pub any: Vec<String>,
    /// All of these themes.
    pub all: Vec<String>,
    /// None of these themes.
    pub none: Vec<String>,
    /// Opening family key, e.g. "Sicilian_Defense".
    pub opening: Option<String>,
}

impl PuzzleFilter {
    pub fn rating(min: i32, max: i32) -> Self {
        Self { min_rating: min, max_rating: max, ..Self::default() }
    }

    pub fn with_any<S: AsRef<str>>(mut self, themes: &[S]) -> Self {
        self.any = themes.iter().map(|s| s.as_ref().to_string()).collect();
        self
    }

    pub fn with_all<S: AsRef<str>>(mut self, themes: &[S]) -> Self {
        self.all = themes.iter().map(|s| s.as_ref().to_string()).collect();
        self
    }
}

/// One row as written by the builder.
#[derive(Debug, Clone)]
pub struct PackRow {
    pub pid: String,
    pub pos: Vec<u8>,
    pub moves: Vec<u8>,
    pub rating: i32,
    pub rd: i32,
    pub popularity: i32,
    pub plays: u32,
    pub themes: ThemeSet,
    pub opening: Option<u32>,
    /// Random order among equal ratings.
    pub shuffle: u32,
}

const SCHEMA: &str = "
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE themes(bit INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, puzzles INTEGER NOT NULL);
    CREATE TABLE openings(id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE);
    CREATE TABLE puzzles(
        id INTEGER PRIMARY KEY,
        pid TEXT NOT NULL,
        pos BLOB NOT NULL,
        moves BLOB NOT NULL,
        rating INTEGER NOT NULL,
        rd INTEGER NOT NULL,
        popularity INTEGER NOT NULL,
        plays INTEGER NOT NULL,
        themes_lo INTEGER NOT NULL,
        themes_hi INTEGER NOT NULL,
        opening INTEGER
    );
    CREATE TABLE rating_index(rating INTEGER PRIMARY KEY, first_id INTEGER NOT NULL) WITHOUT ROWID;
";

/// Writes a pack. Rows go to a staging database next to the output, then
/// are copied in rating order, so memory stays flat however many rows come.
pub struct PackWriter {
    conn: Connection,
    path: PathBuf,
    staging: PathBuf,
    theme_bits: HashMap<String, u32>,
    next_dynamic: u32,
    openings: HashMap<String, u32>,
    theme_counts: HashMap<u32, u64>,
    rows: u64,
    in_tx: u64,
}

impl PackWriter {
    pub fn create(path: &Path) -> Result<Self> {
        let staging = path.with_extension("staging");
        for p in [path.to_path_buf(), staging.clone(), path.with_extension("sqlite-journal")] {
            if p.exists() {
                std::fs::remove_file(&p)?;
            }
        }
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(path)?;
        conn.execute_batch("PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA page_size=4096;")?;
        conn.execute_batch(SCHEMA)?;
        conn.execute("ATTACH DATABASE ?1 AS stage", [staging.to_string_lossy()])?;
        conn.execute_batch(
            "PRAGMA stage.journal_mode=OFF; PRAGMA stage.synchronous=OFF;
             CREATE TABLE stage.rows(pid TEXT, pos BLOB, moves BLOB, rating INTEGER, rd INTEGER,
                popularity INTEGER, plays INTEGER, themes_lo INTEGER, themes_hi INTEGER,
                opening INTEGER, shuffle INTEGER);
             BEGIN;",
        )?;
        Ok(Self {
            conn,
            path: path.to_path_buf(),
            staging,
            theme_bits: HashMap::new(),
            next_dynamic: themes::FIRST_DYNAMIC_BIT,
            openings: HashMap::new(),
            theme_counts: HashMap::new(),
            rows: 0,
            in_tx: 0,
        })
    }

    /// The theme set for `keys`, giving unknown themes new bits (ignored
    /// once all 128 are used).
    pub fn theme_set<S: AsRef<str>>(&mut self, keys: &[S]) -> ThemeSet {
        let mut set = ThemeSet::EMPTY;
        for k in keys {
            let k = k.as_ref();
            let bit = match self.theme_bits.get(k) {
                Some(&b) => Some(b),
                None => {
                    let b = themes::known_bit(k).or_else(|| {
                        (self.next_dynamic < themes::MAX_BITS).then(|| {
                            self.next_dynamic += 1;
                            self.next_dynamic - 1
                        })
                    });
                    if let Some(b) = b {
                        self.theme_bits.insert(k.to_string(), b);
                    }
                    b
                }
            };
            if let Some(b) = bit {
                set = set.with_bit(b);
            }
        }
        set
    }

    pub fn opening_id(&mut self, key: &str) -> u32 {
        let next = self.openings.len() as u32 + 1;
        *self.openings.entry(key.to_string()).or_insert(next)
    }

    pub fn add(&mut self, row: &PackRow) -> Result<()> {
        let (lo, hi) = row.themes.split();
        self.conn
            .prepare_cached("INSERT INTO stage.rows VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)")?
            .execute(params![
                row.pid,
                row.pos,
                row.moves,
                row.rating,
                row.rd,
                row.popularity,
                row.plays,
                lo,
                hi,
                row.opening,
                row.shuffle
            ])?;
        for b in row.themes.bits() {
            *self.theme_counts.entry(b).or_default() += 1;
        }
        self.rows += 1;
        self.in_tx += 1;
        if self.in_tx >= 50_000 {
            self.conn.execute_batch("COMMIT; BEGIN;")?;
            self.in_tx = 0;
        }
        Ok(())
    }

    pub fn rows(&self) -> u64 {
        self.rows
    }

    /// Copies rows in rating order, writes the indexes and metadata, and
    /// removes the staging file.
    pub fn finish(self, meta: &[(&str, String)]) -> Result<PathBuf> {
        let conn = self.conn;
        conn.execute_batch("COMMIT;")?;
        conn.execute_batch(
            "BEGIN;
             INSERT INTO puzzles(pid, pos, moves, rating, rd, popularity, plays, themes_lo, themes_hi, opening)
                SELECT pid, pos, moves, rating, rd, popularity, plays, themes_lo, themes_hi, opening
                FROM stage.rows ORDER BY rating, shuffle;
             INSERT INTO rating_index(rating, first_id) SELECT rating, MIN(id) FROM puzzles GROUP BY rating;
             COMMIT;",
        )?;
        {
            let mut t = conn.prepare("INSERT INTO themes(bit, key, puzzles) VALUES(?1, ?2, ?3)")?;
            for (key, bit) in &self.theme_bits {
                t.execute(params![bit, key, self.theme_counts.get(bit).copied().unwrap_or(0) as i64])?;
            }
            let mut o = conn.prepare("INSERT INTO openings(id, key) VALUES(?1, ?2)")?;
            for (key, id) in &self.openings {
                o.execute(params![id, key])?;
            }
            let mut m = conn.prepare("INSERT INTO meta(key, value) VALUES(?1, ?2)")?;
            m.execute(params!["format", FORMAT_VERSION])?;
            m.execute(params!["count", self.rows.to_string()])?;
            for (k, v) in meta {
                m.execute(params![k, v])?;
            }
        }
        conn.execute_batch("DETACH DATABASE stage;")?;
        conn.execute_batch("PRAGMA journal_mode=DELETE; ANALYZE;")?;
        drop(conn);
        std::fs::remove_file(&self.staging)?;
        Ok(self.path)
    }
}

/// An open pack (read-only).
pub struct Pack {
    conn: Connection,
    path: PathBuf,
    theme_bits: HashMap<String, u32>,
    bit_keys: HashMap<u32, String>,
    theme_counts: HashMap<String, u64>,
    openings: HashMap<u32, String>,
    opening_ids: HashMap<String, u32>,
    /// (rating, first id with that rating), ascending.
    ratings: Vec<(i32, i64)>,
    count: u64,
    meta: HashMap<String, String>,
}

impl Pack {
    pub fn open(path: &Path) -> Result<Self> {
        let conn =
            Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX)?;
        // No mmap: measured with `coach-tools bench-pack` on a 357k-puzzle
        // pack, it saves about a millisecond a query but adds over 20 MB of
        // resident memory, and the app's memory budget matters more.
        conn.execute_batch("PRAGMA query_only = 1;")?;
        let mut theme_bits = HashMap::new();
        let mut bit_keys = HashMap::new();
        let mut theme_counts = HashMap::new();
        {
            let mut s = conn.prepare("SELECT bit, key, puzzles FROM themes")?;
            let rows = s.query_map([], |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?, r.get::<_, i64>(2)?)))?;
            for row in rows {
                let (bit, key, n) = row?;
                theme_bits.insert(key.clone(), bit);
                bit_keys.insert(bit, key.clone());
                theme_counts.insert(key, n.max(0) as u64);
            }
        }
        let mut openings = HashMap::new();
        let mut opening_ids = HashMap::new();
        {
            let mut s = conn.prepare("SELECT id, key FROM openings")?;
            for row in s.query_map([], |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?)))? {
                let (id, key) = row?;
                opening_ids.insert(key.clone(), id);
                openings.insert(id, key);
            }
        }
        let ratings = {
            let mut s = conn.prepare("SELECT rating, first_id FROM rating_index ORDER BY rating")?;
            s.query_map([], |r| Ok((r.get::<_, i32>(0)?, r.get::<_, i64>(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?
        };
        let meta: HashMap<String, String> = {
            let mut s = conn.prepare("SELECT key, value FROM meta")?;
            s.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?
        };
        let count = conn.query_row("SELECT COUNT(*) FROM puzzles", [], |r| r.get::<_, i64>(0))? as u64;
        Ok(Self {
            conn,
            path: path.to_path_buf(),
            theme_bits,
            bit_keys,
            theme_counts,
            openings,
            opening_ids,
            ratings,
            count,
            meta,
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn count(&self) -> u64 {
        self.count
    }

    pub fn meta(&self, key: &str) -> Option<&str> {
        self.meta.get(key).map(String::as_str)
    }

    /// Puzzles per theme key.
    pub fn theme_counts(&self) -> &HashMap<String, u64> {
        &self.theme_counts
    }

    pub fn rating_range(&self) -> Option<(i32, i32)> {
        Some((self.ratings.first()?.0, self.ratings.last()?.0))
    }

    /// Theme set for `keys`; `None` when a key is unknown to this pack.
    fn mask(&self, keys: &[String]) -> Option<ThemeSet> {
        let mut set = ThemeSet::EMPTY;
        for k in keys {
            set = set.with_bit(*self.theme_bits.get(k)?);
        }
        Some(set)
    }

    /// Id range covering ratings in [min, max], or None if empty.
    fn id_window(&self, min: i32, max: i32) -> Option<(i64, i64)> {
        if min > max {
            return None;
        }
        let lo_idx = self.ratings.partition_point(|&(r, _)| r < min);
        let hi_idx = self.ratings.partition_point(|&(r, _)| r <= max);
        if lo_idx >= hi_idx {
            return None;
        }
        let lo = self.ratings[lo_idx].1;
        let hi = if hi_idx < self.ratings.len() { self.ratings[hi_idx].1 - 1 } else { self.count as i64 };
        (lo <= hi).then_some((lo, hi))
    }

    fn row_to_puzzle(&self, r: &rusqlite::Row<'_>) -> rusqlite::Result<Result<Puzzle>> {
        let pid: String = r.get(0)?;
        let pos: Vec<u8> = r.get(1)?;
        let moves: Vec<u8> = r.get(2)?;
        let themes = ThemeSet::join(r.get(7)?, r.get(8)?);
        let opening: Option<u32> = r.get(9)?;
        let rating: i32 = r.get(3)?;
        let rd: i32 = r.get(4)?;
        let popularity: i32 = r.get(5)?;
        let plays: u32 = r.get(6)?;
        Ok(chess::unpack_position(&pos).map(|p| Puzzle {
            id: pid,
            fen: chess::fen_of(&p),
            moves: chess::unpack_moves(&moves),
            rating,
            rd,
            popularity,
            plays,
            themes: themes.bits().filter_map(|b| self.bit_keys.get(&b).cloned()).collect(),
            opening: opening.and_then(|o| self.openings.get(&o).cloned()),
        }))
    }

    /// Up to `n` puzzles matching `filter` from a random point in its rating
    /// window, skipping ids in `exclude`.
    pub fn sample(
        &self,
        filter: &PuzzleFilter,
        n: usize,
        exclude: &HashSet<String>,
        rng: &mut Rng,
    ) -> Result<Vec<Puzzle>> {
        let (Some(any), Some(all), Some((lo, hi))) = (
            if filter.any.is_empty() { Some(ThemeSet::EMPTY) } else { self.any_mask(&filter.any) },
            self.mask(&filter.all),
            self.id_window(filter.min_rating, filter.max_rating),
        ) else {
            return Ok(Vec::new());
        };
        let none = self.any_mask(&filter.none).unwrap_or(ThemeSet::EMPTY);
        let opening = match &filter.opening {
            Some(o) => match self.opening_ids.get(o) {
                Some(&id) => Some(id),
                None => return Ok(Vec::new()),
            },
            None => None,
        };
        let start = rng.range_i64(lo, hi);
        let mut out = Vec::with_capacity(n);
        for (a, b) in [(start, hi), (lo, start - 1)] {
            if a > b || out.len() >= n {
                continue;
            }
            self.scan(a, b, any, all, none, opening, n, exclude, &mut out)?;
        }
        Ok(out)
    }

    /// The most popular puzzles matching `filter`: deterministic examples
    /// for lessons.
    pub fn examples(&self, filter: &PuzzleFilter, n: usize) -> Result<Vec<Puzzle>> {
        let (Some(any), Some(all), Some((lo, hi))) = (
            if filter.any.is_empty() { Some(ThemeSet::EMPTY) } else { self.any_mask(&filter.any) },
            self.mask(&filter.all),
            self.id_window(filter.min_rating, filter.max_rating),
        ) else {
            return Ok(Vec::new());
        };
        let (any_lo, any_hi) = any.split();
        let (all_lo, all_hi) = all.split();
        let mut s = self.conn.prepare_cached(
            "SELECT pid, pos, moves, rating, rd, popularity, plays, themes_lo, themes_hi, opening FROM puzzles
             WHERE id BETWEEN ?1 AND ?2
               AND ((?3 = 0 AND ?4 = 0) OR (themes_lo & ?3) != 0 OR (themes_hi & ?4) != 0)
               AND (themes_lo & ?5) = ?5 AND (themes_hi & ?6) = ?6
             ORDER BY popularity DESC, plays DESC, id LIMIT ?7",
        )?;
        let rows = s.query_map(params![lo, hi, any_lo, any_hi, all_lo, all_hi, n as i64], |r| self.row_to_puzzle(r))?;
        let mut out = Vec::new();
        for r in rows {
            out.push(r??);
        }
        Ok(out)
    }

    /// Mask of the known keys among `keys`; None if none is known.
    fn any_mask(&self, keys: &[String]) -> Option<ThemeSet> {
        let mut set = ThemeSet::EMPTY;
        for k in keys {
            if let Some(&b) = self.theme_bits.get(k) {
                set = set.with_bit(b);
            }
        }
        (!set.is_empty()).then_some(set)
    }

    #[allow(clippy::too_many_arguments)]
    fn scan(
        &self,
        a: i64,
        b: i64,
        any: ThemeSet,
        all: ThemeSet,
        none: ThemeSet,
        opening: Option<u32>,
        n: usize,
        exclude: &HashSet<String>,
        out: &mut Vec<Puzzle>,
    ) -> Result<()> {
        let (any_lo, any_hi) = any.split();
        let (all_lo, all_hi) = all.split();
        let (none_lo, none_hi) = none.split();
        let mut s = self.conn.prepare_cached(
            "SELECT pid, pos, moves, rating, rd, popularity, plays, themes_lo, themes_hi, opening FROM puzzles
             WHERE id BETWEEN ?1 AND ?2
               AND ((?3 = 0 AND ?4 = 0) OR (themes_lo & ?3) != 0 OR (themes_hi & ?4) != 0)
               AND (themes_lo & ?5) = ?5 AND (themes_hi & ?6) = ?6
               AND (themes_lo & ?7) = 0 AND (themes_hi & ?8) = 0
               AND (?9 IS NULL OR opening = ?9)
             ORDER BY id",
        )?;
        let mut rows = s.query(params![a, b, any_lo, any_hi, all_lo, all_hi, none_lo, none_hi, opening])?;
        while let Some(r) = rows.next()? {
            let pid: String = r.get(0)?;
            if exclude.contains(&pid) {
                continue;
            }
            out.push(self.row_to_puzzle(r)??);
            if out.len() >= n {
                break;
            }
        }
        Ok(())
    }

    /// A puzzle by its Lichess id (a full scan: for tools and tests).
    pub fn find(&self, pid: &str) -> Result<Option<Puzzle>> {
        let mut s = self.conn.prepare(
            "SELECT pid, pos, moves, rating, rd, popularity, plays, themes_lo, themes_hi, opening FROM puzzles WHERE pid = ?1",
        )?;
        match s.query_row([pid], |r| self.row_to_puzzle(r)).optional()? {
            Some(p) => Ok(Some(p?)),
            None => Ok(None),
        }
    }
}
