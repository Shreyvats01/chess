//! Builds puzzle packs from the Lichess puzzle database.
//!
//! - [`build_core`]: the pack bundled with the app. Two passes: the first
//!   keeps, for every teaching theme × 100-point rating band, the best few
//!   puzzles by quality (and a larger general pool per band); the second
//!   validates and writes them. Every theme is covered at every level.
//! - [`import_full`]: the optional full library, built on the phone from the
//!   downloaded file in one streaming pass, with progress and cancel.

use std::{
    cmp::Reverse,
    collections::{BinaryHeap, HashMap, HashSet},
    fs::File,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
};

use ruzstd::decoding::{FrameDecoder, StreamingDecoder};
use serde::{Deserialize, Serialize};

use crate::{
    Error, Result, chess,
    lichess::{self, LichessPuzzle, RawRow},
    pack::{PackRow, PackWriter},
    themes,
};

/// Which rows are good enough to keep.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Quality {
    pub min_popularity: i32,
    pub min_plays: u32,
    pub max_rd: i32,
}

impl Quality {
    /// Bundled pack: well-liked, often played, well-calibrated ratings.
    pub const CORE: Quality = Quality { min_popularity: 80, min_plays: 200, max_rd: 85 };
    /// "Best" full library.
    pub const LARGE: Quality = Quality { min_popularity: 85, min_plays: 300, max_rd: 80 };
    /// Everything except the disliked and the barely played.
    pub const COMPLETE: Quality = Quality { min_popularity: 40, min_plays: 30, max_rd: 110 };

    pub fn accepts(&self, row: &RawRow<'_>) -> bool {
        row.popularity >= self.min_popularity && row.plays >= self.min_plays && row.rd <= self.max_rd
    }
}

/// Where the data came from, recorded in the pack.
#[derive(Debug, Clone, Default)]
pub struct SourceInfo {
    pub name: String,
    pub built_at: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BuildReport {
    pub rows: u64,
    pub filtered_out: u64,
    pub invalid: u64,
    pub written: u64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ImportProgress {
    pub rows: u64,
    pub written: u64,
    /// Bytes of the (compressed) input read so far, and its size.
    pub bytes_read: u64,
    pub total_bytes: u64,
}

// ---------------------------------------------------------------- input --

struct CountingReader<R> {
    inner: R,
    count: Arc<AtomicU64>,
}

impl<R: Read> Read for CountingReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.count.fetch_add(n as u64, Ordering::Relaxed);
        Ok(n)
    }
}

type Source = BufReader<CountingReader<File>>;

/// Decodes every zstd frame in a row (zstd files may hold several).
struct ZstdFrames {
    current: Option<StreamingDecoder<Source, FrameDecoder>>,
}

impl Read for ZstdFrames {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        loop {
            let Some(dec) = self.current.as_mut() else { return Ok(0) };
            let n = dec.read(buf)?;
            if n > 0 || buf.is_empty() {
                return Ok(n);
            }
            let mut source = self.current.take().expect("decoder").into_inner();
            if source.fill_buf()?.is_empty() {
                return Ok(0);
            }
            self.current = Some(
                StreamingDecoder::new(source).map_err(|e| std::io::Error::other(e.to_string()))?,
            );
        }
    }
}

/// An opened input file: its decompressed lines, and how far into the
/// compressed file we are.
pub struct Input {
    pub lines: Box<dyn BufRead + Send>,
    pub bytes_read: Arc<AtomicU64>,
    pub total_bytes: u64,
}

const ZSTD_MAGIC: [u8; 4] = [0x28, 0xB5, 0x2F, 0xFD];

/// Opens a CSV file, plain or zstd-compressed (detected from its magic).
pub fn open_input(path: &Path) -> Result<Input> {
    let file = File::open(path)?;
    let total_bytes = file.metadata()?.len();
    let count = Arc::new(AtomicU64::new(0));
    let mut source = BufReader::with_capacity(1 << 16, CountingReader { inner: file, count: count.clone() });
    let is_zstd = source.fill_buf()?.starts_with(&ZSTD_MAGIC);
    let lines: Box<dyn BufRead + Send> = if is_zstd {
        let dec = StreamingDecoder::new(source).map_err(|e| Error::Other(format!("zstd: {e}")))?;
        Box::new(BufReader::with_capacity(1 << 16, ZstdFrames { current: Some(dec) }))
    } else {
        Box::new(source)
    };
    Ok(Input { lines, bytes_read: count, total_bytes })
}

