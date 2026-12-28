# Checks and releases

## The three workflows

Three GitHub Actions workflows:

| Workflow | Runs on | Does |
| --- | --- | --- |
| [Checks](../../.github/workflows/android-ci.yml) | Every pull request, pushes to `main` that change the app, or *Run workflow* | Only the areas the change touches, see below. *All checks passed* sums them up, for a branch rule |
| [Release](../../.github/workflows/android-release.yml) | *Run workflow*, or a pushed tag like `v1.2.0` | All the checks, then signed APKs (universal and one per ABI) and an app bundle for Google Play, whose contents are checked and which are opened on an Android emulator before they are published with notes and checksums |
| [Weekly deep check](../../.github/workflows/weekly.yml) | Mondays, or *Run workflow*. The bots also in pull requests that change their strength | Every check at once; the Rust coach on the newest stable Rust; this month's puzzle pack and the coach's experiments on it; the bots against each other, when they changed (up to two hours) |

### Only what a change touches

| You change | What runs |
| --- | --- |
| Documents, the iOS project | Nothing: *All checks passed* is green within a minute |
| Screens, words, review logic | **app:** formatting, analysis, the app's and the review's tests, 2 to 3 minutes |
| How the coach decides (`rust/coach_core`) | **coach:** Rust lints and tests, the bridge. **simulations:** learners with planted weaknesses |
| Stockfish, the Mind, the phone's memory, lessons and openings | **engine:** the engine's tests, memory and speed budgets |
| Android, dependencies, native code | **apk:** an arm64 test APK, under *Artifacts* on the run's page for 14 days (signed with a throwaway key, for testing only) |

The full list is [`tool/areas.sh`](../tool/areas.sh), and its first lines show how to ask it about your own change. A file it doesn't know runs everything, so add new folders to it.

- **Later pushes** don't repeat an area that already passed with exactly the same files. One that failed or was cancelled runs again.
- **By hand:** *Actions › Checks › Run workflow* takes one area or everything, for example *apk* to try a new screen on a phone.
- **Everything** runs before each release and once a week, in case the list misses something.
- The run's page says for each area whether it ran, and why.

They share their setup (Java 21, Flutter, Rust, the networks, the puzzle pack and all caches) in [`.github/actions/setup-mistook`](../../.github/actions/setup-mistook/action.yml). Its `flutter-version` input pins Flutter and `rust-version` pins the Rust used for linting and tests; change them there when moving to a new release. The app's own Rust build goes through Cargokit, which uses `stable`.

## Publishing a release

*Actions → Release → Run workflow*. Leave the version empty for the next one: `pubspec.yaml`'s version if it is not published yet, else the newest release with its last number raised. A pushed tag does the same:

```sh
git tag v1.2.0
git push origin v1.2.0
```

A suffix (`1.3.0-beta.1`) makes a pre-release. With *publish* off, or from another branch than `main`, everything runs but nothing is published; the files are under *Artifacts*. *only-try* takes the number in an earlier run's address and only tries that run's files on the emulator, in a few minutes: for work on the two scripts that do it.

The newest release is always at the same address, for a website or a message:

    https://github.com/Shreyvats01/chess/releases/latest/download/mistook.apk

The version code is the workflow's run number, so it always increases, and every file in a release shares it, so a phone can switch between the universal and per-ABI APKs. `tool/smoke_test.sh` and `tool/background_test.sh` are the tests on the emulator; they also work with a phone on USB. The second goes through the setup, so it needs a fresh install, and it fetches games from Lichess.

**The store listing** is in [`fastlane/metadata/android/en-US`](../../fastlane/metadata/android/en-US): the title (at most 30 characters), the short description (80) and the full one (4,000). Google Play takes the text by hand or through fastlane, and F-Droid reads the folder itself.

**The app's ID** is `dev.mistook.mistook`. Google Play fixes it with the first upload, and a phone takes an app with another ID for a different app. It was `dev.hindsight.hindsight` in 1.0.0.

**Google Play** asks what a foreground service is for (App content › Foreground service permissions). The type is *data sync*: downloads the player starts, and local processing of the games they fetched.

## Signing key (once, before the first public release)

Android installs an update only if it is signed with the same key as the installed app. Create an upload key and keep a backup of it outside the repository: if it is lost, everyone has to uninstall the app (and lose their saved reviews) to get later versions.

```sh
keytool -genkeypair -v -keystore upload-keystore.jks -storetype PKCS12 \
  -keyalg RSA -keysize 4096 -validity 10000 -alias upload
```

Add it as repository secrets (Settings → Secrets and variables → Actions), or with the GitHub CLI:

```sh
base64 -w0 upload-keystore.jks | gh secret set ANDROID_KEYSTORE_BASE64   # macOS: base64 -i upload-keystore.jks
gh secret set ANDROID_KEYSTORE_PASSWORD
gh secret set ANDROID_KEY_ALIAS --body upload
gh secret set ANDROID_KEY_PASSWORD        # optional: PKCS12 keys share the store password
```

Without these secrets *Release* publishes a preview (`1.0.0-preview.7`), signed with a temporary key: a pre-release with a warning, never the latest one that the address above leads to.

To sign local release builds with the same key, create `android/key.properties` (ignored by git):

```properties
storeFile=/absolute/path/to/upload-keystore.jks
storePassword=...
keyAlias=upload
keyPassword=...
```

## Checklist

1. Move the *Unreleased* part of [CHANGELOG.md](../../CHANGELOG.md) under the new version, in a pull request.
2. Look at the last *Weekly deep check*.
3. Run *Release* from `main`.
4. Install the APK over the last version on a phone, and open a game review.
