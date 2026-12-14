# Zadur roadmap

What comes next for the Mac app and for Zadur mobile (iPad and iPhone). The design and its reasons are in [docs/DESIGN.md](docs/DESIGN.md); the mobile app's state in detail is in [docs/mobile-spike.md](docs/mobile-spike.md).

As of 2026-12-14.

## Where things stand

- **Mac:** Zadur 1.1.0 is released. Versions and snapshots, experiments and milestones, comments and feedback, the wiki and scene facts, export, backups, server sync, signing and timestamps, statistics and the timeline are built. *Sichern unter* came after 1.1.0.
- **Mobile:** works, but isn't released. It runs in the simulator and on one real iPhone. A book starts on the device or comes from a git server, over SSH with a key or over HTTPS with a name and token. You write in the Mac's editor, at the text size iOS is set to, larger or smaller if you like. Versions, snapshots and a scene's history, scenes and chapters with their details (status, summary, facts), the wiki, comments and the spelling check all work. It's prepared for TestFlight. Syncing merges by the Mac's rules and asks where both sides changed the same passage. The Crea format, the merge rules, the wiki and the comments are the Mac's own code.

## Now

**Both**
- **Commit the mobile work**, and have GitHub's tests build the iOS app too. libgit2 has to be built there first, so cache it.
- **Use it for real:** a week with a copy of a real chapter on the iPhone and the Mac, over Wi-Fi and mobile data, with a reader commenting. Fix what comes up.
- **Check what Gitea keeps:** whether snapshots and notes (`refs/crea/snapshots/*`, `refs/notes/*`) survive a push to it (DESIGN.md §18).

**Mac**
- **Fix the two failing self-test checks**, `wikiAppearances` and `rightClickOnSelection`, in the whole-book self-test. They fail on the last commit too.
- **Release 1.2:** *Sichern unter*, the two merge fixes, readers' names on their comments, and the mark for one's own book.

**Mobile**
- **What writers miss first:** find in the book, and the list of every unknown word in the book (the Mac's *Rechtschreibung prüfen …*).
- **TestFlight:** the app has what Apple requires, and `scripts/upload-testflight.sh` uploads ([docs/testflight.md](docs/testflight.md)). The app's record and the support address are set. Left: the encryption answer, then a first build for yourself; then the privacy address and an external group for the writers' club.

## Next

**Mobile**
- **Experiments and milestones** on the device. Branching is what sets Zadur apart, and the merge rules are already shared.
- **The timeline and the book's own details** (title, authors, which fields scenes have), plus a wiki entry's facts on a tapped name (the Mac's card opens only for a trackpad or mouse) and `[[links]]` between entries.
- **Syncing by itself**, when a book opens or closes, and finishing a sync when the app is left.

**Both**
- **Split ZadurCore** into a portable package (Crea format, scenes, manifest, wiki, comments, merging, statistics) and a git engine behind a small interface: the git program on the Mac, libgit2 on the device. Today the phone compiles eight core files by path.
- **An English user interface.**

**Mac**
- **Homebrew cask**, after the first notarized release (docs/RELEASING.md).
- **Suggested edits** (`{++ ++}`, `{-- --}`), so a reader can propose wording, not just comment on it.

## Later

- **Mobile:** signing (sshsig with CryptoKit), timestamps, export, the feedback inbox (its Word import needs Pandoc), an SSH key in the Secure Enclave, Ed25519 keys.
- **Mac:** the wiki as a glossary appendix, version summaries by a local language model.
- **HTTPS on the device:** libgit2 uses Apple's SecureTransport, which Apple deprecated. Check libgit2 2.0; otherwise use mbedTLS with a CA bundle, or a transport on `URLSession`.

## To decide

- **App Store or only TestFlight** for Zadur mobile: a public app, or one for the writers' club.
- **Comment identity:** whether `@Name:` is enough, or comments need IDs to link feedback (DESIGN.md §18).
- The other open questions are in DESIGN.md §18 and the open questions in docs/mobile-spike.md.
