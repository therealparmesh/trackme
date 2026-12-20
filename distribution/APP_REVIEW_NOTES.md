# trackme App Review Notes

trackme records outdoor walks and runs using Core Location. No account or login
is required.

## Review Steps

1. Launch the app. Apple Health is optional and can be connected in Settings.
2. On Track, choose Walk or Run.
3. Tap Enable location and allow precise location while using the app.
4. Wait for Start to become available and tap it.
5. Move with the device to record route and distance data.
6. To check background recording, lock the screen while walking. Unlock it,
   pause, then resume the workout.
7. After 20 meters, tap Finish and Save workout. History opens after the local save.
8. Open the workout to view its route and summary. Tap the trash button at the
   top right to see the deletion options.

## HealthKit

With permission and auto-sync enabled, trackme adds completed workouts, distance,
routes and available elevation gain to Apple Health after saving on the device.
Interrupted exports retry automatically when returning to the app or manually from
History. trackme queries its own HealthKit records during sync, retry and deletion.
It does not request read access to the user's broader Health data or use Health data
for advertising or data mining.

## Background Location

Background location updates are enabled only while a workout is actively
recording. Pausing or finishing stops background recording. The location
indicator is shown while background tracking is active. Before a workout, GPS
warms up only while Track is visible and active.

## Location Accuracy

The Start button is disabled until a recent, accurate location fix is available.
Before a workout starts, readiness expires 5 seconds after that fix was measured,
including when a cached fix arrives late. During a workout, trackme uses Core
Location with the fitness activity type, continuous background updates, and
automatic location pausing disabled. Valid, chronological locations with reported
horizontal accuracy within 50 meters can anchor or continue a route segment.
Recording uses Core Location distance with a 5–10 meter sampling interval
based on horizontal accuracy. It ignores implausible jumps between measurements
and does not require a speed reading. GPS drift or plausible jumps can
still affect the measured distance. Resuming after any pause starts a new
segment. Gaps longer than 20 seconds between usable GPS measurements also
start new segments so missing stretches add no distance. Delayed batches of
continuous GPS measurements remain connected.

## Payments

trackme has no purchases, subscriptions, paywall, or account system.
