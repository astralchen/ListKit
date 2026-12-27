import UIKit
import XCTest

@testable import ListKit

@MainActor final class RefreshMechanismRegressionTests: XCTestCase {

    func testRowLifecyclePairsVisibleRowsAcrossReconfigurationAndScrolling() async {
        let table = TableRefreshRegressionFixture()
        defer { table.close() }
        let grid = CollectionRefreshRegressionFixture()
        defer { grid.close() }
        var appearances: [Int: Int] = [:]
        var disappearances: [Int: Int] = [:]
        func appear(_ context: any ListEventContext) {
            XCTAssertNil(context.supplementaryRole)
            appearances[context.row(as: Int.self) ?? -1, default: 0] += 1
        }
        func disappear(_ context: any ListEventContext) {
            XCTAssertEqual(context.section(as: Int.self), 42)
            disappearances[context.row(as: Int.self) ?? -1, default: 0] += 1
        }

        await table.adapter.apply(transaction: .disabled) {
            TableSection(42) {
                TableRow(1, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
                    .onAppear { cell, context in
                        cell.value = 1
                        appear(context)
                    }
                    .onDisappear(disappear)
                for id in 10..<30 {
                    TableRow(id, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
                }
            }.layout { TableLayout().rowHeight(.fixed(50)) }
        }
        await grid.adapter.apply(transaction: .disabled) {
            ListSection(42) {
                Row(2, model: (), cell: RefreshRegressionCell.self) { _, _, _ in }
                    .onAppear(appear).onDisappear(disappear)
                ProviderRow(3, cell: RefreshRegressionCell.self) { collection, path, _ in
                    collection.lk.dequeue(RefreshRegressionCell.self, for: path)
                }
                .onAppear { cell, context in
                    cell.value = 3
                    appear(context)
                }
                .onDisappear { cell, context in
                    XCTAssertEqual(cell.value, 3)
                    disappear(context)
                }
                for id in 10..<30 {
                    Row(id, model: (), cell: RefreshRegressionCell.self) { _, _, _ in }
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(50))
            }
        }
        func scroll(to offset: CGFloat) {
            for list in [table.table, grid.collection] as [UIScrollView] {
                list.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                list.layoutIfNeeded()
            }
        }
        scroll(to: 0)
        let once = [1: 1, 2: 1, 3: 1]
        XCTAssertEqual(appearances, once)
        _ = await table.adapter.refresh(.row(1), scope: .visible, transaction: .disabled)
        _ = await grid.adapter.refresh(.row(2), scope: .visible, transaction: .disabled)
        XCTAssertEqual(appearances, once)
        XCTAssertTrue(disappearances.isEmpty)
        scroll(to: 600)
        XCTAssertEqual(disappearances, once)
        scroll(to: 0)
        XCTAssertEqual(appearances, [1: 2, 2: 2, 3: 2])
        XCTAssertEqual(disappearances, once)
    }

    func testRowLifecycleIgnoresDuplicateNotificationsAndUsesOriginalPath() {
        let table = UITableView()
        let tableAdapter = TableListAdapter<Int>(tableView: table)
        let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let gridAdapter = CollectionListAdapter<Int>(collectionView: grid)
        let first = IndexPath(item: 0, section: 0)
        let second = IndexPath(item: 1, section: 0)
        var events: [String] = []
        func appear(_ context: any ListEventContext) {
            events.append("+\(context.indexPath.item)")
        }
        func disappear(_ context: any ListEventContext) {
            events.append("-\(context.indexPath.item)")
        }
        tableAdapter.apply(transaction: .disabled) {
            TableSection(42) {
                TableRow(1, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
                    .onAppear { _, _ in XCTFail("Replaced handler") }
                    .onAppear(appear).onDisappear(disappear)
            }
        }
        let tableCell = RefreshRegressionTableCell()
        tableAdapter.tableView(table, didEndDisplaying: tableCell, forRowAt: first)
        tableAdapter.tableView(table, willDisplay: tableCell, forRowAt: first)
        tableAdapter.tableView(table, willDisplay: tableCell, forRowAt: first)
        tableAdapter.tableView(table, didEndDisplaying: tableCell, forRowAt: second)
        tableAdapter.tableView(table, didEndDisplaying: tableCell, forRowAt: first)
        XCTAssertEqual(events, ["+0", "-0"])

        events.removeAll()
        gridAdapter.apply(transaction: .disabled) {
            ListSection(42) {
                for id in 0..<2 {
                    Row(id, model: (), cell: RefreshRegressionCell.self) { _, _, _ in }
                        .onDisappear { _, _ in XCTFail("Replaced handler") }
                        .onAppear(appear).onDisappear(disappear)
                }
            }
        }
        let cell = RefreshRegressionCell()
        gridAdapter.collectionView(grid, willDisplay: cell, forItemAt: first)
        gridAdapter.collectionView(grid, willDisplay: cell, forItemAt: first)
        gridAdapter.collectionView(grid, willDisplay: cell, forItemAt: second)
        gridAdapter.collectionView(grid, didEndDisplaying: cell, forItemAt: first)
        gridAdapter.collectionView(grid, didEndDisplaying: cell, forItemAt: second)
        XCTAssertEqual(events, ["+0", "-0", "+1", "-1"])
    }

    func testSupplementaryLifecycleUsesTypedViewsAndSharedContextAcrossRemoval() async throws {
        let table = TableRefreshRegressionFixture()
        defer { table.close() }
        let grid = CollectionRefreshRegressionFixture()
        defer { grid.close() }
        var appeared: [AnyListIdentity] = []
        var disappeared: [AnyListIdentity] = []
        func appear(_ context: any ListEventContext) {
            XCTAssertEqual(context.section(as: Int.self), 42)
            appeared.append(context.identity)
        }
        func disappear(_ context: any ListEventContext) {
            XCTAssertEqual(context.indexPath.section, 0)
            disappeared.append(context.identity)
        }
        await table.adapter.apply(transaction: .disabled) {
            TableSection(42) {
                TableRow(1, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                TableHeader(1, view: RefreshRegressionHeader.self) { _, _ in }
                    .onAppear { view, context in view.value = 101; appear(context) }
                    .onDisappear(disappear)
                TableFooter(2, view: RefreshRegressionHeader.self) { _, _ in }
                    .onAppear(appear)
                    .onDisappear { view, context in view.value = 102; disappear(context) }
            }.layout { TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(32)).footerHeight(.fixed(32)) }
        }
        let top = UICollectionView.elementKindSectionHeader
        let bottom = UICollectionView.elementKindSectionFooter
        let provider = ProviderSupplementary(4, kind: bottom, view: RefreshRegressionSupplementary.self) {
            collection, kind, path, _ in
            collection.lk.dequeue(RefreshRegressionSupplementary.self, ofKind: kind, for: path)
        }.onAppear(appear).onDisappear { view, context in view.value = 104; disappear(context) }
        let badge = Supplementary(5, kind: "badge", view: RefreshRegressionSupplementary.self) { _, _ in }
            .onAppear { _ in XCTFail("Outer handler must replace the wrapped one") }
            .onDisappear(disappear)
        await grid.adapter.apply(transaction: .disabled) {
            ListSection(42) {
                Row(1, model: (), cell: RefreshRegressionCell.self) { _, _, _ in }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
                    .boundarySupplementaries {
                        BoundarySupplementaryLayout(kind: top, mainAxisSize: .fixed(32), sizingAxis: .vertical, alignment: .top)
                        BoundarySupplementaryLayout(kind: bottom, mainAxisSize: .fixed(32), sizingAxis: .vertical, alignment: .bottom)
                    }
                    .itemSupplementaries {
                        ItemSupplementaryLayout(kind: "badge",
                            size: .init(width: .absolute(20), height: .absolute(20)), itemAnchor: .topTrailing)
                    }
            } supplementaries: {
                SectionSupplementary(3, kind: top, view: RefreshRegressionSupplementary.self) { _, _ in }
                    .onAppear { view, context in view.value = 103; appear(context) }
                    .onDisappear(disappear)
                SectionSupplementary(provider)
                SectionSupplementary(badge).onAppear { view, context in view.value = 105; appear(context) }
            }
        }
        grid.collection.layoutIfNeeded()
        let header = try XCTUnwrap(table.table.headerView(forSection: 0) as? RefreshRegressionHeader)
        let footer = try XCTUnwrap(table.table.footerView(forSection: 0) as? RefreshRegressionHeader)
        func visible(_ kind: String) throws -> RefreshRegressionSupplementary {
            try XCTUnwrap(grid.collection.visibleSupplementaryViews(ofKind: kind).first as? RefreshRegressionSupplementary)
        }
        let providerView = try visible(bottom)
        XCTAssertEqual(header.value, 101)
        XCTAssertEqual(try visible(top).value, 103)
        XCTAssertEqual(try visible("badge").value, 105)
        XCTAssertEqual(Set(appeared).count, 5)
        await table.adapter.apply(transaction: .disabled) {}
        await grid.adapter.apply(transaction: .disabled) {}
        XCTAssertEqual(footer.value, 102)
        XCTAssertEqual(providerView.value, 104)
        XCTAssertEqual(disappeared.count, appeared.count)
        XCTAssertEqual(Set(disappeared), Set(appeared))
    }

    func testSupplementaryEndMatchesOriginalDisplayAndIgnoresLateNotifications() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        let view = RefreshRegressionHeader()
        var ends: [String] = []
        func section(_ version: String) -> TableSection<Int> {
            TableSection(42) {} supplementaries: {
                TableHeader(7, view: RefreshRegressionHeader.self) { _, _ in }
                    .refresh(when: .never)
                    .onDisappear { v, context in
                        if v === view { ends.append("\(version) \(context.indexPath.section)") }
                    }
                TableFooter(7, view: RefreshRegressionHeader.self) { _, _ in }
                    .onDisappear { v, _ in if v === view { ends.append("footer") } }
            }
        }
        await f.adapter.apply(transaction: .disabled) { section("first") }
        f.adapter.tableView(f.table, willDisplayHeaderView: view, forSection: 0)
        await f.adapter.apply(transaction: .disabled) { section("next") }
        f.adapter.tableView(f.table, didEndDisplayingHeaderView: view, forSection: 1)
        f.adapter.tableView(f.table, didEndDisplayingHeaderView: view, forSection: 0)
        f.adapter.tableView(f.table, willDisplayFooterView: view, forSection: 0)
        f.adapter.tableView(f.table, didEndDisplayingHeaderView: view, forSection: 0)
        XCTAssertEqual(ends, ["first 0"])
        f.adapter.tableView(f.table, didEndDisplayingFooterView: view, forSection: 0)
        XCTAssertEqual(ends, ["first 0", "footer"])
    }

    func testSharedTapHandlerRoutesTableAndCollectionSupplementaryEvents() async throws {
        struct Tap: ListEvent { let role: ListSupplementaryRole }
        let table = TableRefreshRegressionFixture()
        defer { table.close() }
        let grid = CollectionRefreshRegressionFixture()
        defer { grid.close() }
        var roles: [ListSupplementaryRole] = []
        func tap(_ context: any ListEventContext) {
            XCTAssertEqual(context.section(as: Int.self), 42)
            XCTAssertEqual(context.item(as: Int.self), 7)
            XCTAssertEqual(context.indexPath.section, 0)
            guard let role = context.supplementaryRole else { return XCTFail("Missing role") }
            context.send(Tap(role: role))
        }
        table.adapter.onEvent(Tap.self) { [weak table] event, context in
            XCTAssertTrue(context.tableView === table?.table)
            roles.append(event.role)
        }
        grid.adapter.onEvent(Tap.self) { [weak grid] event, context in
            XCTAssertTrue(context.collectionView === grid?.collection)
            roles.append(event.role)
        }
        await table.adapter.apply(transaction: .disabled) {
            TableSection(42) {
                TableRow(1, model: (), cell: RefreshRegressionTableCell.self) { _, _, context in
                    XCTAssertNil(context.supplementaryRole)
                }
            } supplementaries: {
                TableHeader(7, view: RefreshRegressionHeader.self) { _, _ in }.onTapGesture(tap)
                TableFooter(7, view: RefreshRegressionHeader.self) { _, _ in }.onTapGesture(tap)
            }.layout { TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(32)).footerHeight(.fixed(32)) }
        }
        let top = UICollectionView.elementKindSectionHeader
        let bottom = UICollectionView.elementKindSectionFooter
        let badge = Supplementary(7, kind: "badge", view: RefreshRegressionSupplementary.self) { _, _ in }
            .onTapGesture(tap)
        let footer = ProviderSupplementary(7, kind: bottom, view: RefreshRegressionSupplementary.self) {
            collection, kind, path, _ in
            collection.lk.dequeue(RefreshRegressionSupplementary.self, ofKind: kind, for: path)
        }.onTapGesture(tap)
        await grid.adapter.apply(transaction: .disabled) {
            ListSection(42) {
                Row(1, model: (), cell: RefreshRegressionCell.self) { _, _, context in
                    XCTAssertNil(context.supplementaryRole)
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
                    .boundarySupplementaries {
                        BoundarySupplementaryLayout(kind: top, mainAxisSize: .fixed(32), sizingAxis: .vertical, alignment: .top)
                        BoundarySupplementaryLayout(kind: bottom, mainAxisSize: .fixed(32), sizingAxis: .vertical, alignment: .bottom)
                    }
                    .itemSupplementaries {
                        ItemSupplementaryLayout(kind: "badge",
                            size: .init(width: .absolute(20), height: .absolute(20)), itemAnchor: .topTrailing)
                    }
            } supplementaries: {
                SectionSupplementary(7, kind: top, view: RefreshRegressionSupplementary.self) { _, _ in }
                    .onTapGesture(tap)
                SectionSupplementary(footer)
                SectionSupplementary(badge)
            }
        }
        grid.collection.layoutIfNeeded()
        // 保留视图模拟进入复用池，避免把视图释放误判为已主动解绑。
        var bindings: [(UIView, ListTapGestureRecognizer)] = []
        func invoke(_ view: UIView?) throws {
            let view = try XCTUnwrap(view)
            let handlers = view.gestureRecognizers?.compactMap { $0 as? ListTapGestureRecognizer }
            XCTAssertEqual(handlers?.count, 1)
            let gesture = try XCTUnwrap(handlers?.first)
            bindings.append((view, gesture))
            gesture.invoke()
        }
        try invoke(table.table.headerView(forSection: 0))
        try invoke(table.table.footerView(forSection: 0))
        for kind in [top, bottom, "badge"] {
            try invoke(grid.collection.visibleSupplementaryViews(ofKind: kind).first)
        }
        XCTAssertEqual(roles, [.header, .footer, .header, .footer, .custom(kind: "badge")])
        for target in [ListRefreshTarget.section(42), .all] {
            await table.adapter.refresh(target, transaction: .disabled)
            try invoke(table.table.headerView(forSection: 0))
            try invoke(table.table.footerView(forSection: 0))
        }
        XCTAssertEqual(roles.suffix(4), [.header, .footer, .header, .footer])
        await table.adapter.apply(transaction: .disabled) {}
        await grid.adapter.apply(transaction: .disabled) {}
        for (view, gesture) in bindings {
            XCTAssertNil(gesture.view, "\(view)")
            XCTAssertNil(gesture.handler, "\(view)")
        }
    }

    func testHeaderAndFooterTapHandlersFollowLatestDescriptionWithoutReconfiguration() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        var taps: [String] = []
        func section(_ version: Int?) -> TableSection<Int> {
            TableSection(42) {
                TableRow(0, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                if let version {
                    TableHeader(7, view: RefreshRegressionHeader.self) { _, _ in }
                        .onTapGesture { context in
                            XCTAssertEqual(context.sectionID, AnyListID(42))
                            XCTAssertEqual(context.itemID, AnyListID(7))
                            taps.append("header \(version)")
                        }
                        .onAppear { _, _ in }
                        .refresh(when: .never)
                } else {
                    TableHeader(7, view: RefreshRegressionHeader.self) { _, _ in }
                }
                if let version {
                    TableFooter(7, view: RefreshRegressionHeader.self) { _, _ in }
                        .refresh(when: .never)
                        .onTapGesture { _ in taps.append("footer \(version)") }
                        .onDisappear { _, _ in }
                } else {
                    TableFooter(7, view: RefreshRegressionHeader.self) { _, _ in }
                }
            }.layout { TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(32)).footerHeight(.fixed(32)) }
                .selectionMode(.none)
        }
        await f.adapter.apply(transaction: .disabled) { section(1) }
        let header = try XCTUnwrap(f.table.headerView(forSection: 0))
        let footer = try XCTUnwrap(f.table.footerView(forSection: 0))
        let external = UITapGestureRecognizer()
        header.addGestureRecognizer(external)
        func handlers(_ view: UIView) -> [ListTapGestureRecognizer] {
            (view.gestureRecognizers ?? []).compactMap { $0 as? ListTapGestureRecognizer }
        }
        try XCTUnwrap(handlers(header).first).invoke()
        try XCTUnwrap(handlers(footer).first).invoke()
        let update = await f.adapter.apply(transaction: .disabled) { section(2) }
        XCTAssertEqual(update.refreshMetrics.visibleReconfiguredSupplementaryCount, 0)
        XCTAssertTrue(header === f.table.headerView(forSection: 0))
        XCTAssertTrue(footer === f.table.footerView(forSection: 0))
        XCTAssertEqual(handlers(header).count, 1)
        XCTAssertEqual(handlers(footer).count, 1)
        try XCTUnwrap(handlers(header).first).invoke()
        try XCTUnwrap(handlers(footer).first).invoke()
        XCTAssertEqual(taps, ["header 1", "footer 1", "header 2", "footer 2"])
        XCTAssertNil(f.table.indexPathForSelectedRow)
        await f.adapter.apply(transaction: .disabled) { section(nil) }
        XCTAssertTrue(handlers(header).isEmpty)
        XCTAssertTrue(handlers(footer).isEmpty)
        XCTAssertTrue(header.gestureRecognizers?.contains(external) == true)
    }

    func testTableSupplementaryVariantAndVisibleTransitions() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int, variant: String = "primary") -> TableSection<Int> {
            TableSection(0) {
                TableRow(1, model: (), cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                TableHeader(1, view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .variant(variant).contentTransition(.opacity(duration: 0.01))
                    .refresh(id: version, when: .everyApply, scope: .visible)
                TableFooter(1, view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(id: version, scope: .visible)
                    .contentTransition(.opacity(duration: 0.01)).variant(variant)
            }.layout { TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(32)).footerHeight(.fixed(32)) }
        }
        let initial = section(0)
        XCTAssertNotEqual(initial.header?.identity, initial.footer?.identity)
        XCTAssertEqual(initial.header?.identity.variant, AnyListID("primary"))
        XCTAssertEqual(initial.footer?.identity.variant, AnyListID("primary"))
        await f.adapter.apply(transaction: .disabled) { initial }
        let animated = ListTransaction.disabled.contentAnimation(.enabled)
        let changed = await f.adapter.apply(transaction: animated) { section(1) }
        XCTAssertEqual(changed.animation.contentTransitionCount, 2)
        let stable = await f.adapter.apply(transaction: animated) { section(1) }
        XCTAssertEqual(stable.animation.contentTransitionCount, 0)
        let targeted = await f.adapter.refresh([.header, .footer], scope: .visible, transaction: animated)
        XCTAssertEqual(targeted.animation.contentTransitionCount, 2)
        let disabled = await f.adapter.refresh(.header, scope: .visible, transaction: .disabled)
        XCTAssertEqual(disabled.animation.contentTransitionCount, 0)
        let replaced = await f.adapter.apply(transaction: .disabled) { section(1, variant: "new") }
        XCTAssertEqual(replaced.refreshMetrics.reloadedSectionCount, 1)
    }

    func testWrappedProviderSupportsDisplayAndVisibleReconfigurationWithoutDequeuing() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        var dequeues = 0
        var appearances = 0
        var disappearances = 0
        var updates = 0
        let kind = UICollectionView.elementKindSectionHeader
        let provider = ProviderSupplementary(7, kind: kind, view: RefreshRegressionSupplementary.self) {
            collection, elementKind, indexPath, _ in
            dequeues += 1
            return collection.lk.dequeue(RefreshRegressionSupplementary.self, ofKind: elementKind, for: indexPath)
        } configureVisibleView: { view, context in
            XCTAssertEqual(context.itemID, AnyListID(7))
            XCTAssertEqual(context.identity.variant, AnyListID("primary"))
            updates += 1
            view.value = updates
        }
        .variant("primary")
        .contentTransition(.opacity(duration: 0.01))
        .onAppear { _, _ in appearances += 1 }
        .onDisappear { _, _ in disappearances += 1 }
        await f.adapter.apply(transaction: .disabled) {
            ListSection(0) {
                Row(0, model: (), cell: RefreshRegressionCell.self) { _, _, _ in }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: kind, size: .init(width: .fractionalWidth(1), height: .absolute(30)), alignment: .top)
                }
            } supplementaries: {
                SectionSupplementary(provider).onTapGesture { _ in }.refresh(when: .never)
            }
        }
        f.collection.layoutIfNeeded()
        let view = try XCTUnwrap(f.collection.visibleSupplementaryViews(ofKind: kind).first as? RefreshRegressionSupplementary)
        XCTAssertGreaterThan(appearances, 0)
        let initialDequeues = dequeues
        let targeted = await f.adapter.refresh(.header(7), scope: .visible, transaction: .disabled.contentAnimation(.enabled))
        XCTAssertEqual(targeted.animation.contentTransitionCount, 1)
        XCTAssertEqual(targeted.refreshMetrics.visibleReconfiguredSupplementaryCount, 1)
        XCTAssertEqual(dequeues, initialDequeues)
        XCTAssertEqual(view.value, 1)
        await f.adapter.apply(transaction: .disabled) { }
        XCTAssertGreaterThan(disappearances, 0)
    }

    func testSectionRefreshCoversOnlyItsOwnRowsAndHeader() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ id: Int) -> TableSection<Int> {
            TableSection(id) {
                TableRow(1, model: id, cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                TableHeader(view: RefreshRegressionHeader.self) { _, _ in }
            }
            .layout { TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(30)) }
        }
        await f.adapter.apply(transaction: .disabled) {
            section(10)
            section(20)
        }
        let mixed = await f.adapter.refresh(
            [.section(10), .section(10), .row(1), .header], transaction: .disabled)
        XCTAssertEqual(mixed.requestedTargetCount, 3)
        XCTAssertEqual(mixed.matchedTargetCount, 5)
        XCTAssertEqual(mixed.refreshMetrics, ListRefreshMetrics(
            snapshotReconfiguredRowCount: 1, visibleReconfiguredSupplementaryCount: 1, reloadedSectionCount: 1))

        let missed = await f.adapter.refresh(.section(10), in: 20, transaction: .disabled)
        XCTAssertEqual(missed.matchedTargetCount, 0)
        XCTAssertEqual(missed.refreshMetrics, .zero)
        let scoped = await f.adapter.refresh(.all, in: 20, transaction: .disabled)
        XCTAssertEqual(scoped.refreshMetrics, ListRefreshMetrics(reloadedSectionCount: 1))
    }

    func testFullRefreshSupersedesOtherTargetsAndVisibleScopeOnlyReloadsVisibleSections() async {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ id: Int) -> ListSection<Int> {
            ListSection(id) {
                Row(id, model: id, cell: RefreshRegressionCell.self) { _, _, _ in }
                    .refresh(when: .everyApply)
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(1000))
            }
        }
        await f.adapter.apply(transaction: .disabled) {
            section(10)
            section(20)
        }
        let visible = await f.adapter.refresh(.all, scope: .visible, transaction: .disabled)
        XCTAssertEqual(visible.matchedTargetCount, 1)
        XCTAssertEqual(visible.refreshMetrics, ListRefreshMetrics(reloadedSectionCount: 1))
        let hidden = await f.adapter.refresh(.section(20), scope: .visible, transaction: .disabled)
        XCTAssertEqual(hidden.matchedTargetCount, 0)
        let full = await f.adapter.refresh(
            [.row(10), .section(20), .all, .all], transaction: .disabled, transition: .identity)
        XCTAssertEqual(full.animation.completionState, .completed)
        XCTAssertEqual(full.requestedTargetCount, 3)
        XCTAssertEqual(full.matchedTargetCount, 1)
        XCTAssertEqual(full.refreshMetrics.snapshotReconfiguredRowCount, 0)
        XCTAssertEqual(full.refreshMetrics.reloadedSectionCount, 0)
        XCTAssertEqual(full.refreshMetrics.visibleReconfiguredRowCount, 1)
        XCTAssertEqual(full.refreshMetrics, f.adapter.lastApplySummary.refreshMetrics)
    }

    func testFullRefreshDoesNotReportApplyOnlyRowOrHeaderReloads() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        await f.adapter.apply(transaction: .disabled) {
            TableSection(0) {
                TableRow(1, model: 1, cell: RefreshRegressionTableCell.self) { _, _, _ in }
                    .refresh(when: .everyApply, action: .reload)
            }
            TableSection(1) {
            } supplementaries: {
                TableHeader(view: RefreshRegressionHeader.self) { _, _ in }
                    .refresh(when: .everyApply, action: .reload)
            }.layout { TableLayout().headerHeight(.fixed(30)) }
        }
        let done = expectation(description: "full refresh")
        let submitted = f.adapter.refresh(.all, transaction: .disabled, transition: .identity) { result in
            XCTAssertEqual(result.animation.completionState, .completed)
            XCTAssertEqual(result.refreshMetrics.reloadedRowCount, 0)
            XCTAssertEqual(result.refreshMetrics.reloadedSectionCount, 0)
            XCTAssertEqual(result.refreshMetrics.visibleReconfiguredRowCount, 1)
            XCTAssertEqual(result.refreshMetrics, f.adapter.lastApplySummary.refreshMetrics)
            done.fulfill()
        }
        XCTAssertEqual(submitted.animation.completionState, .submitted)
        XCTAssertEqual(submitted.refreshMetrics, .zero)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(f.adapter.lastApplySummary.keptSectionCount, 2)
        XCTAssertEqual(f.adapter.lastApplySummary.keptRowCount, 1)
    }

    func testCoalescedLayoutChangeFinishesBeforeUsingNewSignature() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ height: CGFloat) -> ListSection<Int> {
            ListSection(0) {
                Row(0, model: 0, cell: RefreshRegressionCell.self) { _, _, _ in }
                    .refresh(when: .never)
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(height))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(40) }
        let generation = f.adapter.layoutInvalidationGeneration
        let done = expectation(description: "coalesced layout updates")
        done.expectedFulfillmentCount = 2
        f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(120) }
        f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(120) }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(f.adapter.layoutInvalidationGeneration, generation + 1)
        let cell = try XCTUnwrap(f.collection.cellForItem(at: IndexPath(item: 0, section: 0)))
        XCTAssertEqual(cell.frame.height, 120, accuracy: 1)
    }

    func testUnversionedHeaderAndFooterSkipDefaultRefreshButHonorAutomatic() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ value: Int, automatic: Bool = false) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                let header: TableSectionSupplementary<Int, RefreshRegressionHeader> = TableHeader(view: RefreshRegressionHeader.self) { view, _ in
                    view.value = value
                }
                automatic ? header.refresh(.automatic) : header
                let footer: TableSectionSupplementary<Int, RefreshRegressionHeader> = TableFooter(view: RefreshRegressionHeader.self) { view, _ in
                    view.value = value
                }
                automatic ? footer.refresh(.automatic) : footer
            }
            .layout {
                TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(30)).footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(1) }
        let header = try XCTUnwrap(f.table.headerView(forSection: 0) as? RefreshRegressionHeader)
        let footer = try XCTUnwrap(f.table.footerView(forSection: 0) as? RefreshRegressionHeader)
        let unchanged = await f.adapter.apply(transaction: .disabled) { section(2) }
        XCTAssertEqual(unchanged.refreshMetrics.visibleReconfiguredSupplementaryCount, 0)
        XCTAssertEqual(header.value, 1)
        XCTAssertEqual(footer.value, 1)

        let refreshed = await f.adapter.apply(transaction: .disabled) { section(3, automatic: true) }
        XCTAssertEqual(refreshed.refreshMetrics.visibleReconfiguredSupplementaryCount, 2)
        XCTAssertEqual(header.value, 3)
        XCTAssertEqual(footer.value, 3)
    }

    func testPreparedTableHeaderReconfiguresBeforeDisplayOnlyForAllMatching() async throws {
        for scope in [ListRefreshScope.allMatching, .visible] {
            let f = TableRefreshRegressionFixture()
            defer { f.close() }
            var displayedValue = 0
            func section(_ value: Int) -> TableSection<Int> {
                TableSection(1) {
                    TableRow(1, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in }
                } supplementaries: {
                    TableHeader(view: RefreshRegressionHeader.self) { view, _ in view.value = value }
                        .refresh(id: value, when: .idChanges, scope: scope, action: .reconfigure(layout: .invalidate))
                        .onAppear { view, _ in displayedValue = view.value }
                }.layout { TableLayout().headerHeight(.fixed(30)) }
            }
            let first = TableSection(0) {
                TableRow(0, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in }
            }.layout { TableLayout().rowHeight(.fixed(1000)) }
            await f.adapter.apply(transaction: .disabled) {
                first
                section(1)
            }
            // 模拟 UIKit 提前请求视图，延后到下一次 apply 完成后才发出 willDisplay。
            let header = try XCTUnwrap(
                f.adapter.tableView(f.table, viewForHeaderInSection: 1) as? RefreshRegressionHeader)
            XCTAssertEqual(header.value, 1)
            let result = await f.adapter.apply(transaction: .disabled) {
                first
                section(2)
            }
            XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, 0)
            XCTAssertEqual(result.refreshMetrics.reloadedSectionCount, 0)
            XCTAssertEqual(result.animation.layoutInvalidated, scope == .allMatching)
            XCTAssertEqual(header.value, 1)
            f.adapter.tableView(f.table, willDisplayHeaderView: header, forSection: 1)
            XCTAssertEqual(displayedValue, scope == .allMatching ? 2 : 1)
            f.adapter.tableView(f.table, didEndDisplayingHeaderView: header, forSection: 1)
        }
    }

    func testCollectionFooterScopeControlsOffscreenRefreshAndSectionReload() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ value: Int, scope: ListRefreshScope, action: ListRefreshAction) -> ListSection<Int> {
            ListSection(0) {
                for id in 0..<25 {
                    Row(id, model: id, cell: RefreshRegressionCell.self) { _, _, _ in }
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: "footer", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
                        alignment: .bottom)
                }
            } supplementaries: {
                SectionSupplementary(kind: "footer", view: RefreshRegressionSupplementary.self) { view, _ in
                    view.value = value
                }.refresh(id: value, when: .idChanges, scope: scope, action: action)
            }
        }
        let invalidate = ListRefreshAction.reconfigure(layout: .invalidate)
        await f.adapter.apply(transaction: .disabled) { section(1, scope: .allMatching, action: invalidate) }
        f.collection.layoutIfNeeded()
        XCTAssertTrue(f.collection.visibleSupplementaryViews(ofKind: "footer").isEmpty)
        let visible = await f.adapter.apply(transaction: .disabled) {
            section(2, scope: .visible, action: invalidate)
        }
        XCTAssertFalse(visible.animation.layoutInvalidated)
        let all = await f.adapter.apply(transaction: .disabled) {
            section(3, scope: .allMatching, action: invalidate)
        }
        XCTAssertTrue(all.animation.layoutInvalidated)
        XCTAssertEqual(all.refreshMetrics, .zero)
        let skipped = await f.adapter.apply(transaction: .disabled) {
            section(4, scope: .visible, action: .reload)
        }
        XCTAssertEqual(skipped.refreshMetrics.reloadedSectionCount, 0)
        let reload = await f.adapter.apply(transaction: .disabled) {
            section(5, scope: .allMatching, action: .reload)
        }
        XCTAssertEqual(reload.refreshMetrics.reloadedSectionCount, 1)
        f.collection.layoutIfNeeded()
        f.collection.contentOffset.y = f.collection.contentSize.height - f.collection.bounds.height
        f.collection.layoutIfNeeded()
        let footer = try XCTUnwrap(
            f.collection.visibleSupplementaryViews(ofKind: "footer").first as? RefreshRegressionSupplementary)
        XCTAssertEqual(footer.value, 5)
        let displayed = await f.adapter.apply(transaction: .disabled) {
            section(6, scope: .visible, action: .reload)
        }
        XCTAssertEqual(displayed.refreshMetrics.reloadedSectionCount, 1)
    }

    func testTableStableHeaderAndFooterRefreshWithoutReloadingRows() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        var rowConfigurations = 0
        func section(_ version: Int) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in
                    rowConfigurations += 1
                }.refresh(when: .never)
            } supplementaries: {
                TableHeader(view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(id: version)
                TableFooter(view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(id: version)
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .headerHeight(.fixed(30))
                    .footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        let header = try XCTUnwrap(f.table.headerView(forSection: 0))
        let footer = try XCTUnwrap(f.table.footerView(forSection: 0))
        rowConfigurations = 0
        let summary = await f.adapter.apply(transaction: .disabled) { section(1) }
        XCTAssertEqual(summary.refreshMetrics.reloadedSectionCount, 0)
        XCTAssertEqual(summary.refreshMetrics.visibleReconfiguredSupplementaryCount, 2)
        XCTAssertEqual(rowConfigurations, 0)
        XCTAssertTrue(f.table.headerView(forSection: 0) === header)
        XCTAssertTrue(f.table.footerView(forSection: 0) === footer)
        XCTAssertEqual((header as? RefreshRegressionHeader)?.value, 1)
        XCTAssertEqual((footer as? RefreshRegressionHeader)?.value, 1)
    }

    func testTableSupplementaryPresenceChangesWithNeverTrigger() async throws {
        for animated in [false, true] {
            let f = TableRefreshRegressionFixture()
            defer { f.close() }
            func section(_ hasSupplementaries: Bool) -> TableSection<Int> {
                TableSection(0) {
                    TableRow(0, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in }
                        .refresh(when: .never)
                } supplementaries: {
                    if hasSupplementaries {
                        TableHeader(view: RefreshRegressionHeader.self) { view, _ in view.value = 1 }
                            .refresh(when: .never)
                    }
                    if hasSupplementaries {
                        TableFooter(view: RefreshRegressionHeader.self) { view, _ in view.value = 1 }
                            .refresh(when: .never)
                    }
                }
                .layout {
                    TableLayout()
                        .rowHeight(.fixed(40))
                        .headerHeight(.fixed(30))
                        .footerHeight(.fixed(30))
                }
                .selectionMode(.single)
            }
            await f.adapter.apply(transaction: .disabled) { section(false) }
            let selected = IndexPath(row: 0, section: 0)
            f.table.selectRow(at: selected, animated: false, scrollPosition: .none)
            let transaction = ListTransaction(animation: animated ? .enabled : .disabled)
            let added = await f.adapter.apply(transaction: transaction) { section(true) }
            XCTAssertEqual(added.refreshMetrics.reloadedSectionCount, 1)
            XCTAssertEqual(added.refreshMetrics.visibleReconfiguredSupplementaryCount, 0)
            XCTAssertEqual((f.table.headerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
            XCTAssertEqual((f.table.footerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
            XCTAssertEqual(f.table.indexPathForSelectedRow, selected)
            let removed = await f.adapter.apply(transaction: transaction) { section(false) }
            XCTAssertEqual(removed.refreshMetrics.reloadedSectionCount, 1)
            // 移除自定义内容后 UIKit 可以创建系统默认的空 header/footer；
            // 验证旧自定义视图已退出，而不是要求系统连占位视图也必须删除。
            XCTAssertFalse(f.table.headerView(forSection: 0) is RefreshRegressionHeader)
            XCTAssertFalse(f.table.footerView(forSection: 0) is RefreshRegressionHeader)
            XCTAssertEqual(f.table.indexPathForSelectedRow, selected)
        }
    }

    func testCollectionReentrantTargetedRefreshWaitsForQueuedApply() async {
        for reloadSection in [false, true] {
            let f = CollectionRefreshRegressionFixture()
            defer { f.close() }
            func section(_ value: Int) -> ListSection<Int> {
                ListSection(0) {
                    Row(0, model: value, cell: RefreshRegressionCell.self) { cell, value, _ in
                        cell.value = value
                    }
                } layout: {
                    GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
                }
            }
            await f.adapter.apply(transaction: .disabled) { section(0) }
            let transaction = ListTransaction(animation: .disabled, updatePolicy: .serial)
            let done = expectation(description: "queued apply precedes targeted refresh")
            done.expectedFulfillmentCount = 3
            var order: [Int] = []
            f.adapter.apply(
                transaction: transaction,
                completion: { _ in
                    order.append(1)
                    done.fulfill()
                    let complete: (ListRefreshSummary) -> Void = { _ in
                        order.append(3)
                        done.fulfill()
                    }
                    if reloadSection {
                        f.adapter.refresh(.section(0), transaction: transaction, completion: complete)
                    } else {
                        f.adapter.refresh(.row(0), transaction: transaction, completion: complete)
                    }
                }
            ) { section(1) }
            f.adapter.apply(
                transaction: transaction,
                completion: { _ in
                    order.append(2)
                    done.fulfill()
                }
            ) { section(2) }
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual(order, [1, 2, 3])
            XCTAssertEqual(
                (f.collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? RefreshRegressionCell)?
                    .value, 2)
        }
    }
    func testTableReentrantTargetedRefreshWaitsForQueuedApply() async {
        for reloadSection in [false, true] {
            let f = TableRefreshRegressionFixture()
            defer { f.close() }
            func section(_ value: Int) -> TableSection<Int> {
                TableSection(0) {
                    TableRow(0, model: value, cell: RefreshRegressionTableCell.self) { cell, value, _ in
                        cell.value = value
                    }
                }
                .layout { TableLayout().rowHeight(.fixed(40)) }
            }
            await f.adapter.apply(transaction: .disabled) { section(0) }
            let transaction = ListTransaction(animation: .disabled, updatePolicy: .serial)
            let done = expectation(description: "queued apply precedes targeted refresh")
            done.expectedFulfillmentCount = 3
            var order: [Int] = []
            f.adapter.apply(
                transaction: transaction,
                completion: { _ in
                    order.append(1)
                    done.fulfill()
                    let complete: (ListRefreshSummary) -> Void = { _ in
                        order.append(3)
                        done.fulfill()
                    }
                    if reloadSection {
                        f.adapter.refresh(.section(0), transaction: transaction, completion: complete)
                    } else {
                        f.adapter.refresh(.row(0), transaction: transaction, completion: complete)
                    }
                }
            ) { section(1) }
            f.adapter.apply(
                transaction: transaction,
                completion: { _ in
                    order.append(2)
                    done.fulfill()
                }
            ) { section(2) }
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual(order, [1, 2, 3])
            XCTAssertEqual(
                (f.table.cellForRow(at: IndexPath(item: 0, section: 0)) as? RefreshRegressionTableCell)?
                    .value, 2)
        }
    }

    func testUnversionedRowKeepsVisibleContentUntilExplicitReconfiguration() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ value: Int, force: Bool = false) -> ListSection<Int> {
            ListSection(0) {
                let row = Row(0, model: value, cell: RefreshRegressionCell.self) { cell, model, _ in
                    cell.value = model
                }
                if force { row.refresh(when: .everyApply) } else { row }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
            }
        }

        await f.adapter.apply(transaction: .disabled) { section(1) }
        f.collection.layoutIfNeeded()
        let path = IndexPath(item: 0, section: 0)
        let original = try XCTUnwrap(f.collection.cellForItem(at: path) as? RefreshRegressionCell)
        let stable = await f.adapter.apply(transaction: .disabled) { section(2) }
        XCTAssertEqual(stable.refreshMetrics.snapshotReconfiguredRowCount, 0)
        XCTAssertEqual(stable.refreshMetrics.visibleReconfiguredRowCount, 0)
        XCTAssertEqual(stable.refreshMetrics.reloadedRowCount, 0)
        XCTAssertTrue(f.collection.cellForItem(at: path) === original)
        XCTAssertEqual(original.value, 1)

        let explicit = await f.adapter.refresh(.row(0), transaction: .disabled)
        XCTAssertEqual(explicit.refreshMetrics.snapshotReconfiguredRowCount, 1)
        XCTAssertEqual(original.value, 2)

        let forced = await f.adapter.apply(transaction: .disabled) { section(3, force: true) }
        XCTAssertEqual(forced.refreshMetrics.snapshotReconfiguredRowCount, 1)
        XCTAssertEqual(original.value, 3)
    }

    func testDefaultRefreshResizesEstimatedRowAndMovesFollowingCell() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        let middle = IndexPath(item: 1, section: 0)
        let last = IndexPath(item: 2, section: 0)

        for (index, height) in [CGFloat(40), 140, 40].enumerated() {
            let summary = await f.adapter.apply(transaction: .disabled) {
                ListSection(0) {
                    for id in 0..<3 {
                        let size: CGFloat = id == 1 ? height : 40
                        Row(id, model: size, cell: RefreshRegressionSizingCell.self) { cell, value, _ in
                            cell.measuredHeight = value
                        }
                        .refresh(id: size)
                    }
                } layout: {
                    GridLayout(tracks: 1).itemMainAxisSize(.estimated(60)).lineSpacing(20)
                }
            }
            f.collection.layoutIfNeeded()
            let cell = try XCTUnwrap(f.collection.cellForItem(at: middle))
            let next = try XCTUnwrap(f.collection.cellForItem(at: last))
            XCTAssertEqual(cell.frame.minY, 60, accuracy: 0.5)
            XCTAssertEqual(cell.frame.height, height, accuracy: 0.5)
            XCTAssertEqual(next.frame.minY - cell.frame.maxY, 20, accuracy: 0.5)
            XCTAssertEqual(summary.refreshMetrics.snapshotReconfiguredRowCount, index == 0 ? 0 : 1)
            XCTAssertEqual(summary.refreshMetrics.visibleReconfiguredRowCount, 0)
        }
    }

    func testDefaultTableRefreshOnlyReconfiguresChangedIdentitiesIncludingOffscreenRows() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> TableSection<Int> {
            TableSection(0) {
                for id in 0...11 {
                    let value = id == 0 || id == 11 ? version : 0
                    TableRow(id, model: value, cell: RefreshRegressionTableCell.self) { cell, model, _ in
                        cell.value = model
                    }
                    .refresh(id: value)
                }
                TableRow(12, model: version, cell: RefreshRegressionTableCell.self) { cell, model, _ in
                    cell.value = model
                }
            }
            .layout { TableLayout().rowHeight(.fixed(40)) }
        }

        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.table.layoutIfNeeded()
        XCTAssertNil(f.table.cellForRow(at: IndexPath(row: 11, section: 0)))
        let changed = await f.adapter.apply(transaction: .disabled) { section(1) }
        XCTAssertEqual(changed.refreshMetrics.snapshotReconfiguredRowCount, 2)
        XCTAssertEqual(changed.refreshMetrics.visibleReconfiguredRowCount, 0)
        let first = try XCTUnwrap(f.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? RefreshRegressionTableCell)
        XCTAssertEqual(first.value, 1)
        let unchanged = await f.adapter.apply(transaction: .disabled) { section(1) }
        XCTAssertEqual(unchanged.refreshMetrics.snapshotReconfiguredRowCount, 0)
    }

    func testVisibleInvalidateRemeasuresCell() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ height: Int) -> ListSection<Int> {
            ListSection(0) {
                Row(0, model: height, cell: RefreshRegressionSizingCell.self) { cell, model, _ in
                    cell.measuredHeight = CGFloat(model)
                }
                .refresh(
                    id: height,
                    when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.estimated(40))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(40) }
        f.collection.layoutIfNeeded()
        let path = IndexPath(item: 0, section: 0)
        XCTAssertEqual(try XCTUnwrap(f.collection.cellForItem(at: path)).frame.height, 40, accuracy: 1)
        let result = await f.adapter.apply(transaction: .disabled) { section(120) }
        XCTAssertTrue(result.animation.layoutInvalidated)
        f.collection.layoutIfNeeded()
        XCTAssertEqual(try XCTUnwrap(f.collection.cellForItem(at: path)).frame.height, 120, accuracy: 1)
    }
    func testSerialCompletionReentrancyPreservesCallOrder() async {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ value: Int) -> ListSection<Int> {
            ListSection(0) {
                Row(0, model: value, cell: RefreshRegressionCell.self) { cell, model, _ in
                    cell.value = model
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        let done = expectation(description: "three serial completions")
        done.expectedFulfillmentCount = 3
        let transaction = ListTransaction(animation: .disabled, updatePolicy: .serial)
        var order: [Int] = []
        f.adapter.apply(
            transaction: transaction,
            completion: { _ in
                order.append(1)
                done.fulfill()
                f.adapter.apply(
                    transaction: transaction,
                    completion: { _ in
                        order.append(3)
                        done.fulfill()
                    }
                ) { section(3) }
            }
        ) { section(1) }
        f.adapter.apply(
            transaction: transaction,
            completion: { _ in
                order.append(2)
                done.fulfill()
            }
        ) { section(2) }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(order, [1, 2, 3])
    }
    func testTableSerialCompletionReentrancyPreservesCallOrder() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ value: Int) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: value, cell: RefreshRegressionTableCell.self) { cell, model, _ in
                    cell.value = model
                }
            }
            .layout { TableLayout().rowHeight(.fixed(40)) }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        let done = expectation(description: "three serial completions")
        done.expectedFulfillmentCount = 3
        let transaction = ListTransaction(animation: .disabled, updatePolicy: .serial)
        var order: [Int] = []
        f.adapter.apply(
            transaction: transaction,
            completion: { _ in
                order.append(1)
                done.fulfill()
                f.adapter.apply(
                    transaction: transaction,
                    completion: { _ in
                        order.append(3)
                        done.fulfill()
                    }
                ) { section(3) }
            }
        ) { section(1) }
        f.adapter.apply(
            transaction: transaction,
            completion: { _ in
                order.append(2)
                done.fulfill()
            }
        ) { section(2) }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(order, [1, 2, 3])
    }
    func testTableCoalescedVisibleRefreshDoesNotLoseContent() async {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: version, cell: RefreshRegressionTableCell.self) { cell, model, _ in
                    cell.value = model
                }
                .refresh(id: version, when: .idChanges, scope: .visible)
            } supplementaries: {
                TableHeader(view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(id: version)
                TableFooter(view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(id: version)
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .headerHeight(.fixed(30))
                    .footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.table.layoutIfNeeded()
        let done = expectation(description: "two table applies")
        done.expectedFulfillmentCount = 2
        f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
        f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
        await fulfillment(of: [done], timeout: 5)
        f.table.layoutIfNeeded()
        XCTAssertEqual(
            (f.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? RefreshRegressionTableCell)?.value,
            1)
        XCTAssertEqual((f.table.headerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
        XCTAssertEqual((f.table.footerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
    }
    func testTableHeaderIdentityReplacement() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: UITableViewCell.self) { _, _, _ in }.refresh(
                    when: .never)
            } supplementaries: {
                TableHeader(version, view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(when: .never)
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .headerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.table.layoutIfNeeded()
        XCTAssertEqual((f.table.headerView(forSection: 0) as? RefreshRegressionHeader)?.value, 0)
        let result = await f.adapter.apply(transaction: .disabled) { section(1) }
        XCTAssertEqual(result.refreshMetrics.reloadedSectionCount, 1)
        f.table.layoutIfNeeded()
        XCTAssertEqual((f.table.headerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
    }
    func testTableHeaderTypeReplacement() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ other: Bool) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: UITableViewCell.self) { _, _, _ in }.refresh(
                    when: .never)
            } supplementaries: {
                if other {
                    TableHeader(view: RefreshRegressionOtherHeader.self) { view, _ in view.value = 1 }
                        .refresh(when: .never)
                } else {
                    TableHeader(view: RefreshRegressionHeader.self) { view, _ in view.value = 0 }
                }
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .headerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(false) }
        f.table.layoutIfNeeded()
        XCTAssertNotNil(f.table.headerView(forSection: 0))
        await f.adapter.apply(transaction: .disabled) { section(true) }
        f.table.layoutIfNeeded()
        XCTAssertTrue(f.table.headerView(forSection: 0) is RefreshRegressionOtherHeader)
    }
    func testTableFooterIdentityReplacement() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: UITableViewCell.self) { _, _, _ in }.refresh(
                    when: .never)
            } supplementaries: {
                TableFooter(version, view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(when: .never)
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.table.layoutIfNeeded()
        XCTAssertEqual((f.table.footerView(forSection: 0) as? RefreshRegressionHeader)?.value, 0)
        let result = await f.adapter.apply(transaction: .disabled) { section(1) }
        XCTAssertEqual(result.refreshMetrics.reloadedSectionCount, 1)
        f.table.layoutIfNeeded()
        XCTAssertEqual((f.table.footerView(forSection: 0) as? RefreshRegressionHeader)?.value, 1)
    }
    func testTableFooterTypeReplacement() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        func section(_ other: Bool) -> TableSection<Int> {
            TableSection(0) {
                TableRow(0, model: 0, cell: UITableViewCell.self) { _, _, _ in }.refresh(
                    when: .never)
            } supplementaries: {
                if other {
                    TableFooter(view: RefreshRegressionOtherHeader.self) { view, _ in view.value = 1 }
                        .refresh(when: .never)
                } else {
                    TableFooter(view: RefreshRegressionHeader.self) { view, _ in view.value = 0 }
                }
            }
            .layout {
                TableLayout()
                    .rowHeight(.fixed(40))
                    .footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(false) }
        f.table.layoutIfNeeded()
        XCTAssertNotNil(f.table.footerView(forSection: 0))
        await f.adapter.apply(transaction: .disabled) { section(true) }
        f.table.layoutIfNeeded()
        XCTAssertTrue(f.table.footerView(forSection: 0) is RefreshRegressionOtherHeader)
    }
    func testCoalescedVisibleRefreshDoesNotLoseContent() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> ListSection<Int> {
            ListSection(0) {
                Row(0, model: version, cell: RefreshRegressionCell.self) { cell, model, _ in
                    cell.value = model
                }
                .refresh(
                    id: version,
                    when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: "header", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
                        alignment: .top)
                }
            } supplementaries: {
                SectionSupplementary(0, kind: "header", view: RefreshRegressionSupplementary.self) {
                    view, _ in view.value = version
                }
                .refresh(id: version, when: .idChanges)
            }
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.collection.layoutIfNeeded()
        let done = expectation(description: "both completions")
        done.expectedFulfillmentCount = 2
        f.adapter.apply(
            transaction: .disabled,
            completion: { summary in
                XCTAssertEqual(summary.animation.completionState, .superseded)
                done.fulfill()
            }
        ) { section(1) }
        f.adapter.apply(
            transaction: .disabled,
            completion: { summary in
                XCTAssertEqual(summary.animation.completionState, .completed)
                done.fulfill()
            }
        ) { section(1) }
        await fulfillment(of: [done], timeout: 5)
        f.collection.layoutIfNeeded()
        XCTAssertEqual(
            (f.collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? RefreshRegressionCell)?
                .value, 1)
        XCTAssertEqual(
            (f.collection.supplementaryView(forElementKind: "header", at: IndexPath(item: 0, section: 0))
                as? RefreshRegressionSupplementary)?.value, 1)
    }
    func testExplicitSectionReloadPreservesOrthogonalOffset() async throws {
        try await checkOrthogonalVariants(mode: 0)
    }
    func testSupplementaryRuleReloadPreservesOrthogonalOffset() async throws {
        try await checkOrthogonalVariants(mode: 1)
    }
    func testFullRefreshPreservesOrthogonalOffset() async throws { try await checkOrthogonalVariants(mode: 2) }
    private func checkOrthogonalVariants(mode: Int) async throws {
        for animated in [false, true] {
            for behavior: ListOrthogonalScrollingBehavior in [.continuous, .groupPagingCentered] {
                try await checkOrthogonal(mode: mode, animated: animated, behavior: behavior)
            }
        }
    }
    private func checkOrthogonal(mode: Int, animated: Bool, behavior: ListOrthogonalScrollingBehavior)
        async throws
    {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        func section(_ version: Int) -> ListSection<Int> {
            ListSection(0) {
                for i in 0..<30 {
                    Row(i, model: i, cell: RefreshRegressionCell.self) { cell, model, _ in cell.value = model
                    }.refresh(when: .never)
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(100)).crossAxisSize(.fixed(80))
                    .orthogonalScrolling(behavior).trackSpacing(0).lineSpacing(0)
                    .boundarySupplementaries {
                        BoundarySupplementaryLayout(
                            kind: "header", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
                            alignment: .top)
                    }
            } supplementaries: {
                SectionSupplementary(0, kind: "header", view: RefreshRegressionSupplementary.self) {
                    view, _ in view.value = version
                }
                .refresh(id: version, when: .idChanges, action: .reload)
            }.selectionMode(.single)
        }
        await f.adapter.apply(transaction: .disabled) { section(0) }
        f.collection.layoutIfNeeded()
        let old = try XCTUnwrap(f.scrollViews().first)
        old.setContentOffset(CGPoint(x: 600, y: 0), animated: false)
        old.layoutIfNeeded()
        f.collection.layoutIfNeeded()
        let before = old.contentOffset.x
        XCTAssertGreaterThan(before, 0)
        let selected = IndexPath(item: 7, section: 0)
        f.collection.selectItem(at: selected, animated: false, scrollPosition: [])
        let transaction = ListTransaction(animation: animated ? .enabled : .disabled)
        switch mode {
        case 0: _ = await f.adapter.refresh(.section(0), transaction: transaction)
        case 1: _ = await f.adapter.apply(transaction: transaction) { section(1) }
        default: _ = await f.adapter.refresh(.all, transaction: transaction)
        }
        f.collection.layoutIfNeeded()
        let after = try XCTUnwrap(f.scrollViews().first).contentOffset.x
        XCTAssertEqual(after, before, accuracy: 1)
        XCTAssertEqual(f.collection.indexPathsForSelectedItems, [selected])
    }
}
@MainActor private final class CollectionRefreshRegressionFixture {
    let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
    let collection: UICollectionView
    let adapter: CollectionListAdapter<Int>
    init() {
        let vc = UIViewController()
        window.rootViewController = vc
        window.makeKeyAndVisible()
        collection = UICollectionView(
            frame: window.bounds, collectionViewLayout: UICollectionViewFlowLayout())
        collection.contentInsetAdjustmentBehavior = .never
        vc.view.addSubview(collection)
        adapter = CollectionListAdapter(collectionView: collection)
        collection.collectionViewLayout = adapter.makeCompositionalLayout()
    }
    func scrollViews() -> [UIScrollView] {
        func visit(_ view: UIView) -> [UIScrollView] {
            view.subviews.flatMap { child -> [UIScrollView] in
                if child is UICollectionViewCell { return [] }
                var found = visit(child)
                if let s = child as? UIScrollView, s.contentSize.width > s.bounds.width {
                    found.insert(s, at: 0)
                }
                return found
            }
        }
        return visit(collection)
    }
    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}
