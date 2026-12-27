# Write notes on a move

**Size** L · **You need** Flutter, SQLite migrations

## Today

Good players write down what they were thinking. In Hindsight there is no place for "I missed that the knight was pinned", and the review can't be compared with it later.

## What to build

- In a review, "Add a note" on any move. The note is shown under the coach's comment, marked as yours, and can be changed or deleted.
- Moves with a note have a small mark in the move list.
- Deleting a review deletes its notes, and a backup includes them.

## Where to look

Paths start in `hindsight/`.

- `lib/data/review_store.dart`: the database is at version 1 and has no upgrade step yet. This would be its first migration.
- `copyTo` and `check` in the same file are what the backup uses. They have to know the new table.
- `test/backup_test.dart` for how backups are tested.
- `lib/ui/review/review_screen.dart`: the comment card and the move list.

## Watch out for

- This touches players' data. Someone with a version 1 database must open the new version and find everything there. Someone who restores an old backup too.
- `save` replaces the whole row whenever a game is analysed again. Notes in their own table, by review and ply, survive that. Notes in a column would not.
- Notes never leave the phone, and are not used by the coach.

## Done when

- Tests cover: upgrading a real version 1 file, analysing a game again, deleting a review, and a backup and restore with notes.
- An older version of the app refuses the newer backup as it does today, instead of losing the notes silently.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
