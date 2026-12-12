# GPS recording review

Updated on 2026-12-12 for trackme 1.0.9.
This is a source and synthetic-replay review, not outdoor accuracy certification.

## Reference implementations

The inspected revisions are pinned so that comparisons remain reproducible.
No implementation code was copied from these projects.

| Project | Recording policy inspected | Implication |
| --- | --- | --- |
| [OutRun](https://github.com/timfraedrich/OutRun/blob/2ffbffbf8b4140275ad8dcf0f6f1ebf1e8142ced/OutRunCore/Sources/OutRunCore/Recording/WorkoutRecorderState.swift) | Increasing timestamps; valid horizontal accuracy below a user setting; at least 0.5 s between recorded points; displacement above 5 m or an interval above 10 s. Adds native coordinate distance while recording. | No walking/running maximum-speed rejection in this acceptance path. Optional automatic pausing is a separate policy. |
| [OutRun preferences](https://github.com/timfraedrich/OutRun/blob/2ffbffbf8b4140275ad8dcf0f6f1ebf1e8142ced/OutRunCore/Sources/OutRunCore/UserPreferences/UserPreferences.swift) | Default accuracy limit 20 m; selectable values 10–50 m. | These are configurable product defaults, not an industry standard. |
| [OpenTracks recording](https://github.com/OpenTracksApp/OpenTracks/blob/3c23a9f5400c7b5b914a221469d76cc019a18296/src/main/java/de/dennisguse/opentracks/services/TrackRecordingManager.java) and [settings](https://github.com/OpenTracksApp/OpenTracks/blob/3c23a9f5400c7b5b914a221469d76cc019a18296/src/main/res/values/settings.xml) | Default 50 m accuracy gate, 10 m recording distance interval, automatic segment break beyond 200 m. Separate idle handling and optional sensor distance. | A 60 m displacement passes these default distance gates; copying them does not solve the reported jump. |
| [FitoTrack](https://codeberg.org/jannis/FitoTrack/src/commit/b60eb9d56ca5c4570130f1b86891659b4a75f504/app/src/main/java/de/tadris/fitness/recording/component/GpsSampleComponent.kt) | GPS samples are stored after a workout-specific minimum distance and minimum time interval. The GPS component requests updates every second and excludes cached locations older than 10 s. | Uses a time and distance interval for sampling. |

Apple defines [horizontal accuracy](https://developer.apple.com/documentation/corelocation/cllocation/horizontalaccuracy)
as a radius of uncertainty and [speed accuracy](https://developer.apple.com/documentation/corelocation/cllocation/speedaccuracy)
as uncertainty in the speed estimate. Neither establishes a walking speed cap,
a minimum walking speed, or a guaranteed error bound for rejecting outliers.
Instantaneous speed is also not an upper bound on travel over a preceding interval.

## Recording policy

- Request Core Location's best accuracy with the fitness activity type, no native
  distance filter, and automatic location pausing disabled. Background updates
  run only during active recording.
- Accept valid, chronological coordinates with reported horizontal accuracy
  within 50 m, including the first point after Resume or signal recovery.
- Start requires a fix less than 5 seconds old and accurate within 25 meters.
  The same fix anchors the first segment.
- Measure displacement from the last recorded point with Core Location's
  `distance(from:)`. Record a point once displacement reaches the current
  horizontal accuracy, bounded to 5–10 m. Reported speed is optional.
- Reject movement above 10 m/s from the last usable fix, even when that fix
  was too close to record. After restoring a draft, use the saved route point
  until the next usable fix. Also limit displacement from the recorded point
  to 10 m plus 10 m/s times the interval since the previous measurement within
  the 50 m accuracy limit. This bounds repeated jumps without treating
  unsampled steps as a sudden leap. Poor readings cannot shorten the interval.
  Rejected measurements do not refresh the usable signal or add distance.
- Keep the distance anchor separate from the latest usable measurement. Frequent
  stationary or slowly moving updates maintain signal continuity even when no
  new route point is needed.
- Clear the anchor at manual pauses and measurement gaps longer than 20 s. Do not
  add travel across these gaps. Resume excludes fixes measured before Resume.
  Delayed continuous batches remain connected using measurement timestamps.
- Save locally before HealthKit sync. HealthKit distance samples sum the same
  route legs per segment and do not span manual pauses.
- Checkpoint active updates at most once per 10 seconds, with immediate writes
  on start, pause, resume and background entry. Stale recovery pauses at the
  checkpoint. A recording with permission and a checkpoint no older than 20 s
  can resume automatically. A stable ID prevents reimporting a saved workout.
- Health export uses one route per segment of at least two points with timestamps bounded
  by the pause or workout end. Retry uses workout and segment identifiers.
  If the export stops before the Health ID is saved locally, Delete from both
  uses the session ID to find the workout created by trackme.

## Numeric-policy provenance and limits

| Value | Rationale |
| --- | --- |
| 50 m recording accuracy | OpenTracks default; preserves recording availability in moderate reception. An accepted point can still be wrong. |
| 5–10 m spatial sampling | Uses the spacing seen in OutRun and OpenTracks as lower and upper bounds. The accuracy adjustment is specific to trackme. |
| 10 m/s movement limit | A conservative running-speed estimate. Only the separate route displacement check allows an extra sampling interval (10 m). This is an app heuristic, not a Core Location guarantee. |
| 25 m start accuracy | Existing stricter start/status policy; does not prevent recovery while recording. Not an industry standard. |
| 20 s signal gap | Existing continuity policy; conservatively excludes unobserved travel. |
| 5 s readiness lifetime and future tolerance | Existing freshness policies, not distance calibration constants. |
| 20 m minimum saved workout | Existing product save rule, not a GPS accuracy threshold. |
| Elevation: 20 m accuracy, 3 m climb/reversal, 8 m or 4 m/s spike gate, three-point median with endpoint checks | These are heuristics, not standardized GPS constants. |

There is no claim of universal tracker thresholds or guaranteed GPS accuracy.
Gradual drift can still look like travel. Short turns, the unsampled end of
a route and real movement after a burst of poor fixes can be undercounted.
Elevation needs three usable samples within a segment and can still mistake noise for a short climb.

## Verification scope

Regression coverage includes slow walking with continuous fixes, missing and
uncertain speed, moderate-accuracy recovery, pauses, delayed background batches,
signal loss, stale callbacks after finishing, duplicate timestamps, fast turns,
repeated jumps, malformed recovery files,
HealthKit segment distances and deletion after an interrupted export.
Simulator testing verifies lifecycle and saved-data consistency; it does not
reproduce real receiver noise or validate outdoor distance accuracy.

Outdoor evaluation should compare recorded distance against independently measured
routes, including slow walking, ordinary walking, running, repeated sharp turns,
stationary periods, obstructed reception, and pause/resume with a locked screen.
