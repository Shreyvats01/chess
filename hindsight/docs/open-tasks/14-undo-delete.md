# Undo deleting a review

**Size** S · **You need** Flutter

## Today

A swipe to the left deletes a review at once and for good, along with minutes of analysis. It is easy to do by accident while scrolling.

## What to build

- After the swipe, a message at the bottom: "Review deleted", with "Undo".
- Undo brings the review back exactly as it was, in the same place in the list.

## Where to look

Paths start in `hindsight/`.

- `lib/ui/home/home_screen.dart`: the `Dismissible` and its `onDismissed`.
- `lib/data/review_store.dart`: `load` returns the whole row, `delete` removes it. `save` can't put it back, because it sets a new `updated_at` and wants a parsed game. A small `restore(StoredReview)` is what is missing.

## Watch out for

- The app may be closed while the message is up. Deleting at once and restoring on "Undo" is safer than waiting with the deletion.
- Two swipes in a row: each "Undo" belongs to its own game.
- `Dismissible` insists that its row is gone from the list after `onDismissed`. When the row comes back, it needs to build again without an error.
- The row's small board is kept in `_boardCache`.

## Done when

- A store test deletes and restores a review, and every column is the same, `updated_at` and the analysis included.
- A widget test swipes, taps "Undo" and finds the row again.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
