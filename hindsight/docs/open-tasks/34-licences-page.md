# A page with the licences of everything in the app

**Size** S · **You need** Flutter

## Today

The bottom of *Settings* names a few sources in small print. Hindsight contains Stockfish, Maia-3, Lichess data, two typefaces, an icon set and dozens of packages, and their licences ask to be shown.

## What to build

- A row "Licences" in *Settings* that opens a page with all of them, with their full texts.
- A row or line with a link to the source code, which the GPL asks for.
- The small print at the bottom becomes one sentence.

## Where to look

Paths start in `hindsight/`, apart from `.github` and `THIRD_PARTY_NOTICES.md`, which are in the root.

- `lib/ui/settings/settings_screen.dart`: the text at the end of the list.
- Flutter's `showLicensePage` collects the Dart packages by itself. Add the others with `LicenseRegistry.addLicense`.
- `THIRD_PARTY_NOTICES.md` in the root of the repository lists what is contained and under which licence.

## Watch out for

- The Rust crates are not Dart packages, so Flutter doesn't know them. Start with the ones in `THIRD_PARTY_NOTICES.md`. A complete list made by a tool can follow in its own pull request.
- Licence texts are assets. Load them when the page is opened, not when the app starts.
- The text of a licence is quoted, never changed or shortened.
- The page follows the app's theme, light and dark, and has a Back button with a label.

## Done when

- A test opens the page and finds Stockfish, Maia-3, Geist, Phosphor and the GPL.
- The part of `THIRD_PARTY_NOTICES.md` about the app and the page say the same.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