// ------------------------------------------------------------- rows -----

/// A stable pseudo-random order for equal ratings.
fn shuffle_key(pid: &str, seed: u64) -> u32 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325 ^ seed;
    for b in pid.bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0000_0100_0000_01B3);
    }
    (h ^ (h >> 32)) as u32
}

/// Higher is better: liked, often played, confidently rated.
fn quality_score(row: &RawRow<'_>) -> i64 {
    let s = f64::from(row.popularity) + 8.0 * (f64::from(row.plays) + 1.0).ln() - 0.3 * f64::from(row.rd);
    (s * 1000.0) as i64
}

fn pack_row(p: &LichessPuzzle, writer: &mut PackWriter, seed: u64) -> Result<PackRow> {
    Ok(PackRow {
        pid: p.id.clone(),
        pos: chess::pack_position(&p.start)?,
        moves: chess::pack_moves(&p.moves),
        rating: p.rating,
        rd: p.rd,
        popularity: p.popularity,
        plays: p.plays,
        themes: writer.theme_set(&p.themes),
        opening: p.opening.as_deref().map(|o| writer.opening_id(o)),
        shuffle: shuffle_key(&p.id, seed),
    })
}

fn temp_path(out: &Path) -> PathBuf {
    let mut name = out.file_name().map(|n| n.to_os_string()).unwrap_or_default();
    name.push(".part");
    out.with_file_name(name)
}

fn finish_atomically(writer: PackWriter, meta: &[(&str, String)], out: &Path) -> Result<()> {
    let tmp = writer.finish(meta)?;
    std::fs::rename(&tmp, out)?;
    Ok(())
}

// ------------------------------------------------------------ core ------

#[derive(Debug, Clone)]
pub struct CoreOptions {
    pub quality: Quality,
    /// Width of a rating band.
    pub band: i32,
    pub min_rating: i32,
    pub max_rating: i32,
    /// Best puzzles kept per teaching theme and band.
    pub per_theme_band: usize,
    /// Best puzzles kept per band regardless of theme (the adaptive pool).
    pub per_band: usize,
    pub seed: u64,
}

impl Default for CoreOptions {
    fn default() -> Self {
        Self {
            quality: Quality::CORE,
            band: 100,
            min_rating: 400,
            max_rating: 3200,
            per_theme_band: 70,
            per_band: 3000,
            seed: 2026,
        }
    }
}

type Heap = BinaryHeap<Reverse<(i64, String)>>;

fn offer(heap: &mut Heap, cap: usize, score: i64, pid: &str) {
    if cap == 0 {
        return;
    }
    if heap.len() < cap {
        heap.push(Reverse((score, pid.to_string())));
    } else if let Some(Reverse((worst, worst_pid))) = heap.peek() {
        // Ties go to the smaller id, so the selection is deterministic.
        if score > *worst || (score == *worst && pid < worst_pid.as_str()) {
            heap.pop();
            heap.push(Reverse((score, pid.to_string())));
        }
    }
}

