import XCTest

extension XCTestCase {
    /// 读取界面展示的累计次数。首次布局可能已展示过页脚，以滚动前的值为基线。
    @MainActor
    func verifyLifecycleScroll(
        app: XCUIApplication, list: XCUIElement, firstRow: XCUIElement, name: String,
        top: XCUIElement, bottom: XCUIElement, includesBadge: Bool
    ) throws {
        func capture(_ stage: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "\(name)-\(stage)"
            image.lifetime = .keepAlways
            add(image)
        }
        func counts(_ label: XCUIElement) -> [Int] {
            guard label.exists else { return [] }
            return label.label.split(whereSeparator: \.isWhitespace)
                .filter { $0.contains("/") }
                .flatMap { $0.split(separator: "/").compactMap { Int($0) } }
        }
        func check(_ label: XCUIElement, at stage: String, matches: @escaping ([Int]) -> Bool) throws -> [Int] {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                matches(counts(label))
            }, object: nil)
            let result = XCTWaiter.wait(for: [ready], timeout: 8)
            capture(stage)
            let actual = counts(label)
            print("\(name) \(stage): \(label.label)")
            XCTAssertTrue(label.label.contains("Row #1"))
            XCTAssertEqual(firstRow.exists && firstRow.isHittable, stage != "bottom", stage)
            XCTAssertEqual(result, .completed, "\(stage) counts \(actual)")
            return actual
        }

        // 每对数字依次代表 Header、Footer、首行和可选的首个徽标的出现与消失次数。
        let expectedCount = includesBadge ? 8 : 6
        let initial = try check(top, at: "top") { values in
            values.count == expectedCount
                && values[0] == values[1] + 1 && values[2] == values[3]
                && values[4] == values[5] + 1
                && (!includesBadge || values[6] == values[7] + 1)
        }
        guard initial.count == expectedCount else { return }
        list.swipeUp(velocity: .fast)
        let down = zip(initial, [0, 1, 1, 0, 0, 1, 0, 1]).map(+)
        _ = try check(bottom, at: "bottom") { $0 == down }
        list.swipeDown(velocity: .fast)
        _ = try check(top, at: "return") { $0 == initial.map { $0 + 1 } }
    }
}
