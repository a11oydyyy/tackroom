# Releasing Tackroom

## Everyday build (no Apple account)

```bash
./scripts/build-app.sh
```

Produces `build/Tackroom.app` for Apple silicon and Intel Macs, signed locally.
People who download it have to allow it once in System Settings › Privacy & Security › Open Anyway.
`TACKROOM_ARCHS=arm64` builds for Apple silicon only, which is faster while developing.

To also publish the smaller Intel download, package the universal build first. Run `TACKROOM_ARCHS=x86_64 ./scripts/build-app.sh` to rebuild the same output path. Package the new app as `Tackroom-$version-macOS13-Intel.zip` with a matching SHA-256 file. Verify both packages on Intel or via Rosetta. The Sparkle feed always points to the universal archive.

## In-app updates

Keep the official bundle ID `local.tackroom.app` and its existing Sparkle public key. The corresponding Ed25519 private key stays in the release Mac’s login Keychain under that account. Never commit or export it. A different bundle ID disables the official updater. The ad-hoc GUI build needs a library validation exception to load Sparkle without a Team ID. Developer ID builds sign the framework and its helpers with the app identity and keep library validation enabled.

1. Bump the numeric version in `scripts/build-app.sh` and the MCP server version together. Run `./scripts/check.sh` and build the final app. Check both architectures and the bundle signature.
2. Package the finished app and write a short HTML fragment with the changes. From the repository root run the following commands, substituting the new version.

   ```sh
   version=0.2.8
   archive="build/Tackroom-$version-macOS.zip"
   ditto -c -k --keepParent --norsrc build/Tackroom.app "$archive"
   (cd build && shasum -a 256 "Tackroom-$version-macOS.zip" > "Tackroom-$version-macOS.zip.sha256")
   ./scripts/appcast.sh "$archive" build/notes.html
   ```

3. The script uses the pinned Sparkle tools to sign and CryptoKit to verify the ZIP and `appcast.xml`. Commit the unmodified feed with the version changes. Push the tag and publish the exact ZIP and checksum to the corresponding GitHub Release. Verify the public download before advancing main. The feed serves preview builds even when GitHub labels them as prereleases.
4. Compare the published [feed](https://raw.githubusercontent.com/a11oydyyy/tackroom/main/appcast.xml) with the signed file. Check for updates from the packaged app. Never repackage an archive after signing.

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
TACKROOM_NOTARY_PROFILE=tackroom ./scripts/notarize.sh 0.2.8
```

`notarize.sh` uploads the app, waits for Apple, staples the ticket, checks it
with Gatekeeper, and writes `build/Tackroom-<version>-macOS.zip` and its
`.sha256`.

## App icon

The app icon is built from the transparent 2048 × 2048 RGBA master in `scripts/icon/master.png`. The sidebar loads the same `Resources/AppIcon.icns` as the Dock. The menu bar uses a monochrome tray template in `MenuBar.swift`. For a standalone PNG use `swift scripts/AppIcon.swift <out.png> <pixels>`. Rebuild `Resources/AppIcon.icns` with Python 3 and Pillow or uv, then run the app build again.

```bash
./scripts/make-icon.sh
```
