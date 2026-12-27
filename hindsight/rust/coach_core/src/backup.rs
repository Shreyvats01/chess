//! Saving the coach's memory to a file, and checking one before it is put
//! back. The app packs the copy with its other data into one backup file
//! (`lib/data/backup.dart`); nothing here runs on its own.

use std::path::Path;

use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};

use crate::{Error, Result, store::Store};

/// What a copy of the coach's memory holds, to describe it to the player.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SnapshotInfo {
    /// The version of the database (`PRAGMA user_version`).
    pub schema: u32,
    pub games: u32,
    pub puzzles: u32,
    /// Days with any training.
    pub days: u32,
}

fn count(conn: &Connection, sql: &str) -> Result<u32> {
    Ok(conn.query_row(sql, [], |r| r.get(0))?)
}

pub(crate) fn info(conn: &Connection) -> Result<SnapshotInfo> {
    Ok(SnapshotInfo {
        schema: count(conn, "PRAGMA user_version")?,
        games: count(conn, "SELECT COUNT(*) FROM game")?,
        puzzles: count(conn, "SELECT COUNT(*) FROM puzzle_attempt")?,
        days: count(conn, "SELECT COUNT(*) FROM daily WHERE xp > 0")?,
    })
}

/// Checks that the file at `path` is a coach's memory this version can use,
/// and brings it up to this version. The file is somebody's upload: it is
/// read with nothing in it trusted, and changed only once it has passed.
/// Afterwards it is a single file, ready to be moved into place.
pub fn check_snapshot(path: &Path) -> Result<SnapshotInfo> {
    let not_ours = || Error::Other("This is not a Hindsight backup.".into());
    {
        let conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        conn.execute_batch("PRAGMA trusted_schema=OFF;")?;
        let known = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table'
                     AND name IN ('profile', 'skill', 'puzzle_attempt', 'game', 'card', 'daily')";
        // A file that is no database fails at the first read.
        if count(&conn, known).map_err(|_| not_ours())? != 6 {
            return Err(not_ours());
        }
        // The coach's own schema has neither; code hidden in a file would.
        if count(&conn, "SELECT COUNT(*) FROM sqlite_master WHERE type IN ('trigger', 'view')")? != 0 {
            return Err(not_ours());
        }
        let schema = count(&conn, "PRAGMA user_version")?;
        if schema == 0 {
            return Err(not_ours());
        }
        if schema > Store::VERSION {
            return Err(Error::Other(
                "This backup was made by a newer version of Hindsight. Update the app, then restore it.".into(),
            ));
        }
        let state: String = conn.query_row("PRAGMA integrity_check(1)", [], |r| r.get(0))?;
        if state != "ok" {
            return Err(Error::Other("This backup is damaged and cannot be restored.".into()));
        }
    }
    Store::open(path)?.close_as_one_file()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::DailyRow;

    fn dir(name: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("coach-backup-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    fn dump(path: &Path) -> Vec<String> {
        let conn = Connection::open(path).unwrap();
        let tables: Vec<String> = conn
            .prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .map(|r| r.unwrap())
            .collect();
        let mut out = Vec::new();
        for t in tables {
            let mut q = conn.prepare(&format!("SELECT * FROM {t}")).unwrap();
            let n = q.column_count();
            let mut rows = q.query([]).unwrap();
            while let Some(r) = rows.next().unwrap() {
                let cells: Vec<String> = (0..n).map(|i| format!("{:?}", r.get_ref(i).unwrap())).collect();
                out.push(format!("{t}: {}", cells.join(", ")));
            }
        }
        out
    }

    #[test]
    fn a_snapshot_of_an_open_coach_holds_everything() {
        let d = dir("round");
        let live = Store::open(&d.join("coach.sqlite")).unwrap();
        live.set("goal", "50").unwrap();
        live.save_daily(&DailyRow { day: 20_000, xp: 60, goal_met: true, ..DailyRow::default() }).unwrap();
        live.save_daily(&DailyRow { day: 20_001, ..DailyRow::default() }).unwrap();
        let copy = d.join("copy.sqlite");
        // Twice: the second replaces the first.
        live.snapshot(&copy).unwrap();
        live.set("goal", "100").unwrap();
        let info = live.snapshot(&copy).unwrap();
        assert_eq!(info, SnapshotInfo { schema: Store::VERSION, games: 0, puzzles: 0, days: 1 });
        // Later writes do not reach the copy.
        live.set("goal", "20").unwrap();
        assert_eq!(check_snapshot(&copy).unwrap(), info);
        assert!(!d.join("copy.sqlite-wal").exists());
        let restored = Store::open(&copy).unwrap();
        assert_eq!(restored.get("goal").unwrap().as_deref(), Some("100"));
        drop(restored);
        live.set("goal", "100").unwrap();
        drop(live);
        assert_eq!(dump(&copy), dump(&d.join("coach.sqlite")));
    }

    #[test]
    fn a_backup_from_any_older_version_is_brought_up_to_date() {
        let d = dir("old");
        for from in 1..=Store::VERSION {
            let path = d.join(format!("v{from}.sqlite"));
            Store::create_at_version(&path, from)
                .unwrap()
                .execute("INSERT INTO profile VALUES('goal', '30')", [])
                .unwrap();
            assert_eq!(check_snapshot(&path).unwrap().schema, Store::VERSION, "from {from}");
            assert_eq!(Store::open(&path).unwrap().get("goal").unwrap().as_deref(), Some("30"), "from {from}");
        }
    }

    #[test]
    fn refuses_what_it_cannot_use_and_leaves_it_alone() {
        let d = dir("bad");
        let refused = |name: &str, says: &str| {
            let path = d.join(name);
            let before = std::fs::read(&path).unwrap();
            let e = check_snapshot(&path).unwrap_err().to_string();
            assert!(e.contains(says), "{name}: {e}");
            assert_eq!(std::fs::read(&path).unwrap(), before, "{name} was changed");
        };

        std::fs::write(d.join("text"), b"1. e4 e5 2. Nf3 Nc6, and more text than a database header has room for")
            .unwrap();
        refused("text", "not a Hindsight backup");
        std::fs::write(d.join("empty"), b"").unwrap();
        refused("empty", "not a Hindsight backup");
        Connection::open(d.join("other"))
            .unwrap()
            .execute_batch("CREATE TABLE reviews(id TEXT); PRAGMA user_version = 1;")
            .unwrap();
        refused("other", "not a Hindsight backup");

        let good = |name: &str| {
            let path = d.join(name);
            let s = Store::open_in_memory().unwrap();
            for i in 0..400 {
                s.set(&format!("key {i}"), &"x".repeat(200)).unwrap();
            }
            s.snapshot(&path).unwrap();
            path
        };
        Connection::open(good("newer"))
            .unwrap()
            .execute_batch(&format!("PRAGMA user_version = {}", Store::VERSION + 1))
            .unwrap();
        refused("newer", "newer version");
        Connection::open(good("trigger"))
            .unwrap()
            .execute_batch("CREATE TRIGGER t AFTER INSERT ON daily BEGIN DELETE FROM card; END;")
            .unwrap();
        refused("trigger", "not a Hindsight backup");

        // Cut off, and altered in the middle.
        let path = good("cut");
        let bytes = std::fs::read(&path).unwrap();
        std::fs::write(&path, &bytes[..bytes.len() / 2]).unwrap();
        assert!(check_snapshot(&path).is_err());
        let path = good("altered");
        let mut bytes = std::fs::read(&path).unwrap();
        let n = bytes.len();
        bytes[n / 4..n * 3 / 4].fill(0xA5);
        std::fs::write(&path, &bytes).unwrap();
        assert!(check_snapshot(&path).is_err());
    }
}
