// swift-tools-version: 5.10
// ZadurCore: everything that isn't UI. Two libraries:
// - ZadurKit runs on the Mac and on iPad and iPhone: the Crea format (manifest, scenes, IDs),
//   text statistics, the word diff, the merge rules, the wiki model, comments (CriticMarkup),
//   spelling rules, covers, licences, typography, search and export. Both apps use it.
// - ZadurCore is the Mac's: books with git (the git program), history, sync, export, import,
//   signing, backups and safety checks. It re-exports ZadurKit.
import PackageDescription

let package = Package(
    name: "ZadurCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ZadurCore", targets: ["ZadurCore"]),
        .library(name: "ZadurKit", targets: ["ZadurKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0")
    ],
    targets: [
        .target(name: "ZadurKit", dependencies: ["Yams"], resources: [.copy("Templates")]),
        .target(name: "ZadurCore", dependencies: ["ZadurKit", "Yams"], resources: [.copy("Resources")]),
        .testTarget(name: "ZadurCoreTests", dependencies: ["ZadurCore", "ZadurKit"], resources: [.copy("Fixtures")]),
    ]
)
