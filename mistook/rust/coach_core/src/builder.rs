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
    /// Rows that are malformed, illegal or not text (counted in `rows` only
    /// when they could be split).
    pub invalid: u64,
    /// Of the invalid rows: lines that are not UTF-8.
    pub not_utf8: u64,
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

type Compressed = BufReader<CountingReader<File>>;

/// The compressed file, with room to put back a frame's magic number once
/// it has been read to see what kind of frame comes next.
struct Source {
    inner: Compressed,
    back: [u8; 4],
    back_at: usize,
}

impl Source {
    fn unread(&mut self, magic: [u8; 4]) {
        self.back = magic;
        self.back_at = 0;
    }

    /// The next frame's magic number, or `None` at the end of the file.
    fn magic(&mut self) -> std::io::Result<Option<[u8; 4]>> {
        let mut m = [0u8; 4];
        let mut got = 0;
        while got < 4 {
            match self.read(&mut m[got..]) {
                Ok(0) => break,
                Ok(n) => got += n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e),
            }
        }
        match got {
            0 => Ok(None),
            4 => Ok(Some(m)),
            _ => Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "zstd: the file ends inside a frame")),
        }
    }
}

impl Read for Source {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        if self.back_at < self.back.len() {
            let n = (self.back.len() - self.back_at).min(buf.len());
            buf[..n].copy_from_slice(&self.back[self.back_at..self.back_at + n]);
            self.back_at += n;
            return Ok(n);
        }
        self.inner.read(buf)
    }
}

const ZSTD_MAGIC: [u8; 4] = [0x28, 0xB5, 0x2F, 0xFD];

/// Skippable frames (magic 0x184D2A50 to 0x184D2A5F) hold no data: pzstd
/// writes one before each frame, and the seekable format ends with one.
fn is_skippable(magic: &[u8]) -> bool {
    magic.len() >= 4 && magic[1..4] == [0x2A, 0x4D, 0x18] && magic[0] & 0xF0 == 0x50
}

enum Frames {
    /// Between frames: the next one starts here.
    Between(Source),
    In(Box<StreamingDecoder<Source, FrameDecoder>>),
    Done,
}

/// Decodes every frame of a zstd file in turn (a file may hold several),
/// steps over skippable frames, and checks each frame's content checksum,
/// so a damaged file or a decoding fault is an error rather than wrong rows.
struct ZstdFrames {
    state: Frames,
    frames: u32,
}

