---
layout: page
title: TestFlight builds
permalink: /testflight.html
---
<!-- This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/. -->

How the official builds get to TestFlight. This is for the maintainer; forks use their own team and key.

## How it works

The **TestFlight** workflow (`.github/workflows/testflight.yml`) is started by hand from the Actions tab. It runs only from `main` and only on the project's own Mac. It:

1. builds a Release archive with the build number `100 + run number`, so each upload is higher than the last. It archives unsigned, so no development certificate or profile is needed on the Mac;
2. puts the app's entitlements (`Queuecumber/Queuecumber.entitlements`: CarPlay audio, later iCloud) back with an ad-hoc signature, since an unsigned archive carries none;
3. exports it locally with Xcode's cloud signing, using an App Store Connect API key, and checks (`ci/check-entitlements.sh`) that the signed app has every entitlement and its profile allows each one. A capability missing from the App ID stops the run here, before anything is uploaded;
4. signs it again and uploads it to App Store Connect (`ci/ExportOptions.plist`).

Builds are marked **internal testing only**: they can go to the team's own testers, never to external testers or the App Store. Remove `testFlightInternalTestingOnly` from the export options for the first public beta.

## One-time setup

1. **API key.** In App Store Connect: *Users and Access › Integrations › App Store Connect API › Team Keys*, generate a key named `Queuecumber CI` with the **Admin** role. (xcodebuild's cloud signing only works with Admin keys.) Download the `.p8` file (it can only be downloaded once) and note the **Key ID** and the **Issuer ID** above the list.
2. **Environment.** In the GitHub repository: *Settings › Environments › New environment* `testflight`. Under *Deployment branches and tags*, allow only `main`. Optionally add yourself as a required reviewer, so every upload waits for a click.
3. **Secrets** in that environment (not repository secrets, so no other workflow can read them):
   - `ASC_KEY_ID`: the Key ID;
   - `ASC_ISSUER_ID`: the Issuer ID;
   - `ASC_KEY_P8`: the whole contents of the `.p8` file, including the `BEGIN`/`END` lines.
4. **Capabilities.** Every entitlement in `Queuecumber/Queuecumber.entitlements` must be enabled on the App ID `dk.queuecumber.app` (*Certificates, Identifiers & Profiles › Identifiers*). CarPlay audio is a managed capability: Apple has to grant it to the account first, then it can be switched on there.
5. **Internal testers.** In App Store Connect › the app › *TestFlight › Internal Testing*, create a group (e.g. `Team`), add yourself, and turn on *Automatic distribution* so new builds arrive without a click.

## Uploading a build

*Actions › TestFlight › Run workflow* on `main`. Optionally write what to test. After the run, App Store Connect takes 10–30 minutes to process the build; then it appears in the TestFlight app.

Export compliance is answered in the app itself (`ITSAppUsesNonExemptEncryption = NO`: it only uses https), so builds don't stop at that question.

## Signing on the Mac

The runner is a background service, so it can't unlock the login keychain or answer its prompts. The workflow uses a keychain of its own (`ci/signing-keychain.sh`): `~/Library/Keychains/queuecumber-ci.keychain-db`. It is created on the first run, with a random password in `~/.queuecumber-ci/keychain-password` that only the runner's user can read.

Xcode stores the certificates it creates in the default keychain. So while xcodebuild exports, this keychain is made the default; the user's own default and search list are saved to `~/.queuecumber-ci/original-keychains` first and put back straight after. If a run is interrupted before that, the next run puts them back before doing anything else. To put them back by hand, run `ci/signing-keychain.sh restore`. To start over, delete the keychain and the `~/.queuecumber-ci` folder.

## If a run fails
- **"Your account already has an Apple Development signing certificate for this machine, but its private key is not installed"**: an older version of the workflow archived with a development certificate. The archive no longer needs one; it is unsigned. A leftover certificate can be revoked under *Certificates, Identifiers & Profiles › Certificates* if it isn't the one your own Xcode uses.
- **"The provisioning profile doesn't allow com.apple.developer.carplay-audio"**: the capability isn't enabled on the App ID yet (see *Capabilities* above), or the profile was made before it was. Enable it and run again.
- **"User interaction is not allowed"**: a keychain needed a prompt. Check that `ci/signing-keychain.sh use` in the *Upload to TestFlight* step succeeded.

- **"No signing certificate" / "requires an Admin key"**: the key isn't Admin, or the secret is cut short. Re-create it as above.
- **"Cloud signing permission error"**: in *Users and Access*, check the key's role is Admin and that it's a Team key, not an individual key.
- **Build number already used**: re-run the workflow; each run has a new number.

## Texts for TestFlight

Only needed for external testing (internal testers need none). Drafts:

**Beta app description**

> Queuecumber is a podcast player that builds your listening queue for you, on your iPhone, from what you actually listen to. No account, no analytics, no tracking.

**What to test** (first builds)

> Add your shows (paste feed addresses, or import an OPML file), let the queue fill up, and listen as you normally would. Things to watch:
> - Does Up Next put the episodes you'd want first?
> - Do episodes download in the background, on Wi-Fi, and play offline?
> - Lock screen, headphone and car controls.
> - Anything that feels slow, confusing or wrong.

**Feedback email:** t@tommyeriksen.dk
