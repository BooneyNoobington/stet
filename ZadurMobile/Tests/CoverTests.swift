import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ZadurMobile
import ZadurKit

/// The shelf reads a cover with as many pixels as its place has on the screen, across and down,
/// so it's sharp on an iPhone (3 pixels to the point) and an iPad (2), whatever its shape.
final class CoverTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("CoverTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A plain picture of that many pixels, stored turned by `orientation` (EXIF, 1 = upright).
    private func picture(_ width: Int, _ height: Int, orientation: Int = 1) throws -> URL {
        let url = folder.appendingPathComponent("\(width)x\(height)-\(orientation).jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// The size the shelf reads the picture at, for a place `points` wide on a screen with `scale`.
    @MainActor
    private func shown(_ url: URL, points: CGFloat, scale: CGFloat) async throws -> (width: Int, height: Int) {
        let read = await CoverImages.picture(url, date: nil, width: points, scale: scale)
        let picture = try XCTUnwrap(read)
        return (picture.image.width, picture.image.height)
    }

    func testABookShapedCoverHasEveryPixelOfAnIPhonesPlace() async throws {
        // 106 points on an iPhone are 318 pixels across; as a book (2:3) 477 down. It used to be
        // read at 212 × 318 and enlarged by 1.5.
        let size = try await shown(try picture(1200, 1800), points: 106, scale: 3)
        XCTAssertEqual(size.width, 318)
        XCTAssertEqual(size.height, 477)
    }

    func testALandscapePictureIsReadTallEnoughToFillItsPlace() async throws {
        // On the shelf it stands at 0.8 (cut at the sides): 166 points on an iPad are 332 × 415
        // pixels, so the 16:9 picture needs 415 down (it used to get 280).
        let size = try await shown(try picture(1920, 1080), points: 166, scale: 2)
        XCTAssertGreaterThanOrEqual(size.height, 415)
        XCTAssertGreaterThanOrEqual(size.width, 332)
        XCTAssertLessThan(size.height, 420, "not much more than the place has")
    }

    func testAPhotoTurnedAQuarterCountsUpright() async throws {
        // Stored 4032 × 3024 (as a camera does), shown upright: 3024 × 4032, 3:4.
        let size = try await shown(try picture(4032, 3024, orientation: 6), points: 106, scale: 3)
        XCTAssertEqual(size.width, 318)
        XCTAssertEqual(size.height, 424)
    }

    func testASmallPictureIsNotEnlargedWhenRead() async throws {
        let size = try await shown(try picture(200, 300), points: 166, scale: 2)
        XCTAssertEqual(size.width, 200)
        XCTAssertEqual(size.height, 300)
    }

    func testAnotherPlaceReadsItAgain() async throws {
        let url = try picture(1200, 1800)
        let iPhone = try await shown(url, points: 106, scale: 3)
        let iPadAcross = try await shown(url, points: 161, scale: 2)
        XCTAssertEqual(iPhone.width, 318)
        XCTAssertEqual(iPadAcross.width, 322)
    }
}
