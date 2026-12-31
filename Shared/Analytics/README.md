# Analytics

Structured analytics for the WXYC apps. Events are value types conforming to `AnalyticsEvent`; the concrete sink is `StructuredPostHogAnalytics` (forwards to PostHog and stamps `build_type`). Tests use `MockStructuredAnalytics` from the `AnalyticsTesting` product.

## Error-event schema (canonical)

Every reporter path emits the **same** PostHog event so a single insight or alert filter matches every build. The event name is always `error`, and the message lives under the `error` property key.

| Property | Type | Source | Always present |
|----------|------|--------|----------------|
| `error` | String | `error.localizedDescription` | yes |
| `context` | String | caller-supplied "where/why" string | yes |
| `code` | Int | `(error as NSError).code` | when non-nil |
| `domain` | String | `(error as NSError).domain` | when non-nil |
| `category` | String | `Logger.Category.rawValue` | when non-nil |
| `build_type` | String | `WXYC_BUILD_TYPE` Info.plist key | yes (stamped by `StructuredPostHogAnalytics`) |
| *caller extras* | String | `additionalData` | when provided |

Structural keys (`error`/`context`/`code`/`domain`/`category`) win over any colliding `additionalData` key — see `ErrorEvent.properties`.

The schema is defined once in [`ErrorEvent`](Sources/Analytics/Events/ErrorEvents.swift). Do not hand-roll the property dictionary — construct an `ErrorEvent` and `capture` it, or call `AnalyticsService.captureError(_:context:...)`.

### Reporter paths

Both concrete `ErrorReporter`s route through `ErrorEvent`, so their property keys are identical:

- **iOS** — `CompositeErrorReporter` (local log + PostHog `ErrorEvent` + PostHog `$exception`, through the gate below). Wired in `WXYCApp.init()`.
- **watchOS** — `PostHogErrorReporter` (local log + PostHog `ErrorEvent`; no `$exception`). Wired in `WatchXYC.init()`.
- **tvOS** — `PostHogErrorReporter`, as on watchOS. Wired in `WXYCTVApp.init()`.

`ErrorReporting.shared` defaults to a no-op, so an entry point that does not install a reporter discards every error the shared packages report. A new platform target has to wire one.

Historical note: `PostHogErrorReporter` previously emitted the message under a `description` key. Older builds still in the wild carry that key; queries that must include pre-migration data should coalesce `error` and `description` until those builds age out.

## Crash reports

PostHog's own crash handler is the only crash reporter. `AnalyticsBootstrap.applyErrorTrackingPolicy` turns on `errorTrackingConfig.autoCapture`, and the SDK then writes a crash to disk and sends it as a `fatal` `$exception` on the next launch, with the properties the app had when it crashed. PostHog symbolicates it from the uploaded dSYMs (see `docs/configuration.md`).

| Platform | Crashes | Hangs |
|----------|---------|-------|
| iOS, iPadOS, and the iOS app on a Mac | PostHog crash autocapture, and on iOS 27 kills for memory too | MetricKit |
| tvOS | PostHog crash autocapture (signals and uncaught exceptions; tvOS has no Mach exception handling) | none: MetricKit is unavailable |
| watchOS | none: the SDK has no crash handler there (`autoCapture` is unavailable on watchOS and visionOS, checked in 3.98.2) | none |

The limits come from the SDK. The PostHog project's own exception-autocapture setting has to be on as well: the SDK reads it from the remote config, so turning it off turns off crash reporting in builds that have already shipped. The handler does not run while a debugger is attached. An app the system ends for hanging is not reported.

The minimum posthog-ios version is 3.85.0 for two reasons: a crash on the first launch after a fresh install is reported only from 3.68.1, and a kill for memory (iOS 27, built with Xcode 27) only from 3.85.0. The app target's `Package.resolved` is not tracked, so without the floor a release could miss either.

## MetricKit diagnostics

On iOS, `MetricKitSubscriber` (started from `AppBootstrap.setUpAnalytics`) forwards each `MXHangDiagnostic` as a PostHog `$exception` event (`ExceptionEvent`) with `source = metrickit`, `diagnostic_kind = hang` and `$exception_level` `error`, because the app may have recovered. It ignores `MXCrashDiagnostic`: PostHog's crash handler already reports that crash, sooner and with a different type and stack, so forwarding both would file each crash as two issues. MetricKit is the only source for hangs. `MetricKitDiagnosticMapper` builds the event from the diagnostic's JSON. The stack is the most-sampled path through the attributed thread's tree of samples. Other threads are not sent. Frames are oldest first, with the hang site last, which is the order the tree already runs in. Frames carry `platform: "apple"` (without it PostHog reads a frame that has `module` as Python and rejects the event), `instruction_addr`, `image_addr` (the address minus MetricKit's `offsetIntoBinaryTextSegment`, aligned down to the 4 KiB page, because a caller frame's return address otherwise lands one byte past the image base), `image_uuid` (MetricKit's `binaryUUID`), `module`, `package` and `in_app`. These follow posthog-ios's own crash processor, with two differences: posthog-ios sends no `image_uuid` on frames, and it sends `image_size` on debug images, which MetricKit cannot supply. The event also sends `$debug_images`, one `macho` entry per binary with the same page-aligned `image_addr` as its frames, so PostHog can match frames to uploaded dSYMs. The exception `value` holds only the failure kind; the hang duration, the diagnostic's app version and build, and the payload's time range are separate properties (`hang_duration`, `diagnostic_app_version`, `diagnostic_app_build`, `diagnostic_period_start`, `diagnostic_period_end`). `JSONSerialization` rejects JSON nested more than 512 levels, so a stack deeper than about 254 frames is dropped at parse time and not sent. The mapper's 256-frame cap (which keeps the frames nearest the hang site) is only a backstop that real payloads cannot reach. Frames are not symbolicated on device; PostHog does that from the uploaded dSYMs.