impl Read for ZstdFrames {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        use std::io::{Error, ErrorKind};
        if buf.is_empty() {
            return Ok(0);
        }
        loop {
            // A failure leaves `Done`: errors end the stream.
            match std::mem::replace(&mut self.state, Frames::Done) {
                Frames::Done => return Ok(0),
                Frames::In(mut dec) => {
                    let n = dec.read(buf)?;
                    if n > 0 {
                        self.state = Frames::In(dec);
                        return Ok(n);
                    }
                    self.frames += 1;
                    let frame = &dec.decoder;
                    if let (Some(stored), Some(decoded)) =
                        (frame.get_checksum_from_data(), frame.get_calculated_checksum())
                        && stored != decoded
                    {
                        return Err(Error::new(
                            ErrorKind::InvalidData,
                            format!("zstd frame {}: checksum mismatch (the file is damaged)", self.frames),
                        ));
                    }
                    self.state = Frames::Between(dec.into_inner());
                }
                Frames::Between(mut source) => {
                    let Some(magic) = source.magic()? else { return Ok(0) };
                    if is_skippable(&magic) {
                        let mut len = [0u8; 4];
                        source.read_exact(&mut len)?;
                        let len = u64::from(u32::from_le_bytes(len));
                        if std::io::copy(&mut (&mut source).take(len), &mut std::io::sink())? < len {
                            return Err(Error::new(
                                ErrorKind::UnexpectedEof,
                                "zstd: the file ends inside a skippable frame",
                            ));
                        }
                        self.state = Frames::Between(source);
                        continue;
                    }
                    source.unread(magic);
                    let dec = StreamingDecoder::new(source)
                        .map_err(|e| Error::new(ErrorKind::InvalidData, format!("zstd: {e}")))?;
                    self.state = Frames::In(Box::new(dec));
                }
            }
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

/// Opens a CSV file, plain or zstd-compressed (detected from its magic).
pub fn open_input(path: &Path) -> Result<Input> {
    let file = File::open(path)?;
    let total_bytes = file.metadata()?.len();
    let count = Arc::new(AtomicU64::new(0));
    let mut inner = BufReader::with_capacity(1 << 16, CountingReader { inner: file, count: count.clone() });
    let head = inner.fill_buf()?;
    let is_zstd = head.starts_with(&ZSTD_MAGIC) || is_skippable(head);
    let lines: Box<dyn BufRead + Send> = if is_zstd {
        let source = Source { inner, back: [0; 4], back_at: 4 };
        Box::new(BufReader::with_capacity(1 << 16, ZstdFrames { state: Frames::Between(source), frames: 0 }))
    } else {
        Box::new(inner)
    };
    Ok(Input { lines, bytes_read: count, total_bytes })
}

/// A file that gave no rows, or mostly lines that are not text, is not a
/// puzzle CSV: better an error than an empty pack.
fn check_input(input: &Path, report: &BuildReport) -> Result<()> {
    if report.rows == 0 || report.not_utf8 > report.rows {
        return Err(Error::Other(format!(
            "{}: not a Lichess puzzle CSV ({} rows, {} lines that are not text)",
            input.display(),
            report.rows,
            report.not_utf8
        )));
    }
    Ok(())
}

// ------------------------------------------------------------- rows -----

/// Reads the next line into `buf`: `None` at the end, `Some(None)` for a
/// line that is not UTF-8 (one bad row must not stop a build).
pub fn next_line<'a, R: BufRead + ?Sized>(
    lines: &mut R,
    buf: &'a mut Vec<u8>,
) -> std::io::Result<Option<Option<&'a str>>> {
    buf.clear();
    if lines.read_until(b'\n', buf)? == 0 {
        return Ok(None);
    }
    Ok(Some(std::str::from_utf8(buf).ok()))
}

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
    let mut buf = Vec::new();
    let mut lines = open_input(input)?.lines;
    while let Some(line) = next_line(&mut lines, &mut buf)? {
        let Some(line) = line else {
            report.invalid += 1;
            report.not_utf8 += 1;
            continue;
        };
        let row = match lichess::split_row(line) {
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
    check_input(input, &report)?;
    let selected: HashSet<String> = by_theme
        .into_values()
        .chain(by_band.into_values())
        .flat_map(|h| h.into_iter().map(|Reverse((_, pid))| pid))
        .collect();

    if selected.is_empty() {
        return Err(Error::Other(format!("{}: no puzzles pass the filters", input.display())));
    }

    // Pass 2: validate and write.
    let tmp = temp_path(out);
    let mut writer = PackWriter::create(&tmp)?;
    let mut lines = open_input(input)?.lines;
    while let Some(line) = next_line(&mut lines, &mut buf)? {
        let Some(Ok(Some(row))) = line.map(lichess::split_row) else { continue };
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
    if report.written == 0 {
        drop(writer);
        for p in [tmp.clone(), tmp.with_extension("staging")] {
            let _ = std::fs::remove_file(p);
        }
        return Err(Error::Other(format!("{}: no valid puzzles to pack", input.display())));
    }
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
    let mut buf = Vec::new();
    let report_progress = |report: &BuildReport, progress: &mut dyn FnMut(ImportProgress) -> bool| {
        progress(ImportProgress {
            rows: report.rows,
            written: report.written,
            bytes_read: bytes_read.load(Ordering::Relaxed),
            total_bytes,
        })
    };
    while let Some(line) = next_line(&mut lines, &mut buf)? {
        let Some(line) = line else {
            report.invalid += 1;
            report.not_utf8 += 1;
            continue;
        };
        let row = match lichess::split_row(line) {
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
    check_input(input, &report)?;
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
            let mut bytes =
                ruzstd::encoding::compress_to_vec(a.as_bytes(), ruzstd::encoding::CompressionLevel::Fastest);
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
    fn a_row_that_is_not_utf8_is_skipped_and_counted() {
        let d = dir("utf8");
        let csv = synth::rows(&SynthOptions { rows: 300, seed: 9, invalid_share: 0.0 });
        let mut bytes = csv.as_bytes().to_vec();
        // Break the 101st data row with a byte that cannot start UTF-8.
        let at = csv.match_indices('\n').nth(100).unwrap().0 + 3;
        bytes[at] = 0xFF;
        let input = d.join("bad.csv.zst");
        std::fs::write(
            &input,
            ruzstd::encoding::compress_to_vec(&bytes[..], ruzstd::encoding::CompressionLevel::Fastest),
        )
        .unwrap();
        let opts = FullOptions { quality: Quality::COMPLETE, max_count: None };
        let r = import_full(&input, &d.join("full.sqlite"), &opts, &source(), &mut |_| true).unwrap();
        assert_eq!((r.not_utf8, r.rows), (1, 299));
        assert_eq!(r.invalid, 1 + (r.rows - r.written - r.filtered_out));
    }

    #[test]
    fn a_damaged_frame_is_an_error_not_wrong_rows() {
        let d = dir("damaged");
        let csv = synth::rows(&SynthOptions { rows: 300, seed: 9, invalid_share: 0.0 });
        let mut bytes = ruzstd::encoding::compress_to_vec(csv.as_bytes(), ruzstd::encoding::CompressionLevel::Fastest);
        // The frame ends with its content checksum.
        *bytes.last_mut().unwrap() ^= 0x55;
        let input = d.join("damaged.csv.zst");
        std::fs::write(&input, bytes).unwrap();
        let mut s = String::new();
        let err = open_input(&input).unwrap().lines.read_to_string(&mut s).unwrap_err();
        assert!(err.to_string().contains("checksum mismatch"), "{err}");
    }

    #[test]
    fn skippable_frames_are_stepped_over() {
        let d = dir("skippable");
        let csv = synth::rows(&SynthOptions { rows: 200, seed: 4, invalid_share: 0.0 });
        let (a, b) = csv.split_at(csv.rfind('\n').unwrap() / 2);
        let frame = |text: &str| {
            ruzstd::encoding::compress_to_vec(text.as_bytes(), ruzstd::encoding::CompressionLevel::Fastest)
        };
        let skip = |magic: u8, data: &[u8]| {
            let mut f = vec![magic, 0x2A, 0x4D, 0x18];
            f.extend((data.len() as u32).to_le_bytes());
            f.extend(data);
            f
        };
        // As pzstd writes: a skippable frame before each frame, and one at
        // the end as in the seekable format.
        let mut bytes = skip(0x50, &[1, 2, 3, 4]);
        bytes.extend(frame(a));
        bytes.extend(skip(0x5E, &[]));
        bytes.extend(frame(b));
        bytes.extend(skip(0x5F, &[9; 300]));
        let p = d.join("skippable.csv.zst");
        std::fs::write(&p, &bytes).unwrap();
        let mut s = String::new();
        open_input(&p).unwrap().lines.read_to_string(&mut s).unwrap();
        assert_eq!(s, csv);

        // A file cut inside a frame header is an error.
        std::fs::write(&p, &bytes[..bytes.len() - 302]).unwrap();
        assert!(open_input(&p).unwrap().lines.read_to_string(&mut String::new()).is_err());
    }

    #[test]
    fn a_file_that_is_not_a_puzzle_csv_is_an_error() {
        let d = dir("notcsv");
        let p = d.join("random.bin");
        std::fs::write(&p, (0..200_000u32).map(|i| (i.wrapping_mul(2_654_435_761) >> 13) as u8).collect::<Vec<_>>())
            .unwrap();
        let out = d.join("full.sqlite");
        let opts = FullOptions { quality: Quality::COMPLETE, max_count: None };
        let err = import_full(&p, &out, &opts, &source(), &mut |_| true).unwrap_err();
        assert!(err.to_string().contains("not a Lichess puzzle CSV"), "{err}");
        assert!(!out.exists() && !temp_path(&out).exists());
        let opts = CoreOptions::default();
        assert!(build_core(&p, &d.join("core.sqlite"), &opts, &source()).is_err());
    }

    /// Decodes ZSTD_CHECK (a .zst) and compares it with ZSTD_CHECK_PLAIN.
    #[test]
    #[ignore = "needs a large file"]
    fn zstd_matches_reference() {
        use std::io::Read as _;
        let zst = std::env::var("ZSTD_CHECK").unwrap();
        let plain = std::env::var("ZSTD_CHECK_PLAIN").unwrap();
        let mut a = open_input(Path::new(&zst)).unwrap().lines;
        let mut b = BufReader::new(File::open(plain).unwrap());
        let (mut ba, mut bb) = (vec![0u8; 1 << 20], vec![0u8; 1 << 20]);
        let mut at = 0u64;
        loop {
            let na = a.read(&mut ba).unwrap();
            if na == 0 {
                let mut rest = Vec::new();
                b.read_to_end(&mut rest).unwrap();
                assert!(rest.is_empty(), "decoded stream ends early at {at}");
                break;
            }
            b.read_exact(&mut bb[..na]).unwrap();
            if let Some(i) = (0..na).find(|&i| ba[i] != bb[i]) {
                panic!("first difference at byte {}", at + i as u64);
            }
            at += na as u64;
        }
        eprintln!("{at} bytes match");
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
        let fork =
            pack.sample(&PuzzleFilter::rating(1200, 1800).with_any(&["fork"]), 50, &HashSet::new(), &mut rng).unwrap();
        assert!(!fork.is_empty());
        assert!(fork.iter().all(|p| (1200..=1800).contains(&p.rating) && p.themes.iter().any(|t| t == "fork")));
        let excluded: HashSet<String> = fork.iter().map(|p| p.id.clone()).collect();
        let again =
            pack.sample(&PuzzleFilter::rating(1200, 1800).with_any(&["fork"]), 50, &excluded, &mut rng).unwrap();
        assert!(again.iter().all(|p| !excluded.contains(&p.id)));
        let both = pack
            .sample(&PuzzleFilter::rating(0, 4000).with_all(&["fork", "middlegame"]), 50, &HashSet::new(), &mut rng)
            .unwrap();
        assert!(both.iter().all(|p| p.themes.contains(&"fork".into()) && p.themes.contains(&"middlegame".into())));
        let mut no_mid = PuzzleFilter::rating(0, 4000);
        no_mid.none = vec!["middlegame".into()];
        assert!(
            pack.sample(&no_mid, 50, &HashSet::new(), &mut rng)
                .unwrap()
                .iter()
                .all(|p| !p.themes.contains(&"middlegame".into()))
        );
        assert!(
            pack.sample(&PuzzleFilter::rating(0, 4000).with_all(&["noSuchTheme"]), 5, &HashSet::new(), &mut rng)
                .unwrap()
                .is_empty()
        );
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
        let r = import_full(&input, &capped, &FullOptions { max_count: Some(500), ..opts }, &source(), &mut |_| true)
            .unwrap();
        assert_eq!(r.written, 500);
        assert_eq!(Pack::open(&capped).unwrap().count(), 500);
    }
}
