use thiserror::Error;

#[derive(Debug, Error)]
pub enum Error {
    #[error("database: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("json: {0}")]
    Json(#[from] serde_json::Error),
    #[error("invalid position: {0}")]
    Position(String),
    #[error("invalid move {0}")]
    Move(String),
    #[error("invalid puzzle {id}: {reason}")]
    Puzzle { id: String, reason: String },
    #[error("spaced repetition: {0}")]
    Fsrs(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("cancelled")]
    Cancelled,
    #[error("{0}")]
    Other(String),
}

pub type Result<T, E = Error> = std::result::Result<T, E>;
