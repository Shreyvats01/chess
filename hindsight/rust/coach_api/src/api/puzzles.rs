//! Building a full puzzle library on the device from the downloaded Lichess
//! export. Runs outside the coach's lock; reopen the packs when it is done.

use std::{
    path::Path,
    sync::atomic::{AtomicBool, Ordering},
    time::Instant,
};

use anyhow::Result;
use coach_core::builder::{self, FullOptions, Quality, SourceInfo};
use flutter_rust_bridge::frb;

use crate::frb_generated::StreamSink;

static CANCEL: AtomicBool = AtomicBool::new(false);

/// How much of the export to keep.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LibrarySize {
    /// The best-rated, most played puzzles (about a million).
    Best,
    /// Everything except disliked and barely played puzzles.
    Everything,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ImportUpdate {
    /// 0..1 of the input read.
    pub fraction: f64,
    pub rows: u32,
    pub kept: u32,
    pub done: bool,
}

/// Imports `input` (the `.csv.zst` export, or a plain CSV) into a puzzle
/// pack at `output`, replacing it only when the import completes.
pub fn import_library(
    input: String,
    output: String,
    size: LibrarySize,
    source_name: String,
    built_at: String,
    sink: StreamSink<ImportUpdate>,
) -> Result<()> {
    CANCEL.store(false, Ordering::SeqCst);
    let quality = match size {
        LibrarySize::Best => Quality::LARGE,
        LibrarySize::Everything => Quality::COMPLETE,
    };
    let mut last = Instant::now();
    let report = builder::import_full(
        Path::new(&input),
        Path::new(&output),
        &FullOptions { quality, max_count: None },
        &SourceInfo { name: source_name, built_at },
        &mut |p| {
            if last.elapsed().as_millis() >= 200 {
                last = Instant::now();
                let fraction = if p.total_bytes > 0 { p.bytes_read as f64 / p.total_bytes as f64 } else { 0.0 };
                let _ = sink.add(ImportUpdate {
                    fraction: fraction.min(1.0),
                    rows: u32::try_from(p.rows).unwrap_or(u32::MAX),
                    kept: u32::try_from(p.written).unwrap_or(u32::MAX),
                    done: false,
                });
            }
            !CANCEL.load(Ordering::SeqCst)
        },
    )?;
    let _ = sink.add(ImportUpdate {
        fraction: 1.0,
        rows: u32::try_from(report.rows).unwrap_or(u32::MAX),
        kept: u32::try_from(report.written).unwrap_or(u32::MAX),
        done: true,
    });
    Ok(())
}

/// Stops a running import; its stream ends with an error.
#[frb(sync)]
pub fn cancel_import() {
    CANCEL.store(true, Ordering::SeqCst);
}
