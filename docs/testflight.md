# Zadur mobile on TestFlight

How Zadur mobile gets to testers. The repository has what the app itself needs:
- the privacy manifest
- the licences under *Über Zadur › Lizenzen*
- a script that builds, signs and uploads

What's left happens once in App Store Connect, and then for each build.

As of 2026-12-14. Nothing has been uploaded yet.

## In the repository

| What | Where |
|---|---|
| Privacy manifest: Zadur collects nothing and tracks no one. It gives Apple a reason for three system functions: the app's settings (UserDefaults), the files' dates (libgit2) and elapsed time (libgit2). | `ZadurMobile/Resources/PrivacyInfo.xcprivacy` |
| Licences: Zadur's own (GPL-3.0-or-later) and those of everything built in. That is the editor's packages, Yams with libYAML, and libgit2. The app shows them under *Über Zadur › Lizenzen*. After changing a dependency, run `scripts/third-party-notices.sh`. | `LICENSE`, `THIRD-PARTY-NOTICES.md` |
| Version and build: *Über Zadur* shows both, for example `1.1.0 (20261214.153200)`, so testers can say which build they mean. | `ZadurMobile/Sources/AboutViews.swift` |
| Build, sign, upload. | `scripts/upload-testflight.sh` |

## Once, in App Store Connect

1. **The app's identifier** is `io.github.booneynoobington.zadur.mobile`. Xcode registered it with your team when `scripts/run-on-iphone.sh` first signed the app. If App Store Connect doesn't offer it, add it under Certificates, Identifiers & Profiles › Identifiers. **It can't change once the app's record exists,** and updates later go only to the same identifier. If you want another one, change `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` first.
2. **Apps › + › New App:**
   - Platform iOS.
   - Primary language German.
   - The identifier above.
   - Any SKU, for example `zadur-mobile`.
   - The name must be unique on the whole App Store. If "Zadur" is taken, something like "Zadur – Schreiben" works. The name under the icon stays "Zadur" either way.
3. **Support and privacy pages:** [support.md](support.md) and [privacy.md](privacy.md), in German. App Store Connect asks for a support address and a privacy policy address.
   - **Fill in first:** your contact address in both, and in privacy.md who is responsible. German privacy law expects a name and an address there.
   - **Their addresses:** once they're pushed to the public repository, `https://github.com/BooneyNoobington/stet/blob/main/docs/support.md` and `…/docs/privacy.md`.
4. **TestFlight › Test Information:**
   - the description for testers (draft below)
   - a feedback e-mail
   - the privacy policy's address (and, under App Information, the support address)
   - under Beta App Review: your contact details and the notes for the reviewers (draft below)
   - No sign-in is needed, because the app works without an account or server.
5. **Groups:**
   - **Internal testers** must be members of your App Store Connect team. They get each build without review, which suits you and perhaps one helper.
   - **External testers** are everyone else, the writers' club for instance. You invite them by e-mail or with a public link. Apple reviews the first build for them, which usually takes about a day.

## Each build

1. **Commit.** The script warns about uncommitted changes. `build/TestFlight/uploads.log` notes which commit each build came from.
2. **Build and upload:**
   ```bash
   scripts/upload-testflight.sh
   ```
   - **Build number:** the script gives the build the time in UTC as its number (`20261214.153200`), so each upload is higher than the last. The version (`1.1.0`) comes from `project.yml`.
   - **Signing:** it uses your login keychain and Xcode's account, so it runs on your Mac, like `scripts/run-on-iphone.sh`.
   - **API key:** with an App Store Connect API key, set `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID`.
   - **Without uploading:** `--export-only` only builds and signs, leaving an `.ipa` in `build/TestFlight/<build>/`.
3. **Wait for processing.** It takes about 10–30 minutes. Apple sends an e-mail, and the build appears under TestFlight.
4. **Encryption:** until the app answers the question itself, App Store Connect marks each build "Missing Compliance" and asks it. See [Encryption](#encryption).
5. **What to Test:** a line or two on what's new.
6. **Hand it out:** add the build to a group. External groups get it after the review. Later builds of the same version usually pass faster.

Builds expire after 90 days, so upload a new one before then.

## Encryption

App Store Connect asks whether the app uses encryption and of what kind. The answer is a declaration you make, so the repository doesn't answer it for you. The facts:

- **HTTPS** goes through Apple's own encryption (SecureTransport). It is the app's only encryption.
- **No SSH** since 2026-12-17: libgit2 is built without libssh2 and Mbed TLS, which would have brought encryption with standard algorithms *in addition to* Apple's (scripts/build-libgit2-ios.sh). In App Store Connect's terms, that kind needs the French encryption declaration for the App Store in France; encryption limited to Apple's operating system needs no documents.
- **Signatures** (since 2026-12-18) are made with Apple's CryptoKit and checked with it and Apple's Security framework. They show who made a version and encrypt nothing.
- **Nothing proprietary.** libgit2's own SHA-1 and SHA-256 compute object names; they don't encrypt.
- **What it's for:** protecting the writer's books on the way to the writer's own server.

App Store Connect's questions follow from those answers. Apple's page "Complying with encryption export regulations" explains what each answer means. Once you know your answer, the key `ITSAppUsesNonExemptEncryption` can go into the app's Info.plist, with `ITSEncryptionExportComplianceCode` if Apple gives you one. Later builds then skip the question.

## Licences and the GPL

- **Third-party licences:** all components built in allow distribution through TestFlight and the App Store. They are under MIT, BSD and GPL-2.0 with the linking exception. Their notices ship with the app under *Lizenzen*.
- **Zadur's own licence:** Zadur is GPL-3.0-or-later. As its sole copyright holder you may distribute it through Apple.
- **One open point** from [mobile-spike.md](mobile-spike.md#licences): libgit2's merge code (`deps/xdiff`, from git) carries LGPL-2.1 headers, and libgit2's `COPYING` doesn't say whether its linking exception covers them. Other App Store apps ship libgit2. It's worth a look before a public release, less so for a test with your club.
- **Outside contributions:** GPL code from other people is a different matter. By the Free Software Foundation's reading, the App Store's terms add restrictions the GPL forbids. So before accepting code from others, get their consent to App Store distribution, for example in a short contributor agreement.

## Drafts

### Description for testers

> Zadur ist ein Schreibprogramm für Romane und Erzählungen. Jede Version, die du sicherst, bleibt im Buch erhalten, auch ohne Server. Mit einem eigenen git-Server (etwa Gitea) gleichst du deine Bücher mit dem Mac und mit anderen ab.
>
> Diese Testversion kann Szenen schreiben und ordnen, Figuren und Orte im Wiki festhalten, Kommentare setzen und die Rechtschreibung prüfen. Nimm für den Anfang bitte eine Kopie deines Textes.
>
> Deine Bücher findest du in der App „Dateien“ unter „Auf meinem iPhone › Zadur“. Ein Buch ohne Server gibt es nur auf diesem Gerät. Löschst du die App, ist es weg.

### Notes for Apple's reviewers

> No account is needed. Tap "Neues Buch …", enter a title and a name, and write. "Version sichern" saves a version, and "Verlauf" shows the history. Syncing is optional: it needs the writer's own git server (HTTPS), and the app works fully without one.

### Privacy policy and support

They are pages of their own: [privacy.md](privacy.md) and [support.md](support.md).
