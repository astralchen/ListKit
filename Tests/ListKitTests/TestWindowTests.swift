import UIKit
import XCTest

@MainActor
final class TestWindowTests: XCTestCase {
    func testWindowsKeepIndependentFramesAndViewHierarchies() {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let first = makeTestWindow(frame: frame)
        XCTAssertTrue(first.isHidden)
        let controller = UIViewController()
        first.rootViewController = controller
        first.isHidden = false
        defer { first.isHidden = true }

        let second = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 480, height: 320))
        XCTAssertTrue(second.isHidden)
        XCTAssertNil(second.rootViewController)
        XCTAssertEqual(second.bounds.size, CGSize(width: 480, height: 320))
        XCTAssertEqual(first.frame, frame)
        XCTAssertTrue(controller.view.window === first)
    }
}
