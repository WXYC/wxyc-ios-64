# Configuration, Signing & Extensions

## Configuration

App configuration (PostHog API key, API base URL, request-o-matic URL, donation destination) is managed by `AppConfiguration` in the AppServices package. Values are hardcoded as defaults and fetched from the backend `/config` endpoint at launch. The `AppConfig` type itself is the generated `WXYCAPIModels.AppConfig`, re-exported by AppServices via a scoped `@_exported import` (#915) — its field set and doc comments come from `api.yaml`, and contract drift is a build error rather than silent skew. Confidential API credentials (Discogs, Spotify) are no longer embedded in the app; those calls are proxied through Backend-Service behind anonymous device session auth.

### The launch fetch

`Singletonia.fetchConfiguration()` calls `AppConfiguration.config()` **before** its secrets retry loop and stores the result in `Singletonia.appConfig`, an `@Observable` property views read. Order matters: the loop is 4-attempt exponential backoff for the *authenticated* `/config/secrets` endpoint and returns outright when secrets never arrive, so a `/config` call appended after it would be skipped in exactly the cold-launch/no-auth case that matters most. `/config` is unauthenticated and must not be gated on auth.

The fetch happens once per launch. That is the right cadence for an endpoint served `Cache-Control: public, max-age=3600` — which also means every remote value here is a **deploy-time** switch with up to an hour of propagation delay, not an instant one.

`AppConfiguration.cached` is per-*instance*, and `fetchConfiguration()` builds a local `AppConfiguration()`, so the fetched value must be stored on `Singletonia` rather than read back off the actor.

### Donation fields

| Field | Backend-Service env var (EC2) | Absent value |
|---|---|---|
| `donateUrl` | `DONATE_URL` | `""` (not `null`) |
| `donateEnabled` | `DONATE_ENABLED` | `false` |

Both are **optional** in Swift. Non-optional properties would make `JSONDecoder.decode` throw against any backend that doesn't serve them yet, and `config()` catches a decode error by returning `defaults` wholesale — silently discarding the remote PostHog key and `apiBaseUrl` too. A backend rollback, a stale cached response, or shipping iOS ahead of Backend-Service all trigger that path, so `AppConfigurationTests` pins the missing-field decode.

`DonateRowModel` (`WXYC/iOS/Views/Station/DonateRowModel.swift`) resolves both into what the Station tab's Donate row renders:

- **Visibility** is `donateEnabled ?? false`. `nil` means "the backend doesn't serve the field" — the live state until Backend-Service PR#2115 deploys — and the row is a solicitation, so absence resolves dark; it renders only when the backend says `true` explicitly. `AppConfiguration.defaults` pins `donateEnabled: false` too, so every failure path agrees with the default rather than depending on it. Lighting up is three steps, in order: merge + deploy Backend-Service PR#2115 (it emits both donate fields and registers `DONATE_ENABLED` in `set-ec2-env-var.yml`'s allowlist — until then the runbook variable doesn't exist), set `DONATE_ENABLED` to lowercase `true` — the reader compares strictly — via that workflow (the light-up platform is EC2, not Railway), then flip the `defaults` literal in the next regular release so offline launches show the row too.
- **Destination** is the fetched `donateUrl` when it yields an http(s) URL, else the compile-time `RadioStation.WXYC.donateURL` (`https://wxyc.org/donate`); `defaults` carries no `donateUrl`, so there is no middle rung. `""`, a scheme-relative string, and `mailto:`/`javascript:` all count as absent, because `SFSafariViewController` traps on anything that isn't http(s).

The row opens its destination in an `SFSafariViewController` sheet, not `openURL`. Donations must be collected outside the app (App Store Review Guideline 3.2.1(vi) reserves in-app fundraising for approved nonprofits, which requires a Candid Seal that SEB does not have), so this is a web checkout regardless; the sheet keeps the listener in the app with a Done button and uninterrupted audio, and Apple Pay on the Web works in `SFSafariViewController` — the restriction is on `WKWebView`.

## PostHog Debug Symbols (dSYM upload)

PostHog symbolicates exception stacks, crashes included, from dSYMs uploaded by the `Upload Debug Symbols to PostHog` build phase on the WXYC target. The phase is a one-line `exec` of `scripts/upload-dsyms-posthog.sh`, so the logic can be tested instead of edited blind inside `project.pbxproj`; the tests are `scripts/tests/test-upload-dsyms-posthog.sh`. It runs `posthog-cli dsym upload --directory "$DWARF_DSYM_FOLDER_PATH" --include-source` against project `134292` (set in the script), plus the release flags below.

**The release has to match the events.** The iOS SDK stamps `$app_namespace` (the bundle identifier), `$app_version` (`CFBundleShortVersionString`) and `$app_build` (`CFBundleVersion`) on every event, so the script passes `--main-dsym "$DWARF_DSYM_FILE_NAME" --release-name "$PRODUCT_BUNDLE_IDENTIFIER" --release-version "$MARKETING_VERSION" --build "$CURRENT_PROJECT_VERSION"`, the build settings the Info.plist takes the same values from.

On this repo's own release path the build number often will not match. `CURRENT_PROJECT_VERSION` is always 1, the upload happens during the archive, and `build_and_upload.sh` then exports with `manageAppVersionAndBuildNumber`, which lets the build number change. Only the link from an event to its release is affected. Function names still resolve, because PostHog finds a dSYM by the binary's UUID, and the export does not relink the binary.

**Only an archive or a Release build uploads.** The phase runs on every build, but unless `ACTION` is `install` (an archive, whatever its configuration) or `CONFIGURATION` is `Release`, it prints a `note:` and stops. The WXYC target makes a dSYM in every configuration, and all but Debug use the release's bundle identifier and version, so a local run or test build would otherwise upload under a release's name.

**A missed upload fails an archive.** With no dSYM for the app, no `posthog-cli`, no `POSTHOG_CLI_API_KEY`, or an upload that was rejected or left a dSYM out, an archive prints an `error:` line and stops, and `build_and_upload.sh` stops with it. Nothing else uploads symbols, and a release shipped without them reports crashes as bare addresses. A Release build that is not an archive prints a `warning:` (a `note:` when there is no dSYM) and continues.

The app's dSYM is checked by name (`DWARF_DSYM_FILE_NAME`), because the same folder holds the extensions' dSYMs. `posthog-cli` exits 0 even when it skips a dSYM it cannot read or one over its size limit, so the script reads its log: the upload counts only if the log says `dSYM upload complete` and names no skipped dSYM. Symbols PostHog already has count as uploaded, so archiving the same build twice passes. If an archive stops with `did not report "dSYM upload complete"` after a `posthog-cli` upgrade, check whether the CLI reworded that line.

To archive anyway, say during a PostHog outage, create `.posthog-dsym-optional` in the repo root (`touch .posthog-dsym-optional`). The error becomes a warning that names the file. It is gitignored; delete it afterwards, and upload the dSYMs by hand from the `.xcarchive`. It is a file and not a variable because an archive started from Xcode.app inherits no shell variables.

- Install: `brew install posthog/tap/posthog-cli`. The script also looks in `/opt/homebrew/bin` and `/usr/local/bin` (override with `POSTHOG_CLI_SEARCH_DIRS`), because a build phase under Xcode.app does not get Homebrew on its `PATH`. It adds the CLI's own folder to `PATH` for the upload, because an npm install of `posthog-cli` is a Node script that needs the `node` beside it.
- Credentials: put `POSTHOG_CLI_API_KEY=<personal API key>` in `~/.posthog-cli.env`. The script sources that file only when `POSTHOG_CLI_API_KEY` is unset, so an exported key wins, and a file is the one channel that reaches an archive started from Xcode.app. The key is never echoed.

## Code Signing

- Development Team: `92V374HC38`
- Code Sign Style: Automatic
- All targets (including extensions) must have `DevelopmentTeam` in their TargetAttributes

### Simulator builds

Simulator builds are signed too: ad hoc ("Sign to Run Locally"), which needs no certificate, profile, or Apple ID. Do not turn that off in the project with `CODE_SIGNING_ALLOWED = NO`, whether conditional on the simulator SDK or not. Two things ride on it:

- **The launch screen.** An unsigned bundle has no resource seal, and SpringBoard will not render a launch storyboard out of an unsealed bundle. It logs `Resource validation error: Security error -67056`, denylists the app, and every launch from then on starts from solid black instead of `LaunchScreen.storyboard`. Nothing in the build reports it, and launch-time appearance measured on such a build is not what a device shows (#1137).
- **Entitlements.** They are embedded as part of signing. Without them every Keychain call fails with `errSecMissingEntitlement (-34018)`, and `group.wxyc.iphone` is not a shared container: the suite's defaults are written into each app's private data container instead.

On the simulator the App ID prefix is the Team ID (`92V374HC38`) for every bundle ID, so a signed simulator build's Keychain access group is `92V374HC38.group.wxyc.iphone`. The production prefix `Q43UJWVEZV` exists only on a device build of `org.wxyc.iphoneapp` — see `KeychainAccessGroup`.

`scripts/test-affected.sh` and the CI workflows pass `CODE_SIGNING_ALLOWED=NO` on the command line, so the test host they build is still unsigned and unentitled. That is scoped to those invocations. `SimulatorCodeSigningTests` fails if the setting returns to the project file or an xcconfig.

To see whether a simulator install has a launch image, look for a `<bundle id> - {DEFAULT GROUP}` folder under `Library/SplashBoard/Snapshots/` in the app's data container, or read SpringBoard's side of it with `xcrun simctl spawn <udid> log show --last 5m --predicate 'subsystem == "com.apple.SplashBoard"'`. Installing a signed build over a denylisted one clears the denylist.

### Extension Targets

- **Request Share Extension**: Share sheet integration for sharing songs
- **NowPlayingWidget**: Home screen widget showing current track
- **CarPlay**: CarPlay scene delegate in main app

## App Delegate

`WXYC/iOS/AppDelegate.swift`, wired into `WXYCApp` via `@UIApplicationDelegateAdaptor`, exists for exactly one reason: `application(_:handlerFor:)` returns `PlayMediaIntentHandler` (`Shared/Intents/Sources/Intents/PlayMediaIntentHandler.swift`) for a directly-dispatched `INPlayMediaIntent` — the background-capable entry point a media-suggestion tile (the one iOS offers after headphones connect) needs, since the app's only other SiriKit intake, the `NSUserActivity` continuation in `AppLifecycleModifier.swift`, requires a foreground launch. See #829.

**`AppDelegate` must never implement `application(_:configurationForConnecting:options:)`.** That method takes precedence over the `UIApplicationSceneManifest` declared in `WXYC/iOS/Assets/Info.plist` (`:87-112`), which is what wires `WXYC.CarPlaySceneDelegate` (`:101`) for the CarPlay scene role. An app delegate that implements it — even to fall through to a default — silently breaks CarPlay scene creation, and nothing in the automated test suite would catch that failure mode on its own; `AppDelegateTests` guards it mechanically by asserting `responds(to:)` is `false` for that selector, but the constraint itself has to be honored by never adding the method in the first place.

`com.apple.developer.siri` is already granted in `WXYC/Entitlements/WXYC.entitlements`, so no capability work was needed to add the handler. `INIntentsSupported` (`[INPlayMediaIntent]`) is declared only in `WXYC/iOS/Assets/Info.plist` — the Share Extension and NowPlayingWidget have their own separate `INFOPLIST_FILE`s, and `WXYC/WXYC TV/WXYC-TV-Info.plist` / `WXYC/WatchXYC/WatchXYC-Info.plist` don't need it, so there's no inheritance to guard against.

## Opening the DJ App

The playcut detail's "Open in WXYC DJ" button (`OpenInDJAppButton`, #1151) opens `wxycdj://album/<album_id>` in `wxyc-dj-ios`. The link is built by `DJAppLink.albumURL(albumId:)` in the Playlist package from `Playcut.albumId`, the flowsheet's `album_id` (`FlowsheetConverter` turns a non-positive id into `nil`). Liked songs get the button too: `LikedSongSnapshot` keeps the album id, and `LikedSongsStore.heal(from:)` fills it in for older likes from a later play of any track on the same artist and release. The button renders only when the play has an album id and the environment's `canOpenURL` (`CanOpenURLAction`, which wraps `UIApplication.canOpenURL` and answers `false` on Mac Catalyst) reports the DJ app installed; it asks again each time the app returns to the foreground. It sits directly under the detail's header, the one part of the detail that does not load late, so the cards that resolve after the detail opens (the Box Office ticket, metadata, reviews, streaming and Discogs/Wikipedia links) cannot push it down while a DJ reaches for it; listeners never see it, so their layout is unchanged. A tap is recorded as `open_in_dj_app_tapped` (`OpenInDJAppTapped` in the Analytics package) only once the system accepts the URL. That event carries no properties: only DJs have the DJ app, so the tap identifies the listener as a DJ, and a song, artist, album or id on it would tie their listening to that. It is deliberately not an `ExternalLinkTapped`, which the detail's other links record with the play's identity; `UIEventsTests` fails if a property is added. `canOpenURL` answers only for schemes listed under `LSApplicationQueriesSchemes` in `WXYC/iOS/Assets/Info.plist`, and for any other scheme it returns `false` without an error, so dropping `wxycdj` from that list would hide the button for everyone. `OpenInDJAppButtonTests` fails if it does, and also pins the visibility rule. The scheme literal also lives in `wxyc-dj-ios` with no shared source; `DJAppLinkTests` pins this side.

## Widget Considerations

- Widget refresh budget: 40-70 updates/day, per widget *instance*
- Background refresh scheduled every 15 minutes

WXYC turns over 10-15 playcuts an hour, so the budget cannot track the flowsheet play-for-play. The timeline asks for a flat `.after(5 minutes)` reload and is throttled once the day's budget is spent; the freshness that actually reaches the user comes from the budget-exempt path below.

**Budget-exempt reloads.** WidgetKit doesn't charge a reload while the containing app is in the foreground *or* holds an active audio session. `WidgetStateService` takes every reload that qualifies and declines every one that doesn't, so a listener's widget tracks the flowsheet change-for-change for free, while an idle backgrounded app spends nothing. Both conditions are in `reloadsAreExemptFromBudget`; `WidgetReloading` is the seam that makes them testable, since `WidgetCenter` silently no-ops under test.

## App Store Previews

App Store screenshots and preview assets live in a separate project at `../app-store-previews`. Use that project when preparing assets for App Store publication.

## Minimum iOS Version

iOS 18.6 (based on SDK version in built app)
