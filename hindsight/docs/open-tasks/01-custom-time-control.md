# Set your own time control

**Size** S · **You need** Flutter

## Today

The Play tab offers five clocks and "No clock". Someone training for a 25 + 10 tournament, or who likes 1 + 1, can't set it.

## What to build

- A last chip in the *Time* section, "Custom". It opens a sheet to pick minutes (1 to 180) and increment (0 to 60 seconds).
- Once set, the chip shows the control like the others do ("25 + 10  Classical"), and it is still there the next time you set up a game.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/play/play_screen.dart`: the `ChoiceChip`s built from `TimeControl.presets`.
- `lib/play/time_control.dart`: `TimeControl` already gives any control its `label`, `kind` and PGN tag.
- `lib/play/last_setup.dart`: `LastSetup` stores base and increment as numbers, so a custom control survives a restart without a format change.
- `lib/ui/settings/settings_screen.dart` has sheets to copy the style from.

## Watch out for

- When the last game used a custom control, its chip has to be the selected one on opening.
- `lib/ui/train/hand_over.dart` picks a preset by its base time for the daily session. Leave that as it is.
- The two pickers need spoken values ("25 minutes"), and have to work at text scale 1.6.

## Done when

- A game with a custom control starts, runs and is saved with the right PGN `TimeControl` tag.
- `test/play/play_screens_test.dart` sets a custom control and finds it again after the screen is rebuilt. `test/play/game_clock_test.dart` covers the label and kind of an unusual one.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
