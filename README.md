# Wet Sign

For the iPhone and iPad version, see [Wet Sign for iOS](iOS/README.md).

Wet Sign signs IPA files on your Mac using your certificate. `Wet Sign.app` includes the [zsign](https://github.com/zhlynn/zsign) engine and its dependencies. The app requires macOS 13 or later.

1. Drag an IPA file into the window or select it using the file picker.
2. Select a `.p12` or `.pfx` file containing the private key and add one or more `.mobileprovision` files matching the certificate. Wet Sign selects an unexpired profile for the final bundle ID, preferring an exact match over a wildcard.
3. Wet Sign fills in the **Bundle ID** from the IPA. If you clear the field, Wet Sign uses the original ID. Click **Settings** in the main window to set a **Bundle ID Prefix**. Wet Sign adds the prefix before signing if the ID doesn't already begin with it. The provisioning profile must cover the final bundle ID.
4. Enter the password if your certificate requires one, click **Sign & Save…**, and choose where to save the signed IPA.
5. The signed IPA appears in the green plaque at the bottom of the window: **Show in Finder**, the AirDrop icon, the **Share Link** icon, the **Add to Apps** icon, and a dismiss button. You can also drag the signed IPA into another app or folder.
6. Click the **Share Link** icon to create a temporary install link. Wet Sign uploads the signed IPA to your [link server](Server/README.md) and shows a link you can **Copy** and send. The recipient opens the link in Safari on their iPhone and taps **Install**; the page also shows a QR code for opening it on another device. Click **Stop** to retire the link. The **Add to Apps** icon uploads the IPA to the permanent Apps library instead, with upload progress and cancellation; the library keeps the newest version per bundle ID.

**App extensions and App Groups.** Add the main app’s profile and a profile for each `.appex` in **Provisioning profiles**. Use the same team and signing certificate. Wet Sign matches each final Bundle ID independently (for example, `com.example.app` and `com.example.app.widget`). An exact match wins over a wildcard. For identical patterns, the profile with the latest expiration wins. Enable the shared App Group in both profiles. Wet Sign preserves each component’s original group IDs without renaming them when the Bundle ID changes. By default, signing stops if a required group is missing from a profile.

Enable **Settings → Remove unsupported App Groups** to keep only the groups each component's profile allows. If none are allowed, Wet Sign removes the App Groups entitlement from that component. Extensions may lose access to shared data. Each component still needs a matching profile.

The install link is a random, unguessable address that is not indexed. It expires after 24 hours, keeps working when the Mac is offline, and installation succeeds only on devices registered in the provisioning profile. Configure the server in **Settings → Install link server** (URL, upload token, read token), or apply a base64 configuration profile. Reads are gated by the read token, which shared links carry automatically.

Settings can be moved between devices as a base64 configuration profile (**Settings → Configuration profile**): the full profile includes the upload and read tokens, the reader profile includes only the read token so other users can browse and install apps without upload access. **Paste from Clipboard** applies a copied profile in one click.

The default output filename is `<name>-signed.ipa`.

Wet Sign saves copies of the certificate and provisioning profiles, along with the password, in Keychain after a successful signing operation or when you click **Save to Keychain**. It loads the saved credentials automatically the next time you open the app. Click **Forget…** to remove the saved entry. During signing, Wet Sign stores the credential files in a private temporary directory and passes the password to zsign through standard input.

## Build

Building requires Swift 6 or later from Xcode or the Command Line Tools. On the first build, the script downloads the zsign and OpenSSL source archives, verifies their SHA-256 checksums, and builds the engine for your Mac's architecture. Subsequent builds use the local cache.

```sh
./build.sh
open "build/Wet Sign.app"
```

After building, run `python3 Scripts/test-extension-profiles.py` with Xcode and OpenSSL 3 or later on PATH. The test signs a synthetic IPA with two extensions using temporary credentials. It checks profile selection, App Groups in XML and DER, and failure cases. Device installation requires real Apple credentials.

Licenses for bundled components are in `Wet Sign.app/Contents/Resources/Licenses`.

See [AGENTS.md](AGENTS.md) for the source map and build verification commands for both platforms.
