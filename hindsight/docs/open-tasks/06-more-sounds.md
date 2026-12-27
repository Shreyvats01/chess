# Sounds for check, the end of a game and low time

**Size** S · **You need** Flutter, a little Python

## Today

There are five sounds: move, capture, correct, wrong and badge. A check sounds like any move, a game ends in silence, and the clock only turns red below 20 seconds, which you don't see while looking at the board.

## What to build

- Three new sounds: check, end of the game, and low time (once, when your own clock falls below 20 seconds).
- They follow the "Move sounds" switch.

## Where to look

Paths start in `hindsight/`.

- `tool/make_sounds.py` makes every sound from maths, so there is no licence to worry about. Add yours there and commit the WAV files it writes to `assets/sounds/`.
- `lib/audio/sounds.dart`: one method per sound.
- `lib/ui/play/game_screen.dart` and `lib/ui/play/clock_view.dart` for when to play them.

## Watch out for

- One move, one sound: a check that captures plays the check. Mate plays the end, not both.
- Low time sounds once per game, not again when the increment lifts you over 20 seconds.
- In a review the check sound is right, the end-of-game sound is not.
- Quiet and short, like the others. Nothing that startles in a library.

## Done when

- The script writes the same files on every run.
- A test shows that low time triggers once. It helps to pull "which sound does this move make" out into a plain function and test that.
- Say in the pull request on which phone you listened to them.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
