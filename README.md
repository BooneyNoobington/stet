# Zadur

<img src="Zadur-Icon-Kit/ZadurIcons.xcassets/AppIcon.appiconset/mac-256.png" width="128" alt="Zadur's icon: a lowercase z, a period and a red insertion cursor">

***Keep writing!*** · *Schreib weiter!*

A macOS app for long-form creative writing with a lossless, branchable history: git under the hood, without the writer ever seeing git. An app for iPad and iPhone, Zadur mobile, is in the works. The name is stylized from Turkish *yazadur*, roughly "keep writing". (Until version 1.0 it was called Stet; books ending in `.stet` still open.)

- [docs/DESIGN.md](docs/DESIGN.md): the design (package format, saving, experiments, comments, wiki, export, signing)
- [ROADMAP.md](ROADMAP.md): what comes next, for the Mac and Zadur mobile
- [docs/mobile-spike.md](docs/mobile-spike.md): Zadur mobile on iPad and iPhone, how to run it and what works
- [docs/testflight.md](docs/testflight.md): getting Zadur mobile to testers through TestFlight
- [docs/support.md](docs/support.md), [docs/privacy.md](docs/privacy.md): help and privacy policy for Zadur mobile (in German), the pages App Store Connect links to
- [docs/editor-spike.md](docs/editor-spike.md): the editor prototype, its results and the hands-on checklist

## Layout

```
docs/       design and decisions
editor/     writing pane: TypeScript + CodeMirror 6 (shared with Zadur mobile)
ZadurCore/   Swift package, no UI: book format, git, history, word diff, import, safety checks (+ tests)
Zadur/       macOS app: SwiftUI shell + WKWebView hosting the editor
            QuickLookThumbnail/, QuickLookPreview/: Finder icons and space-bar preview for books
            Shared/ZadurArtwork.swift: book icon and title page, drawn in code; Resources/: rendered .icns
ZadurMobile/ iPad and iPhone app: SwiftUI + libgit2, with ZadurCore's portable files (docs/mobile-spike.md)
Zadur-Icon-Kit/  the app icons (ZadurIcons.xcassets: the z with the period for the Mac, the plain z for mobile), masters and alternates
project.yml XcodeGen spec for Zadur.xcodeproj (generated, not committed)
scripts/    build.sh builds build/Zadur.app; make-icons.sh re-renders the book icon after artwork changes
```

## Requirements

Xcode, Node.js with npm, XcodeGen (`brew install xcodegen`), macOS 14+. For exporting, Pandoc and Typst: Zadur offers to download them, or `brew install pandoc typst`.

Releases (DMG/ZIP, signing and notarization): see [docs/RELEASING.md](docs/RELEASING.md).

## Build and run

```bash
./scripts/build.sh --test
```

```bash
open build/Zadur.app
```

To work in Xcode, run `xcodegen` once and open `Zadur.xcodeproj`.

## Self-tests

Both print a JSON report and exit non-zero on failure. Neither prints manuscript text.

```bash
build/Zadur.app/Contents/MacOS/Zadur --selftest
```

```bash
build/Zadur.app/Contents/MacOS/Zadur --selftest-book <folder with Markdown scenes>
```

To check the Quick Look preview page of a book in a browser:

```bash
build/Zadur.app/Contents/MacOS/Zadur --preview-html <book.zadur> preview.html
```

The `--selftest-book` check imports the folder into a temporary book and drives the whole flow: scenes, editing, versions, notes, snapshots, history, restore, structure and health. It deletes the temporary book afterwards and only reads the folder.

## License

Zadur is free software, licensed under the [GNU General Public License v3.0 or later](LICENSE). Copyright © 2026 Markus Roth.

The apps contain third-party components under the MIT license (CodeMirror and Lezer in the editor, Yams with libYAML in the core, Sparkle for updates on the Mac), and Zadur mobile also libgit2 (GPL-2.0 with the linking exception), libssh2 (BSD-3-Clause) and Mbed TLS (Apache-2.0); their notices are in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md), which `scripts/third-party-notices.sh` regenerates after dependency changes. Pandoc, Typst and git are separate programs that Zadur runs; on request Zadur downloads Pandoc's and Typst's official releases from their projects. They are not part of it.
