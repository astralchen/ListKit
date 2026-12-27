import XCTest

@MainActor
final class AdminTableSelectionUITests: XCTestCase {
    func testNativeMoveKeepsRowOrderAfterApplyingMoreRows() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        XCUIDevice.shared.orientation = .portrait
        app.tabBars["design-scheme-tabs"].buttons["Admin Table"].tap()
        let table = app.tables["admin-table-demo-table"]
        let edit = app.buttons["admin-table-reorder"]
        let first = table.cells["admin-event-mod-1"]
        let third = table.cells["admin-event-mod-3"]
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.midY, third.frame.midY)
        edit.tap()

        // 按住行尾的系统排序手柄，拖到第三行下半部。
        let handle = first.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        let target = third.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.85))
        handle.press(forDuration: 0.3, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertGreaterThan(first.frame.midY, third.frame.midY, table.debugDescription)
        edit.tap()
        table.buttons.matching(identifier: "admin-load-more").firstMatch.tap()
        XCTAssertTrue(table.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '14 active'"))
            .firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(first.frame.midY, third.frame.midY)
    }

    func testRowHeaderAndFooterLifecycleWhileScrolling() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        XCUIDevice.shared.orientation = .portrait
        app.tabBars["design-scheme-tabs"].buttons["Admin Table"].tap()
        let table = app.tables["admin-table-demo-table"]
        table.buttons.matching(identifier: "admin-load-more").firstMatch.tap()
        try verifyLifecycleScroll(
            app: app, list: table, firstRow: table.cells["admin-event-mod-1"], name: "table",
            top: table.staticTexts.matching(identifier: "admin-lifecycle-top").firstMatch,
            bottom: table.staticTexts.matching(identifier: "admin-lifecycle-bottom").firstMatch,
            includesBadge: false)
    }

    func testSectionHeaderAndFooterRespondToIndependentTaps() {
        continueAfterFailure = false
        let originalOrientation = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = originalOrientation
        }
        let tabs = app.tabBars["design-scheme-tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        tabs.buttons["Admin Table"].tap()
        let table = app.tables["admin-table-demo-table"]
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        let header = table.staticTexts.matching(identifier: "moderation-header-taps").firstMatch
        let footer = table.staticTexts.matching(identifier: "moderation-footer-taps").firstMatch
        let rows = (1...3).map { table.cells["admin-event-mod-\($0)"] }

        func check(_ element: XCUIElement, _ label: String, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.label == label
            }, object: nil)
            if XCTWaiter.wait(for: [ready], timeout: 8) != .completed {
                capture("Expected \(label)")
                XCTFail("Expected \(label). \(table.debugDescription)", line: line)
            }
        }
        func tap(_ label: XCUIElement) {
            // 手势绑在分区视图上，提示文字本身不参与命中测试。
            let frame = label.frame
            let bounds = table.frame
            table.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - bounds.minX, dy: frame.midY - bounds.minY))
                .tap()
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        capture("Admin table before tapping")
        check(header, "Tap header")
        XCTAssertEqual(rows.map(\.isSelected), [true, false, true])
        tap(header)
        check(header, "Header taps: 1")
        capture("Admin header after tap")

        table.swipeUp()
        check(footer, "Tap footer")
        tap(footer)
        check(footer, "Footer taps: 1")
        tap(footer)
        check(footer, "Footer taps: 2")
        capture("Admin footer after two taps")

        table.swipeDown()
        check(header, "Header taps: 1")
        tap(header)
        check(header, "Header taps: 2")
        XCTAssertEqual(rows.map(\.isSelected), [true, false, true])
        capture("Admin header after scrolling back")
    }

    func testAdminTableSupportsIndependentMultipleSelection() {
        runSelectionScenario(holdingRefreshes: false)
    }

    func testAdminTableWaitsForDelayedApplyBeforeCheckingSelection() {
        runSelectionScenario(holdingRefreshes: true)
    }

    private struct ProbeState: Decodable {
        let editing: Bool
        let requestedGeneration: Int
        let completedGeneration: Int
        let heldGeneration: Int

        func isComplete(generation: Int) -> Bool {
            requestedGeneration == generation && completedGeneration == generation
        }
    }

    private func runSelectionScenario(holdingRefreshes: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AdminTableSelectionProbe"]
        if holdingRefreshes { app.launchArguments.append("-AdminTableHoldRefreshes") }
        app.launch()
        defer { app.terminate() }
        let tabBar = app.tabBars["design-scheme-tabs"]
        XCTAssertTrue(tabBar.waitForExistence(timeout: 5))
        tabBar.buttons["Admin Table"].tap()
        let table = app.tables["admin-table-demo-table"]
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        let first = table.cells["admin-event-mod-1"]
        let second = table.cells["admin-event-mod-2"]
        let third = table.cells["admin-event-mod-3"]

        let rows = [first, second, third]
        var expectedGeneration = 1
        func readState() -> ProbeState? {
            guard let value = table.value as? String, let data = value.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(ProbeState.self, from: data)
        }
        func selectionMatches(_ expected: [Bool]) -> Bool {
            zip(rows, expected).allSatisfy { $0.exists && $0.isSelected == $1 }
        }
        func isReady(_ expected: [Bool], editing: Bool, generation: Int) -> Bool {
            guard let state = readState() else { return false }
            return state.isComplete(generation: generation)
                && state.editing == editing && selectionMatches(expected)
        }
        func check(
            _ expected: [Bool], editing: Bool, _ stage: String,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            let generation = expectedGeneration
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                isReady(expected, editing: editing, generation: generation)
            }, object: nil)
            let result = XCTWaiter.wait(for: [ready], timeout: 20)
            let actual = rows.map { $0.exists ? $0.isSelected : nil }
            let state = readState()
            let message = "\(stage): expected generation \(generation), editing \(editing), selection \(expected); got \(String(describing: state)), \(actual)"
            if result != .completed || actual != expected.map(Optional.some)
                || state?.editing != editing || state?.isComplete(generation: generation) != true {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Admin Table \(stage) failure"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "Admin Table \(stage) hierarchy"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertEqual(result, .completed, message, file: file, line: line)
            XCTAssertEqual(actual, expected.map(Optional.some), stage, file: file, line: line)
            XCTAssertEqual(state?.editing, editing, stage, file: file, line: line)
            XCTAssertEqual(state?.requestedGeneration, generation, stage, file: file, line: line)
            XCTAssertEqual(state?.completedGeneration, generation, stage, file: file, line: line)
            XCTAssertEqual(state?.heldGeneration, 0, stage, file: file, line: line)
        }
        func tap(
            _ row: XCUIElement, expecting expected: [Bool], editing: Bool, _ stage: String,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            // 由操作序列决定目标代次，不能把尚未接收到请求的旧完成状态当作就绪。
            expectedGeneration += 1
            let generation = expectedGeneration
            row.tap()
            if holdingRefreshes {
                let pending = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    guard let state = readState() else { return false }
                    return state.requestedGeneration == generation
                        && state.completedGeneration == generation - 1
                        && state.heldGeneration == generation
                        && state.editing == editing && selectionMatches(expected)
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 10), .completed,
                               "\(stage): native selection must change before the held apply finishes", file: file, line: line)
                // 与正常等待共用就绪条件；删掉完成代次判断会在这里直接失败。
                XCTAssertFalse(isReady(expected, editing: editing, generation: generation),
                               "\(stage): pending apply must not be ready", file: file, line: line)
                app.buttons["admin-table-resume-render"].tap()
            }
            check(expected, editing: editing, stage, file: file, line: line)
        }
        check([true, false, true], editing: false, "initial controlled selection")
        tap(second, expecting: [true, true, true], editing: false, "select second without clearing others")
        tap(second, expecting: [true, false, true], editing: false, "deselect second")
        tap(first, expecting: [false, false, true], editing: false, "deselect first")
        tap(first, expecting: [true, false, true], editing: false, "reselect first before editing")
        app.buttons["admin-table-reorder"].tap()
        check([true, false, true], editing: true, "enter editing preserves both selections")
        tap(second, expecting: [true, true, true], editing: true, "select while editing")
        tap(first, expecting: [false, true, true], editing: true, "deselect while editing")
        let editingScreenshot = XCTAttachment(screenshot: app.screenshot())
        editingScreenshot.name = "Admin Table editing selection"
        editingScreenshot.lifetime = .keepAlways
        add(editingScreenshot)
        app.buttons["admin-table-reorder"].tap()
        check([false, true, true], editing: false, "exit editing preserves both selections")
        tap(first, expecting: [true, true, true], editing: false, "normal selection and refresh preserve both selections")
        tap(second, expecting: [true, false, true], editing: false, "normal deselection resumes after editing")
        let normalScreenshot = XCTAttachment(screenshot: app.screenshot())
        normalScreenshot.name = "Admin Table normal selection"
        normalScreenshot.lifetime = .keepAlways
        add(normalScreenshot)
    }
}
