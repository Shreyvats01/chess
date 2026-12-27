# A switch for vibration

**Size** S · **You need** Flutter

## Today

The app vibrates on moves, warnings and brilliant moves, and there is no way to stop it other than in the phone's own settings. Sounds have a switch; vibration doesn't.

## What to build

- A row "Vibration" under "Move sounds" in *Settings*, on by default.
- Off means that nothing in the app vibrates.

## Where to look

Paths start in `hindsight/`.

- `lib/design/bits.dart`: `Haptics` is called from about ten files.
- `lib/settings/settings.dart`: `AppSettings` needs the field in its constructor, `copyWith`, `toJson` and `fromJson`. Follow `sound`.
- `lib/ui/settings/settings_screen.dart`: the "Move sounds" row.

## Watch out for

- `Haptics` has only static methods and doesn't know the settings. Give it one place that is told when the setting changes, rather than passing the setting through every screen.
- Settings stored by an older version have no such field. They have to read as on.
- Search for direct calls to `HapticFeedback` outside `Haptics` too.

## Done when

- `test/settings_test.dart` covers the round trip and the missing field.
- A test shows that no haptic call reaches the platform while it is off (mock `SystemChannels.platform`).

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
