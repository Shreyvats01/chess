# Changelog

What a player notices, newest first. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org).

## [Unreleased]

The first public version.

### Changed

- The app is called Mistook. It was Hindsight up to 1.0.0. To the phone it is a new app: save a backup in Hindsight (Settings › Backup), restore it in Mistook, then uninstall Hindsight. Backups and games from Hindsight work as before.

- *Settings › Reset settings* asks first, and says what is reset and what stays.

### Fixed

- Lists of games say "Yesterday" for the day before also in the week after the clocks go forward. They said "Today".
- The Hint button works again right after a takeback. Before, a takeback while a hint was loading left it busy for the rest of the game.

### Added

- Game review with Stockfish 19: a grade for every move, accuracy, the rating you played like, phases, the opening, and explanations in plain words.
- Walking through the best line and through what a move led to, trying a move again with a hint, and the engine's lines on request.
- Games against the coach bot, human-like opponents and your own rival, with a blunder check, hints, take-backs, and a focus mode.
- A daily session, plans of two to eight weeks, and reminders set on the phone.
- Puzzles at your level and by theme, Puzzle Rush, endgames, openings, strategy lessons, blunder checks, and positions from your own games to play out.
- Your openings: how each one does, your mistakes in them by kind with what to play instead, and another opening to try when you keep losing with one.
- The memory of the mistakes you repeat, and whether they stop.
- Badges, quests, levels and streaks, which one switch hides.
- A picture of its own for every badge and every find. The frame shows the piece you reached, and its rim how far the next one is.
- Levels: all your XP moves a pawn up its file. It is a queen every five levels, and eight queens fill a board.
- The sealed move: two of the day's quests earn an envelope with a famous move, or one of your own, to find. It waits until you open it, and an album keeps it.
- Your week at a glance, a race against your own usual week, and a page for the streak with its freezes and next mark.
- An end to every session that shows what it moved: your XP, level, day, quests and the badge that is nearest.
- XP follows how hard a puzzle was for you. A finished session keeps the streak, however short, and reviewing a game to the end earns XP.
- Light and dark design.
- Import by PGN, or by username from Chess.com and Lichess. Backup to a file.
- The setup offers the coach brain and the puzzle library. They download in the background, one after the other, and go on from where they stopped after a lost connection.
- A Vibration switch in Settings, on by default, turns off every vibration of the app except notifications.
- The first games you fetch are analysed on their own. On Android this and the downloads go on with the app closed to the background, and a silent notification shows how many games are done, with a button to stop.
- Settings › Notifications: a daily reminder with what waits for you, a word when a streak would end, and when something is ready. At most one reminder a day.

[Unreleased]: https://github.com/Shreyvats01/chess/commits/main
