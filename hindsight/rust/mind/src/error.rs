use thiserror::Error;

#[derive(Debug, Error)]
pub enum MindError {
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("not a known Maia-3 model file ({bytes} bytes, SHA-256 {sha256})")]
    UnknownFile { bytes: u64, sha256: String },
    #[error("the model could not be loaded: {0}")]
    Model(String),
    #[error("invalid position: {0}")]
    Position(String),
    #[error("cancelled")]
    Cancelled,
}

pub type Result<T, E = MindError> = std::result::Result<T, E>;
