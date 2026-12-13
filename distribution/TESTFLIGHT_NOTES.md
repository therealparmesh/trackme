# TestFlight Notes

Use a walk and a run to check the following behaviors.

## Workout Lifecycle

- Enable location. Wait for Start, then record at least 20 meters, pause, resume, finish and save.
- Walk outdoors with the screen locked for a minute or two. Unlock the phone,
  pause and walk briefly, then resume and keep walking. Finish and check that
  History includes the locked stretch and excludes the distance covered while paused.
- With at least nine saved workouts, open the oldest one. Change the chart
  range and verify that all workouts remain accessible.
- With large accessibility text, verify Pause and Finish stay reachable.

## GPS Accuracy and Recovery

- Before starting, confirm Start becomes unavailable 5 seconds after the last accurate
  location was measured, including when a cached location arrives late.
- After finishing or discarding a workout, confirm Start becomes unavailable after five seconds if no new
  location arrives.
- Before starting a workout, confirm a temporary location error disappears when
  an accurate fix enables Start.
- Leave an active workout stationary for several minutes, including with the
  screen locked, and note any distance added by GPS drift. Spatial sampling
  suppresses movements below 5 meters but does not guarantee zero drift.
- Walk slowly, including below 0.35 meters per second. Confirm distance continues
  accumulating every 5–10 meters of displacement, depending on GPS accuracy.
- Test standing still both at the start and during a workout, then begin
  walking. With continuous GPS updates, confirm route and distance tracking
  continue from the existing anchor. After a GPS gap, confirm recording resumes
  in a new segment without adding distance across the gap.
- Run through a brief patch of poor reception. Confirm distance resumes on
  the first accurate fix and the route stays connected across a short gap.
- Interrupt updates for more than 20 seconds. Verify the next segment does
  not add distance across the gap. A shorter interruption can stay connected.
- If GPS remains too inaccurate to record a route for more than 20 seconds,
  confirm recovery starts a new segment even if location updates kept arriving.

## Permission Changes and Restoration

- Pause a workout, turn off Location permission in Settings, and confirm Resume
  is replaced by Settings. Restore permission and confirm Resume works.
- Turn off Precise Location and confirm the app points to Settings. Restore
  Precise Location and confirm the app can acquire a fix again.
- Reopen a recording after a minute away with the process terminated.
  Verify that it is paused and the time away was excluded.
- Reopen the app with an unfinished workout and Location permission off. Confirm
  the workout is preserved and paused until permission is restored and Resume is
  tapped.

## Apple Health

- With Sync new workouts on, confirm the walk appears in Apple Health after it saves in
  History. Compare workout distance, elevation gain, and route in Fitness.
- Test both deletion options after complete and interrupted syncs. Local-only
  deletion should preserve the Health copy. Delete from both should remove
  the workout and any distance or routes already saved to Health.
- Interrupt a sync and verify it retries automatically on returning to the app
  (or manually from History). Verify that Health has a single workout with no
  duplicate segments or distances.

Please include the iPhone model, iOS version, and any context that helps explain
the issue.
