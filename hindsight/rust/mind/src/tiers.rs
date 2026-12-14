//! The two published Maia-3 files the app accepts, and how a file on disk is
//! recognised: by its size, then its SHA-256. A file that matches neither is
//! refused, so a truncated download or a different network can never load.

use std::{fs::File, io::Read, path::Path};

use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::{MindError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Tier {
    /// Stable id, stored with everything derived from this model.
    pub id: &'static str,
    /// What the app calls it.
    pub name: &'static str,
    pub file: &'static str,
    pub bytes: u64,
    pub sha256: &'static str,
    pub params: u32,
}

/// For phones with less than 4 GB of memory, or slow ones.
pub const LIGHT: Tier = Tier {
    id: "maia3-5m",
    name: "Light",
    file: "maia3-5m.fp16.onnx",
    bytes: 10_755_531,
    sha256: "ca22fc3031975932e693f9758149302efc177749165443ed52de828add8864fa",
    params: 5_164_182,
};

/// The default.
pub const FULL: Tier = Tier {
    id: "maia3-23m",
    name: "Full",
    file: "maia3-23m.fp16.onnx",
    bytes: 45_790_054,
    sha256: "c093e4c54ead1ca51a4a52135c0f21f64b8639a0469d128fea0d0cdeb6fac1c7",
    params: 22_673_558,
};

pub const TIERS: [Tier; 2] = [LIGHT, FULL];

pub fn by_id(id: &str) -> Option<&'static Tier> {
    TIERS.iter().find(|t| t.id == id)
}

/// Which tier the file at `path` is. Reads the whole file once.
pub fn identify(path: &Path) -> Result<&'static Tier> {
    let mut f = File::open(path)?;
    let bytes = f.metadata()?.len();
    let mut hash = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
    }
    let sha256: String = hash.finalize().iter().map(|b| format!("{b:02x}")).collect();
    TIERS
        .iter()
        .find(|t| t.bytes == bytes && t.sha256 == sha256)
        .ok_or(MindError::UnknownFile { bytes, sha256 })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_file_that_is_not_a_model_is_refused() {
        let dir = std::env::temp_dir().join(format!("mind-tiers-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("x.onnx");
        std::fs::write(&p, b"hello").unwrap();
        match identify(&p) {
            Err(MindError::UnknownFile { bytes, sha256 }) => {
                assert_eq!(bytes, 5);
                assert_eq!(sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");
            }
            other => panic!("{other:?}"),
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn tiers_are_distinct() {
        assert_ne!(LIGHT.id, FULL.id);
        assert_eq!(by_id("maia3-23m"), Some(&FULL));
        assert_eq!(by_id("nope"), None);
    }
}