@MainActor private final class TableRefreshRegressionFixture {
    let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
    let table: UITableView
    let adapter: TableListAdapter<Int>
    init() {
        let vc = UIViewController()
        window.rootViewController = vc
        window.makeKeyAndVisible()
        table = UITableView(frame: window.bounds, style: .plain)
        table.contentInsetAdjustmentBehavior = .never
        vc.view.addSubview(table)
        adapter = TableListAdapter(tableView: table)
    }
    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}
private final class RefreshRegressionCell: UICollectionViewCell { var value = 0 }
private final class RefreshRegressionSupplementary: UICollectionReusableView { var value = 0 }
private class RefreshRegressionHeader: UITableViewHeaderFooterView { var value = 0 }
private final class RefreshRegressionOtherHeader: RefreshRegressionHeader {}

private final class RefreshRegressionTableCell: UITableViewCell { var value = 0 }
private final class RefreshRegressionSizingCell: UICollectionViewCell {
    var measuredHeight: CGFloat = 40
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes
    {
        let result = attributes.copy() as! UICollectionViewLayoutAttributes
        result.size.height = measuredHeight
        return result
    }
}

extension RefreshMechanismRegressionTests {
  func testSupersededCollectionSummaryIncludesPerformedWork() async throws {
    let f = CollectionRefreshRegressionFixture()
    defer { f.close() }
    var rows = 0
    var headers = 0
    func section(_ version: Int) -> ListSection<Int> {
      ListSection(0) {
        Row(0, model: version, cell: RefreshRegressionCell.self) { cell, model, _ in
          rows += 1
          cell.value = model
        }.refresh(
          id: version,
          when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
      } layout: {
        GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
          BoundarySupplementaryLayout(
            kind: "header", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
            alignment: .top)
        }
      } supplementaries: {
        SectionSupplementary(0, kind: "header", view: RefreshRegressionSupplementary.self) {
          view, _ in
          headers += 1
          view.value = version
        }.refresh(id: version)
      }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.collection.layoutIfNeeded()
    rows = 0
    headers = 0
    let before = f.adapter.layoutInvalidationGeneration
    let done = expectation(description: "two coalesced callbacks")
    done.expectedFulfillmentCount = 2
    var first: ListApplySummary?
    f.adapter.apply(
      transaction: .disabled,
      completion: {
        first = $0
        XCTAssertEqual(f.adapter.lastApplySummary, $0)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    let result = try XCTUnwrap(first)
    XCTAssertEqual(result.animation.completionState, .superseded)
    XCTAssertEqual(rows, 1)
    XCTAssertEqual(headers, 1)
    XCTAssertEqual(f.adapter.layoutInvalidationGeneration, before + 1)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredRowCount, rows)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, headers)
    XCTAssertTrue(result.animation.layoutInvalidated)
  }
  func testSupersededTableSummaryIncludesPerformedWork() async throws {
    let f = TableRefreshRegressionFixture()
    defer { f.close() }
    var rows = 0
    var headers = 0
    func section(_ version: Int) -> TableSection<Int> {
      TableSection(0) {
        TableRow(0, model: version, cell: RefreshRegressionTableCell.self) { cell, model, _ in
          rows += 1
          cell.value = model
        }.refresh(
            id: version,
            when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
      } supplementaries: {
        TableHeader(view: RefreshRegressionHeader.self) { view, _ in
          headers += 1
          view.value = version
        }.refresh(id: version)
      }
      .layout {
        TableLayout()
          .rowHeight(.fixed(version == 0 ? 40 : 80))
          .headerHeight(.fixed(30))
      }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.table.layoutIfNeeded()
    rows = 0
    headers = 0
    let done = expectation(description: "two table callbacks")
    done.expectedFulfillmentCount = 2
    var first: ListApplySummary?
    f.adapter.apply(
      transaction: .disabled,
      completion: {
        first = $0
        XCTAssertEqual(f.adapter.lastApplySummary, $0)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    let result = try XCTUnwrap(first)
    XCTAssertEqual(result.animation.completionState, .superseded)
    XCTAssertEqual(rows, 1)
    XCTAssertEqual(headers, 1)
    XCTAssertEqual(f.table.rectForRow(at: IndexPath(row: 0, section: 0)).height, 80, accuracy: 1)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredRowCount, rows)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, headers)
    XCTAssertTrue(result.animation.layoutInvalidated)
  }
}

extension RefreshMechanismRegressionTests {
  func testSupersededCollectionFooterSummaryIncludesPerformedWork() async throws {
    let f = CollectionRefreshRegressionFixture()
    defer { f.close() }
    var rows = 0
    var footers = 0
    func section(_ version: Int) -> ListSection<Int> {
      ListSection(0) {
        Row(0, model: version, cell: RefreshRegressionCell.self) { cell, model, _ in
          rows += 1
          cell.value = model
        }.refresh(
          id: version,
          when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
      } layout: {
        GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
          BoundarySupplementaryLayout(
            kind: "footer", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
            alignment: .bottom)
        }
      } supplementaries: {
        SectionSupplementary(0, kind: "footer", view: RefreshRegressionSupplementary.self) {
          view, _ in
          footers += 1
          view.value = version
        }.refresh(id: version)
      }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.collection.layoutIfNeeded()
    rows = 0
    footers = 0
    let before = f.adapter.layoutInvalidationGeneration
    let done = expectation(description: "two coalesced callbacks")
    done.expectedFulfillmentCount = 2
    var first: ListApplySummary?
    f.adapter.apply(
      transaction: .disabled,
      completion: {
        first = $0
        XCTAssertEqual(f.adapter.lastApplySummary, $0)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    let result = try XCTUnwrap(first)
    XCTAssertEqual(result.animation.completionState, .superseded)
    XCTAssertEqual(rows, 1)
    XCTAssertEqual(footers, 1)
    XCTAssertEqual(f.adapter.layoutInvalidationGeneration, before + 1)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredRowCount, rows)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, footers)
    XCTAssertTrue(result.animation.layoutInvalidated)
  }
  func testSupersededTableFooterSummaryIncludesPerformedWork() async throws {
    let f = TableRefreshRegressionFixture()
    defer { f.close() }
    var rows = 0
    var footers = 0
    func section(_ version: Int) -> TableSection<Int> {
      TableSection(0) {
        TableRow(0, model: version, cell: RefreshRegressionTableCell.self) { cell, model, _ in
          rows += 1
          cell.value = model
        }.refresh(
            id: version,
            when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
      } supplementaries: {
        TableFooter(view: RefreshRegressionHeader.self) { view, _ in
          footers += 1
          view.value = version
        }.refresh(id: version)
      }
      .layout {
        TableLayout()
          .rowHeight(.fixed(version == 0 ? 40 : 80))
          .footerHeight(.fixed(30))
      }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.table.layoutIfNeeded()
    rows = 0
    footers = 0
    let done = expectation(description: "two table callbacks")
    done.expectedFulfillmentCount = 2
    var first: ListApplySummary?
    f.adapter.apply(
      transaction: .disabled,
      completion: {
        first = $0
        XCTAssertEqual(f.adapter.lastApplySummary, $0)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(transaction: .disabled, completion: { _ in done.fulfill() }) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    let result = try XCTUnwrap(first)
    XCTAssertEqual(result.animation.completionState, .superseded)
    XCTAssertEqual(rows, 1)
    XCTAssertEqual(footers, 1)
    XCTAssertEqual(f.table.rectForRow(at: IndexPath(row: 0, section: 0)).height, 80, accuracy: 1)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredRowCount, rows)
    XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, footers)
    XCTAssertTrue(result.animation.layoutInvalidated)
  }
}

extension RefreshMechanismRegressionTests {
  func testSupersededCollectionApplyDoesNotExecutePendingScroll() async throws {
    let f = CollectionRefreshRegressionFixture()
    defer { f.close() }
    func section(_ version: Int) -> ListSection<Int> {
      ListSection(0) {
        for id in 0..<30 {
          Row(id, model: version, cell: RefreshRegressionCell.self) { cell, model, _ in
            cell.value = model
          }
          .refresh(
            id: version,
            when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
        }
      } layout: {
        GridLayout(tracks: 1).itemMainAxisSize(.fixed(40))
      }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.collection.layoutIfNeeded()
    let originalOffset = f.collection.contentOffset
    let done = expectation(description: "both coalesced requests complete")
    done.expectedFulfillmentCount = 2
    done.assertForOverFulfill = true
    f.adapter.apply(
      transaction: .disabled.scrollBehavior(.scrollTo(ListScrollTarget(29), position: .bottom)),
      completion: { result in
        XCTAssertEqual(result.animation.completionState, .superseded)
        XCTAssertTrue(result.animation.layoutInvalidated)
        XCTAssertFalse(result.animation.scrollAnimated)
        XCTAssertEqual(f.collection.contentOffset.y, originalOffset.y, accuracy: 1)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(
      transaction: .disabled,
      completion: { result in
        XCTAssertEqual(result.animation.completionState, .completed)
        done.fulfill()
      }
    ) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    XCTAssertEqual(f.collection.contentOffset.y, originalOffset.y, accuracy: 1)
  }
  func testSupersededTableApplyDoesNotExecutePendingScroll() async throws {
    let f = TableRefreshRegressionFixture()
    defer { f.close() }
    func section(_ version: Int) -> TableSection<Int> {
      TableSection(0) {
        for id in 0..<30 {
          TableRow(id, model: version, cell: RefreshRegressionTableCell.self) { cell, model, _ in
            cell.value = model
          }
            .refresh(
              id: version,
              when: .idChanges, scope: .visible, action: .reconfigure(layout: .invalidate))
        }
      }
      .layout { TableLayout().rowHeight(.fixed(40)) }
    }
    await f.adapter.apply(transaction: .disabled) { section(0) }
    f.table.layoutIfNeeded()
    let originalOffset = f.table.contentOffset
    let done = expectation(description: "both coalesced requests complete")
    done.expectedFulfillmentCount = 2
    done.assertForOverFulfill = true
    f.adapter.apply(
      transaction: .disabled.scrollBehavior(.scrollTo(ListScrollTarget(29), position: .bottom)),
      completion: { result in
        XCTAssertEqual(result.animation.completionState, .superseded)
        XCTAssertTrue(result.animation.layoutInvalidated)
        XCTAssertFalse(result.animation.scrollAnimated)
        XCTAssertEqual(f.table.contentOffset.y, originalOffset.y, accuracy: 1)
        done.fulfill()
      }
    ) { section(1) }
    f.adapter.apply(
      transaction: .disabled,
      completion: { result in
        XCTAssertEqual(result.animation.completionState, .completed)
        done.fulfill()
      }
    ) { section(1) }
    await fulfillment(of: [done], timeout: 4)
    XCTAssertEqual(f.table.contentOffset.y, originalOffset.y, accuracy: 1)
  }
}

extension RefreshMechanismRegressionTests {
    func testTableTargetedRefreshDistinguishesRolesAndDeduplicatesMixedTargets() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        var version = 1
        func section(_ id: Int) -> TableSection<Int> {
            TableSection(id) {
                TableRow(7, model: 7, cell: RefreshRegressionTableCell.self) { cell, _, _ in
                    cell.value = version
                }.refresh(when: .never)
            } supplementaries: {
                TableHeader(7, view: RefreshRegressionHeader.self) { view, _ in
                    view.value = version
                }.refresh(when: .never)
                TableFooter(7, view: RefreshRegressionHeader.self) { view, _ in
                    view.value = version
                }.refresh(when: .never)
            }.layout {
                TableLayout().rowHeight(.fixed(40)).headerHeight(.fixed(30)).footerHeight(.fixed(30))
            }
        }
        await f.adapter.apply(transaction: .disabled) {
            section(0)
            section(1)
        }
        let header = try XCTUnwrap(f.table.headerView(forSection: 0) as? RefreshRegressionHeader)
        let footer = try XCTUnwrap(f.table.footerView(forSection: 0) as? RefreshRegressionHeader)
        let other = try XCTUnwrap(f.table.headerView(forSection: 1) as? RefreshRegressionHeader)
        let cell = try XCTUnwrap(f.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? RefreshRegressionTableCell)
        version = 2
        let itemID = try XCTUnwrap(f.adapter.rowIdentity(at: IndexPath(row: 0, section: 0))?.rowID)
        let first = await f.adapter.refresh(.header(itemID), in: 0, transaction: .disabled)
        XCTAssertEqual(first.matchedTargetCount, 1)
        XCTAssertEqual(first.refreshMetrics, ListRefreshMetrics(visibleReconfiguredSupplementaryCount: 1))
        XCTAssertEqual([header.value, footer.value, other.value, cell.value], [2, 1, 1, 1])
        let mixed = await f.adapter.refresh(
            [.footer, .footer, .footer(7), .row(7), .row(itemID), .header("7")],
            in: 0, action: .reconfigure(layout: .invalidate), transaction: .disabled)
        XCTAssertEqual(mixed.requestedTargetCount, 4)
        XCTAssertEqual(mixed.matchedTargetCount, 2)
        XCTAssertTrue(mixed.animation.layoutInvalidated)
        XCTAssertEqual(mixed.refreshMetrics, ListRefreshMetrics(
            snapshotReconfiguredRowCount: 1, visibleReconfiguredSupplementaryCount: 1))
        XCTAssertEqual([footer.value, cell.value, other.value], [2, 2, 1])
        XCTAssertTrue(f.table.footerView(forSection: 0) === footer)

        let done = expectation(description: "all matching headers")
        let submitted = f.adapter.refresh(.header, scope: .visible, transaction: .disabled) { result in
            XCTAssertEqual(result.animation.completionState, .completed)
            XCTAssertEqual(result.matchedTargetCount, 2)
            XCTAssertEqual(result.refreshMetrics.visibleReconfiguredSupplementaryCount, 2)
            done.fulfill()
        }
        XCTAssertEqual(submitted.animation.completionState, .submitted)
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(other.value, 2)
        let reload = await f.adapter.refresh([.row(7), .header, .footer], in: 0, action: .reload, transaction: .disabled)
        XCTAssertEqual(reload.matchedTargetCount, 3)
        XCTAssertEqual(reload.refreshMetrics, ListRefreshMetrics(reloadedSectionCount: 1))
    }

    func testCollectionTargetedRefreshMatchesKindAndElementAndPreservesRows() async throws {
        let f = CollectionRefreshRegressionFixture()
        defer { f.close() }
        var version = 1
        let headerKind = UICollectionView.elementKindSectionHeader
        await f.adapter.apply(transaction: .disabled) {
            ListSection(0) {
                Row(7, model: 7, cell: RefreshRegressionCell.self) { cell, _, _ in
                    cell.value = version
                }
            } layout: {
                GridLayout(tracks: 1).itemMainAxisSize(.fixed(40)).boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: headerKind, size: .init(width: .fractionalWidth(1), height: .absolute(30)),
                        alignment: .top)
                    BoundarySupplementaryLayout(
                        kind: "summary", size: .init(width: .fractionalWidth(1), height: .absolute(30)),
                        alignment: .bottom)
                }
            } supplementaries: {
                SectionSupplementary(kind: headerKind, view: RefreshRegressionSupplementary.self) { view, _ in
                    view.value = version
                }.refresh(when: .never)
                SectionSupplementary(7, kind: "summary", view: RefreshRegressionSupplementary.self) { view, _ in
                    view.value = version
                }.refresh(when: .never)
            }
        }
        f.collection.layoutIfNeeded()
        let header = try XCTUnwrap(f.collection.visibleSupplementaryViews(ofKind: headerKind).first
            as? RefreshRegressionSupplementary)
        let footer = try XCTUnwrap(f.collection.visibleSupplementaryViews(ofKind: "summary").first
            as? RefreshRegressionSupplementary)
        let cell = try XCTUnwrap(f.collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? RefreshRegressionCell)
        version = 2
        let wrong = await f.adapter.refresh(.supplementary(8, kind: "summary"), transaction: .disabled)
        XCTAssertEqual(wrong.matchedTargetCount, 0)
        XCTAssertEqual(wrong.animation.completionState, .completed)
        let first = await f.adapter.refresh(.header, in: 0, transaction: .disabled)
        XCTAssertEqual(first.refreshMetrics, ListRefreshMetrics(visibleReconfiguredSupplementaryCount: 1))
        XCTAssertEqual([header.value, footer.value, cell.value], [2, 1, 1])
        let mixed = await f.adapter.refresh(
            [.row(7), .supplementary(7, kind: "summary"), .supplementary(kind: "summary")],
            scope: .visible, transaction: .disabled)
        XCTAssertEqual(mixed.matchedTargetCount, 2)
        XCTAssertEqual(mixed.refreshMetrics, ListRefreshMetrics(
            visibleReconfiguredRowCount: 1, visibleReconfiguredSupplementaryCount: 1))
        XCTAssertEqual([footer.value, cell.value], [2, 2])
        let reload = await f.adapter.refresh(
            [.header, .supplementary(kind: "summary"), .row(7)], action: .reload, transaction: .disabled)
        XCTAssertEqual(reload.refreshMetrics, ListRefreshMetrics(reloadedSectionCount: 1))
        XCTAssertEqual(reload.matchedTargetCount, 3)
    }
}

extension RefreshMechanismRegressionTests {
    func testTargetedFooterScopeHandlesPreparedViewsAndOffscreenReload() async throws {
        let f = TableRefreshRegressionFixture()
        defer { f.close() }
        var version = 1
        await f.adapter.apply(transaction: .disabled) {
            TableSection(0) {
                TableRow(0, model: 0, cell: RefreshRegressionTableCell.self) { _, _, _ in }
            }.layout { TableLayout().rowHeight(.fixed(1000)) }
            TableSection(1) {
                TableRow(1, model: 1, cell: RefreshRegressionTableCell.self) { _, _, _ in }
            } supplementaries: {
                TableFooter(view: RefreshRegressionHeader.self) { view, _ in view.value = version }
                    .refresh(when: .never)
            }.layout { TableLayout().footerHeight(.fixed(30)) }
        }
        let footer = try XCTUnwrap(f.adapter.tableView(f.table, viewForFooterInSection: 1) as? RefreshRegressionHeader)
        version = 2
        let visible = await f.adapter.refresh(.footer, in: 1, scope: .visible, action: .reload, transaction: .disabled)
        XCTAssertEqual(visible.matchedTargetCount, 0)
        XCTAssertEqual(visible.refreshMetrics, .zero)
        let all = await f.adapter.refresh(.footer, in: 1, action: .reconfigure(layout: .invalidate), transaction: .disabled)
        XCTAssertEqual(all.matchedTargetCount, 1)
        XCTAssertTrue(all.animation.layoutInvalidated)
        XCTAssertEqual(all.refreshMetrics, .zero)
        XCTAssertEqual(footer.value, 1)
        f.adapter.tableView(f.table, willDisplayFooterView: footer, forSection: 1)
        XCTAssertEqual(footer.value, 2)
        f.adapter.tableView(f.table, didEndDisplayingFooterView: footer, forSection: 1)
        let reload = await f.adapter.refresh(.footer, in: 1, action: .reload, transaction: .disabled)
        XCTAssertEqual(reload.refreshMetrics, ListRefreshMetrics(reloadedSectionCount: 1))
    }
}
