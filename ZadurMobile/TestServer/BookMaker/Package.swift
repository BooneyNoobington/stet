// swift-tools-version: 5.10
// The Mac side of the Zadur mobile spike: makes test books with ZadurCore (the Mac app's own
// code), shows versions as the Mac sees them and makes Mac-side edits. See docs/mobile-spike.md.
import PackageDescription

let package = Package(
    name: "BookMaker",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../ZadurCore")],
    targets: [.executableTarget(name: "BookMaker", dependencies: [.product(name: "ZadurCore", package: "ZadurCore")])]
)
