# Mobile spike: Zadur on iPad and iPhone with libgit2

**Question:** can an iPad/iPhone app (working title "Zadur mobile") work on a Crea book the way the Mac does? That means a full git working copy on the device, synced with any git server, with no server-side API.

**Status (2026-12-07):** yes, in the simulator. The spike clones a book, shows its table of contents, edits a scene, and saves a version in the Mac's format (subject and `Crea-` trailers). It sends that version to the server and brings in versions made on the Mac, by fast-forward or by a merge. This works over SSH, smart HTTP, `git://` and a file path. ZadurCore on the Mac reads the iPad's versions like its own. Not tested: a real device and HTTPS/TLS.

**Update (2026-12-11):** prepared for a test on a real iPhone, see [On a real iPhone](#on-a-real-iphone). Loading a book never replaces one on the device any more, versions carry the writer's name and e-mail, and the app works in the iPhone's layout (tried on a simulated iPhone 17). The app now merges as the Mac does and asks the writer where both sides changed the same passage, see [Merging](#merging).

**Update (2026-12-12):** a book no longer needs a server. *Neues Buch* starts one on the device, made like the Mac's (the recipe is shared, `Manifest.newBook`), with versions and history from the start. A server can be added later, see [Starting without a server](#starting-without-a-server). Scenes and chapters can now be added, renamed, moved and deleted on the device, see [Scenes and chapters](#scenes-and-chapters). The device writes in the Mac's editor, see [The editor](#the-editor). A server can also be reached over HTTPS with a name and a password or access token instead of an SSH key, see [Name and token (HTTPS)](#name-and-token-https).

**Update (2026-12-13):** the device keeps snapshots of unsaved work as the Mac does, and the Verlauf shows the open scene's versions and snapshots, compares them with the text now and brings one back, see [Snapshots and a scene's history](#snapshots-and-a-scenes-history).

**Update (2026-12-13, later):** the wiki is on the device: figures, places, terms and notes, read and edited with the Mac's own code, names underlined in the text, see [Wiki and notes](#wiki-and-notes).

**Update (2026-12-13, evening):** comments and TODOs: the Mac's list of them on the device, and in someone else's book the reader's comments carry the reader's name, see [Comments and TODOs](#comments-and-todos).

**Update (2026-12-13, night):** a scene's details (title, status, summary, facts) and a chapter's and part's facts, as in the Mac's Inspector ▸ Details, and the status as a dot in the contents, see [Scene and chapter details](#scene-and-chapter-details). The app icon comes from the icon kit: the plain z, while the Mac keeps the z with the period (since 2026-12-14; at first it was a choice in the library).

**Update (2026-12-13, late night):** spelling: unknown words are marked as on the Mac, with iOS's dictionaries and the Mac's rules, and suggestions appear above the keyboard, see [Spelling](#spelling).

**Update (2026-12-14):** prepared for TestFlight: Apple's privacy manifest, *Über Zadur* with the version and the licences, and `scripts/upload-testflight.sh`. What's left happens in App Store Connect, see [docs/testflight.md](testflight.md).

**Update (2026-12-17, later):** statistics and the timeline, the Mac's own views: words per day and week, the series, the book's growth, chapters, a daily and a book goal; the story's time scene by scene, flashbacks marked, a tap opens the scene. See [Statistics and the timeline](#statistics-and-the-timeline).

**Update (2026-12-17, evening):** experiments and milestones, as the Mac has them: start, switch, shelve and bring back an experiment, adopt all of it (deciding where both changed the same passage) or only some scenes, set milestones, and sync both with the server. See [Experiments and milestones](#experiments-and-milestones).

**Update (2026-12-17):** HTTPS only, no SSH. libgit2 is built without libssh2 and Mbed TLS, so the app's only encryption is Apple's. An App Store release then needs no export documents, in France too (see [testflight.md](testflight.md#encryption)). A book that came over SSH asks for its HTTPS address at the next *Abgleichen*; touching and holding *Abgleichen* changes a book's server address at any time. The device's SSH key is removed from its keychain. See [Name and token (HTTPS)](#name-and-token-https).

**Update (2026-12-18):** signatures and timestamps: versions and milestones signed with the device's own key, trusted timestamps, and proofs anyone can check, see [Signatures and timestamps](#signatures-and-timestamps).

**Update (2026-12-18, later):** what writers miss first: the book's details, licence and book pages, find and replace in the whole book, the list of every unknown word, *Sichern unter* and backups, see [The book's details and pages](#the-books-details-and-pages), [Find and replace](#find-and-replace), [Spelling](#spelling) and [Copies and backups](#copies-and-backups).

**Update (2026-12-18, evening):** the feedback inbox, with comments from a returned Word file, see [Feedback](#feedback).

**Update (2026-12-18, late):** syncing by itself, when a book opens and closes, after saving, and when the app is left, see [Syncing by itself](#syncing-by-itself). Later that day: servers with a certificate of their own, which the writer agrees to once, see [Certificates of private servers](#certificates-of-private-servers).

This began as a spike and isn't released yet. What comes next is in [ROADMAP.md](../ROADMAP.md).

## Run it

Build libgit2 for iOS once (it needs `brew install cmake`; it downloads libgit2, checked by SHA-256, and takes under a minute):

```bash
scripts/build-libgit2-ios.sh
```

Then build the scheme **ZadurMobile** from `Zadur.xcodeproj` for the simulator "iPad Air 11-inch (M4)". `scripts/build.sh` still builds only the Mac app; the new target doesn't change it.

Throwaway test servers on this Mac, all on 127.0.0.1 (the simulator reaches the Mac's `localhost`). The book tool uses ZadurCore, so the books are made by the Mac's own code:

```bash
swift build --package-path ZadurMobile/TestServer/BookMaker
```

```bash
ZadurMobile/TestServer/BookMaker/.build/debug/BookMaker sample /tmp/zm/work/sample.crea
```

```bash
git clone --bare /tmp/zm/work/sample.crea /tmp/zm/repos/sample.crea && git -C /tmp/zm/repos/sample.crea config http.receivepack true
```

```bash
ZadurMobile/TestServer/start-servers.sh /tmp/zm/repos
```

The servers are `git://localhost:9418/<name>` and `http://localhost:8080/<name>`, and, once `ZadurMobile/TestServer/make-certificate.sh /tmp/zm/tls` has made a certificate, `https://localhost:8443/<name>` with a login like Gitea's (name `schreiber`, token `test-token-123`). The certificate's authority must be trusted in the simulator (`xcrun simctl keychain booted add-root-cert /tmp/zm/tls/authority.pem`); its private key is deleted right after, so it can't vouch for anything else.

Timed runs: a fresh clone, opening, an edit, a version and a push, per address. The results go to the app's `Documents/spike-results.json`:

```bash
ZadurMobile/TestServer/measure.sh booted 5 git://localhost:9418/large.crea
```

`BookMaker large <dir> 200000 40` makes the *large* book below and `BookMaker large <dir> 200000 300 20000` the *heavy* one (9 s and 54 s on the Mac); clone them bare, set `http.receivepack`, and `git gc`. `BookMaker log <dir>` shows versions as the Mac sees them. `BookMaker edit <dir> <text> [scene]` saves and pushes a change from the Mac side.

## On a real iPhone

Needed once:

- Xcode signed in with your Apple account (Xcode › Settings › Accounts).
- Your developer team's ID in `ZadurMobile/Signing.local.xcconfig` (not in git): `DEVELOPMENT_TEAM = ABCDE12345`.
- On the iPhone, Developer Mode: Settings › Privacy & Security › Developer Mode.

Then, with the iPhone on the cable or in the same Wi-Fi:

```bash
scripts/run-on-iphone.sh
```

It builds the app, installs it on the one iPhone paired with this Mac that has Developer Mode on, and starts it (`scripts/run-on-iphone.sh "iPad Air"` picks another device by name or model). The first time, signing registers the device and the app's identifier in your developer account.

Use a throwaway copy of a book, not the manuscript: what `BookMaker sample <dir>` makes, or any Crea book, in a new private repository on the server. Then, in the app, tap *Buch vom Server laden …*:

1. Make an access token on the server that may write to repositories (Gitea: Settings › Applications).
2. Enter the repository's `https://` address, your name and the token, and tap *Laden*. If the server is in the home network, iOS asks first whether Zadur may reach devices there; allow it, and load again if the first try failed meanwhile.
3. Say who writes (the suggestion comes from the book's last version).
4. Change a scene, *Abgleichen*, and look at the version on the Mac. Then the other way round.
5. *Verlauf* lists how long each step took, for real network numbers.

Good to know:

- **Both sides changed the same passage:** *Abgleichen* asks, passage by passage, what should stay (see [Merging](#merging)). *Später* puts it off; until it's decided, the phone's new versions stay on the phone.
- **Deleting a book** (swipe left in the list) says first what isn't on the server yet, or, for a book without a server, that its whole history goes with it.
- Text is written to disk when you leave the app, and what's new goes to the server; iOS gives it a little time for that.

## The library: books on a shelf

The books on the device stand on shelves, as covers: the book's own cover (`assets/cover.jpg` or `.png`, as on the Mac), or else the title page that Finder shows for such a book on the Mac (`ZadurArtwork.drawTitlePage`, drawn again in SwiftUI: the title in the serif, the author in italics, the oxblood cursor). Its paper takes one of six quiet tints from the title (an FNV-1a hash, so a book has the same colour on every device), so a row of new books isn't a row of the same blank. A faint shadow along the left edge hints at the spine, the covers stand on a hairline with a soft shadow, and the title and author (or "Nur auf diesem iPad") are underneath. Three in a row on an iPhone, four on an iPad upright, six across; sorted by title (`LibraryViews.swift`). The shelf, the covers and the title pages are the views of the Mac's start screen too (`Zadur/Sources/Bookshelf.swift`). A cover keeps its own shape within limits, so books of different heights can stand side by side; beyond them it's cut to fit.

Each cover is read for its place on that screen (`CoverImages`): with as many pixels as the place has across and down, so it's sharp at the iPhone's 3 pixels to the point and the iPad's 2, and read again when the place changes (turning the iPad). The first TestFlight build with the shelf took the place's width times 3 for the picture's long side, so a book-shaped cover was enlarged 1.5 times on an iPhone, and a landscape picture, cut to fit, up to 1.5 times on an iPad; it looked pixelated (seen on a real iPad and iPhone, 2026-12-17). `CoverTests` checks the sizes; on the simulators, a cover with small text was soft before and is sharp now.

- **Long-press a book:** *Öffnen*; *Titelbild › Aus Fotos …*, *Aus Dateien …*, *Entfernen*; *Löschen …*. The cover is written by the Mac's own code (`CoverFile`, split from `Cover.swift`): HEIC from Photos becomes JPEG, JPEG and PNG stay as they are, and a photo's location is taken out. It goes into the book's next version, as *Struktur geändert*, as on the Mac.
- **Under the shelves** a quiet line says what a long press does. **The last two places on the shelf** are *Neues Buch* and *Vom Server laden*. Who writes, *Rechtschreibung*, *Textgröße im Buch*, *Über Zadur* and the Protokoll moved into *Einstellungen*, behind the gear.
- **Tried** on the simulated iPad (upright and across) and iPhone, light and dark: a HEIC picture from Photos, a PNG from Files, removing the cover, saving the version; the cover tests check that a location doesn't make it into the book.

## Starting without a server

The library ends with *Neues Buch* and *Vom Server laden …*. A new book asks for a title (and who writes, if the app doesn't know yet) and opens its first scene. It is a whole Crea book with git history: *Version sichern* and *Verlauf* work as with any other. It lives in the app's container like every book; until it has a server, the only other copy is the device's backup. The library and the word count say "nur auf diesem iPhone" (or iPad).

For such a book the sync button is *Mit Server verbinden*. It asks for the address of an **empty** repository (in Gitea: a new one without README), saves what isn't saved yet, and sends the whole history. From then on *Abgleichen* syncs it like a book loaded from the server. A server that already holds something else is refused, and so is one that can't be reached; either way the book stays as it was, without a server. The Mac reads such a book from the server like its own (checked with ZadurCore's `Git.log` on a clone).

## Name and token (HTTPS)

Since 2026-12-17 this is the only way to a server besides `http://` and `git://` in the home network: SSH is gone, see the update at the top. For the writers' club an SSH key was a hurdle anyway: copy it from the phone, find the right page in Gitea, paste it there. An `https://` address works with a name and a password, or better an access token (Gitea: Settings › Applications, with write access to repositories; a password doesn't work once two-factor login is on).

- **The server sheet** shows what the address needs: name and password/token for `https://` (and `http://`, with a warning that it goes unencrypted). For an SSH address (`ssh://` or `git@server:…`) it says that SSH doesn't work on the device and offers the same address with `https://`. A login is kept in the app's keychain (an internet password per scheme, host and port, as git's credential helpers keep them) once the server has taken it, and filled in again for every book on that server.
- **When the server says no:** without a login, or with one it refuses (a revoked or expired token), *Abgleichen* opens a login sheet with the name filled in; *Anmelden und abgleichen* tries again and keeps the new login if it works. A refused password isn't tried again: libgit2 asks a second time, and the app answers that the server refused it.
- **Plain messages** instead of git's: "will eine Anmeldung", "hat die Anmeldung abgelehnt", "erlaubt das diesem Konto nicht" (403: no write access), "kein Repository unter dieser Adresse" (404).
- **Certificates** are checked by SecureTransport against the device's trust store, as Safari does. A server with a certificate from a public authority (Let's Encrypt behind a reverse proxy, as Gitea is usually run) needs nothing. For any other, the writer decides, see [Certificates of private servers](#certificates-of-private-servers).
- **A new address for the server:** touch and hold *Abgleichen* › *Serveradresse ändern …*, and a book that came over SSH gets the sheet at its next *Abgleichen*, with the same address over `https://` suggested. The app first fetches from the new address into `refs/zadur/peek/*`, keeps the address only if the book's history meets what's there (`MobileBook.changeServer`), deletes the look either way, and then syncs. Tried in the simulator with a book whose address was set to `ssh://` and the HTTP test server.
- **iOS's Passwords app** isn't offered the token: the field is marked as a one-time code, the usual way to keep iOS from asking to save a password that the app keeps itself.
- Tried in the simulator against the HTTPS test server: untrusted certificate, no login, wrong token (refused after one try), right token (loaded, kept); sync with the kept login (fetch and push); a token changed on the server (login sheet, new token, sent); a new book connected to an empty repository over HTTPS with the kept login. Not tried against a real Gitea or on a device.

## Certificates of private servers

Most private servers come with a certificate they made out themselves, and the device can't tell whose it is. Until 2026-12-18 such a server couldn't be reached, short of installing the certificate as a profile. Now Zadur asks, once (`ServerCertificate.swift` in ZadurKit, `CertificateViews.swift`). The Mac has the same rules and words since later that day, with git instead of libgit2 (docs/DESIGN.md §13):

- **The sheet *Zertifikat prüfen*** opens when *Laden*, *Verbinden* or *Abgleichen* meets a certificate the device doesn't trust. It shows the SHA-256 fingerprint as openssl, browsers and the Mac's keychain show it, how to get the right one to compare, who made the certificate out and for which names, and in orange what doesn't fit: expired, not valid yet, for another name. *Diesem Zertifikat vertrauen* keeps it and goes on with what was asked for.
- **Nothing goes to the server before that.** libgit2 asks about the certificate right after the TLS handshake, before the first request. Refused, the server gets neither the login nor any text.
- **What's agreed to counts for that server only**, host and port, for every book on it. It's the certificate that counts then, not its date or the names in it: at home, servers are often reached by an IP address, and their certificates run out unnoticed.
- **Renewed with the same key:** no question. Whoever answers with it holds the key, so it's the same server.
- **Another certificate later on:** the sheet warns, and shows the old fingerprint as well.
- **A server the device trusted by itself until now** (a public certificate, or an authority installed as a profile) that suddenly shows one it doesn't: a warning of its own, rather than the friendly words for a private server. The usual reason is the sign-in page of a hotel's Wi-Fi. For this the device remembers which servers it trusted by itself.
- **Syncing by itself never asks.** The line below the contents says *Zertifikat prüfen*; a tap opens the sheet. With *Abbrechen* everything stays as it was, and the line goes on reminding.
- ***Einstellungen › Server › Zertifikate*** lists what was agreed to, and takes it back.

**An authority of one's own** (Caddy's `tls internal`, step-ca) makes out certificates for a short time, some for twelve hours, each with a new key. Agreeing to each would teach the writer to agree to anything. libgit2 hands over only the server's own certificate, not the authority's, so Zadur can't offer to trust that. The sheet suggests installing the authority's root certificate as a profile instead, as before; then the device trusts the server by itself.

`CertificateTests` runs against a TLS server inside the test, with certificates made for it: what's sent before and after agreeing (nothing, then the login), renewed and changed certificates, expired and misnamed ones, and the open book. `ServerCertificateTests` (ZadurCore) compares the reading with openssl's, also with damaged certificates. To try it by hand: `make-certificate.sh --self-signed <folder>`, then `start-servers.sh`.

## Syncing by itself

Since 2026-12-18 the device syncs without being asked, by the Mac's rules (DESIGN.md §13; `QuietSync.swift`):

- **When a book opens**, and when you come back to the app (or the network does, after the server couldn't be reached): fetch, bring in what the server has, send what's new here. Not again within a minute.
- **After a version is saved**, and after a milestone, an experiment started, shelved or brought back, or a timestamp: send, and only look whether the server has something new.
- **When the book is closed or the app is left:** send, including the snapshot of what isn't in a version yet. `beginBackgroundTask` asks iOS for the time; when that runs out, the sync is ended and done the next time.
- **If there's nothing to send**, the server isn't asked. That includes the snapshot: the server lists its refs with their commits.

**Nothing happens that the writer would have to know about.** No version is saved and nothing is merged by itself. New versions come in only if the main version (or the open experiment) is simply behind, everything written is in a version, and no sheet is open. Otherwise they wait, and a line below the contents says what there is to do: *Neues vom Server holen*, *Mit dem Server zusammenführen*, *Beim Server anmelden*, *Zertifikat prüfen*, *Nicht alles abgeglichen*. A tap on it is *Abgleichen*, whose symbol changes too (on iPhone the line isn't in view while writing). Beside the word count stands "abgeglichen um 14:02" or "Server nicht erreichbar"; touching and holding *Abgleichen* shows the reason. No sync by itself opens a login, a question or a message, except to say how many versions came in.

**It never holds up the writing.** The server is talked to on a queue and a repository handle of their own (`MobileBook.look`, `sendBeside`), so a version can be saved while a server doesn't answer. libgit2 waited 75 seconds for a server that isn't there, and without end for one that stops answering. Now it's 10 and 60 seconds, for *Abgleichen* too (`LibGit2.setTimeouts`; Swift can't call libgit2's option function, hence the small bridging header). Only bringing in locks the files, for a moment: the cursor leaves the text, the editor is asked once more for what was typed, and only then the files change. What the writer starts in that moment waits for it. *Abgleichen*, a new server address and copying the book end a sync that's going on by itself first; a backup waits for it.

**Only servers this device knows.** A book from someone else (a restored backup, say) may name a server of theirs, and syncing by itself would send the text there. So the device keeps the Mac's list of servers the writer has set up or agreed to (`ServerTrust`, now in ZadurKit). Loading from a server or connecting to one puts it on the list. For any other, the line says *Server bestätigen*, and the first *Abgleichen* asks, showing the address. Books that were on the device before this came count as known.

*Einstellungen › Server › Von selbst abgleichen* turns it off.

`QuietSyncTests` covers what comes in and what waits, sending after saving and on closing, experiments and milestones, unknown servers, a server that isn't there and one that never answers, and the writer saving, closing and switching versions while something comes in.

## Snapshots and a scene's history

A book that is only on the device has no copy anywhere else, and its writer may never tap *Version sichern*. So the device keeps **snapshots** of what isn't in a version yet, as the Mac does (Crea spec §9.6):

- **When:** when the app is left (Home, app switcher, lock), when the book is closed, every ten minutes while it is open, and before an older text is brought back. Nothing new, no snapshot. Quietly: the Protokoll lists each one with its time (a few milliseconds).
- **What:** a commit on `refs/crea/snapshots/<device>` with the trailer `Crea-Snapshot: <device>`, after the device's previous snapshot while that still builds on the last version, otherwise after the last version. The tree is built in an index of its own that is never written (`LibGit2Engine.workingTree`: a second libgit2 handle on the repository, `read_tree` of HEAD, `add_all`, `update_all`, `write_tree`), so the book's index, files and branches stay as they are. What goes into a snapshot and its message are ZadurKit's (`BookVersions.snapshot`, `Snapshots`), the same code as on the Mac. The device's ID is a random `ZadurID`, kept in the app's settings.
- **Sent along** when a sync or *Mit Server verbinden* sends versions, as the Mac sends its own (`+refs/crea/snapshots/<device>`); a server that refuses them changes nothing.
- **Verlauf:** with a scene open, it first lists that scene's versions and this device's snapshots since the last version, newest first, with the scene's words then (as the Mac's inspector, without following renames from before an import). Tapping one compares it with the text now (green: come since, struck through: gone since). *Diese Fassung wiederherstellen* takes a snapshot of the text now, then puts the older text into the editor as one edit and writes it to disk. Nothing is saved as a version.
- Checked with the git program on a book from the simulator: the snapshot's parent is the last version, `git diff --cached` is empty, the working tree equals the snapshot, `git fsck` is clean, and the Mac's history query (`git log HEAD..refs/crea/snapshots/<device> -- scenes/`) finds it. Restoring a version and then the snapshot again put the right text on disk each time. The ten-minute timer and the iPad weren't tried.

## Statistics and the timeline

Both open from the menu under the book's title in the contents (*Statistik*, *Zeitleiste*); the word count under the contents opens the statistics too.

- **The same figures as the Mac:** `WritingStats` and `BookVersions.writingStats` are in ZadurKit and read the commits through the `GitEngine`, here libgit2 (`log` from every branch, `files(at:)`, `blobs`). Versions on experiments count; a version without word trailers (made by hand with git) is counted from its files once, and the count kept in the book's `.local/zadur-word-counts.json`, as on the Mac.
- **The same views:** `Zadur/Sources/WritingStatsView.swift` and `StoryTimelineView.swift` are compiled into both apps; the device shows them as sheets. The tiles go two by two where four in a row don't fit; the goal fields have a number pad.
- **Writing time:** the editor tells the app when something is typed, and each minute with typing in it counts, as on the Mac. The minutes go into the next version as `Crea-Minutes` (from *Version sichern* or a sync) and show as today's time until then.
- **Goals:** the daily goal is this device's, the book's goal travels with the book (`goal` in the manifest).
- Tried in the simulator on the example book: both sheets, both orders of the timeline, opening a scene from it; typing a word showed in *Heute* (words and one minute). The Mac's self-test draws both views in its own windows with a test book (`SelfTest+Stats.swift`).

## Experiments and milestones

The Mac's version menu is in the menu under the book's title: the versions of the book (*Hauptfassung* and the experiments, the open one checked), then *Meilenstein setzen …*, *Neues Experiment …*, adopting and shelving. While an experiment is open, its name with a flask stands under the contents and opens the same menu.

- **The same rules:** what an experiment is (a branch `experiments/<name>`, its name in the branch description), shelving (`shelved/`), what it changed, which scenes to copy, milestones and how experiments sync are ZadurKit's (`BookVersions`, `Experiments.swift`), the same code as on the Mac. The `GitEngine` grew what that needs: the current branch, ahead and behind, the merge base, branch descriptions, creating, renaming and switching branches, a fast-forward, and tags.
- **Starting:** a name, and if something isn't saved yet, whether it goes into the experiment or is first saved as a version of the open one. Choosing another version saves the open one first.
- **Adopting:** *„…“ übernehmen …* lists what the experiment changed since it started, scene by scene with the words gained or lost (for the open experiment after saving what's new in it, on the Mac too). *Alles übernehmen* opens the main version and merges in memory as a sync does (`BookMerge`, formerly `ServerMerge`). Where both changed the same passage, the same screen asks, with *Hauptfassung* and *Experiment* as the sides and *Abbrechen*. The version says `Experiment „…“ übernommen` with `Crea-Adopted-From`, as on the Mac. *Nur ausgewählte Szenen* copies those scenes into the main version as one version; a new scene goes where the experiment has it.
- **Adopted:** an experiment counts as adopted once the main version has all of it and has gone on. A fresh one, with nothing of its own yet, no longer does (the Mac called it adopted until 2026-12-17).
- **Milestones:** a name and a note; what's new is saved first, then the version gets an annotated tag `milestone/<name>`, signed if versions are. The Verlauf shows them with a flag, an export's mark plainer.
- **Sync:** the server's experiments come in as on the Mac (forward where they can, a warning where both sides went on, shelved where another device shelved them), and this device's experiments, shelvings, snapshots and new milestones go out; tags the server doesn't have yet are sent one by one. Fetching no longer prunes tags, so a milestone that isn't on the server yet stays. While an experiment is open, a main version that both sides went on with waits: in the main version, *Abgleichen* brings both together.
- Tried in the simulator on the example book: starting with unsaved changes, writing in the experiment, adopting one scene, a milestone and its flag in the Verlauf, adopting the rest with a passage decided for the experiment (a version with two parents and the trailers), shelving and bringing back. Sync over HTTP wasn't tried, because the test server couldn't listen in my sandbox; `ExperimentTests` checks sync with two copies of a book and a server folder.

## Signatures and timestamps

Both are off until the writer turns them on, for all books: *Einstellungen › Signatur & Zeitstempel*. The rules and reasons are in DESIGN.md §14; the code for receipts, stamps, checks and proofs is ZadurKit's, the same as on the Mac.

- **The key:** made on the device with CryptoKit (Ed25519) and kept in its keychain, only there. The settings show its fingerprint; touching and holding it copies the public key, for Gitea's *SSH-/GPG-Schlüssel*, say.
- **Signed versions with libgit2:** it builds a version's content (`git_commit_create_buffer`), CryptoKit signs it in git's SSH format, and `git_commit_create_with_signature` writes it; then the branch moves, only if it's still where it was. A milestone's tag is written the same way (`git_tag_create_from_buffer`).
- **Timestamps** are notes (`refs/notes/crea-stamps`). libgit2 can't merge notes, so `GitRepository.mergeNotes` does what git's `cat_sort_uniq` does. A sync fetches the server's notes, joins both sides and sends the result; a loaded book's notes come along as well.
- **Where it shows:** a seal and a small clock at each version in the Verlauf; tapping a version in *Versionen des Buchs* shows who signed it and when it was stamped, and saves its proof. *Nachweise*, in the menu under the book's title, has the book's state, *Zeitstempel jetzt holen*, and *Datei prüfen …* for a file that was exported on the Mac.
- **A proof** is made in a temporary folder, and the Files dialog puts it where the writer wants.
- `scripts/test-mobile-signing.sh <simulator UDID>` checks it against the Mac, both ways (throwaway keys, a local authority). The Mac's git accepts the device's versions and milestone (`git tag -v`, `git fsck --strict`), and openssl, shasum and ssh-keygen accept its proof.
- Tried in the simulator on the example book with the real services: turning both on, *Dienste testen*, a signed version with both stamps a moment later, its page, and a proof saved in Files; on the Mac, every command in that proof's read-me worked (macOS's own openssl refuses Sectigo's stamp, as the read-me says). Not tried: a real device, and sending stamps to a server over HTTPS (`ProofTests` uses a server folder).

## Wiki and notes

The book's wiki (DESIGN.md §10: `wiki/<slug>.md`, front matter and text) is on the device, read and written with the Mac's own code: `WikiModel.swift` (entries, kinds, facts, the name matcher, and the new `WikiFolder` that lists, writes, creates and deletes entries and finds where a name occurs) is compiled into the app unchanged. The Mac's `Book` now hands these to `WikiFolder` too; the ZIP import and export stay Mac-only in `Wiki.swift`. Notes are entries of the kind *Notiz*, as on the Mac.

- **Wiki button** (book icon) in the toolbar; in a scene on an iPhone it is in the „…“ menu. The wiki opens as a sheet (a panel on the iPad): entries by kind, search, ＋ for a new one with the Mac's questions. A name the wiki already knows (ignoring case) opens that entry instead.
- **An entry** has the Mac's fields: name, kind, other names, *Nicht gemeint*, facts, *Kommt vor in* (scenes with how often, in reading order) and the text. A note shows its text first. Saved 0.6 s after typing stops, when it's left, and when the app is left, in the Mac's format. Deleting asks first, and says when the entry isn't in any version yet and would be lost. Autocorrect is off for names and facts.
- **In the text,** wiki names are underlined as on the Mac (the editor's `setWikiTerms`). Above the keyboard, the bar shows the name the cursor is on, which opens its entry, or *Ins Wiki* for a selected word, with the kinds to choose from. The editor reports this in a new message, `cursor` (`api.ts`), which the Mac ignores.
- ***Kommt vor in*** closes the wiki, opens the scene and puts the cursor at the name's first mention, marked for three seconds. It isn't selected: a selection set while the keyboard is down left WebKit in a state where taps no longer reached the text.
- **Versions** say *Wiki* when entries changed (`MobileBook.saveVersion`, as the Mac's). After a sync the wiki is read anew.
- Tried on the simulated iPhone and iPad: list, entry, other names (underlined right after), *Kommt vor in*, the name above the keyboard, *Ins Wiki* from a selection, a new note, deleting, and a version with the subject *Wiki*. The Mac's card with an entry's facts opens only for a trackpad or mouse: a tap brought WebKit's emulated mouse events, so the card opened under the finger and stayed over the text (the editor now notes the last `pointerType`). Not yet: the card on a tap, `[[links]]` that open another entry, renaming an entry's name in the text, and the ZIP import and export.

## Comments and TODOs

Comments are CriticMarkup in the text (DESIGN.md §9), so they travel with the book through every sync. The device writes them with the Mac's editor and lists them with the Mac's code: `CriticMarkup.swift` (comments and TODOs in a scene, removing one, finding a passage again) is split from `Notes.swift` for this and compiled into the app unchanged.

- **Writing:** the speech bubble above the keyboard inserts a comment, around the selection if there is one; held, it offers a TODO (the Mac's ⌥⌘T). On a narrow screen a comment is a numbered marker that unfolds when the cursor is next to it; with room (an iPad without the contents beside the text), the margin shows them as on the Mac, labelled with their author.
- **Whose comment:** in someone else's book, new comments begin with the reader's name, `{>>@Gisela: …<<}`, the form the Mac already uses for comments from others, so the author can tell them apart. "Someone else's" means: the name under *Wer schreibt* is not one of the book's `authors` (`manuscript.yaml`); a first name is enough ("Paul" counts as "Paul Weber"), and a book without authors counts as one's own. The list says when this applies and why. Under a pen name, *Ja, es ist mein Buch* in the list marks the book as one's own on this device (`.local/zadur-own-book`, not synced), and comments carry no name. The editor gets the name through a new call, `setCommentAuthor`. The Mac does the same since 2026-12-13, with git's `user.name` as the writer; the rule is shared (`CriticMarkup.commentAuthor`). TODOs stay without a name.
- **Kommentare** (speech bubble in the toolbar; on an iPhone in the „…“ menu): every comment and TODO in the book, by scene in reading order, filtered *Alle / Kommentare / TODOs*, with the author and the commented passage. A tap opens the scene and marks the comment; a swipe settles it: *Erledigt* for a TODO, *Entfernen* for a comment (also in the row's menu). The comment goes from the text, a commented passage stays as plain text, and the history keeps it. In the open scene this is an edit in the editor, which can be undone; in another scene the file is written.
- Tried on the simulated iPhone and iPad: the list, the jump, a comment with the reader's name around a selected word, a TODO from the held button, settling TODOs in the open and in another scene (checked in the files), and the margin with a comment from someone else. Not on the device: replying to a comment, which the Mac doesn't have either.

## Feedback

The Mac's inbox for what readers send back (DESIGN.md §9, folder `feedback/`): *Feedback* in the book's title menu and at the top of *Kommentare*. On an iPad it's a column beside the text (upright, the contents step aside for it and come back when it closes); on an iPhone it's a sheet over the lower half, with the text above it still there to read and type in.

- **A new entry:** who it's from (earlier names to choose from), when it came, which export or milestone it's about (the newest export is preselected), the text, and attachments from Photos or Files. Photos become JPEG of at most 2560 pixels, without the place they were taken.
- **A Word file with comments:** the app reads the `.docx` itself, says how many comments from whom are in it, and takes the one who commented most as the sender.
- **Comments into the text:** one at a time or all at once, by the Mac's rules. In the open scene that's one edit, which can be undone; other scenes are written, after a snapshot if there are several comments. If someone types while a place is being looked for, it's looked for again. Where a passage is gone, the entry says so and the comment can go to the cursor. Text selected in the feedback can go into the scene as a comment, also from the menu at the selection.
- **On an iPhone**, the text ends where the sheet begins, so a comment just inserted and the last lines can be seen, and the format bar stands above the sheet while typing. After an insertion the sheet goes down to half height and the keyboard stays away. SwiftUI ignores the chosen height on the sheet an inspector becomes, so `FeedbackInbox.showText` asks UIKit.
- **Comparing:** what changed in the open scene since the version that was read, in the history's comparison view, from which that version can also be brought back.
- **Not on the device:** taking a photo from within the app (Photos has it, or Files), and comments in `.odt` files, which the Mac doesn't read either.

## Export

*Exportieren …* in the menu under the book's title (since 2026-12-19): **PDF – Manuskript**, **PDF – Buch**, **ePUB**, **Word** and **Markdown**, written by ZadurKit itself (`BookExport`, DESIGN.md §11), since iOS can run neither Pandoc nor Typst. OpenDocument stays on the Mac.

- **The Mac's choices and rules:** quotation marks (starting with the book's), scene titles as subheadings, comments and TODOs as Word comments. What's new is saved as a version first, the file names that version, and the Verlauf gets the mark `export/<date>-<format>`, which a later feedback entry can refer to.
- **Afterwards:** look at the file (iOS shows no ePUB itself; *Bücher* does), share or print it, or put it into Files. The app keeps it only until the next export.
- **With timestamps on**, the file gets one of its own, and its proof can be saved from the same sheet.
- **Time**, in the simulator on an M-series Mac, for 74,000 words: the book PDF (542 pages) 2.8 s, the manuscript PDF 1.5 s, ePUB and Word under 0.5 s. A real iPhone or iPad hasn't been timed.
- Tried on the simulated iPad and iPhone: the sheet, the book PDF page by page, the preview, sharing, Files (the saved file is the exported one, byte for byte), Word with comments, timestamps. Not tried: the ePUB in Apple's Books, and the Word file in Microsoft Word (LibreOffice and Quick Look show it well).
- **Found on the way:** on an iPhone a large title opens no menu, so *Buch-Details*, *Statistik*, backups and the rest couldn't be reached in a book too short to scroll. The title is small there now too, as on the iPad, with its arrow. *Statistik*, *Zeitleiste* and *Nachweise* stand side by side at the menu's top, so the whole menu fits an iPhone.

## Scene and chapter details

What the Mac edits in Inspector ▸ Details (DESIGN.md §4.2, §5), the device edits in a sheet: *Details …* in a scene's long-press menu, in the scene's title menu above the text and as ⓘ in the toolbar; *Kapitel-Details …* in a chapter's menu.

- **A scene:** title (empty: the contents show its first words), status (*Entwurf / Überarbeitet / Fertig*, a dot in the contents in the Mac's colours), summary and facts: the book's fields (`factFields`) and the scene's extra ones, plus *Feld hinzufügen …* for one more (kept once it has a value). An empty field shows in grey what the scene takes over from its chapter or part. A value that names a wiki entry (`[[Seehaus]]` or simply a known name) gets a button that opens it.
- **Its chapter and part:** the chapter's title and facts, and the part's facts, below the scene's (a chapter's sheet has only those).
- **The Mac's rules:** which fields a scene shows, the order facts are written in, dropping empty ones and what a scene inherits are the Mac's own code: `Manifest.factRows`, `setFact`, `inheritedFact`, `effectiveFacts` and `Fact.setting` moved from the Mac's `BookSession` and `Timeline.swift` into `WikiModel.swift`, which both apps compile. A test writes a scene's details on the device and compares the file byte for byte with what the same calls write on the Mac.
- **Written as typing pauses** (0.6 s, and when the sheet closes or the app is left), and only what the writer changed, onto the files as they are then (`MobileBook.applyDetails`): a sync in between keeps everything else it brought, and a scene or `manuscript.yaml` that didn't change isn't written. Front matter written by hand stays byte for byte until one of its fields changes. The text of the scene is never touched; the editor writes only the text, reading the file again first.
- Tried on the simulated iPhone and iPad: status, a fact naming a wiki entry, a chapter fact that another scene then shows in grey, the wiki button, a chapter's own sheet (checked in the files). Not on the device: the book's own details (title, authors, language, quotation marks, which fields scenes have) and the timeline.

## Spelling

As on the Mac (DESIGN.md §7, *Spelling*), the app checks the open scene itself, right after loading it and a moment after typing stops, and the editor draws red wavy lines; WebKit's own check and autocorrection stay off, so names and dialect aren't "fixed". The dictionary is iOS's (`UITextChecker`) for the book's language (`de` → `de_DE`); the rules are the Mac's own code, moved from its `Spelling.swift` into ZadurCore's `SpellingRules.swift`, which both apps compile: the wiki's names count as right (also their parts, with genitive s, and -ens after s, ß, x, z), and so do the book's words (`words:` in `manuscript.yaml`); comments aren't checked; German books get the apostrophe hint („Gabriela's“ → „Gabrielas“) as a quieter blue line.

- **On a marked word** (the cursor in it or at its end, or the word selected), a row above the keyboard shows up to three suggestions; a tap replaces the word (one edit, undoable). The „…“ menu has more suggestions, *Für dieses Buch erlauben* (into the book's word list, so it travels with the book and counts on the Mac too) and *Ignorieren* (until the book is closed). For a hint, the row offers the German form, and the menu says why and offers *so lassen*. The editor reports the marked word under the cursor in its `cursor` message (`spelling`); the Mac ignores that message.
- **Einstellungen (the gear in the library) › Rechtschreibung:** *Unbekannte Wörter markieren*, on by default (the Mac's Darstellung ▸ Rechtschreibfehler markieren). If iOS has no dictionary for the book's language, nothing is marked and the Protokoll says so.
- Nothing goes into iOS's dictionary: the Mac's „Ins macOS-Wörterbuch“ has no counterpart here.
- **Not on the device:** the Mac's window that lists every unknown word of the book (*Rechtschreibung prüfen …*).

**Every unknown word in the book** (2026-12-18): the book's title ▸ *Rechtschreibung* lists them, with how often each occurs and where. A tap shows the places with the text around them, and jumps to one; a word can be added to the book's words, ignored, or replaced everywhere. The list is the Mac's (`SpellingReview` in ZadurKit); it checks a scene again when its text changed, so places stay right after a replacement.

## The book's details and pages

The book's title ▸ *Buch-Details …* has the Mac's *Buch* settings: title and authors, the cover, language and quotation marks (and changing the ones already in the text), the fields scenes have, the licence and the copyright statement (Crea §3.3). Below the contents, **+** ▸ *Buchseite* adds a dedication, a motto, a foreword, an afterword or acknowledgements (§3.4); they stand before and after the chapters, as on the Mac.

## Find and replace

The field above the contents searches the whole book, book pages included, with the Mac's rules (`BookSearch`). The hits replace the contents, by scene, with the text around each; a tap opens the scene there. While the search is open, a bar above the text goes from hit to hit and replaces one or all. Before *Alle ersetzen* there's a snapshot, so the Verlauf has the text from before. ⌘F, ⌘G and ⇧⌘G work with a keyboard.

## Copies and backups

Both are under the book's title ▸ *Kopie und Backups*.

**Sichern unter …** makes a whole copy in the library and goes on in it; the original stays as it is. The rules are the Mac's (`BookCopy` in ZadurKit, DESIGN.md §6): a hidden name until it's complete, git's locks waited out, and the copy only counts when its whole history is there. The Mac asks `git fsck --connectivity-only`; here `GitRepository.integrityProblem` walks every version that any branch, milestone, note or snapshot leads to, and each file in it. For a book with a server, the writer says whether the copy stays connected. The copy keeps the book's title, so books that share one show their folder's name on the shelf.

**Backups …** makes one ZIP of the whole book, as on the Mac, and either app restores the other's (DESIGN.md §12). By itself at most once a day, on opening a book and after *Version sichern*, for all books on the device, and the newest N are kept. They go to the app's own folder (*Auf meinem iPad › Zadur › Backups*) until the writer picks another in Files: iOS's permission for that folder is kept as a bookmark, and files are written with `NSFileCoordinator`, as iCloud Drive and other services want it. The list shares a backup through iOS's share sheet. *Backup wiederherstellen …* is in the library's settings; a book of the same name stays.

Tried in the simulator (2026-12-18): copying, backing up by hand and by itself into the app's own folder, and restoring a backup chosen in Files; copy and restored book have the same refs and files as the original. Not tried yet, as it needs a real device: a folder in iCloud Drive or Nextcloud, and opening *Auf meinem iPad › Zadur* in Files. The simulator's Files (iOS 27.2) lists apps' folders but opens none, not even a bare test app's; for the test, the backup's ZIP was copied next to them.

## The editor

The device writes in the Mac's editor (`editor/`, CodeMirror 6) in a `WKWebView`, built and copied into the app as for the Mac (two build steps in `project.yml`). So it has the Mac's live preview (italics, bold, quotes, scene breaks), comments and TODOs, the book's quotation marks and dashes while typing, and it keeps the text exactly as written, a final line break included (the plain `TextEditor` before it didn't).

- **One editor per app**, made when a book opens (the page takes about a second to start), and moved from scene to scene, as on the Mac (`WebEditor.swift`).
- **Writing to disk:** 0.6 s after typing stops, and before a version, a sync, a new server, another scene, the library or leaving the app. Only the scene's text is written; its title (front matter) is read from the file each time, so a rename in between isn't undone. A scene deleted in the meantime isn't written back.
- **Reloading:** after a version is saved or the book is renamed, the scene stays as it is, with the cursor where it was. After a sync that brought a new version of the open scene, the editor shows the new text.
- **Locked only while git may change the files** (*Abgleichen*, merging, loading, and the moment in which a sync by itself brings something in), so the keyboard stays up when a version is saved. The rest of the window (contents, buttons) waits during any git work as before.
- **Above the keyboard** a format bar: *Kursiv*, *Fett*, *Zitat*, *Kommentar* (the Mac's buttons and symbols), and one to put the keyboard away. WebKit's own bar for web forms (arrows between fields, a tick) is removed: on iPhone by giving its content view a subclass without it, as apps commonly do; on iPad, by clearing the arrows from the keyboard's shortcut bar.
- **Width:** where the comments' margin would squeeze the text (under 780 points: an iPhone, or an iPad upright with the contents beside the text), the margin is hidden (`zadur-narrow` in `editor.css`, set only by the app). Comments keep their numbered markers, and a comment shows in the text when the cursor is next to it. Under 500 points the text is 18 px instead of 19.
- **Text size:** those 18 and 19 px are for iOS's standard text size. The editor follows the size set in iOS (*Anzeige & Helligkeit › Textgröße*, and the larger accessibility sizes), scaled as iOS scales body text (`UIFontMetrics`), and changes along while a scene is open. On top of that, the writer's own factor, 80–200 %: in the library's *Einstellungen* under *Textgröße im Buch* (a slider with a sample line) and while writing in the scene title's menu (*Kleiner*, *Größer*, in steps of 10 %). Never below 12 or above 56 px.
- **Hardware keyboard (iPad):** iPadOS gives its keyboard focus to the scene list and left it there while the writer typed, so Return "selected" the scene instead of starting a new line, and the arrow keys went from scene to scene (found on a real iPad, 2026-12-15). WebKit's content view now takes that focus while it has the keyboard (`canBecomeFocused` in the same subclass that removes the form bar); only then, because focused at the touch, WebKit put the cursor at the start of the text instead of at the tap. A hardware Return (and Shift-Return) goes to the editor as a key command (`EditorWebView`, `zadur.enter`), with the Mac's Enter bindings: with WebKit inserting the line and CodeMirror replaying the key, one Return could make two lines. The on-screen keyboard and text being composed (marked text) go their usual way. Tried on the simulated iPad: Return and ↑ right after the first tap, after switching scenes, with the keyboard connected while the app runs, and the on-screen Return.
- **Word counts** in the contents follow the open scene while typing (the editor's own count, as on the Mac).
- **Not yet:** find and replace, focus mode, the Mac's other display settings (font, line width), and comparing with an older version.
- **On a device:** not tried yet. In the simulator, the keyboard's quote key gave Zadur's quotation marks (»…«); whether iOS's smart punctuation gets there first on a real iPhone is to be checked.

## Scenes and chapters

The device edits a book's structure as the Mac's navigator does, with the Mac's labels and rules:

- **Each scene** has a context menu (long press): *Szene umbenennen …*, *Neue Szene danach*, *In Kapitel verschieben* and *Szene löschen …*. Swiping left also offers *Löschen*. Dragging a scene reorders it within its chapter; to another chapter it goes with *In Kapitel verschieben* (to the chapter's end).
- **Each chapter** has a "…" button in its heading: *Kapitel umbenennen …*, *Neue Szene in diesem Kapitel*, *Neues Kapitel danach*, *Kapitel nach oben* / *nach unten* and *Kapitel auflösen (Szenen bleiben)*.
- **"+"** at the bottom of the contents makes a *Neue Szene* after the open one (or at the end of the book) or a *Neues Kapitel*; either opens its new scene. The open scene can also be renamed from its title at the top.
- **Same rules as the Mac.** IDs, new scenes' places and new chapters' names ("Kapitel N") come from shared code in `Manifest.swift`, which the Mac's `Book` now uses too. A scene title goes into the scene's front matter; without one, the contents show its first words.
- **Deleting** says whether the scene is in a saved version (then it stays in the history) or would be lost for good. Side by side (iPad), the next scene opens in its place.
- **Changes go into the next version** like edits: its subject says *Neu: …*, *Entfernt: …* and *Struktur geändert*, as on the Mac.
- **While saving or syncing**, the structure can't change; a change asked for at that moment is refused with a note instead of being skipped silently.

Two things about iOS met on the way:

- **Reordering in a SwiftUI `List`** (`onMove`): after the model applied a move, the list showed the old order, because it applied the move a second time on screen. A new `id` for the chapter's rows (from their order) makes the list draw them anew. The list can also hand a later gesture an outdated order, so moves are applied to the book's current order, with a range check.
- **A confirmation dialog's action runs after the dialog has closed** (about 0.3 s later). A tap on *Version sichern* within that moment saves the version before the deletion; the deletion then goes into the next one. Nothing is lost, so it stays as it is.

## What's in it

| Part | What it does |
|---|---|
| `scripts/build-libgit2-ios.sh` | libgit2 1.9.7 with SecureTransport for HTTPS and without SSH, as static libraries for iOS devices (arm64) and the simulator (arm64, x86_64). It makes `ZadurMobile/Vendor/libgit2.xcframework` with a module map (`import Clibgit2`). The XCFramework isn't checked in |
| `ZadurMobile/Sources/LibGit2.swift` | A thin Swift layer: clone, status, `add --all` + commit, fetch, fast-forward, merge in memory, push, log. Name and password or token come from the keychain |
| `ZadurMobile/Sources/MobileBook.swift` | The Mac's `Book` on libgit2: reading and writing scenes, changing the structure, and `saveVersion` with the same subject and trailers (ZadurKit's `VersionMessage`), snapshots and a scene's history (ZadurKit's `BookVersions`), plus a reduced sync (save → fetch → fast-forward or merge → experiments → push) |
| `ZadurMobile/Sources/LibGit2Engine.swift` | ZadurKit's `GitEngine` on libgit2, for `BookVersions`; every call on the app's one git queue |
| `ZadurMobile/Sources/BookMerge.swift`, `MergeView.swift` | Merging with the server's version or with an experiment being adopted, and the screen that asks the writer |
| `ZadurMobile/Sources/AppModel+Versions.swift`, `ExperimentViews.swift` | Experiments and milestones: the version menu, starting an experiment, adopting, a milestone |
| `ZadurMobile/Sources/DeviceSigning.swift` | The device's signing key in the keychain, and signing with it |
| `ZadurMobile/Sources/AppModel+Proofs.swift`, `ProofViews.swift` | Signatures, timestamps and proofs: the settings, the signs in the Verlauf, *Nachweise*, *Datei prüfen …* (`Zadur/Sources/SignatureSeal.swift` is shared with the Mac) |
| `ZadurMobile/Info.plist` | The exception for the timestamp services' http addresses, and `UIFileSharingEnabled`, without which Files doesn't show the app's folder (it was missing until 2026-12-18); Xcode generates the rest |
| `ZadurMobile/Sources/WebEditor.swift` | The Mac's editor (`editor/`) in a web view: loading and reading a scene's text, settings, the format bar |
| `ZadurMobile/Sources/HistoryViews.swift` | The Verlauf: a scene's versions and snapshots, comparing, bringing one back |
| `ZadurMobile/Sources/StatsSheets.swift` | The statistics and the timeline as sheets, around the views shared with the Mac (`Zadur/Sources/WritingStatsView.swift`, `StoryTimelineView.swift`) |
| `ZadurMobile/Sources/WikiViews.swift` | The wiki: entries by kind, search, new entries and notes, an entry's fields, where it occurs |
| `ZadurMobile/Sources/CommentViews.swift` | The book's comments and TODOs: list, filter, jump, settle |
| `ZadurMobile/Sources/Spelling.swift` | The spelling check with iOS's dictionaries (`SpellChecker`), and the suggestions above the keyboard |
| `ZadurMobile/Sources/SpellingListViews.swift` | Every unknown word in the book: the list, a word's places, replacing it |
| `ZadurMobile/Sources/Find.swift` | Find and replace in the whole book: the hits, the bar above the text |
| `ZadurMobile/Sources/AppModel+Book.swift`, `BookDetailsViews.swift` | The book's details, licence and book pages; changing the quotation marks |
| `ZadurMobile/Sources/AppModel+Backup.swift`, `BackupViews.swift` | *Sichern unter …* and backups: the folder and its permission, making, listing and restoring |
| `ZadurMobile/Sources/AppModel+Export.swift`, `ExportViews.swift` | *Exportieren …*: saving first, writing the file with ZadurKit's `BookExport`, the mark, the file's timestamp; then looking at it, sharing it, putting it into Files |
| `ZadurMobile/Sources/DetailsViews.swift` | A scene's and a chapter's details (title, status, summary, facts), read and written by `MobileBook.details` / `applyDetails` |
| `ZadurMobile/Sources/CertificateViews.swift` | The sheet that asks about a server's certificate. What it says, and the list of those agreed to, are in `Zadur/Sources/CertificateForm.swift`, shared with the Mac |
| `ZadurMobile/Sources/QuietSync.swift` | Syncing by itself: when, what comes in, what waits for the writer, and how it shows |
| `ZadurMobile/Sources/LibGit2Options.h` | The app's bridging header: libgit2's timeouts, which Swift can't set |
| `ZadurMobile/Sources/ServerLogin.swift` | Logins for HTTPS servers in the keychain, one per server; the server's refusals as plain messages |
| `ZadurMobile/Sources/LibraryViews.swift` | The library: the books as covers on shelves (a drawn title page where a book has none), the cover menu, the settings sheet |
| `Zadur/Sources/Bookshelf.swift` | Shared with the Mac's start screen: the shelf, a book's cover or drawn title page, the cover pictures read for their place |
| `ZadurMobile/Sources/Views.swift`, `AppModel.swift` | The books on the device, *Neues Buch*, *Buch vom Server laden* and a new server address, who writes, a book's cover; table of contents with word counts, where scenes and chapters are added, renamed, moved and deleted; the editor and its format bar; toolbar buttons *Version sichern*, *Abgleichen*, *Verlauf* |
| `Zadur-Icon-Kit/ZadurIcons.xcassets` | The app icon: the kit's plain z (`ZadurPlain`); the Mac has the z with the period (`AppIcon`) |
| `scripts/run-on-iphone.sh`, `ZadurMobile/Signing.xcconfig` | Build, sign, install and start on a real device |
| `scripts/upload-testflight.sh`, `ZadurMobile/Resources/PrivacyInfo.xcprivacy` | Build, sign and upload to App Store Connect for TestFlight; Apple's privacy manifest ([docs/testflight.md](testflight.md)) |
| `ZadurMobile/Sources/AboutViews.swift` | *Über Zadur*: the version and build, and the licences from `LICENSE` and `THIRD-PARTY-NOTICES.md` |
| `ZadurMobile/TestServer/` | Test servers, `BookMaker` (Mac side, uses ZadurCore) and `measure.sh` |
| `scripts/test-mobile-merge.sh`, `scripts/test-mobile-signing.sh`, `ZadurMobile/Tests/` | Compare the app's merging, signatures and timestamps with the Mac's |

## What works

Each of these was tried in the simulator, and the Mac side was checked with the git program and with ZadurCore's own `Git.log`:

| | `git://` (daemon) | smart HTTP | SSH (key) | file path |
|---|---|---|---|---|
| clone | ✓ | ✓ | ✓ | ✓ (simulator only, see below) |
| push | ✓ | ✓ | ✓ | ✓ |
| fetch + fast-forward | ✓ | ✓ | ✓ | ✓ |

- **Round trip.** In the app (by hand, over SSH), I edited „Am Steg“ and tapped *Version sichern*. The app saved a version with the subject `Bearbeitet: „Am Steg“ · +2 Wörter` and the trailers `Crea-Words: 190`, `Crea-Words-Delta: +2`, `Crea-Scenes: mdbce0`. *Abgleichen* sent it. `git log` on the bare repository shows it, `git fsck` is clean, and ZadurCore's `Git.Commit.trailers` reads the same values. Then ZadurCore changed the scene on the Mac and pushed. *Abgleichen* on the iPad fast-forwarded and showed the new text and word count.
- **Merge.** Both sides saved a version on different scenes, then the iPad synced. libgit2 merged cleanly. The app made `Mit dem Server zusammengeführt` with `Crea-Words` and `Crea-Merged-From: origin/main <tip>`, as the Mac writes it, and pushed. The Mac sees the merge.
- **Conflict.** Both sides changed the same passage, or one side deleted a scene the other went on writing: the app asks, see [Merging](#merging).
- **SSH** (until 2026-12-17). The device made a P-256 key in its keychain and shows the public half to add to the server. libssh2 gets the key from memory, and the server logs `Accepted publickey … ECDSA`. The host key is stored on first use, per host and port as ssh's known_hosts does. If it changes later, the app stops and asks (*Anderer Schlüssel beim Server*): it shows the old and new fingerprints and says to accept only if the server was set up anew. *Neuen Schlüssel annehmen* replaces the key for that host and port only, notes it in *Verlauf* and repeats the sync; when loading or connecting, the writer taps the button again. Tried on 2026-12-14 with a throwaway sshd that got new host keys between a load and a sync.
- **File path:** works in the simulator only, because simulator apps can read the Mac's disk. On a device this would mean a folder from the Files app (security-scoped URL); that's untested and not a goal.
- **HTTPS with a name and token** (2026-12-12): see [Name and token (HTTPS)](#name-and-token-https).

## Merging

*Abgleichen* merges when both sides have new versions, by the Mac's rules (DESIGN.md §8): the structure as a structure, a scene's title block and prose each on their own. The rules are the Mac's own code: they moved from `Adoption.swift` to `Merging.swift`, now in ZadurKit (`ZadurCore/Sources/ZadurKit`), which both apps use.

Where both sides changed the same passage, a screen asks, in book order: *Dieses iPhone* (or *iPad*) and *Server* below each other (side by side on the iPad), with **Diese Fassung / Beide behalten / Selbst formulieren …**. The words that differ are marked. A scene deleted on one side and changed on the other offers **Szene behalten / Szene löschen**.

- **Nothing changes until it's decided.** libgit2 merges in memory; the book's files and versions change only with *Abschließen*. So *Später*, or iOS ending the app, leaves the book as it was. The decisions so far are kept in the book's `.git/zadur-merge.json` and count again if both sides still have the same versions.
- **If sending fails** after *Abschließen*, the merged version stays on the device and the next *Abgleichen* sends it.
- **Not taken over:** the Mac's search for a scene's ancestor from before an import (by title).

`scripts/test-mobile-merge.sh <simulator UDID> [cases]` checks it against the Mac: ZadurCore makes books that two sides went on writing (hand-written cases and random ones) and merges them with the git program; the app then merges the same books in the simulator. It has to ask the same questions, and with the same answers come out with the same files, byte for byte, and the same version message. On 2026-12-11 it did in 417 cases, 213 of them with something to decide.

## Numbers

Simulator "iPad Air 11-inch (M4)", iOS 27.2, Release build, servers on the same Mac. Each figure is the median of 5 runs, each with a fresh clone. The timer runs on the app's git queue itself, so it doesn't count waiting for the main thread.

Two synthetic books made with ZadurCore: 3 parts, 30 chapters, 150 scenes, about 204,000 words.

- **large**: 42 versions, words from a 200-word list. The text compresses unusually well, so the pack is 480 KB (1.2 MB of text).
- **heavy**: 302 versions, words made up from a 20,000-word vocabulary. The text compresses about like prose (gzip 43 %), so the pack is 1.33 MB (2.5 MB of text). It is the more realistic one.

| ms | clone | open¹ | table of contents² | version (commit)³ | push |
|---|---|---|---|---|---|
| large, `git://` | 101 | 1 | 87 | 84 | 58 |
| large, HTTP | 144 | 1 | 86 | 84 | 87 |
| large, SSH | 162 | 1 | 88 | 84 | 113 |
| large, path | 89 | 1 | 86 | 84 | 5 |
| heavy, `git://` | 137 | 1 | 125 | 120 | 58 |
| heavy, HTTP | 171 | 1 | 126 | 120 | 86 |
| heavy, SSH | 189 | 1 | 124 | 121 | 113 |
| heavy, path | 85 | 1 | 118 | 131 | 5 |

¹ `git_repository_open` plus parsing `manuscript.yaml` (Yams).
² Reading all 150 scenes, with front matter and word counts.
³ Status, the scenes' old versions and `totalWords()`; the word count of all scenes is most of it and could be cached.

**Fetching a change from the Mac** (heavy, SSH, 1 new version): fetch 95 ms, fast-forward 4 ms. **Merge sync** (sample book, SSH): fetch 112 ms, merge 8 ms, push 105 ms.

**Simulator timings are optimistic.** The simulator runs natively on the Mac's CPU, with no thermal or energy limits, on the Mac's SSD, and over loopback: no latency, no TLS. The CPU-bound parts (table of contents, version) should be similar on an M4 iPad and slower on iPhones and older iPads. Over a real network the round trips dominate. SSH needs a handshake and auth (several round trips) and HTTP needs 2–3 requests per operation, so a clone of 0.5–1.5 MB or a sync will likely take a second or a few, not 0.1–0.2 s. That is an estimate, not measured.

**App size** (Release, arm64 device build, from the link map, after dead stripping):

| | linked size |
|---|---|
| libgit2 | 1.04 MB |
| mbedTLS (only crypto is used, for SSH) | 0.23 MB |
| libssh2 | 0.11 MB |
| **libgit2 + SSH, total** | **≈ 1.35 MB** |
| Yams | 0.47 MB |
| the app's own Swift | 0.36 MB |

The whole executable is 3.6 MB (2.7 MB stripped), and the whole `.app` zips to 1.3 MB. So libgit2 with SSH adds roughly 1.4 MB uncompressed, which is well under 1 MB in an App Store download. The static library in the XCFramework is bigger (4.1 MB for devices) because the linker drops what isn't used. Without SSH (since 2026-12-17) it is 2.5 MB, and mbedTLS and libssh2 no longer count.

## What ZadurCore can share

ZadurCore doesn't build for iOS as a whole. I compiled every file for the iOS simulator. **10 of 36 files use Mac-only APIs:**

| File | Why not on iOS |
|---|---|
| `Git.swift`, `Tools.swift`, `RepositoryGuard.swift`, `Backup.swift`, `Exporter.swift`, `Keys.swift` | `Process` (running git, ssh-keygen, pandoc …) |
| `Safety.swift`, `Signing.swift` | `FileManager.homeDirectoryForCurrentUser` |
| `ServerLogin.swift` | `SecKeychain`, `kSecUseKeychain` (the Mac's file keychains) |
| `Timestamp.swift` | `CMSDecoder` (Mac-only CMS API for timestamp tokens); in ZadurKit since 2026-12-18, with a reader of its own |

The other 26 compile, but many need `Git` at runtime: `Book`, `Sync`, `Adoption`, `Experiments`, `Importer`, `Proofs`, `Stats`, `HistoryGraph`, `BookCopy`, `Feedback`.

- **ZadurKit** (since 2026-12-17): the portable files are a library of their own in the ZadurCore package (`ZadurCore/Sources/ZadurKit`), built for macOS and iOS. ZadurCore re-exports it, so the Mac app's `import ZadurCore` is unchanged; the app links it (`import ZadurKit`) instead of compiling files by path. In it: `ZadurKit.swift` (`ZadurID`, `TextStats`, `Slug`, `Snapshots`), `Manifest.swift`, `SceneFile.swift`, `Merging.swift`, `WordDiff.swift`, `WikiModel.swift` (split from `Wiki.swift`; it also has the rules for scene, chapter and part facts), `CriticMarkup.swift` (split from `Notes.swift`), `SpellingRules.swift` (from the Mac's `Spelling.swift`), `CoverFile.swift` (from `Cover.swift`), `Rights.swift`, `Typography.swift` and `TextSearch.swift`, with Yams. What only ZadurCore needs of them is `package`, what the app needs is `public`.
- **Ported to libgit2:** `Git` (the subset that's needed) → `GitRepository`; `Book.saveVersion` → `MobileBook.saveVersion`; a reduced `Sync`.

The git engine is behind a small interface since 2026-12-17 (`GitEngine`, DESIGN.md §16): snapshots and a scene's history, statistics from commit trailers, and experiments and milestones are ZadurKit's `BookVersions` in both apps, and timestamps its `BookStamps` (since 2026-12-18). The Mac would keep the git program, iOS would use libgit2, or one day both use libgit2. The Mac's merge rules already are such a part (`Merging.swift`).

## Open questions

- **SSH** (dropped 2026-12-17). It worked with one P-256 key per device, made on the device and kept in its keychain. But libssh2 brings Mbed TLS's encryption, and with it France's declaration for an App Store release. To bring SSH back without that: Apple's SwiftNIO SSH, which uses CryptoKit, as a libgit2 transport (`git_transport_register`); it does Ed25519 and ECDSA keys, and a key in the Secure Enclave would be possible. Until then, HTTPS with a token.
- **Where the working copy lives.** The spike keeps books in the app's own container (`Documents/Books`, visible in Files under *On My iPad › Zadur*). Recommendation: keep it there, not in iCloud Drive. iCloud syncs folders file by file and evicts files to save space ("Optimise Storage"), so a `.git` folder can break the way DESIGN.md warns about for Nextcloud on the Mac. The git server is the sync. The app container is in the device backup.
- **Merges and conflicts** (solved 2026-12-11): see [Merging](#merging).
- **Who wrote a version** (solved 2026-12-11). iOS has no git config, so the app has its own name and e-mail, asked for when a book is first open and suggested from the book's last version. Without them, versions fall back to the book's first author with `zadur@localhost`, as on a Mac without git config.
- **What the spike left out.** Export came on 2026-12-19 (see [Export](#export)). Experiments and milestones came on 2026-12-17; signing and timestamps, find, the book's details, copies, backups and the feedback inbox on 2026-12-18.
- **HTTPS.** Works in the simulator (see [Name and token (HTTPS)](#name-and-token-https)). libgit2 uses Apple's SecureTransport here, which Apple deprecated long ago but still ships. libgit2 2.0 is in RC; check whether it keeps SecureTransport. Otherwise use mbedTLS with a CA bundle, or a custom libgit2 transport on `URLSession`.
- **iOS life cycle** (built 2026-12-18): see [Syncing by itself](#syncing-by-itself). Not tried on a device yet: whether the time iOS gives is enough over mobile data.
- **Editor** (solved 2026-12-12): the Mac's editor, see [The editor](#the-editor).
- **On a device.** Runs on the user's iPhone since 2026-12-11 (`scripts/run-on-iphone.sh`); loading over an SSH port other than 22 led to host keys per host and port. Still to do: longer real use, over Wi-Fi and mobile data, with real network numbers.

## Licences

- **libgit2**: GPL-2.0 with the *linking exception*. It may be linked into any program and that program distributed without GPL restrictions coming from libgit2, so the App Store is fine. Its bundled parts:
  - zlib (zlib licence), PCRE2 and wildmatch (BSD), llhttp, SHA-1 collision detection and ntlmclient (MIT; ntlmclient isn't compiled in).
  - `deps/xdiff` (diff and merge, from git) carries **LGPL-2.1-or-later** headers, and libgit2's `COPYING` doesn't say whether the linking exception covers it. Other App Store apps ship libgit2 (Working Copy, for example). It's worth a short look before shipping, but it doesn't look like a blocker. I'm not a lawyer.
- **Yams**: MIT. (libssh2, BSD-3-Clause, and mbedTLS, Apache-2.0, were in the app until 2026-12-17.)
- **Zadur** itself is GPL-3.0 and the user holds the rights, so they can publish it in the App Store despite the App Store's terms. That only holds while they hold all the rights: contributions from others would need their permission (a CLA).
- **Pandoc** is GPL without such an exception and **must not go into the iOS app**. iOS can't run programs anyway, so the app exports with code of its own (see [Export](#export)).
- Since 2026-12-14 `THIRD-PARTY-NOTICES.md` covers both apps: `scripts/third-party-notices.sh` adds libgit2's `COPYING` (with its bundled parts). The phone shows them under *Über Zadur › Lizenzen*.
