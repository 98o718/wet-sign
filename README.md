# Wet Sign

For the iPhone and iPad version, see [Wet Sign for iOS](iOS/README.md).

Wet Sign signs IPA files on your Mac using your certificate. `Wet Sign.app` includes the [zsign](https://github.com/zhlynn/zsign) engine and its dependencies, plus [cloudflared](https://github.com/cloudflare/cloudflared) for temporary install links. The app requires macOS 13 or later.

1. Drag an IPA file into the window or select it using the file picker.
2. Select a `.p12` or `.pfx` file containing the private key and a `.mobileprovision` file that matches the certificate and the app's bundle ID.
3. Wet Sign fills in the **Bundle ID** from the IPA. If you clear the field, Wet Sign uses the original ID. Click **Settings** in the main window to set a **Bundle ID Prefix**. Wet Sign adds the prefix before signing if the ID doesn't already begin with it. The provisioning profile must cover the final bundle ID.
4. Enter the password if your certificate requires one, click **Sign & Save…**, and choose where to save the signed IPA.
5. The signed IPA appears at the bottom of the window. Click **AirDrop…** to choose a recipient, click **Show in Finder** to locate the file, or drag it into another app.
6. Click **Share Link** to create a temporary install link. Wet Sign serves the signed IPA through a bundled cloudflared quick tunnel (no Cloudflare account needed) and shows a link you can **Copy** and send. The recipient opens the link in Safari on their iPhone and taps **Install**; the page also shows a QR code for opening it on another device. Creating the link usually takes about 20 seconds while the tunnel's DNS propagates. Click **Stop** to retire the link.

The install link is a random, unguessable address that is not indexed. It works only while Wet Sign stays open and the Mac stays awake, and installation succeeds only on devices registered in the provisioning profile. The install page and manifest are served from the Mac through the tunnel; no external signing or manifest service is involved.

For links that keep working when the Mac is offline, configure **Settings → Install link server** with the bundled [link server](Server/README.md) (Cloudflare Worker + R2, free plan). **Share Link** then uploads the signed IPA and returns a link that expires after 24 hours. An optional named Cloudflare tunnel (**Settings → Cloudflare tunnel**) gives the tunnel mode a stable hostname.

Settings can be moved between devices as a base64 configuration profile (**Settings → Configuration profile**): the full profile includes the upload token, the reader profile omits it so other users can browse and install apps without upload access.

The default output filename is `<name>-signed.ipa`.

Wet Sign saves copies of the certificate and provisioning profile, along with the password, in Keychain after a successful signing operation or when you click **Save to Keychain**. It loads the saved credentials automatically the next time you open the app. Click **Forget…** to remove the saved entry. During signing, Wet Sign stores the credential files in a private temporary directory and passes the password to zsign through standard input.

## Build

Building requires Swift 6 or later from Xcode or the Command Line Tools. On the first build, the script downloads the zsign and OpenSSL source archives, verifies their SHA-256 checksums, and builds the engine for your Mac's architecture. It also downloads a pinned cloudflared release, verifies its checksums, and combines the arm64 and x86_64 binaries into a universal executable. Subsequent builds use the local cache.

```sh
./build.sh
open "build/Wet Sign.app"
```

Licenses for bundled components are in `Wet Sign.app/Contents/Resources/Licenses`.

See [AGENTS.md](AGENTS.md) for the source map and build verification commands for both platforms.