/// Builds the bundled core pack from `input` (read twice) into `out`.
pub fn build_core(input: &Path, out: &Path, opts: &CoreOptions, source: &SourceInfo) -> Result<BuildReport> {
    let mut report = BuildReport::default();
    let mut by_theme: HashMap<(String, i32), Heap> = HashMap::new();
    let mut by_band: HashMap<i32, Heap> = HashMap::new();

    // Pass 1: choose.
    let mut line = String::new();
    let mut lines = open_input(input)?.lines;
    loop {
        line.clear();
        if lines.read_line(&mut line)? == 0 {
            break;
        }
        let row = match lichess::split_row(&line) {
            Ok(Some(r)) => r,
            Ok(None) => continue,
            Err(_) => {
                report.invalid += 1;
                continue;
            }
        };
        report.rows += 1;
        if !opts.quality.accepts(&row) || row.rating < opts.min_rating || row.rating > opts.max_rating {
            report.filtered_out += 1;
            continue;
        }
        let band = (row.rating - opts.min_rating) / opts.band;
        let score = quality_score(&row);
        offer(by_band.entry(band).or_default(), opts.per_band, score, row.id);
        for t in row.themes.split_whitespace().filter(|t| themes::is_teaching(t)) {
            offer(by_theme.entry((t.to_string(), band)).or_default(), opts.per_theme_band, score, row.id);
        }
    }
    let selected: HashSet<String> = by_theme
        .into_values()
        .chain(by_band.into_values())
        .flat_map(|h| h.into_iter().map(|Reverse((_, pid))| pid))
        .collect();

    // Pass 2: validate and write.
    let tmp = temp_path(out);
    let mut writer = PackWriter::create(&tmp)?;
    let mut lines = open_input(input)?.lines;
    loop {
        line.clear();
        if lines.read_line(&mut line)? == 0 {
            break;
        }
        let Ok(Some(row)) = lichess::split_row(&line) else { continue };
        if !selected.contains(row.id) {
            continue;
        }
        match lichess::validate(&row) {
            Ok(p) => {
                let r = pack_row(&p, &mut writer, opts.seed)?;
                writer.add(&r)?;
            }
            Err(_) => report.invalid += 1,
        }
    }
    report.written = writer.rows();
    let meta = [
        ("kind", "core".to_string()),
        ("source", source.name.clone()),
        ("built_at", source.built_at.clone()),
        ("quality", serde_json::to_string(&opts.quality)?),
        ("license", "Lichess puzzle database, CC0 (public domain)".to_string()),
    ];
    finish_atomically(writer, &meta, out)?;
    Ok(report)
}

// ------------------------------------------------------------ full ------

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FullOptions {
    pub quality: Quality,
    /// Stop after this many puzzles. The file is ordered by puzzle id, which
    /// is random, so this keeps a random sample of the accepted puzzles.
    pub max_count: Option<u64>,
}

/// Builds a full library from the downloaded file, reporting progress every
/// few thousand rows. `progress` returns false to cancel; the partial
/// output is removed and [`Error::Cancelled`] returned.
pub fn import_full(
    input: &Path,
    out: &Path,
    opts: &FullOptions,
    source: &SourceInfo,
    progress: &mut dyn FnMut(ImportProgress) -> bool,
) -> Result<BuildReport> {
    let tmp = temp_path(out);
    let result = import_into(input, &tmp, opts, source, progress);
    match result {
        Ok((report, writer)) => {
            let meta = [
                ("kind", "full".to_string()),
                ("source", source.name.clone()),
                ("built_at", source.built_at.clone()),
                ("quality", serde_json::to_string(&opts.quality)?),
                ("license", "Lichess puzzle database, CC0 (public domain)".to_string()),
            ];
            finish_atomically(writer, &meta, out)?;
            Ok(report)
        }
        Err(e) => {
            for p in [tmp.clone(), tmp.with_extension("staging")] {
                let _ = std::fs::remove_file(p);
            }
            Err(e)
        }
    }
}

