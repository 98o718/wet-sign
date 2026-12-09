# Wet Sign

Wet Sign signs IPA files with the user's credentials. The macOS app requires macOS 13 or later and builds with Swift Package Manager using Swift 6 or later. The iPhone and iPad app requires iOS 16 or later and builds with the `WetSignMobile` Xcode scheme. User instructions are in [README.md](README.md) and [iOS/README.md](iOS/README.md).

## Source map

| Area | Files |
| --- | --- |
| macOS UI, file selection, and settings | `Sources/WetSign/WetSignApp.swift` |
| macOS IPA metadata and bundled zsign execution | `Sources/WetSign/IPAInfo.swift`, `Sources/WetSign/SigningRunner.swift` |
| macOS install link sharing (loopback server + cloudflared tunnel) | `Sources/WetSign/ShareServer.swift`, `Sources/WetSign/InstallLinkShare.swift` |
| Link server client and settings (shared macOS/iOS) | `Sources/WetSign/LinkServer.swift` |
| Cloudflare Worker link server (manifests + R2 sharing) | `Server/src/index.ts`, `Server/wrangler.toml`, `Server/README.md` |
| iOS UI and state | `iOS/App/WetSignMobile.swift`, `iOS/App/WetSignModel.swift` |
| iOS IPA import, signing, and installation | `iOS/App/MobileSigning.swift`, `iOS/Bridge/WetSignEngine.mm`, `iOS/App/LocalIPA.swift` |
| Shared bundle ID rules and credential storage | `Sources/WetSign/BundleID.swift`, `Sources/WetSign/CredentialKeychain.swift` |
| zsign and OpenSSL builds | `Scripts/build-zsign.sh`, `iOS/Scripts/build-engine.sh`, and patches in `Scripts/` and `iOS/Scripts/` |
| Bundled cloudflared download | `Scripts/build-cloudflared.sh` |

The iOS target compiles `BundleID.swift`, `CredentialKeychain.swift`, and `LinkServer.swift` directly from the Swift package sources. Verify both builds after changing any of these files or `Scripts/zsign-wildcard-app-id.patch`. When adding a Swift file under `iOS/App/`, add it to the `WetSignMobile` target in Xcode.

## Local verification

Run these commands from the repository root.

```sh
# Quick macOS Swift compilation check
swift build

# Build and open the macOS app with bundled zsign
./build.sh
open "build/Wet Sign.app"

# Build for iOS devices without code signing or a developer team
xcodebuild -project iOS/WetSignMobile.xcodeproj -scheme WetSignMobile \
  -destination 'generic/platform=iOS' -derivedDataPath build/ios-derived \
  CODE_SIGNING_ALLOWED=NO build
```

On the first engine build, the build scripts download pinned versions of zsign and OpenSSL and verify their SHA-256 checksums. Build artifacts are cached in `.build/wet-engine/` and `.build/wet-ios-engine/`. The repository has no automated tests. To verify signing manually, use a test IPA and a certificate with a provisioning profile that covers the final bundle ID. Verify installation on a physical iPhone using the instructions in [iOS/README.md](iOS/README.md).

## Signing and installation

- Use the shared `BundleID` type to resolve the bundle ID and prefix. Use the IPA's original bundle ID when the field is blank. Apply the configured prefix only if the bundle ID does not already begin with it.
- Keep signing credentials in Keychain. On macOS, pass the password to zsign through stdin. On iOS, pass it to the embedded engine through the bridge. Keep passwords, certificates, provisioning profiles, IPA files, and build outputs out of Git and logs.
- On iOS, signing takes place on the device. For installation, an external HTTPS service receives the metadata needed to generate the manifest. The IPA is served from `127.0.0.1`.
- On macOS, **Share Link** serves the signed IPA, install manifest, and install page from a loopback server through a bundled cloudflared quick tunnel. Wait for the tunnel connection to register plus a DNS grace period before the first reachability check; an early lookup caches NXDOMAIN for a minute.
- The link server (`Server/`) implements the same `/genPlist` manifest contract and hosts temporary install links in R2. Uploads require the `UPLOAD_TOKEN` secret; keep it out of Git and logs. Metadata lives in R2 (strongly consistent), not KV. Temporary links (`meta/link:` keys) expire after 24 hours via an hourly cron; permanent apps (`meta/app:` keys, iOS Apps tab) never expire. Access policies may protect `/i/*` only — the installer fetches `/m/*` and `/f/*` without a browser, and the Apps tab fetches `/api/apps` natively.
