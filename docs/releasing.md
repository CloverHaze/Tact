# Releasing Tact

### 1. Enroll and install a certificate

Open [Apple Developer Program enrollment](https://developer.apple.com/programs/enroll/). Enroll as an individual if you are publishing on your own behalf, or choose your organization’s team. Follow Apple’s identity, agreement, and payment screens. Apple lists the price during enrollment.

With an active membership, open **Xcode → Settings → Accounts**. Add your Apple Account if needed, select the paid team, and open **Manage Certificates**. Use **+ → Developer ID Application**. If Xcode doesn’t offer it, create it as the Account Holder using Apple’s certificate portal and install the downloaded certificate on the Mac where you made the signing request. [Apple’s Developer ID certificate instructions](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)

Run this to see the exact identity name. The certificate and its matching private key must both be available to Keychain.

```sh
security find-identity -v -p codesigning
```

### 2. Store notarization credentials in Keychain

Find your Team ID in the [Apple developer account](https://developer.apple.com/account/). Create an app-specific password from **Apple Account → Sign-In and Security → App-Specific Passwords**. Replace the email and Team ID below and paste the generated password only when Terminal prompts for it. [Apple’s app-specific password instructions](https://support.apple.com/en-us/102654)

```sh
xcrun notarytool store-credentials Tact \
  --apple-id 'your-apple-account@example.com' \
  --team-id 'YOURTEAMID'
```

### 3. Create the update key and choose the host

Download and verify the official Sparkle tool archive from Terminal, then generate Tact’s key. Sparkle stores the private key in your login Keychain and supplies the public key to the release script. Use the same key on future releases and keep a secure backup of it. [Sparkle 2.10.1 release and checksums](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1) · [Sparkle signing guidance](https://sparkle-project.org/documentation/#3-segue-for-security-concerns)

```sh
# Run from the Tact repository root.
mkdir -p build/release-tools
curl -fL https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz \
  -o build/release-tools/Sparkle-2.10.1.tar.xz
printf '%s\n' '1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27  build/release-tools/Sparkle-2.10.1.tar.xz' \
  | shasum -a 256 -c - \
  && tar -xf build/release-tools/Sparkle-2.10.1.tar.xz -C build/release-tools ./bin
export TACT_SPARKLE_BIN="$PWD/build/release-tools/bin"
"$TACT_SPARKLE_BIN/generate_keys" --account tact
```

Choose a permanent HTTPS directory you control for both the `appcast.xml` feed and the DMGs. Set these two variables each time you open a fresh Terminal for a release:

```sh
export TACT_SIGNING_IDENTITY='Developer ID Application: Your Name (YOURTEAMID)'
export TACT_UPDATE_BASE_URL='https://downloads.example.com/tact/'
```

### 4. Build, verify, and upload

From the repo, run:

```sh
./scripts/release.sh 0.1.0 1 stable
```

Use a higher build number for every later release, including beta releases. Pass `beta` as the last argument to mark an update for beta subscribers. Users opt into beta updates from **Tact → Settings → General → Update channel**. **Settings → About → Check for Updates…** checks manually.

The script embeds the feed URL and Sparkle public key in the app, signs the nested code and app with Hardened Runtime, notarizes and staples the app and the DMG, and adds an EdDSA-signed DMG enclosure to the appcast. The output is in `build/releases/feed/`. Upload the new DMG first, then the updated `appcast.xml`. Keep older referenced downloads available. If you release from another Mac, restore the existing appcast and its archives into that directory before building the next release. [Apple notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/) · [Sparkle publishing guide](https://sparkle-project.org/documentation/publishing/)

For an update test, install a lower build from Applications, verify it launches normally, publish a higher build to a test feed, and select **Check for Updates…**. Test Stable and Beta with an actual beta item before promoting the feed.

### Local preview DMG

After a development build, run `./scripts/package-dmg.sh --local build/Debug/Tact.app build/Tact-local.dmg`. The local preview uses your development signature. Public distribution uses the Developer ID and notarization workflow above.

If the local image contains `Tact.zip`, drag the ZIP to Downloads, double-click it to unpack, then move the unpacked app to Applications. The ZIP preserves the app’s signature on preview images built without Disk Arbitration.
