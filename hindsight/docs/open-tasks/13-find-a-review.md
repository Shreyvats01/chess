# Search and filter your reviews, and reach the old ones

**Size** M · **You need** Flutter, SQL

## Today

The Review tab lists the newest 100 games. Older ones are still on the phone, but there is no way to open them. There is also no search, so finding "that game against the French" means scrolling.

## What to build

- The list loads more as you scroll, down to the oldest game.
- A search field for the opponent's name, and filters for result and colour.
- When nothing fits, say so, with one tap to clear the filters.

## Where to look

Paths start in `hindsight/`.

- `lib/data/review_store.dart`: `recent({int limit = 100})` selects the columns for the list. It needs an offset or, better, "older than this one", and conditions.
- `lib/providers.dart`: `recentReviewsProvider`. It is invalidated from eight places after a game is saved or deleted, so keep its name or change them all.
- `lib/ui/home/home_screen.dart`: the list and its rows.

## Watch out for

- A review is always from one side (`review_side`). "Won", and "the opponent", depend on it.
- A name can contain `%` or `_`. Escape them in a `LIKE`, and never build SQL from what someone typed.
- A review finished while you are scrolling must not make a row appear twice or go missing. That is why "older than" beats an offset.
- `updated_at` can be equal for two games, so order by `id` as well.

## Done when

- A test stores 250 reviews and reaches the oldest, and others cover the search, each filter, and a name with `%`.
- Scrolling a long list stays smooth on a phone in a release build.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
