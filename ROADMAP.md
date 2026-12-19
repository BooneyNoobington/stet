# Zadur roadmap

What comes next for the Mac app and for Zadur mobile (iPad and iPhone). The design and its reasons are in [docs/DESIGN.md](docs/DESIGN.md); the mobile app's state in detail is in [docs/mobile-spike.md](docs/mobile-spike.md).

As of 2026-12-19.

## Where things stand

- **Mac:** Zadur 1.1.0 is released. Versions and snapshots, experiments and milestones, comments and feedback, the wiki and scene facts, export, backups, server sync, signing and timestamps, statistics and the timeline are built. *Sichern unter* came after 1.1.0 (with it, backups that tell a copy from its original), private servers with a certificate of their own, with the same rules as in Zadur mobile, and so did the start screen's shelf of covers, shared with Zadur mobile, and a book's licence, copyright statement and book pages (dedication, motto, foreword, afterword, acknowledgements; Crea §3.3–3.4).
- **Mobile:** works, but isn't released. It runs in the simulator, on one real iPhone and, through TestFlight, on an iPad. A book starts on the device or comes from a git server over HTTPS with a name and token, also from a private server with a self-signed certificate, once the writer has compared its fingerprint (SSH was dropped on 2026-12-17, so that the app's only encryption is Apple's; a book that came over SSH asks for its HTTPS address). You write in the Mac's editor, at the text size iOS is set to, larger or smaller if you like. The library shows the books as covers on a shelf, with a drawn title page where a book has no cover. Versions, snapshots and a scene's history, experiments and milestones, signatures, timestamps and proofs, statistics and the timeline, scenes and chapters with their details (status, summary, facts), the wiki, comments, the feedback inbox (with comments from a returned Word file), the spelling check and the list of every unknown word, find and replace in the whole book, a book's details, licence and book pages, *Sichern unter*, backups and export (Markdown, ePUB, Word, and the PDF as manuscript and as book; all but OpenDocument) all work. It's prepared for TestFlight. A book syncs by itself when it opens and closes, after saving and when the app is left (tried in the simulator only). Syncing merges by the Mac's rules and asks where both sides changed the same passage. The Crea format, the merge rules, the wiki and the comments are the Mac's own code. With export, what the Mac has and the app doesn't is down to SSH, OpenDocument, the wiki's ZIP export and import, importing a folder of Markdown scenes, the window with the branches' graph, and the sample book.

## Now

**Both**
- **Commit the mobile work**, and have GitHub's tests build the iOS app too. libgit2 has to be built there first, so cache it.
- **Use it for real:** a week with a copy of a real chapter on the iPhone and the Mac, over Wi-Fi and mobile data, with a reader commenting. Fix what comes up.
- **Check what Gitea keeps:** whether snapshots and notes (`refs/crea/snapshots/*`, `refs/notes/*`) survive a push to it (DESIGN.md §18).

**Mac**
- **Run the whole-book self-test** once more. Its check `rightClickOnSelection` failed because it clicked beside the selected word (the app was right); it clicks on the word since 2026-12-19, but hasn't run since. (`wikiAppearances` failed too until 2026-12-18 and passes since, without a fix aimed at it.)
- **Release 1.2.0:** the version is set and the notes are in `docs/releases/1.2.0.md`. Release 1.1.0 lacks `appcast.xml`, so installed copies find no update until 1.2.0 is out; `scripts/publish-release.sh` makes sure no release goes out like that again (docs/RELEASING.md).

**Mobile**
- **Watch the cursor after a tap:** once, on the simulated iPhone (2026-12-18), a tap at the end of a scene brought up the keyboard but left the cursor at the start. Four attempts to repeat it failed.
- **Sample books for the first start:** a few short texts that may ship with the app (being gathered, with their licence and credits, and covers if there are any). They're copied into the library on the first start as ordinary books with a first version; a button in *Einstellungen* brings them back.
- **TestFlight:** the app has what Apple requires, and `scripts/upload-testflight.sh` uploads ([docs/testflight.md](docs/testflight.md)). The app's record and the support address are set. Left: the encryption answer, then a first build for yourself; then the privacy address and an external group for the writers' club.

## Next

**Mobile**
- **A wiki entry's facts on a tapped name** (the Mac's card opens only for a trackpad or mouse) and `[[links]]` between entries.

**Both**
- **Split ZadurCore**, continued: the portable part is ZadurKit since 2026-12-17, and both apps use it, with one version message and, behind the `GitEngine` interface (the git program on the Mac, libgit2 on the device), one way of keeping snapshots and listing a scene's history, the same statistics and timeline (the views too), the same experiments and milestones, and since 2026-12-18 the same timestamps, signature checks and proofs, search, list of unknown words, rules for copies and backups, feedback inbox, and list of known servers. That was the planned order (DESIGN.md §16); more moves over when the device needs it.
- **An English user interface.**

**Mac**
- **Homebrew cask**, after the first notarized release (docs/RELEASING.md).
- **Suggested edits** (`{++ ++}`, `{-- --}`), so a reader can propose wording, not just comment on it.

## Later

- **Export without Pandoc and Typst on the Mac too:** Zadur mobile's own export is in ZadurKit (DESIGN.md §11). If it proves itself, the Mac needs no download for PDF, ePUB and Word any more.
- **Mobile:** SSH again, if wanted, over Apple's SwiftNIO SSH (CryptoKit) as a libgit2 transport rather than libssh2: Ed25519 keys and a key in the Secure Enclave, and still no encryption but Apple's.
- **Mac:** the wiki as a glossary appendix, version summaries by a local language model.
- **Placeholder covers from the blurb:** Apple's Image Playground could draw a cover from what a book is about, on devices with Apple Intelligence (iPhone, iPad and Mac). The manifest has no blurb yet; one would be a new field in the Crea format, and the ePUB's description could use it too.
- **HTTPS on the device:** libgit2 uses Apple's SecureTransport, which Apple deprecated. Check libgit2 2.0; if it drops SecureTransport, a libgit2 transport on `URLSession` keeps the encryption Apple's (mbedTLS would bring back the French declaration).

## To decide

- **App Store or only TestFlight** for Zadur mobile: a public app, or one for the writers' club.
- Mainland China needs an ICP filing for a public release of Zadur mobile. (SSH or only HTTPS was decided on 2026-12-17: only HTTPS, so France needs no encryption declaration.)
- **Comment identity:** whether `@Name:` is enough, or comments need IDs to link feedback (DESIGN.md §18).
- The other open questions are in DESIGN.md §18 and the open questions in docs/mobile-spike.md.
