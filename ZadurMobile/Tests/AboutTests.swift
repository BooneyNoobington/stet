import XCTest
@testable import ZadurMobile

/// What TestFlight needs inside the app: the privacy manifest, and the licences shown under
/// „Über Zadur“ › Lizenzen.
final class AboutTests: XCTestCase {
    func testTheAppShipsItsLicencesWithoutTheMacsUpdater() throws {
        let notices = Notices.bundled
        let names = notices.groups.flatMap(\.components).map(\.name)
        for needed in ["libgit2", "libssh2", "Mbed TLS", "Yams", "libYAML"] {
            XCTAssertTrue(names.contains(needed), "\(needed) in \(names)")
        }
        XCTAssertTrue(names.contains { $0.hasPrefix("@codemirror/view ") }, "the editor's packages")
        XCTAssertFalse(names.contains { $0.contains("Sparkle") }, "Sparkle is only in the Mac app")
        for component in notices.groups.flatMap(\.components) {
            XCTAssertFalse(component.text.isEmpty, component.name)
            XCTAssertFalse(component.text.contains("```"), component.name)
        }
        XCTAssertEqual(notices.groups.first { $0.name == "libgit2" }?.components.map(\.name), ["libgit2", "libssh2", "Mbed TLS"])
        let ssh = try XCTUnwrap(notices.groups.flatMap(\.components).first { $0.name == "libssh2" })
        XCTAssertEqual(ssh.licence, "BSD-3-Clause")
        XCTAssertTrue(ssh.text.contains("Redistributions in binary form"), "libssh2's notice itself")
        XCTAssertTrue(Notices.zadurLicence.contains("GNU GENERAL PUBLIC LICENSE"))
    }

    func testHeadingsGiveNameAndLicence() {
        let markdown = """
        # Third-party notices

        Intro.

        ## Editor (bundled into both apps)

        ### crelt 1.0.7 – MIT

        ```
        crelt text
        ### not a heading: part of the licence
        ```

        ## Sparkle (Zadur.app/Contents/Frameworks, Mac only) – updates

        ```
        sparkle text
        ```

        ## Yams (compiled into both apps)

        6.0.1 – MIT

        ### libYAML (contained in Yams) – MIT, https://github.com/yaml/libyaml

        libyaml text
        """
        let notices = Notices.parse(markdown, skipping: "Mac only")
        XCTAssertEqual(notices.groups.map(\.name), ["Editor", "Yams"])
        XCTAssertEqual(notices.groups[0].components,
                       [.init(name: "crelt 1.0.7", licence: "MIT", text: "crelt text\n### not a heading: part of the licence")])
        XCTAssertEqual(notices.groups[1].components.map(\.name), ["Yams", "libYAML"])
        XCTAssertEqual(notices.groups[1].components.map(\.licence), ["MIT", "MIT"])
    }

    func testThePrivacyManifestIsInTheApp() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let types = (plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []).compactMap { $0["NSPrivacyAccessedAPIType"] as? String }
        XCTAssertEqual(Set(types), ["NSPrivacyAccessedAPICategoryUserDefaults", "NSPrivacyAccessedAPICategoryFileTimestamp",
                                    "NSPrivacyAccessedAPICategorySystemBootTime"])
    }
}
