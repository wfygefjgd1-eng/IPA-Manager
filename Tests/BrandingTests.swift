import UIKit
import XCTest
@testable import IPA_GaN

final class BrandingTests: XCTestCase {
    func testAppIdentityAndBrandAsset() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "IPA GaN")
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.ipamanager.app")
        let image = try XCTUnwrap(UIImage(named: "BrandMark")?.cgImage)
        XCTAssertEqual(image.width, image.height)
        XCTAssertGreaterThanOrEqual(image.width, 58 * 3)
        XCTAssertLessThanOrEqual(image.width, 256)
    }
}
