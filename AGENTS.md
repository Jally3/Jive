# Repository Guidelines

## Project Structure & Module Organization

Jive is a Flutter Android/iOS video-on-demand MVP. Application code lives in `lib/`:

- `lib/app/` contains app setup (`app.dart`) and theme definitions (`theme.dart`); `lib/main.dart` is the entry point.
- `lib/shared/` contains reusable widgets and shared UI state views: `app_states.dart` (moved from the removed `lib/core/`), `app_toast.dart`, `playback_scrubber.dart`, `source_selector.dart`, `video_card.dart`, and `video_grid.dart`.
- `lib/domain/` contains pure business models such as `Video`, `Library`, `VodSource`, and playback records.
- `lib/data/` contains repositories and API/persistence integration. `video_repository.dart`, `library_repository.dart`, and `history_repository.dart` sit at its root, alongside five subdirectories: `vod_source/` (source config/registry/adapter interface/preferences plus `adapters/` implementations), `content/` (category nav, blocklist, filter policy), `playback/` (playback session, URL resolver, local proxy, HLS/ad filtering/sniffing/prefetch), `cache/` (cache manager/index/IO/TTL/policy/providers), and `download/` (download managers, providers, disk space).
- `lib/features/` contains one subdirectory per page/feature: `home/`, `search/`, `detail/`, `player/` (page plus `widgets/` components), `profile/`, `watch_history/` (watch-record resume/delete flows shared by home and profile), `cache/`, `download/`, and `settings/`.
- `test/` mirrors `lib/`: `test/data/{playback,cache,download,vod_source,content}/`, `test/domain/`, `test/features/<feature>/`, and `test/shared/`, with `widget_test.dart` at the root.

For a per-file index of what each Dart file does, see `doc/codebase/CODEBASE_MAP.md` (keep it in sync when adding/moving/deleting files).
- `android/` and `ios/` contain platform runners. Product and architecture documentation is in `doc/` (active docs under `doc/<topic>/`, completed ones under `doc/archive/<topic>/`; see `doc/README.md` for the index); see `README.md` and `ARCHITECTURE.md` first.

## Build, Test, and Development Commands

Run these from the repository root:

```bash
fvm use                         # Sync the local SDK link to .fvmrc
fvm flutter pub get             # Install/resolve Dart and Flutter dependencies
./tool/check_flutter_sdk.sh     # Verify generated configs use the same SDK
./tool/restore_fvm.sh           # Restore FVM-managed generated configs after any ohos-flutter command
fvm flutter analyze             # Run the configured static lints and analyzer
fvm flutter test                # Run all unit and widget tests
fvm flutter run                 # Launch on a connected device or emulator
fvm flutter build apk           # Build the Android APK
```

Use `fvm flutter test test/video_repository_test.dart` to run one test file. `.fvmrc` is the single source of truth for the Flutter version; never mix bare `flutter` commands with `fvm flutter` in this repository.

## Coding Style & Naming Conventions

Follow `flutter_lints` from `analysis_options.yaml`. Use two-space indentation, trailing commas for multiline Dart, `UpperCamelCase` types, `lowerCamelCase` members/variables, and `snake_case.dart` filenames (for example, `playback_scrubber.dart`). Keep UI pages in `features/`, domain models free of UI concerns, and repository/network or persistence logic in `data/`. Run `fvm dart format lib test` before submitting.

## Testing Guidelines

Tests use `flutter_test` and cover repositories, playback state, controllers, widgets, and UI components. Add focused tests alongside behavior changes, using `_test.dart` and descriptive test/group names. Run `fvm flutter analyze` and `fvm flutter test` before a PR. There is no numeric coverage threshold, but new data and playback logic should include regression coverage.

### OpenCode test execution rules

- Prefer `fvm flutter test` for routine Flutter verification. Run native UI automation only when the scenario requires it.
- Before each test run or retry, check system memory pressure (on macOS: `sysctl -n kern.memorystatus_vm_pressure_level`). At warning or critical pressure, suspend all new tests, including queued runs, until pressure returns to normal (`1` on macOS).
- Run only one `xcodebuild` test job at a time across sessions, agents, and temporary workspaces on this Mac. Check for an existing test job before launching another, including `test-without-building`. Wait for the process to exit even if XCTest has reported completion.
- Set a finite wall-clock timeout for every automated test run. Track the process tree and arrange cleanup on failure, timeout, or cancellation. Terminate only processes started by that run, allow a grace period, then force-stop any remaining owned processes. A tool timeout that backgrounds the command does not count as cleanup.
- After a failure, timeout, or cancellation, verify that the previous test command and its test subprocesses have all exited before retrying. If exit cannot be confirmed, stop and report the remaining processes instead of retrying.

## Commit & Pull Request Guidelines

Recent commits are short, feature-focused descriptions (for example, `Initialize Jive with enhanced player controls` and `首页优化v2`). Keep commits scoped, descriptive, and preferably imperative. PRs should explain the user-visible change, list validation commands, link relevant docs/issues, and include screenshots or a recording for UI changes. Call out platform, API, dependency, or configuration changes.

## Security & Configuration Tips

Do not commit secrets or private API credentials. Review third-party VOD sources for authorization and platform compliance before release, as noted in `README.md`. Preserve fallback behavior for the official demo video so playback remains testable when external services are unavailable.
