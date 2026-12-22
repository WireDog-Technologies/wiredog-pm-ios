# WireDog Private Messenger for iOS

A free, end-to-end encrypted messenger for iPhone and iPad from WireDog Technologies. It also runs on Macs with Apple
silicon. No phone number and no email.

## Encryption

Messages are encrypted and decrypted by the app, on your devices. The app uses
[libsignal](https://github.com/signalapp/libsignal) for this. libsignal is part of this client application only: the
server does not include it.

The libsignal version is pinned in the Xcode project and its compiled library in `Vendor/LibSignalFfi`; update both
together.

This repository holds the app. The server is not part of it.

## Build

You need a Mac with Xcode 16 or later. The app runs on iOS 17 or later.

1. Create your settings files from the examples:

   ```
   cd Config
   cp Shared.xcconfig.example Shared.xcconfig
   cp Debug.xcconfig.example Debug.xcconfig
   cp Release.xcconfig.example Release.xcconfig
   ```

2. Open `WireDogMessenger.xcodeproj` and run the `WireDogMessenger` scheme.

Without a server, use a Debug build and open the screen gallery to see every screen with sample content.

| | Debug | Release |
| --- | --- | --- |
| Sample content and screen gallery | With `DEMO_DATA` | No |
| Used by | Run, Test | Profile, Archive |

To override settings on your machine only, create `Config/Overrides.local.xcconfig`.

### Using your own bundle ID

To install on a real device, set `DEVELOPMENT_TEAM` and `WDPM_BUNDLE_ID` in `Shared.xcconfig`, then replace
`com.wiredog.messenger` in the three `.entitlements` files and `Shared/AppGroup.swift`.

### Using your own server

Set `WDPM_API_BASE_URL` in `Debug.xcconfig` or `Release.xcconfig`. The app pins the certificate authorities for
WireDog's hosts. To pin your own host, add it under `NSPinnedDomains` in `Config/Info.plist`,
`Config/NotificationService-Info.plist` and `Config/ShareExtension-Info.plist`.

## Test

Run the tests with Product > Test in Xcode. Tests that need a server are written for a local test server that is not
included here.

The UI tests are in the `WireDogMessengerATS` scheme. They run against the server the Debug build points at and create
accounts on it, so never point them at a server with real users.

## Debug logs

Open Settings, then **Help**, then **Debug Logs** to read, export or clear the diagnostic log. Log events only, never
anything a person typed or received, and give every popup a fixed `logID`.

Release builds keep the log too. It is encrypted, left out of backups, and leaves the phone only when the person sends
it.

## Screen gallery

In a Debug build with `DEMO_DATA`, open Settings and choose **Screen gallery** to see every screen and state. To launch
straight into one, pass the launch argument `-screen 11` (or `-screen 07-empty`, `-screen 24-full`, and so on).

Steps that need a second device (scanning a code, linking, moving) continue when you tap the code or the viewfinder.

## Layout

```
WireDogMessenger/         the app
  App/                    entry point, app state, navigation, screen gallery
  Features/               one file per group of screens
  Components/             shared controls
  Theme/                  screen layout
  Models/                 data types and input checks
  Services/               server connection, calls, backups, device transfer, sample data
  Resources/              images, font, word list, privacy manifest
Shared/                   encryption, accounts, storage and theme, also used by the extensions
NotificationService/      notification extension
ShareExtension/           share sheet extension
Config/                   Info.plist files and example build settings
Vendor/                   package for the compiled half of libsignal
WireDogMessengerTests/    unit and integration tests
WireDogMessengerUITests/  UI tests
```

## Security

Please report vulnerabilities privately: see [SECURITY.md](SECURITY.md).

## License

[GNU AGPL v3](LICENSE), with [additional terms](ADDITIONAL-TERMS.md). Third-party components are listed in
[ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md). Contributions are accepted under the same license and terms.
