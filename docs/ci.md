# CI and release APKs

GitHub Actions checks Cart Dash on every push and builds an APK. Version tags
become signed GitHub Releases. The workflow is
[`.github/workflows/ci.yml`](../.github/workflows/ci.yml). The repo is
private, so its APKs and releases are visible only to people with access to
it.

## What runs when

| Job | When | What |
|---|---|---|
| Check | every push to `main` or `feature/**`, and pull requests from this repo | `tools/check.sh` on Linux: format, analyze, every test (goldens: see below) |
| Build APK | after Check | The default release build for arm64 head units, signed with a throwaway key: a **test APK** (`…-test.apk`), kept 30 days |
| Goldens | version tags, or run by hand (Actions → CI → Run workflow) | `tools/check.sh cart_ui cart_dash` on macOS, goldens pixel-compared |
| Sign | version tags, after the three above | Re-signs the test APK with the Cart Dash release key and checks it |
| GitHub Release | version tags, after Sign | A release with the signed APK and its SHA-256 |

**The APK is always the default build.** CI passes no `--dart-define`, so
controller writes and the probe test stay compiled out
([`safety.md`](safety.md)).

**Test APKs can't update an installed Cart Dash.** Each runner signs with
its own throwaway key, and Android only installs an update signed with the
installed app's key. Use them to check that a build works; install release
APKs.

**Goldens on Linux.** They are recorded on macOS, and Linux anti-aliases
text slightly differently. With `CARTDASH_GOLDENS=render-only` (set by the
Check job), every golden test still builds, lays out and paints its screen,
so an overflow or exception still fails. Its reference image must exist, be
a PNG and have the rendered size. Only the pixel comparison is skipped, and
updating goldens is refused. So a pixel change on `main` (a wrong colour, a
moved widget) is caught by `tools/check.sh` on your Mac and by the Goldens
job before a release, not by Check. The Goldens job runs only for tags and
by hand because macOS minutes cost ten times Linux minutes on a private repo.

## Making a release

1. Raise `version:` in `apps/cart_dash/pubspec.yaml`, for example from
   `0.1.0+1` to `0.2.0+2`. Always raise the number after `+`: Android refuses
   an APK whose version code is lower than the installed one.
2. Commit, merge to `main`, push.
3. Tag the merged `main` commit and push the tag:
   `git tag v0.2.0 origin/main && git push origin v0.2.0`. The tag must match
   the version before the `+`, or Sign fails.

Only a repo admin (the owner) can create, move or delete a `v*` tag: the
repo's "Release tags" ruleset. Together with the `release` environment, that
is what keeps the release key to releases the owner made.

## Where the release key is, and who can use it

- **In GitHub:** the four `CARTDASH_*` secrets (the keystore, its passwords
  and the alias `cartdash`) exist only in the repo's **`release`
  environment**, and only `v*` tags may use that environment. A branch push
  or pull request can't reach them. The Sign job, the only job that uses
  them, checks out no code and runs no build scripts: it downloads the APK
  that Build made, signs it with `apksigner`, deletes the keystore, and
  checks that exactly one certificate signed it, the one below.
- **On the owner's Mac:** `~/.android/cartdash-release.jks`, with the
  passwords in `~/.android/cartdash-release.properties` (both readable only
  by the owner). **Back both up somewhere safe** (a password manager). If the
  key is lost, no later APK can update an installed Cart Dash.
- **The certificate:** made 2026-12-15, RSA 4096, `CN=Cart Dash`, SHA-256
  `8467642f276826da21eee779e1651d2511ce1b8f6bbc92ee934c9f56b7d2d5fc`. The
  workflow checks the signed APK against it, and checks the package name and
  version.

The repo-level secret `CHARGER_KIT_DEPLOY_KEY` is the private half of a
**read-only** deploy key on `ril3y/charger-kit` ("cart-dash CI (read-only)").
cart-dash builds against charger-kit by relative path, so every job checks
out both. All jobs use the same charger-kit commit, `CHARGER_KIT_REF` in the
workflow. Raise it on purpose when charger-kit changes. Pull requests from
forks get no secrets, so they don't run.

Every action in the workflow is pinned to a commit, with its version in a
comment.

## Signing a local build

`apps/cart_dash/android/app/build.gradle.kts` signs a release build with the
release key when it is configured, from one source only:

- the four environment variables `CARTDASH_KEYSTORE`,
  `CARTDASH_KEYSTORE_PASSWORD`, `CARTDASH_KEY_ALIAS` and
  `CARTDASH_KEY_PASSWORD`, if any of them is set;
- otherwise a `key.properties` file in `apps/cart_dash/android/`
  (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`; ignored by git).

A source that is missing a value, or names a keystore that isn't there,
stops the build; values are never printed. With neither source, the build is
signed with the machine's debug key, as before. That is what the owner's unit
runs today.

## Moving a unit from a debug-signed build (not done)

A unit running a debug-signed build, like the owner's (as of 2026-12-15),
must move to the release key once before it can install release APKs.
Android allows that only by uninstalling, which erases the app's data. **It
has not been done on the owner's unit, and needs the owner's OK at each
step.** Before it is tried, the procedure must be written and rehearsed on a
throwaway install. It must cover:

- **What to keep, and how:** both SQLite databases (`cart_log.db` and
  `messages.db`) with their WAL files, or consistent SQLite backups taken
  with every writer stopped; the preferences, including the DataStore files;
  offline map downloads; and owner-supplied themes and mini apps in external
  storage.
- **A tested copy before any uninstall:** restore it into a throwaway place
  and check database integrity, row counts and settings.
- **Restoring only that list**, not the whole old app folder. No caches,
  compiled code, native libraries, or state tied to the old install. Use
  the new install's own folders, owner, groups and SELinux labels.
- **After restoring:** the adb-only grants, the USB device association,
  Home ([setup guide](head-units/k706-setup-guide.md), step 5) and access
  to themes, each checked.
- **A way back:** keep the old debug-signed APK and the backup until the
  move is confirmed.

After the move, the unit installs release APKs, and local builds need the
release key in `key.properties`; a debug-signed build would be refused.

Last checked against code: 2026-12-15.
