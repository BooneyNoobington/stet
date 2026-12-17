import UIKit
import XCTest
@testable import ZadurMobile
import ZadurKit

/// The book's text follows iOS's text size, times the writer's own factor.
@MainActor
final class TextSizeTests: XCTestCase {
    func testTheTextFollowsIOSAndTheWritersFactor() {
        XCTAssertEqual(WebEditor.fontSize(phone: true, category: .large, scale: 1), 18, "iOS's standard size: as before")
        XCTAssertEqual(WebEditor.fontSize(phone: false, category: .large, scale: 1), 19)
        let larger = WebEditor.fontSize(phone: true, category: .extraExtraExtraLarge, scale: 1)
        XCTAssertGreaterThan(larger, 18, "iOS set larger")
        XCTAssertGreaterThan(WebEditor.fontSize(phone: true, category: .large, scale: 1.5), 26)
        XCTAssertLessThan(WebEditor.fontSize(phone: true, category: .large, scale: 0.8), 18)
        XCTAssertGreaterThan(WebEditor.fontSize(phone: true, category: .accessibilityLarge, scale: 1), larger)
        XCTAssertEqual(WebEditor.fontSize(phone: true, category: .accessibilityExtraExtraExtraLarge, scale: 2), 56, "never larger than this")
        XCTAssertGreaterThanOrEqual(WebEditor.fontSize(phone: true, category: .extraSmall, scale: 0.8), 12, "never smaller than this")
    }
}
