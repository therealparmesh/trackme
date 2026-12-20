# trackme

trackme is a minimal walk and run tracker for iPhone. It helps you follow a
workout live, save the result, and look back at your recent movement without
accounts, feeds, or clutter.

## Highlights

- Live 2D route tracking
- Walk and run modes
- Simple workout summaries
- Full workout history with distance totals for 7 days, 30 days or 3 calendar months
- Optional Apple Health sync with automatic and per-workout retries
- On-device recovery for interrupted workouts

## Documentation

- [Support](https://therealparmesh.github.io/trackme/support)
- [Privacy policy](https://therealparmesh.github.io/trackme/privacy)
- [App Store metadata](distribution/APP_STORE_METADATA.md)
- [App review notes](distribution/APP_REVIEW_NOTES.md)
- [TestFlight notes](distribution/TESTFLIGHT_NOTES.md)
- [GPS recording policy and source review](GPS_REVIEW.md)

## Development

The Xcode project is generated from `project.yml` with XcodeGen.

```sh
xcodegen generate
open trackme.xcodeproj
```

Format the app and tests with the Swift formatter bundled with Xcode. The only
formatting override keeps collection commas consistent with SwiftLint defaults.

```sh
xcrun swift-format format --in-place --recursive trackme trackmeTests trackmeUITests
```

## Verification

Run the shared trackme scheme with Product → Test in Xcode on an iPhone
simulator. For line coverage, enable Code Coverage for the Test action or run
these commands after setting `SIMULATOR_ID` to the device ID from `xcrun simctl list devices available`.

```sh
xcrun swift-format lint --strict --recursive trackme trackmeTests trackmeUITests
swiftlint --strict
xcodebuild test -scheme trackme -destination "id=$SIMULATOR_ID" -enableCodeCoverage YES
```

Unit tests use synthetic fixes and a fake Health store. The Debug UI test
opens a paused run from a temporary recovery file, saves it to an in-memory
history, and deletes it. It disables Health export for the fixture. Use the
[TestFlight checks](distribution/TESTFLIGHT_NOTES.md) for outdoor GPS, screen
locking and real Health behavior.

## Release workflow

Use lowercase, subject-only Conventional Commits. Commit fixes and documentation
first. The final release commit uses `chore: prepare <version> build <number>`.

1. Check the latest version and uploaded builds in App Store Connect. Use a new
   build number for every replacement upload, even under the same version.
2. Run the checks above and the [device checks](distribution/TESTFLIGHT_NOTES.md).
   Compare the saved distance, segments and pauses with Apple Health.
3. Set the version and build in `project.yml`, run `xcodegen generate`, and update
   [store metadata](distribution/APP_STORE_METADATA.md), including What's New.
   Commit those changes and the generated project last. Push the tested commits.
4. Archive the Release scheme for a generic iOS device with `xcodebuild archive`.
   Upload with `xcodebuild -exportArchive` and App Store Connect upload options.
   Verify signing and keep automatic build renumbering off.
5. After Apple processes the upload, select the exact build. Check TestFlight
   availability, release notes, review details and screenshots. Replace outdated
   screenshots before submitting for review. Verify the submission status and
   automatic release after approval.

Previous releases used Fastlane's Spaceship API for App Store Connect. The
release-specific Ruby scripts were temporary and are not part of this repo.
