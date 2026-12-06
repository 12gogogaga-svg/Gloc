# Gloc

An original on-device location simulator for iPhone (iOS 17+). It changes the location **your own iPhone** reports, using Apple's developer location-simulation service, reached through the LocalDevVPN loopback tunnel and your pairing file. No jailbreak. Nothing leaves the phone.

Features: map with search and tap-to-drop pin, "Move here", Live timer and Stop, on-screen joystick with pace, saved routes with playback and loop, scheduled moves.

MIT licensed. Uses [idevice](https://github.com/jkcoxson/idevice) (MIT).

## What is in here

- `core/` Rust static library (`gloc_core`) wrapping idevice: pairing file, loopback tunnel, RSD, DVT location simulation. C header in `core/include/gloc.h`.
- `Sources/` SwiftUI app.
- `project.yml` XcodeGen project definition (the .xcodeproj is generated).
- `.github/workflows/build.yml` builds an unsigned `Gloc.ipa` on a free GitHub macOS runner.

## Build without a Mac

1. Put this whole folder in a new GitHub repository (Working Copy on iPhone, or github.com upload from any computer). Keep the folder structure.
2. Open the repo's **Actions** tab, choose **Build IPA**, tap **Run workflow**.
3. When it finishes (about 10-20 minutes the first time), download the **Gloc-ipa** artifact and unzip it to get `Gloc.ipa`.
4. Install the IPA with the same on-device sideloading tool you used for other apps (SideStore, AltLoad, Tetherless, etc.). Free Apple IDs need a re-sign every 7 days.

If the build fails, open the failed step, copy the last 40 lines of the log and send them to me. This code has not been compiled on a real Mac yet, so the first run may need a small fix.

## First run on the phone

1. Connect LocalDevVPN.
2. Settings > Privacy & Security > Developer Mode > on.
3. In Gloc, tap the gear and import your pairing file (`.plist` / `.mobiledevicepairing`, the same one your sideloading tool made).
4. Search a place or tap the map, then **Move here**.

If you get a "DVT service" error, the Developer Disk Image is probably not mounted. Mount it once with a tool that does that (for example StikDebug), then try again.

## Notes

- Keep LocalDevVPN connected while a location is set. Gloc plays silent audio so iOS keeps it alive on a locked screen.
- Stop clears the simulation and returns to your real location.
- Scheduled moves only fire while the app is running.
- Use it on your own device and within the rules of the apps you use.