fn import_into(
    input: &Path,
    tmp: &Path,
    opts: &FullOptions,
    _source: &SourceInfo,
    progress: &mut dyn FnMut(ImportProgress) -> bool,
) -> Result<(BuildReport, PackWriter)> {
    let Input { mut lines, bytes_read, total_bytes } = open_input(input)?;
    let mut writer = PackWriter::create(tmp)?;
    let mut report = BuildReport::default();
    let mut line = String::new();
    let report_progress = |report: &BuildReport, progress: &mut dyn FnMut(ImportProgress) -> bool| {
        progress(ImportProgress {
            rows: report.rows,
            written: report.written,
            bytes_read: bytes_read.load(Ordering::Relaxed),
            total_bytes,
        })
    };
    loop {
        line.clear();
        if lines.read_line(&mut line)? == 0 {
            break;
        }
        let row = match lichess::split_row(&line) {
            Ok(Some(r)) => r,
            Ok(None) => continue,
            Err(_) => {
                report.invalid += 1;
                continue;
            }
        };
        report.rows += 1;
        if report.rows % 20_000 == 0 && !report_progress(&report, progress) {
            return Err(Error::Cancelled);
        }
        if !opts.quality.accepts(&row) {
            report.filtered_out += 1;
            continue;
        }
        match lichess::validate(&row) {
            Ok(p) => {
                let r = pack_row(&p, &mut writer, 7)?;
                writer.add(&r)?;
                report.written += 1;
            }
            Err(_) => report.invalid += 1,
        }
        if opts.max_count.is_some_and(|m| report.written >= m) {
            break;
        }
    }
    if !report_progress(&report, progress) {
        return Err(Error::Cancelled);
    }
    Ok((report, writer))
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;
    use crate::{
        pack::{Pack, PuzzleFilter},
        synth::{self, SynthOptions},
        util::Rng,
    };

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("coach-core-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    fn fixture(d: &Path, rows: usize, zstd: bool) -> PathBuf {
        let csv = synth::rows(&SynthOptions { rows, seed: 42, invalid_share: 0.02 });
        if zstd {
            let p = d.join("puzzles.csv.zst");
            // Two frames, as zstd files concatenated with `cat` would have.
            let (a, b) = csv.split_at(csv.len() / 2);
            let cut = a.rfind('\n').unwrap() + 1;
            let (a, b) = (&csv[..cut], format!("{}{}", &a[cut..], b));
            let mut bytes = ruzstd::encoding::compress_to_vec(a.as_bytes(), ruzstd::encoding::CompressionLevel::Fastest);
            bytes.extend(ruzstd::encoding::compress_to_vec(b.as_bytes(), ruzstd::encoding::CompressionLevel::Fastest));
            std::fs::write(&p, bytes).unwrap();
            p
        } else {
            let p = d.join("puzzles.csv");
            std::fs::write(&p, csv).unwrap();
            p
        }
    }

    fn source() -> SourceInfo {
        SourceInfo { name: "synthetic".into(), built_at: "2026-12-14".into() }
    }

    #[test]
    fn reads_plain_and_multi_frame_zstd_alike() {
        let d = dir("input");
        let read = |p: &Path| {
            let mut s = String::new();
            open_input(p).unwrap().lines.read_to_string(&mut s).unwrap();
            s
        };
        let plain = read(&fixture(&d, 200, false));
        let zst = read(&fixture(&d, 200, true));
        assert_eq!(plain.lines().count(), 201);
        assert_eq!(plain, zst);
    }

    #[test]
    fn core_pack_is_stratified_sorted_and_queryable() {
        let d = dir("core");
        let input = fixture(&d, 3000, true);
        let out = d.join("core.sqlite");
        let opts = CoreOptions {
            quality: Quality { min_popularity: 60, min_plays: 30, max_rd: 105 },
            per_theme_band: 3,
            per_band: 10,
            ..CoreOptions::default()
        };
        let report = build_core(&input, &out, &opts, &source()).unwrap();
        assert_eq!(report.rows, 3000);
        assert!(report.filtered_out > 0);
        assert!(report.written > 100 && report.written < 3000, "{report:?}");
        assert!(!out.with_file_name("core.sqlite.part").exists());
        assert!(!out.with_extension("staging").exists());

        let pack = Pack::open(&out).unwrap();
        assert_eq!(pack.count(), report.written);
        assert_eq!(pack.meta("kind"), Some("core"));
        assert_eq!(pack.meta("source"), Some("synthetic"));

        // Every puzzle round-trips and lies within its filter.
        let mut rng = Rng::new(5);
        let all = pack.sample(&PuzzleFilter::rating(0, 4000), 10_000, &HashSet::new(), &mut rng).unwrap();
        assert_eq!(all.len() as u64, pack.count());
        let ids: HashSet<_> = all.iter().map(|p| p.id.clone()).collect();
        assert_eq!(ids.len(), all.len(), "no duplicates");
        for p in &all {
            let start = crate::chess::parse_fen(&p.fen).unwrap();
            crate::chess::play_line(&start, &p.moves).unwrap();
            assert!(p.moves.len() % 2 == 0);
        }
        // At most `per_theme_band` per teaching theme and band, beyond the
        // general pool: count per (theme, band) is bounded by both caps.
        let mut per: HashMap<(String, i32), usize> = HashMap::new();
        for p in &all {
            for t in p.themes.iter().filter(|t| themes::is_teaching(t)) {
                *per.entry((t.clone(), (p.rating - opts.min_rating) / opts.band)).or_default() += 1;
            }
        }
        assert!(per.values().all(|&n| n <= opts.per_theme_band + opts.per_band));

        // Rating windows, theme filters, exclusions.
        let fork = pack.sample(&PuzzleFilter::rating(1200, 1800).with_any(&["fork"]), 50, &HashSet::new(), &mut rng).unwrap();
        assert!(!fork.is_empty());
        assert!(fork.iter().all(|p| (1200..=1800).contains(&p.rating) && p.themes.iter().any(|t| t == "fork")));
        let excluded: HashSet<String> = fork.iter().map(|p| p.id.clone()).collect();
        let again = pack.sample(&PuzzleFilter::rating(1200, 1800).with_any(&["fork"]), 50, &excluded, &mut rng).unwrap();
        assert!(again.iter().all(|p| !excluded.contains(&p.id)));
        let both = pack
            .sample(&PuzzleFilter::rating(0, 4000).with_all(&["fork", "middlegame"]), 50, &HashSet::new(), &mut rng)
            .unwrap();
        assert!(both.iter().all(|p| p.themes.contains(&"fork".into()) && p.themes.contains(&"middlegame".into())));
        let mut no_mid = PuzzleFilter::rating(0, 4000);
        no_mid.none = vec!["middlegame".into()];
        assert!(pack.sample(&no_mid, 50, &HashSet::new(), &mut rng).unwrap().iter().all(|p| !p.themes.contains(&"middlegame".into())));
        assert!(pack.sample(&PuzzleFilter::rating(0, 4000).with_all(&["noSuchTheme"]), 5, &HashSet::new(), &mut rng).unwrap().is_empty());
        assert!(pack.sample(&PuzzleFilter::rating(5000, 6000), 5, &HashSet::new(), &mut rng).unwrap().is_empty());

        // Examples: most popular first, deterministic.
        let ex = pack.examples(&PuzzleFilter::rating(0, 4000).with_any(&["pin"]), 5).unwrap();
        assert!(ex.windows(2).all(|w| w[0].popularity >= w[1].popularity));
        assert_eq!(ex, pack.examples(&PuzzleFilter::rating(0, 4000).with_any(&["pin"]), 5).unwrap());

        let first = &all[0];
        assert_eq!(pack.find(&first.id).unwrap().as_ref(), Some(first));
        assert!(pack.theme_counts().get("fork").copied().unwrap_or(0) > 0);
    }

    #[test]
    fn full_import_reports_progress_and_can_be_cancelled() {
        let d = dir("full");
        let input = fixture(&d, 45_000, true);
        let out = d.join("full.sqlite");
        let opts = FullOptions { quality: Quality::COMPLETE, max_count: None };
        let mut seen = Vec::new();
        let report = import_full(&input, &out, &opts, &source(), &mut |p| {
            seen.push(p);
            true
        })
        .unwrap();
        assert_eq!(report.rows, 45_000);
        assert_eq!(report.rows, report.written + report.filtered_out + report.invalid);
        assert!(seen.len() >= 3);
        assert!(seen.windows(2).all(|w| w[0].bytes_read <= w[1].bytes_read));
        assert_eq!(seen.last().unwrap().bytes_read, seen.last().unwrap().total_bytes);
        assert_eq!(Pack::open(&out).unwrap().count(), report.written);

        let cancelled = d.join("cancelled.sqlite");
        let err = import_full(&input, &cancelled, &opts, &source(), &mut |p| p.rows < 20_000).unwrap_err();
        assert!(matches!(err, Error::Cancelled));
        assert!(!cancelled.exists());
        assert!(!d.join("cancelled.sqlite.part").exists());

        let capped = d.join("capped.sqlite");
        let r = import_full(&input, &capped, &FullOptions { max_count: Some(500), ..opts }, &source(), &mut |_| true).unwrap();
        assert_eq!(r.written, 500);
        assert_eq!(Pack::open(&capped).unwrap().count(), 500);
    }
}