## Exception rate limit

`StructuredPostHogAnalytics.captureException` (the handled-error path, which `captureReportedError` also reaches) passes every error through an `ExceptionGate` before it calls PostHog, because PostHog's free plan stops accepting `$exception` events at 100K a month, org-wide, and the listener app has the largest install base of any WXYC surface. One device in a retry loop could otherwise exhaust the cap for every surface, servers included. The gate is the client form of the server contract in [wiki `patterns/error-tracking.md` §5](https://github.com/WXYC/wiki/blob/main/patterns/error-tracking.md#5-error-budget). Two gates run in order:

1. **Dedupe, 60 seconds.** An error whose key was admitted less than 60 seconds ago is dropped and costs no token. The key is the error's type, then its `$exception_fingerprint` property when it has one or otherwise its message (domain and code for an `NSError`), then the call site's static label. The label is a `StaticString` (`dedupeLabel`), so only a compile-time constant can join the key; for `ErrorReporter.report` it is the static `context`, so two call sites that raise the same error stay separate keys. The runtime `context` property is sent but never enters the key. The table holds at most 1,000 keys; when full it drops expired keys, then the oldest.
2. **Token bucket, per launch.** Burst 20, refilling one whole token every 30 minutes (1,800 seconds), a steady-state ceiling of 48 a day. A full bucket restarts the refill clock, so time spent full earns nothing toward the next token. Twenty covers the distinct failures of a bad launch; 30 minutes holds a stuck device to 48 a day so the fleet's share of the cap stays small. The bucket lives in memory and starts full at every launch.

Dropped events are counted and logged as a warning at most once every 15 minutes. They are never sent, but the next `$exception` that is sent carries the number dropped since the last one as the integer `dropped_since_last` (absent when zero). The gate reads an injected monotonic clock, so tests drive it by hand.

**Crashes bypass the gate on purpose.** Crashes come from PostHog's crash autocapture, which never touches `StructuredPostHogAnalytics`, and an install sends at most one per launch. Hangs come from MetricKit forwarding, which sends each as an `ExceptionEvent` through `capture(_:)`, not `captureException`, and the OS delivers those in at most one payload a day. Crashes and hangs are the signal the cap exists to protect, so neither is limited. The plain `error` event (`ErrorEvent`) is product analytics, counted against the event allowance, and is not gated either.

## Exception privacy scrub

`AnalyticsBootstrap.start` installs a before-send hook on every platform that runs `ExceptionListScrub` over each event's properties. It removes the query and fragment from every URL inside every string leaf of `$exception_list` (`captureException`, MetricKit hangs and crash autocapture all land there), because a URLSession error can carry the failing request URL in its description, `NSDebugDescriptionErrorKey` or `NSUnderlyingErrorKey` chain. Other properties are not rewritten. The URL rule is copied from the DJ app's `URLScrubbing` and `TelemetryPrivacyScrub` (wxyc-dj-ios), so both apps treat the field the same way.

## Platform labels

The PostHog SDK labels iOS, iPadOS, macOS and tvOS events with `$os`, `$os_name`, `$os_version` and `$device_type` on its own. It has no watchOS branch for any of the four, so `AnalyticsBootstrap.start` stamps them on every watch event through the same before-send hook (`$os_name = watchOS`, `$device_type = Wearable`). The hook is installed on the config before `setup` runs, which is what lets it reach the lifecycle events `setup` captures itself.

| Platform | `$os_name` | `$device_type` | Labeled by |
|----------|------------|----------------|------------|
| iPhone | `iOS` | `Mobile` | SDK |
| iPad | `iPadOS` | `Tablet` | SDK |
| Mac | `macOS` | `Desktop` | SDK |
| Apple TV | `tvOS` | `TV` | SDK |
| Apple Watch | `watchOS` | `Wearable` | `AnalyticsBootstrap` |

The Apple TV row is read from the SDK source, not from observed events: as of 2026-10-01 no tvOS build that reports has shipped.

Watch events from 3.1 and earlier carry none of these, and 3.2.x watch builds carry the OS keys but no `$device_type`. To count the watch across every build, filter on `$app_namespace = org.wxyc.iphoneapp.watchkitapp` instead.

A watch `app_launch` is not evidence that anyone opened the watch app. Over the 120 days to 2026-10-01, 255 of 1,161 watch launches followed a phone `play` from the same IP address by under two minutes, against 3 or 4 when the same match is run at a shifted time. That is the signature of watchOS opening an audio app's watch companion by itself when the phone starts playing. Count watch `play` events to measure watch listening.
