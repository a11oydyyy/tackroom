# Releasing Tackroom

## Everyday build (no Apple account)

```bash
./scripts/build-app.sh
```

Produces `build/Tackroom.app` for Apple silicon and Intel Macs, signed locally.
People who download it have to allow it once in System Settings › Privacy & Security › Open Anyway.
`TACKROOM_ARCHS=arm64` builds for Apple silicon only, which is faster while developing.

## Signed and notarized build

Notarization lets people open the app with a double-click, without the
"cannot verify the developer" warning. It needs a paid Apple Developer
Program membership (US$99 a year).

One-time setup:

1. Join the Apple Developer Program with the account that will publish Tackroom.
2. In Xcode › Settings › Accounts, add that account and create a
   **Developer ID Application** certificate (Manage Certificates › +).
   `security find-identity -v -p codesigning` then lists it.
3. Create an app-specific password at appleid.apple.com, and store it once:
   ```bash
   xcrun notarytool store-credentials tackroom --apple-id <apple id> --team-id <TEAMID>
   ```
4. Pick a permanent app identifier, for example `io.github.<user>.tackroom`.
   Changing it from `local.tackroom.app` starts the app's own settings (language,
   appearance) fresh; skills, records and the store are not affected.

Each release:

```bash
TACKROOM_SIGN_ID="Developer ID Application: <Name> (<TEAMID>)" \
TACKROOM_BUNDLE_ID=io.github.<user>.tackroom ./scripts/build-app.sh
TACKROOM_NOTARY_PROFILE=tackroom ./scripts/notarize.sh 0.2.1
```

`notarize.sh` uploads the app, waits for Apple, staples the ticket, checks it
with Gatekeeper, and writes `build/Tackroom-<version>-macOS.zip` and its
`.sha256`.

## App icon

`scripts/AppIcon.swift` draws the icon. After changing it:

```bash
./scripts/make-icon.sh
```
