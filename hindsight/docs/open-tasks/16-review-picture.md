# Save a review as a picture

**Size** M · **You need** Flutter, design

## Today

People like to show a good game to a friend or their club. The only way is a screenshot, with the status bar and half a list in it.

## What to build

- "Save as a picture" in the summary's menu. It shows the picture first, then saves it as a PNG where you choose.
- On it: the players and result, both accuracies, the evaluation graph, and the key position of the game on a board with its best line in one sentence.
- A choice for the key position, and a switch to leave out the names.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/plan/report_screen.dart` does this for a finished plan: a `RepaintBoundary`, `toImage`, and `FilePicker.saveFile` behind a function that tests replace. Take out what both need rather than copying it.
- `lib/ui/summary/summary_screen.dart` for the numbers, `EvalGraph` in `lib/ui/widgets/eval_widgets.dart` and `ChessBoard` for the drawing.

## Watch out for

- The picture has one size, whatever the phone. It must look the same at text scale 1.6 and on a tablet.
- It follows the app's appearance, light or dark. Look at both.
- Long names, and names in other scripts.
- Nothing is uploaded or shared by the app itself. It saves a file; what happens then is up to the player.

## Done when

- A widget test saves a picture with a replaced `savePicture` and checks that the bytes are a PNG of the right size.
- Two example pictures are in the pull request.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
