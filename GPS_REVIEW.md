# GPS recording review

Updated on 2026-12-19. This review covers the source and synthetic GPS replays.
Outdoor accuracy still needs field testing.

## Reference implementations

The inspected revisions are pinned so that comparisons remain reproducible.
No implementation code was copied from these projects.

| Project | Recording policy inspected | Implication |
| --- | --- | --- |
| [OutRun](https://github.com/timfraedrich/OutRun/blob/2ffbffbf8b4140275ad8dcf0f6f1ebf1e8142ced/OutRunCore/Sources/OutRunCore/Recording/WorkoutRecorderState.swift) | Increasing timestamps; valid horizontal accuracy below a user setting; at least 0.5 s between recorded points; displacement above 5 m or an interval above 10 s. Adds native coordinate distance while recording. | Simple accuracy + spatial sampling on Core Location fixes. |
| [OutRun preferences](https://github.com/timfraedrich/OutRun/blob/2ffbffbf8b4140275ad8dcf0f6f1ebf1e8142ced/OutRunCore/Sources/OutRunCore/UserPreferences/UserPreferences.swift) | Default accuracy limit 20 m; selectable values 10–50 m. | Configurable product defaults, not a universal standard. |
| [OpenTracks recording](https://github.com/OpenTracksApp/OpenTracks/blob/3c23a9f5400c7b5b914a221469d76cc019a18296/src/main/java/de/dennisguse/opentracks/services/TrackRecordingManager.java) and [settings](https://github.com/OpenTracksApp/OpenTracks/blob/3c23a9f5400c7b5b914a221469d76cc019a18296/src/main/res/values/settings.xml) | Default 50 m accuracy gate, 10 m recording distance interval, automatic segment break beyond 200 m. | Preserves tracking availability in moderate reception. |
| [FitoTrack](https://codeberg.org/jannis/FitoTrack/src/commit/b60eb9d56ca5c4570130f1b86891659b4a75f504/app/src/main/java/de/tadris/fitness/recording/component/GpsSampleComponent.kt) | Stores GPS samples after a workout-specific minimum distance and minimum time interval; excludes stale cached fixes. | Standard time/distance sampling and freshness gating. |

Apple defines [horizontal accuracy](https://developer.apple.com/documentation/corelocation/cllocation/horizontalaccuracy)
as a radius of uncertainty and [speed accuracy](https://developer.apple.com/documentation/corelocation/cllocation/speedaccuracy)
as uncertainty in the speed estimate. Neither establishes a walking speed cap,
a minimum walking speed, or a guaranteed error bound for rejecting outliers.

## Recording policy

- Wait for [Core Location's initial authorization callback](https://developer.apple.com/documentation/corelocation/cllocationmanagerdelegate/locationmanagerdidchangeauthorization%28_%3A%29)
  before deciding whether to resume an interrupted recording. Request permission
  only after the user taps Enable location.
- Configure Core Location with `kCLLocationAccuracyBest`, `activityType = .fitness`,
  `distanceFilter = kCLDistanceFilterNone`, and `pausesLocationUpdatesAutomatically = false`.
  Run background updates only during active recording.
- Require a valid, chronological coordinate within `futureTimestampTolerance` (5 s).
- Start requires a fix younger than 5 s with horizontal accuracy within 25 m. That fix
  anchors the first segment at `startDate`, while retaining its original measurement
  timestamp for the first speed check.
- During recording, accept fixes with horizontal accuracy within 50 m.
- Check speed against the most recent plausible fix, using the actual time
  between measurements, including fractions of a second. A jump faster than
  10 m/s never advances the speed reference. If it stays within the sampling
  threshold, it can still keep the GPS signal alive.
- Use Core Location's `distance(from:)` to measure from the last recorded point.
  Append a point and add distance when a plausible fix moves at least
  `min(10, max(5, horizontalAccuracy))` meters. A smaller plausible movement
  updates the speed reference while the recorded point stays in place.
- Start a new route segment after manual pauses or measurement gaps longer than 20 s
  without bridging unobserved travel. Delayed continuous batches stay connected using
  measurement timestamps.
- Calculate elevation gain per segment from points with vertical accuracy within 20 m
  (minimum 3 usable points), smoothed with a plain 3-point median filter and accumulated
  with a 3 m hysteresis deadband.
- Save locally before Apple Health sync. If authorization is still being checked,
  export only after access is confirmed and the workout is still in History.
  Export one `distanceWalkingRunning` sample and one `HKWorkoutRoute`
  (batched in chunks of 500 points) per active segment of at least
  two points, with timestamps monotonically clamped within active intervals, valid
  non-zero pause/resume events, `HKMetadataKeyExternalUUID`, and
  `HKMetadataKeyElevationAscended` when elevation is available.
- Retry interrupted Health exports automatically on foreground/connection (when auto-sync
  is enabled) and manually from workout detail without duplicating workouts or completed
  route segments. Delete from both removes linked or interrupted Health records alongside
  their distance and route samples.
- Save periodic checkpoints on new GPS updates, at most once every 10 s. Write
  immediately on start, pause, resume, recovery and background entry. Include
  the speed reference even when the user has been standing still. A stable
  session ID prevents a saved workout from being imported twice.
- Restore an active draft paused if its checkpoint is over 20 s old, is in the
  future, or precise location is unavailable. During recording, a clock rollback
  of more than 5 s pauses at the last recorded time. Resuming requires the
  clock to have reached the pause time.

## Numeric thresholds

| Value | Rationale |
| --- | --- |
| 50 m recording accuracy | OpenTracks default; preserves recording in moderate reception. |
| 5–10 m spatial sampling | Balances route detail and stationary drift suppression. |
| 10 m/s max speed (`distance <= 10 * dt`) | Bounds each step between plausible fixes, including steps too short to add distance. |
| 25 m start accuracy / 5 s lifetime | Ensures a fresh lock before starting; does not block recovery while recording. |
| 20 s signal gap | Conservatively excludes unobserved travel across outages. |
| 20 m minimum saved workout | Product save threshold. |
| Elevation: 20 m accuracy, 3-point median, 3 m hysteresis | Standard smoothing and deadband to suppress vertical GPS noise. |

## Verification scope

Unit tests cover GPS accuracy gating, sampling, speed plausibility, accuracy refinement
recovery, sub-second updates, stationary jitter and brief teleports, signal gaps, delayed
batches, elevation smoothing/hysteresis, permissions, idle readiness expiry, clock
rollbacks, file recovery, Apple Health sample preparation, map camera framing,
calendar boundaries and SwiftData migration. A fake Health store exercises
authorization, retries and deletion. The UI test covers Settings, returning
to Track, canceling a discard, retrying save failures, saving, opening History
detail, canceling a deletion and then confirming it.

Outdoor GPS accuracy and live physical-device HealthKit behavior still require real-world
testing via TestFlight.
