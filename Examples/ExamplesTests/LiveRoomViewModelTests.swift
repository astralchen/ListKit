import Testing
import UIKit

@testable import Examples
@testable import ListKit

@MainActor
struct LiveRoomViewModelTests {
    @Test func builderOutputsContainExpectedCollectionAndTableSections() {
        let viewModel = LiveRoomViewModel()

        #expect(
            viewModel.liveConsoleSections.map(\.id) == [
                .consoleToolbar, .status, .micSeats, .messages, .gifts, .diagnostics,
            ])
        #expect(viewModel.tableSections.map(\.id) == [.moderation])
        #expect(
            viewModel.roomToolkitSections.map(\.id) == [
                .roomMetrics, .apiGuide, .roomActivityTitle, .roomActivity,
            ])
        #expect(viewModel.studioControlSections.map(\.id) == [.studioControls, .messages])
        #expect(viewModel.messageCount == 4)
        #expect(viewModel.pendingModerationCount == 7)
    }

    @Test func singleAdminSectionDoesNotExposeIndexBar() {
        let viewModel = LiveRoomViewModel()

        #expect(viewModel.tableSections.compactMap(\.indexTitle).isEmpty)
    }

    @Test func moderationRowsKeepBothLifecycleCallbacksAfterLoadingMore() throws {
        let model = LiveRoomViewModel()
        model.loadEarlierModerationEvents()
        let section = try #require(model.tableSections.first)
        #expect(section.rows.allSatisfy { $0.displayHandler != nil && $0.endDisplayHandler != nil })
    }

    @Test func loadingEarlierEventsKeepsSelectionsAndProvidesDistinctRows() throws {
        let model = LiveRoomViewModel()
        let initial = try #require(model.tableSections.first)
        model.loadEarlierModerationEvents()
        model.loadEarlierModerationEvents()
        let extended = try #require(model.tableSections.first)
        #expect(extended.rows.count == initial.rows.count * 3)
        #expect(Set(extended.rows.map(\.identity)).count == extended.rows.count)
        #expect(extended.rows.prefix(initial.rows.count).map(\.identity) == initial.rows.map(\.identity))
        #expect(extended.rows.filter { $0.isSelected == true }.map(\.identity)
            == initial.rows.filter { $0.isSelected == true }.map(\.identity))
        #expect(extended.header?.identity == initial.header?.identity)
        #expect(extended.footer?.identity == initial.footer?.identity)
    }

    @Test func adminSectionTapsRefreshOnlyTheirOwnContent() throws {
        let viewModel = LiveRoomViewModel()
        let initial = try #require(viewModel.tableSections.first)
        let header = try #require(initial.header)
        let footer = try #require(initial.footer)

        viewModel.recordSectionTap(.header)
        let first = try #require(viewModel.tableSections.first)
        #expect(first.header?.refreshRule.id != header.refreshRule.id)
        #expect(first.footer?.refreshRule.id == footer.refreshRule.id)

        viewModel.recordSectionTap(.footer)
        let second = try #require(viewModel.tableSections.first)
        #expect(second.header?.refreshRule.id == first.header?.refreshRule.id)
        #expect(second.footer?.refreshRule.id != footer.refreshRule.id)
        #expect(second.header?.identity == header.identity)
        #expect(second.footer?.identity == footer.identity)
        #expect(second.rows.map(\.isSelected) == initial.rows.map(\.isSelected))
        #expect(second.rows.map(\.refreshRule.id) == initial.rows.map(\.refreshRule.id))

        viewModel.performMenuAction(.resetDemo)
        let reset = try #require(viewModel.tableSections.first)
        #expect(reset.header?.refreshRule.id == header.refreshRule.id)
        #expect(reset.footer?.refreshRule.id == footer.refreshRule.id)
    }

    @Test func adminSelectionChangesOnlyTheTargetRowAndKeepsOtherSelections() throws {
        let viewModel = LiveRoomViewModel()
        let initial = try #require(viewModel.tableSections.first)
        #expect(initial.selectionMode == .multiple)
        #expect(initial.rows.map(\.isSelected) == [true, false, true, false, false, false, false])
        #expect(initial.rows.allSatisfy { $0.primaryActionHandler == nil })

        viewModel.setModerationSelection("mod-2", isSelected: true)
        let selected = try #require(viewModel.tableSections.first).rows
        #expect(selected.map(\.isSelected) == [true, true, true, false, false, false, false])
        for index in initial.rows.indices {
            #expect((initial.rows[index].refreshRule.id != selected[index].refreshRule.id) == (index == 1))
        }

        viewModel.setModerationSelection("mod-1", isSelected: false)
        let deselected = try #require(viewModel.tableSections.first).rows
        #expect(deselected.map(\.isSelected) == [false, true, true, false, false, false, false])
        for index in selected.indices {
            #expect((selected[index].refreshRule.id != deselected[index].refreshRule.id) == (index == 0))
        }

        viewModel.setModerationSelection("mod-1", isSelected: false)
        viewModel.setModerationSelection("missing", isSelected: true)
        #expect(viewModel.tableSections.first?.rows.map(\.refreshRule.id) == deselected.map(\.refreshRule.id))
        #expect(viewModel.tableSections.first?.rows.map(\.isSelected) == deselected.map(\.isSelected))
    }

    @Test func applyDiagnosticsExposeSectionAndRowChangesSeparately() {
        let viewModel = LiveRoomViewModel()

        viewModel.recordCollectionApply(
            ListApplySummary(
                insertedSectionCount: 2,
                deletedSectionCount: 1,
                movedSectionCount: 1,
                keptSectionCount: 3,
                insertedRowCount: 4,
                deletedRowCount: 2,
                movedRowCount: 1,
                keptRowCount: 8
            )
        )

        #expect(viewModel.diagnostics.insertedSectionCount == 2)
        #expect(viewModel.diagnostics.deletedSectionCount == 1)
        #expect(viewModel.diagnostics.movedSectionCount == 1)
        #expect(viewModel.diagnostics.keptSectionCount == 3)
        #expect(viewModel.diagnostics.insertedRowCount == 4)
        #expect(viewModel.diagnostics.deletedRowCount == 2)
        #expect(viewModel.diagnostics.summaryText.contains("S +2 -1 ↕1"))
        #expect(viewModel.diagnostics.summaryText.contains("R +4 -2 ↕1"))
    }

    @Test func designScreensInstallNativeListViewsAsRootViews() {
        let liveConsole = LiveConsoleDesignViewController()
        let studioControl = StudioControlDesignViewController()
        let roomToolkit = RoomToolkitDesignViewController()
        let adminTable = AdminTableDemoViewController()

        #expect(liveConsole.view is UICollectionView)
        #expect(studioControl.view is UICollectionView)
        #expect(roomToolkit.view is UICollectionView)
        #expect(adminTable.view is UITableView)
        #expect((adminTable.view as? UITableView)?.tableHeaderView != nil)
    }

    @Test func collectionScreensPreserveUIKitInsetDefaults() {
        let viewController = LiveConsoleDesignViewController()
        guard let collectionView = viewController.view as? UICollectionView,
            let layout = collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout
        else {
            Issue.record("Live Console should install a compositional collection view")
            return
        }

        #expect(collectionView.contentInsetAdjustmentBehavior == .automatic)
        #expect(collectionView.automaticallyAdjustsScrollIndicatorInsets)
        #expect(
            layout.configuration.contentInsetsReference
                == UICollectionViewCompositionalLayoutConfiguration().contentInsetsReference
        )
    }

    @Test func adminTableHeaderUsesDynamicSafeAreaMargins() throws {
        let viewController = AdminTableDemoViewController()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 900, height: 420)
        window.rootViewController = viewController
        window.isHidden = false
        defer { window.isHidden = true }

        viewController.additionalSafeAreaInsets = UIEdgeInsets(
            top: 0,
            left: 48,
            bottom: 0,
            right: 24
        )
        window.layoutIfNeeded()
        viewController.viewDidLayoutSubviews()

        guard let tableView = viewController.view as? UITableView,
            let header = tableView.tableHeaderView,
            let summary = header.subviews.first(where: {
                $0.accessibilityIdentifier == "admin-table-summary"
            })
        else {
            Issue.record("Admin Table should install its safe-area-aware summary header")
            return
        }

        #expect(header.directionalLayoutMargins.leading == 20 + tableView.safeAreaInsets.left)
        #expect(header.directionalLayoutMargins.trailing == 20 + tableView.safeAreaInsets.right)
        #expect(summary.frame.minX == header.directionalLayoutMargins.leading)
        #expect(summary.frame.maxX == header.bounds.width - header.directionalLayoutMargins.trailing)
    }

    @Test func adminEventCellKeepsItsBackgroundOutsideTheEditingContentView() {
        let cell = AdminEventTableCell()

        #expect(cell.backgroundView?.backgroundColor == .secondarySystemGroupedBackground)
        #expect(cell.contentView.backgroundColor == .clear)
    }

    @Test func sendingMessageAppendsMessageAndRequestsScroll() {
        let viewModel = LiveRoomViewModel()
        let initialCount = viewModel.messageCount
        let initialHeader = viewModel.liveConsoleSections.first { $0.id == .messages }?
            .supplementaries.first

        viewModel.sendMessage()

        #expect(viewModel.messageCount == initialCount + 1)
        #expect(viewModel.pendingScrollMessageID == viewModel.latestMessageID)
        #expect(
            viewModel.liveConsoleSections.first { $0.id == .messages }?.rows.count == initialCount + 1)
        let updatedSection = viewModel.liveConsoleSections.first { $0.id == .messages }
        #expect(updatedSection?.supplementaries.first?.identity == initialHeader?.identity)
        #expect(initialHeader?.refreshRule.id == AnyListID(initialCount))
        #expect(updatedSection?.supplementaries.first?.refreshRule.id == AnyListID(initialCount + 1))
    }

    @Test func headerMenuActionsUpdateRoomStateAndResetDemo() {
        let viewModel = LiveRoomViewModel()
        let initialViewerCount = viewModel.viewerCount
        let initialHeat = viewModel.heat

        viewModel.performMenuAction(.refreshStatus)
        #expect(viewModel.viewerCount == initialViewerCount + 5)
        #expect(viewModel.heat == initialHeat + 128)
        #expect(viewModel.pendingScrollMessageID == nil)

        viewModel.performMenuAction(.addSystemEvent)
        #expect(viewModel.messageCount == 5)
        #expect(viewModel.pendingScrollMessageID == viewModel.latestMessageID)
        viewModel.setRoomActivityFilter(.system)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.count == 1)

        viewModel.performMenuAction(.selectStudioMode(2))
        #expect(viewModel.selectedStudioMode == 2)

        viewModel.performMenuAction(.resetDemo)
        #expect(viewModel.viewerCount == initialViewerCount)
        #expect(viewModel.heat == initialHeat)
        #expect(viewModel.messageCount == 4)
        #expect(viewModel.activityFilter == .all)
        #expect(viewModel.selectedStudioMode == 0)
        #expect(viewModel.pendingScrollMessageID == nil)
    }

    @Test func selectingGiftOnlyChangesGiftSectionRuleIDs() {
        let viewModel = LiveRoomViewModel()
        let before = viewModel.liveConsoleSections.first { $0.id == .gifts }?.rows.map(\.refreshRule.id)

        let changed = viewModel.selectGift("rose")

        let after = viewModel.liveConsoleSections.first { $0.id == .gifts }?.rows.map(\.refreshRule.id)
        #expect(changed)
        #expect(before != after)
        #expect(viewModel.selectedGiftID == "rose")
        #expect(viewModel.liveConsoleSections.first { $0.id == .messages }?.rows.count == 4)
    }

    @Test func micAndGiftSelectionAreIdempotent() {
        let viewModel = LiveRoomViewModel()

        #expect(viewModel.selectMicSeat("host") == false)
        #expect(viewModel.selectMicSeat("missing") == false)
        #expect(viewModel.selectMicSeat("guest-1"))
        let micVersions = viewModel.liveConsoleSections
            .first { $0.id == .micSeats }?.rows.map(\.refreshRule.id)
        #expect(viewModel.selectMicSeat("guest-1") == false)
        #expect(
            viewModel.liveConsoleSections.first { $0.id == .micSeats }?.rows.map(\.refreshRule.id)
                == micVersions)

        #expect(viewModel.selectGift("rocket") == false)
        #expect(viewModel.selectGift("missing") == false)
        #expect(viewModel.selectGift("rose"))
        let giftVersions = viewModel.liveConsoleSections
            .first { $0.id == .gifts }?.rows.map(\.refreshRule.id)
        #expect(viewModel.selectGift("rose") == false)
        #expect(
            viewModel.liveConsoleSections.first { $0.id == .gifts }?.rows.map(\.refreshRule.id) == giftVersions
        )
    }

    @Test func sendGiftPayloadSelectsAndSendsInOneMutation() {
        let viewModel = LiveRoomViewModel()
        let messageCount = viewModel.messageCount

        #expect(viewModel.sendGift("rose"))
        #expect(viewModel.selectedGiftID == "rose")
        #expect(viewModel.messageCount == messageCount + 1)
        #expect(viewModel.pendingScrollMessageID == viewModel.latestMessageID)
        #expect(viewModel.sendGift("missing") == false)
    }

    @Test func handlingModerationEventRemovesItFromTableOutput() {
        let viewModel = LiveRoomViewModel()
        let firstEventID = viewModel.visibleModerationEventIDs[0]

        viewModel.handleModeration(firstEventID)

        #expect(viewModel.visibleModerationEventIDs.contains(firstEventID) == false)
        #expect(viewModel.pendingModerationCount == 6)
        #expect(viewModel.tableSections.first { $0.id == .moderation }?.rows.count == 6)
    }

    @Test func roomToolkitUsesNativeExpandableAPIGuide() {
        let viewModel = LiveRoomViewModel()
        let section = viewModel.roomToolkitSections.first { $0.id == .apiGuide }

        #expect(section?.hasOutlineHierarchy == true)
        #expect(section?.rows.count == 4)
        #expect(section?.outlineRoots.first?.isExpanded == true)
        #expect(section?.rows.first?.showsOutlineDisclosure == true)
        #expect(section?.rows.first?.selectHandler == nil)
        #expect(section?.rows.dropFirst().allSatisfy { $0.isFocusable == true } == true)
        #expect(section?.indexTitle == "API")
        #expect(
            section?.declaredLayout
                == .uiKitListConfiguration(.init(appearance: .insetGrouped, headerTopPadding: 0)))
    }

    @Test func apiGuideSelectionDoesNotActivateOrScroll() {
        let viewModel = LiveRoomViewModel()
        let section = viewModel.roomToolkitSections.first { $0.id == .apiGuide }
        let capabilityIDs: Set<LiveRoomRowID> = [
            .apiAsyncApply, .apiStableIdentity, .apiNativeInteractions,
        ]
        let capabilityRows =
            section?.rows.filter {
                guard let rowID = $0.identity.rowID.typed(LiveRoomRowID.self) else { return false }
                return capabilityIDs.contains(rowID)
            } ?? []

        #expect(capabilityRows.count == 3)
        #expect(capabilityRows.allSatisfy { $0.selectHandler == nil })
        #expect(capabilityRows.allSatisfy { $0.primaryActionHandler == nil })
        #expect(capabilityRows.allSatisfy { $0.contextMenuProvider != nil })
        #expect(capabilityRows.allSatisfy { $0.trailingSwipeActionsProvider != nil })
    }

    @Test func apiGuideExpansionStateHidesAndRestoresAllChildren() {
        let viewModel = LiveRoomViewModel()

        #expect(viewModel.isAPIGuideExpanded == true)
        #expect(
            viewModel.roomToolkitSections.first { $0.id == .apiGuide }?.outlineRoots.first?.isExpanded
                == true)

        viewModel.setAPIGuideExpanded(false)

        #expect(viewModel.isAPIGuideExpanded == false)
        #expect(
            viewModel.roomToolkitSections.first { $0.id == .apiGuide }?.outlineRoots.first?.isExpanded
                == false)

        viewModel.setAPIGuideExpanded(true)

        #expect(viewModel.isAPIGuideExpanded == true)
        #expect(
            viewModel.roomToolkitSections.first { $0.id == .apiGuide }?.outlineRoots.first?.isExpanded
                == true)
    }

    @Test func roomActivityFilterUpdatesOnlyMatchingRowsWithoutRequestingScroll() {
        let viewModel = LiveRoomViewModel()
        let initialTitleRuleID = viewModel.roomToolkitSections
            .first { $0.id == .roomActivityTitle }?
            .rows.first?.refreshRule.id

        #expect(viewModel.activityFilter == .all)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.count == 4)

        viewModel.setRoomActivityFilter(.messages)
        #expect(viewModel.activityFilter == .messages)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.count == 3)
        #expect(viewModel.pendingScrollMessageID == nil)
        #expect(
            viewModel.roomToolkitSections.first { $0.id == .roomActivityTitle }?.rows.first?.refreshRule.id
                != initialTitleRuleID
        )

        viewModel.setRoomActivityFilter(.gifts)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.count == 1)

        viewModel.setRoomActivityFilter(.system)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.isEmpty == true)

        viewModel.setRoomActivityFilter(.all)
        #expect(viewModel.roomToolkitSections.first { $0.id == .roomActivity }?.rows.count == 4)
    }

    @Test func micSeatsStartAtTheSectionLeadingBoundary() {
        let viewModel = LiveRoomViewModel()
        let section = viewModel.liveConsoleSections.first { $0.id == .micSeats }

        guard let layout = section?.resolvedForTesting() else {
            Issue.record("Expected horizontal mic-seat layout")
            return
        }
        #expect(layout.orthogonalScrollingBehavior == .continuousGroupLeadingBoundary)
        guard case .environment(let selector) = section?.layout,
            case .builtIn(.gridConfiguration(let grid)) = selector.resolve(TestLayoutEnvironment())
        else {
            Issue.record("Expected environment-resolved mic-seat grid")
            return
        }
        let geometry = try? grid.geometry(in: TestLayoutEnvironment(), scrollDirection: .vertical)
        #expect(geometry?.groupExtent == 390)
        #expect(section?.rows.allSatisfy { $0.isFocusable == true } == true)
    }

    @Test func moderationMovePersistsBusinessOrder() {
        let viewModel = LiveRoomViewModel()
        let firstID = viewModel.visibleModerationEventIDs[0]

        viewModel.moveModeration(
            from: IndexPath(row: 0, section: 0),
            to: IndexPath(row: 2, section: 0)
        )

        #expect(viewModel.visibleModerationEventIDs[2] == firstID)
    }

    @Test func capabilityActivationUsesStableMessageIdentity() {
        let viewModel = LiveRoomViewModel()

        viewModel.activateCapability("Async snapshot apply")

        #expect(viewModel.pendingScrollMessageID == viewModel.latestMessageID)
        #expect(viewModel.messageCount == 5)
    }

    @Test func sectionContentKeepsDefaultPaddingInsideBackground() {
        let viewModel = LiveRoomViewModel()
        let sections =
            viewModel.liveConsoleSections + viewModel.studioControlSections
            + viewModel.roomToolkitSections

        for section in sections {
            var source = section.layout
            if case .environment(let selector) = source {
                guard let resolved = selector.resolve(TestLayoutEnvironment()) else {
                    Issue.record("Expected a complete environment layout")
                    continue
                }
                source = resolved
            }
            guard let backgroundInsets = source.options?.decorations?.first?.backgroundInsets,
                case .builtIn(let layout) = source else { continue }
            let sectionInsets = layout.sectionInsets

            #expect(sectionInsets.leading - backgroundInsets.leading == 8)
            #expect(sectionInsets.trailing - backgroundInsets.trailing == 8)
        }
    }

    @Test func statusSectionDoesNotUseNestedBackgroundDecoration() {
        let viewModel = LiveRoomViewModel()
        let statusSection = viewModel.liveConsoleSections.first { $0.id == .status }

        #expect(statusSection?.decorations.isEmpty == true)
    }

    @Test func consoleCardsUseCompactSystemSpacing() throws {
        let viewModel = LiveRoomViewModel()
        let toolbarSection = try #require(
            viewModel.liveConsoleSections.first { $0.id == .consoleToolbar }
        )
        let statusSection = try #require(
            viewModel.liveConsoleSections.first { $0.id == .status }
        )
        let toolbarLayout = try #require(toolbarSection.declaredLayout)
        let statusLayout = try #require(statusSection.declaredLayout)

        let spacing =
            toolbarLayout.sectionInsets.bottom
            + statusLayout.sectionInsets.top

        #expect(spacing == 16)
    }

    @Test func contentSectionHeadersDoNotPinOverRows() {
        let viewModel = LiveRoomViewModel()
        let sections = viewModel.liveConsoleSections.filter {
            [.micSeats, .messages, .gifts].contains($0.id)
        }

        for section in sections {
            let boundary = section.resolvedForTesting().boundarySupplementaryItems.first
            #expect(boundary?.pinToVisibleBounds == false)
        }
    }

}

extension ListSectionLayout {
    fileprivate var sectionInsets: ListLayoutInsets {
        switch self {
        case .gridConfiguration(let configuration):
            return configuration.sectionInsets
        case .waterfallConfiguration(let configuration):
            return configuration.grid.sectionInsets
        case .uiKitListConfiguration:
            return .zero
        }
    }
}
