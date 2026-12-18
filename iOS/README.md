# Wet Sign for iOS

Wet Sign for iOS is a separate native app for iPhone and iPad running iOS 16 or later. It signs IPA files on the device using the embedded zsign library.

1. Tap **Choose IPA** and select an app file. Open **Bundle ID** to edit the prefilled identifier if needed.
2. Tap **Set Up Signing** if credentials are missing. Choose a `.p12` or `.pfx` file and add one or more `.mobileprovision` files, then enter the password if required. Tap **Save Credentials** to store them in Keychain, then tap **Sign IPA**. If you set a **Bundle ID prefix** in **Settings**, Wet Sign adds it before signing if the ID doesn't already begin with it. Wet Sign selects an unexpired profile covering the final bundle ID, preferring an exact match over a wildcard. Profiles must match the certificate.
3. Tap **Install** and confirm the iOS prompt, or tap **Share IPA**. With a link server configured, tap **Share Link** to upload the signed IPA and get a temporary install link you can send to another person. Signed IPAs are stored on this device and listed in the **Library** tab, where you can install, share, or delete them; they are also available in **Files → On My iPhone → Wet Sign → Signed**.

**App extensions and App Groups.** Add the main app’s profile and a profile for each `.appex` in **Provisioning profiles**. Use the same team and signing certificate. Wet Sign matches each final Bundle ID independently (for example, `com.example.app` and `com.example.app.widget`). An exact match wins over a wildcard. For identical patterns, the profile with the latest expiration wins. Enable the shared App Group in both profiles. Wet Sign preserves each component’s original group IDs without renaming them when the Bundle ID changes. By default, signing stops if a required group is missing from a profile.

Enable **Settings → Remove unsupported App Groups** to keep only the groups each component's profile allows. If none are allowed, Wet Sign removes the App Groups entitlement from that component. Extensions may lose access to shared data. Each component still needs a matching profile.

**Install** uses the same approach as [ForgeSign](https://github.com/Mesutcydev/ForgeSign-iOS). An HTTPS service receives the app name, version, bundle ID, and a temporary URL on `127.0.0.1` to generate the installation manifest. The iOS installer downloads the IPA from that local URL. If the system prompt doesn't open directly, Wet Sign shows an **Open the iOS installer** link in Safari. After confirming the prompt, return to Wet Sign and wait for the transfer to finish.

The manifest service is your own [Wet Sign link server](../Server/README.md) (Cloudflare Worker, free plan), configured in **Settings → Link server**; it is required for Install, Share Link, and the Apps tab. The upload token enables publishing; the read token enables browsing and installing. Share Link produces links that expire after 24 hours, and installation still requires a device registered in the provisioning profile.

## Apps tab

The **Apps** tab lists permanently stored apps from the configured link server with their marketing version, size, bundle ID, and app icon, App Store style: one **Install** button per row; long-press a row for **Resign** (downloads the app and signs it again on the Sign screen), **Share Link**, **Copy Bundle ID**, and **Remove** (owner only). Anyone with the read token can browse and install; only the owner (with the upload token) can add or remove apps. Tap **+** to upload a signed IPA — a progress card shows byte-level upload progress and can be cancelled. Apps stay available until the owner removes them, and the library keeps the newest version per bundle ID: newer uploads replace older entries, older uploads are rejected. You can also publish straight from the Sign screen with **Add to Apps** after signing.

## Configuration profiles

In **Settings → Configuration profile** you can copy the current settings as a base64 string and apply a pasted one:

- **Copy Full Config** includes the upload and read tokens — use it only on your own devices.
- **Copy Reader Config** includes only the read token — send it to other users so they can browse and install apps without upload access.
- **Paste from Clipboard** applies a copied profile in one click.

Applying a profile replaces the current server settings.

## Build

Open `WetSignMobile.xcodeproj` in Xcode with the iOS SDK installed. In **Signing & Capabilities**, select your development team and set a custom bundle ID for Wet Sign if needed. Select a connected iPhone and run the **WetSignMobile** scheme. Xcode signs the Wet Sign app separately from the IPA files that Wet Sign processes.

The first build downloads pinned versions of zsign and OpenSSL, verifies their SHA-256 checksums, and builds a static library for the selected platform. Subsequent builds use the local cache. Verify installation of signed IPA files on a physical device.
