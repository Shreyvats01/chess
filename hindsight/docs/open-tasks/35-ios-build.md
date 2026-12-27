# Build the iOS app on every change that could break it

**Size** M · **You need** GitHub Actions, Xcode, CocoaPods

## Today

Hindsight is set up for iOS as well, but it has never been tried on an iPhone, and no check would notice if the build broke. Changes under `ios/` start no check at all.

## What to build

- A job on a macOS runner that builds the app for the iOS simulator, without signing.
- It starts for changes that can break an iOS build, and only for those.
- Whatever has to be fixed to make it pass.

## Where to look

Paths start in `hindsight/`, apart from `.github` and `THIRD_PARTY_NOTICES.md`, which are in the root.

- `.github/workflows/android-ci.yml`: the jobs, and how `changes` decides which of them run.
- `tool/areas.sh`: the one list of which files need which checks. `ios/*` maps to nothing. It needs an area `ios`, next to `apk`.
- `.github/actions/setup-hindsight` prepares Flutter, Rust and the downloads. It was written for Linux.
- `packages/stockfish_bridge/ios` and `packages/coach_bridge/ios`: the podspecs. The second builds the Rust part through cargokit.
- `docs/building.md` for the files that are not in git.

## Watch out for

- If you have a Mac, build it there first: `flutter build ios --simulator --debug`. Every fix is quicker on your desk than in a workflow.
- *All checks passed* waits for every job it lists. A job that is skipped must not hold it up.
- Cache CocoaPods, Cargo and the downloads, as the other jobs do. The workflow can also be started by hand for one area, so add `ios` to that list.
- cargokit and Stockfish are copies. If one of them needs a fix, ask first.
- Two pull requests are fine: what makes it build, then the job.

## Done when

- The job is green on your pull request, and turns red when a podspec is broken on purpose. Link both runs.
- `docs/building.md` says what you learned about building for iOS.
- If you have an iPhone: does a review run on it? A few words on that are worth as much as the job.

## Before you start

Comment on this task's issue, so that no two people do the same work. Say how you would go about it if the task is an M or an L. [CONTRIBUTING.md](https://github.com/Shreyvats01/chess/blob/main/CONTRIBUTING.md) explains the setup, the checks and what a pull request needs. Questions are welcome at any point.
