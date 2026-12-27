import ListKit
import UIKit

enum LiveRoomCollectionEvent: ListEvent {
    case addMessage
    case sendSelectedGift
    case sendGift(String)
    case selectMicSeat(String)
    case selectGift(String)
    case studioModeChanged(Int)
    case roomActivityFilterChanged(RoomActivityFilter)
    case activateCapability(String)
}

/// 两种 adapter 的附属视图共用同一个手势处理函数。
struct DemoSupplementaryTap: ListEvent {
    let role: ListSupplementaryRole

    @MainActor static func send(_ context: any ListEventContext) {
        guard let role = context.supplementaryRole else { return }
        context.send(Self(role: role))
    }
}

enum AdminSectionRole: String {
    case header
    case footer
}

struct AdminSectionContent: Hashable, Sendable {
    let role: AdminSectionRole
    let count: Int
    let taps: Int
}

enum LiveRoomAdminEvent: ListEvent {
    case selectionChanged(String, Bool)
    case resolve(String)
}

@MainActor
final class LiveRoomViewModel {
    private static let cardBackgroundHorizontalInset: CGFloat = 16
    private static let cardContentHorizontalInset: CGFloat = cardBackgroundHorizontalInset + 8

    private static let sectionHeaderKind = UICollectionView.elementKindSectionHeader
    private static let cardDecorationKind = "section-decoration"
    private static let micTitleKind = "mic-title"
    private static let micCardKind = "mic-card"

    private var state: LiveRoomState
    private var selectedStudioModeIndex = 0
    private var sectionTaps: [AdminSectionRole: Int] = [:]

    init(state: LiveRoomState = .sample()) {
        self.state = state
    }

    private var toolbarViewModel: LiveRoomToolbarViewModel {
        LiveRoomToolbarViewModel(
            messageButtonTitle: "Add Message",
            giftButtonTitle: "Send Gift",
            selectedGiftName: selectedGift?.name ?? "Select gift"
        )
    }

    @ListSectionBuilder<LiveRoomSection>
    var liveConsoleSections: [ListSection<LiveRoomSection>] {
        makeConsoleToolbarSection()
        makeStatusSection()
        makeMicSeatsSection()
        makeMessagesSection()
        makeGiftsSection()
        makeDiagnosticsSection()
    }

    @ListSectionBuilder<LiveRoomSection>
    var studioControlSections: [ListSection<LiveRoomSection>] {
        makeStudioControlsSection()
        makeMessagesSection()
    }

    @ListSectionBuilder<LiveRoomSection>
    var roomToolkitSections: [ListSection<LiveRoomSection>] {
        makeRoomMetricsSection()
        makeAPIGuideSection()
        makeRoomActivityTitleSection()
        makeRoomActivitySection()
    }

    var tableSections: [TableSection<AdminSection>] {
        [
            makeModerationSection()
        ]
    }

    var pendingScrollMessageID: String? {
        state.pendingScrollMessageID
    }

    var isAPIGuideExpanded: Bool {
        state.isAPIGuideExpanded
    }

    var activityFilter: RoomActivityFilter {
        state.activityFilter
    }

    var messageCount: Int {
        state.messages.count
    }

    var diagnostics: ApplyDiagnostics {
        state.diagnostics
    }

    var viewerCount: Int {
        state.viewerCount
    }

    var heat: Int {
        state.heat
    }

    var selectedStudioMode: Int {
        selectedStudioModeIndex
    }

    var pendingModerationCount: Int {
        state.moderationEvents.count
    }

    var selectedGiftID: String {
        state.selectedGiftID
    }

    var latestMessageID: String? {
        state.messages.last?.id
    }

    var visibleModerationEventIDs: [String] {
        state.moderationEvents.map(\.id)
    }

    func sendMessage() {
        state.messageSequence += 1
        let message = LiveMessage(
            id: "msg-\(state.messageSequence)",
            sender: ["Rin", "Sam", "Tara", "Bo"][state.messageSequence % 4],
            text: nextMessageText(),
            tone: "chat",
            version: 0
        )
        state.messages.append(message)
        state.viewerCount += 7
        state.heat += 216
        state.statusVersion += 1
        state.pendingScrollMessageID = message.id
    }

    @discardableResult
    func selectMicSeat(_ id: String) -> Bool {
        guard let index = state.micSeats.firstIndex(where: { $0.id == id }),
            !state.micSeats[index].isSpeaking
        else { return false }
        for seatIndex in state.micSeats.indices {
            let shouldSpeak = seatIndex == index
            guard state.micSeats[seatIndex].isSpeaking != shouldSpeak else { continue }
            state.micSeats[seatIndex].isSpeaking = shouldSpeak
            state.micSeats[seatIndex].version += 1
        }
        state.statusVersion += 1
        return true
    }

    @discardableResult
    func selectGift(_ id: String) -> Bool {
        guard state.gifts.contains(where: { $0.id == id }),
            state.selectedGiftID != id
        else { return false }
        state.selectedGiftID = id
        for index in state.gifts.indices {
            let isSelected = state.gifts[index].id == id
            guard state.gifts[index].isSelected != isSelected else { continue }
            state.gifts[index].isSelected = isSelected
            state.gifts[index].version += 1
        }
        return true
    }

    @discardableResult
    func sendGift() -> Bool {
        guard let selectedGift else { return false }
        if let index = state.gifts.firstIndex(where: { $0.id == selectedGift.id }) {
            state.gifts[index].sentCount += 1
            state.gifts[index].version += 1
        }
        state.messageSequence += 1
        let message = LiveMessage(
            id: "msg-\(state.messageSequence)",
            sender: "System",
            text: "\(selectedGift.name) sent to \(state.hostName).",
            tone: "gift",
            version: 0
        )
        state.messages.append(message)
        state.heat += selectedGift.price * 18
        state.statusVersion += 1
        state.pendingScrollMessageID = message.id
        return true
    }

    /// 在一个状态事务中完成必要选择和发送，供带 gift payload 的列表事件使用。
    @discardableResult
    func sendGift(_ id: String) -> Bool {
        guard state.gifts.contains(where: { $0.id == id }) else { return false }
        _ = selectGift(id)
        return sendGift()
    }

    func selectStudioMode(_ index: Int) {
        selectedStudioModeIndex = min(max(index, 0), 2)
    }

    func performMenuAction(_ action: LiveRoomMenuAction) {
        switch action {
        case .addMessage:
            sendMessage()
        case .sendSelectedGift:
            sendGift()
        case .refreshStatus:
            state.viewerCount += 5
            state.heat += 128
            state.statusVersion += 1
            state.pendingScrollMessageID = nil
        case .addSystemEvent:
            state.messageSequence += 1
            let message = LiveMessage(
                id: "msg-\(state.messageSequence)",
                sender: "System",
                text: "System health check completed.",
                tone: "system",
                version: 0
            )
            state.messages.append(message)
            state.heat += 64
            state.statusVersion += 1
            state.pendingScrollMessageID = message.id
        case .selectStudioMode(let index):
            selectStudioMode(index)
            state.pendingScrollMessageID = nil
        case .resetDemo:
            state = .sample()
            sectionTaps.removeAll()
            selectedStudioModeIndex = 0
        }
    }

    func handleModeration(_ id: String) {
        guard let index = state.moderationEvents.firstIndex(where: { $0.id == id }) else { return }
        let event = state.moderationEvents.remove(at: index)
        state.messageSequence += 1
        state.messages.append(
            LiveMessage(
                id: "msg-\(state.messageSequence)",
                sender: "Admin",
                text: "Resolved: \(event.title)",
                tone: "system",
                version: 0
            )
        )
        state.statusVersion += 1
        state.pendingScrollMessageID = state.messages.last?.id
    }

    func activateCapability(_ title: String) {
        state.messageSequence += 1
        let message = LiveMessage(
            id: "msg-\(state.messageSequence)",
            sender: "ListKit",
            text: "Activated \(title) through a stable row context.",
            tone: "system",
            version: 0
        )
        state.messages.append(message)
        state.pendingScrollMessageID = message.id
    }

    func setAPIGuideExpanded(_ isExpanded: Bool) {
        state.isAPIGuideExpanded = isExpanded
    }

    func setRoomActivityFilter(_ filter: RoomActivityFilter) {
        guard state.activityFilter != filter else { return }
        state.activityFilter = filter
        state.pendingScrollMessageID = nil
    }

    func moveModeration(from source: IndexPath, to destination: IndexPath) {
        guard source.section == destination.section,
            state.moderationEvents.indices.contains(source.row)
        else { return }
        let event = state.moderationEvents.remove(at: source.row)
        let destinationRow = min(max(destination.row, 0), state.moderationEvents.count)
        state.moderationEvents.insert(event, at: destinationRow)
    }

    func recordCollectionApply(_ summary: ListApplySummary) {
        state.diagnostics.collectionApplyCount += 1
        recordApply(summary)
    }

    func recordTableApply(_ summary: ListApplySummary) {
        state.diagnostics.tableApplyCount += 1
        recordApply(summary)
    }

    private func recordApply(_ summary: ListApplySummary) {
        state.diagnostics.insertedSectionCount = summary.insertedSectionCount
        state.diagnostics.deletedSectionCount = summary.deletedSectionCount
        state.diagnostics.movedSectionCount = summary.movedSectionCount
        state.diagnostics.keptSectionCount = summary.keptSectionCount
        state.diagnostics.insertedRowCount = summary.insertedRowCount
        state.diagnostics.deletedRowCount = summary.deletedRowCount
        state.diagnostics.movedRowCount = summary.movedRowCount
        state.diagnostics.keptRowCount = summary.keptRowCount
        state.diagnostics.rowIDChangedCount = summary.rowIDChangedCount
        state.diagnostics.visibleReconfiguredRowCount =
            summary.refreshMetrics.visibleReconfiguredRowCount
        state.diagnostics.contentTransitionCount = summary.animation.contentTransitionCount
        state.diagnostics.anchorCompensation = summary.animation.anchorCompensation
        state.diagnostics.lastCompletionState = String(describing: summary.animation.completionState)
        state.diagnostics.diagnosticsIssueCount = summary.diagnosticsIssues.count
    }

    func recordPrefetch(rowCount: Int, cancelled: Bool = false) {
        if cancelled {
            state.diagnostics.cancelledPrefetchRowCount += rowCount
        } else {
            state.diagnostics.prefetchedRowCount += rowCount
        }
    }

    func clearPendingScroll() {
        state.pendingScrollMessageID = nil
    }

    private var selectedGift: GiftItem? {
        state.gifts.first { $0.id == state.selectedGiftID }
    }

    var liveConsoleNavigation: ScreenNavigationViewModel {
        ScreenNavigationViewModel(
            title: "Live Console",
            inlineSubtitle: state.mode,
            largeSubtitle: "Room status, mic seats, activity, gifts, and diagnostics",
            menuItems: liveConsoleMenuItems
        )
    }

    var studioControlNavigation: ScreenNavigationViewModel {
        ScreenNavigationViewModel(
            title: "Studio Control",
            inlineSubtitle: ["Room Mode", "Gift Mode", "Log Mode"][selectedStudioModeIndex],
            largeSubtitle: "Segmented modes, filters, collection sections, and admin actions",
            menuItems: studioControlMenuItems
        )
    }

    var roomToolkitNavigation: ScreenNavigationViewModel {
        ScreenNavigationViewModel(
            title: state.roomName,
            inlineSubtitle: state.mode,
            largeSubtitle: "Live UI experiments with ListKit",
            menuItems: roomToolkitMenuItems
        )
    }

    private var liveConsoleMenuItems: [LiveRoomMenuItem] {
        [
            LiveRoomMenuItem(action: .addMessage, title: "Add Message", symbolName: "text.bubble"),
            LiveRoomMenuItem(action: .sendSelectedGift, title: "Send Selected Gift", symbolName: "gift"),
            LiveRoomMenuItem(
                action: .refreshStatus, title: "Refresh Status", symbolName: "arrow.clockwise"),
            LiveRoomMenuItem(
                action: .resetDemo,
                title: "Reset Demo",
                symbolName: "arrow.counterclockwise",
                role: .destructive
            ),
        ]
    }

    private var studioControlMenuItems: [LiveRoomMenuItem] {
        let modes = ["Room Mode", "Gift Mode", "Log Mode"]
        var items = modes.indices.map { index in
            LiveRoomMenuItem(
                action: .selectStudioMode(index),
                title: modes[index],
                symbolName: ["person.3", "gift", "text.alignleft"][index],
                isSelected: selectedStudioModeIndex == index
            )
        }
        items.append(
            LiveRoomMenuItem(
                action: .refreshStatus, title: "Refresh Status", symbolName: "arrow.clockwise")
        )
        items.append(
            LiveRoomMenuItem(
                action: .resetDemo,
                title: "Reset Demo",
                symbolName: "arrow.counterclockwise",
                role: .destructive
            )
        )
        return items
    }

    private var roomToolkitMenuItems: [LiveRoomMenuItem] {
        [
            LiveRoomMenuItem(
                action: .refreshStatus, title: "Refresh Status", symbolName: "arrow.clockwise"),
            LiveRoomMenuItem(
                action: .addSystemEvent, title: "Add System Event", symbolName: "bolt.horizontal"),
            LiveRoomMenuItem(
                action: .resetDemo,
                title: "Reset Demo",
                symbolName: "arrow.counterclockwise",
                role: .destructive
            ),
        ]
    }

    private var studioControlPanelViewModel: StudioControlPanelViewModel {
        StudioControlPanelViewModel(
            selectedModeIndex: selectedStudioModeIndex,
            summary: studioModeSummary,
            chips: ["Hot", "Guest Requests", "Moderation", "Gift Goal"]
        )
    }

    private var roomActivityTitleViewModel: RoomActivityTitleViewModel {
        RoomActivityTitleViewModel(
            title: "Live Activity",
            buttonTitle: "Filter",
            symbolName: "slider.horizontal.3",
            selectedFilter: state.activityFilter
        )
    }

    private var filteredRoomActivityMessages: [LiveMessage] {
        state.messages.filter(state.activityFilter.includes)
    }

    private var studioModeSummary: String {
        switch selectedStudioModeIndex {
        case 1:
            return "Gift mode shows how .refresh(id:) updates gifts when their selection changes."
        case 2:
            return "Log mode focuses on swipe actions, context menus, and table selection."
        default:
            return "Room mode keeps the live control surface dense and scan-friendly."
        }
    }

    private var statusViewModel: RoomStatusViewModel {
        RoomStatusViewModel(
            roomName: state.roomName,
            hostName: state.hostName,
            mode: state.mode,
            viewerCount: state.viewerCount,
            heat: state.heat,
            pendingModerationCount: state.moderationEvents.count,
            refreshVersion: state.statusVersion
        )
    }

    private func makeStudioControlsSection() -> ListSection<LiveRoomSection> {
        let model = studioControlPanelViewModel
        return ListSection(.studioControls) {
            Row(LiveRoomRowID.studioControls, model: model, cell: StudioControlPanelCell.self) {
                cell, model, context in
                cell.configure(model)
                cell.onModeChange = { index in
                    context.send(LiveRoomCollectionEvent.studioModeChanged(index))
                }
            }
            .refresh(id: model)
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.fixed(274))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 12, leading: 16, bottom: 10, trailing: 16))
        }
    }

    private func makeRoomMetricsSection() -> ListSection<LiveRoomSection> {
        ListSection(.roomMetrics) {
            Row(LiveRoomRowID.roomMetrics, model: statusViewModel, cell: RoomMetricStripCell.self) {
                cell, model, _ in
                cell.configure(model)
            }
            .refresh(id: statusViewModel.refreshVersion)
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.fixed(112))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 12, leading: 16, bottom: 14, trailing: 16))
        }
    }

    private func makeAPIGuideSection() -> ListSection<LiveRoomSection> {
        let root = ListKitCapability(
            id: .apiGuideRoot,
            title: "SwiftUI-style API guide",
            detail: "Expand to try stable identity, async apply, focus, menus, and native swipe actions.",
            symbolName: "point.3.connected.trianglepath.dotted"
        )
        let capabilities = [
            ListKitCapability(
                id: .apiAsyncApply,
                title: "Async snapshot apply",
                detail: "Rendering waits for diffable and outline snapshots before scrolling.",
                symbolName: "arrow.triangle.2.circlepath"
            ),
            ListKitCapability(
                id: .apiStableIdentity,
                title: "Stable row context",
                detail: "Selection and events use business identity instead of captured index paths.",
                symbolName: "number.square"
            ),
            ListKitCapability(
                id: .apiNativeInteractions,
                title: "Native interactions",
                detail: "Try keyboard focus, Return, a context menu, or swipe this row.",
                symbolName: "hand.tap"
            ),
        ]

        return ListSection(.apiGuide) {
            apiGuideRows(root: root, capabilities: capabilities)
        } layout: {
            UIKitListLayout(appearance: .insetGrouped, headerTopPadding: 0)
        }
        .selectionMode(.single)
        .indexTitle("API")
        .onExpansionChange { [weak self] identity, isExpanded in
            guard identity.rowID.typed(LiveRoomRowID.self) == .apiGuideRoot else { return }
            self?.setAPIGuideExpanded(isExpanded)
        }
    }

    private func apiGuideRows(
        root: ListKitCapability,
        capabilities: [ListKitCapability]
    ) -> RowGroup {
        RowGroup {
            DisclosureGroup(
                Row(root.id, model: root, cell: UICollectionViewListCell.self) { cell, capability, _ in
                    Self.configureCapabilityCell(cell, capability: capability)
                }
                .refresh(id: root)
                .focusable()
                .outlineDisclosure()
                .outlineAnimation(.automatic),
                isExpanded: state.isAPIGuideExpanded
            ) {
                ForEach(capabilities, id: \.id) { capability in
                    Row(model: capability, cell: UICollectionViewListCell.self) { cell, capability, _ in
                        Self.configureCapabilityCell(cell, capability: capability)
                    }
                    .refresh(id: capability)
                    .focusable()
                    .selectionFollowsFocus()
                    .springLoadingEnabled()
                    .contextMenu { context, _ in
                        UIContextMenuConfiguration(
                            identifier: nil,
                            previewProvider: { Self.makeCapabilityPreview(capability) }
                        ) { _ in
                            UIMenu(children: [
                                UIAction(title: "Activate", image: UIImage(systemName: "bolt.fill")) { _ in
                                    context.send(LiveRoomCollectionEvent.activateCapability(capability.title))
                                }
                            ])
                        }
                    }
                    .contextMenuPreview(
                        highlighting: { context, _ in
                            guard let collectionView = context.collectionViewIfAvailable,
                                let cell = collectionView.cellForItem(at: context.indexPath),
                                cell.window != nil
                            else { return nil }
                            return UITargetedPreview(view: cell)
                        },
                        dismissal: { context, _ in
                            guard let collectionView = context.collectionViewIfAvailable,
                                let cell = collectionView.cellForItem(at: context.indexPath),
                                cell.window != nil
                            else { return nil }
                            return UITargetedPreview(view: cell)
                        }
                    )
                    .onContextMenuCommit { context, _, animator in
                        animator.addCompletion {
                            context.send(LiveRoomCollectionEvent.activateCapability(capability.title))
                        }
                    }
                    .trailingSwipeActions { context in
                        let action = UIContextualAction(style: .normal, title: "Try") { _, _, completion in
                            context.send(LiveRoomCollectionEvent.activateCapability(capability.title))
                            completion(true)
                        }
                        action.backgroundColor = .systemIndigo
                        action.image = UIImage(systemName: "bolt.fill")
                        return UISwipeActionsConfiguration(actions: [action])
                    }
                }
            }
        }
    }

    /// 创建 API 能力预览；点击预览通过 Row commit 触发与菜单操作相同的事件。
    private static func makeCapabilityPreview(_ capability: ListKitCapability) -> UIViewController {
        let controller = UIViewController()
        controller.preferredContentSize = CGSize(width: 320, height: 160)
        controller.view.backgroundColor = .secondarySystemBackground
        let title = UILabel()
        title.text = capability.title
        title.font = .preferredFont(forTextStyle: .headline)
        let detail = UILabel()
        detail.text = capability.detail
        detail.font = .preferredFont(forTextStyle: .body)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [title, detail])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
        ])
        return controller
    }

    private static func configureCapabilityCell(
        _ cell: UICollectionViewListCell,
        capability: ListKitCapability
    ) {
        var content = cell.defaultContentConfiguration()
        content.text = capability.title
        content.secondaryText = capability.detail
        content.secondaryTextProperties.numberOfLines = 2
        content.image = UIImage(systemName: capability.symbolName)
        content.imageProperties.tintColor = .systemIndigo
        cell.contentConfiguration = content
    }

    private static func cardContentInsets(top: CGFloat, bottom: CGFloat) -> ListLayoutInsets {
        ListLayoutInsets(
            top: top,
            leading: cardContentHorizontalInset,
            bottom: bottom,
            trailing: cardContentHorizontalInset
        )
    }

    private static func cardBackgroundInsets(top: CGFloat, bottom: CGFloat) -> ListLayoutInsets {
        ListLayoutInsets(
            top: top,
            leading: cardBackgroundHorizontalInset,
            bottom: bottom,
            trailing: cardBackgroundHorizontalInset
        )
    }

    private func makeRoomActivityTitleSection() -> ListSection<LiveRoomSection> {
        let model = roomActivityTitleViewModel
        return ListSection(.roomActivityTitle) {
            Row(LiveRoomRowID.roomActivityTitle, model: model, cell: RoomActivityTitleCell.self) {
                cell, model, context in
                cell.configure(model) { filter in
                    context.send(LiveRoomCollectionEvent.roomActivityFilterChanged(filter))
                }
            }
            .refresh(id: model)
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.fixed(42))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 4, leading: 16, bottom: 6, trailing: 16))
        }
    }

    private func makeRoomActivitySection() -> ListSection<LiveRoomSection> {
        ListSection(.roomActivity) {
            messageRows(filteredRoomActivityMessages)
        }
        .layout {
            roomActivityLayout
        }
        .decorations {
            SectionDecoration(LiveActivityBackgroundView.self, kind: Self.cardDecorationKind)
        }
    }

    private var roomActivityLayout: ListSectionGridLayout {
        GridLayout(tracks: 1)
            .itemMainAxisSize(.estimated(106))
            .trackSpacing(0).lineSpacing(0)
            .sectionInsets(Self.cardContentInsets(top: 0, bottom: 28))
            .decorationItems {
                DecorationItemLayout(
                    kind: Self.cardDecorationKind,
                    backgroundInsets: Self.cardBackgroundInsets(top: 0, bottom: 28)
                )
            }
    }

    private func makeStatusSection() -> ListSection<LiveRoomSection> {
        let model = statusViewModel
        return ListSection(.status) {
            Row(LiveRoomRowID.status, model: model, cell: LiveRoomStatusCell.self) { cell, model, _ in
                cell.configure(model)
            }
            .refresh(id: model.refreshVersion)
            .selectionDisabled()
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.estimated(118))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 10, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func makeMicSeatsSection() -> ListSection<LiveRoomSection> {
        ListSection(.micSeats) {
            micSeatRows()
        }
        .layout {
            micSeatsLayout
        }
        .supplementaries {
            micSeatsHeader(version: state.micSeats.map(\.refreshToken).joined(separator: "|"))
        }
        .decorations {
            SectionDecoration(LiveSectionBackgroundView.self, kind: Self.micCardKind)
        }
        .selectionMode(.single)
    }

    private func micSeatRows() -> RowGroup {
        ForEach(state.micSeats, id: \.id) { seat in
            let row = Row(model: seat, cell: MicSeatCell.self) { cell, seat, _ in
                cell.configure(seat)
            }
            .refresh(id: seat.refreshToken)
            .selected(seat.isSpeaking)
            .focusable()
            .selectionFollowsFocus()
            .onSelect { seat, context in
                context.send(LiveRoomCollectionEvent.selectMicSeat(seat.id))
            }
            if #available(iOS 16.0, *) {
                row.onPrimaryAction { seat, context in
                    context.send(LiveRoomCollectionEvent.selectMicSeat(seat.id))
                }
            } else {
                row
            }
        }
    }

    private var micSeatsLayout: ListSectionLayoutSource<LiveRoomSection> {
        EnvironmentLayout(layoutKey: "mic-seats-full-width") { environment in
            GridLayout(tracks: 1)
                .itemMainAxisSize(.fixed(92))
                .lineGrouping(.fitting(mainAxisSize: .fixed(environment.container.effectiveContentSize.width)))
                .crossAxisSize(.fixed(112))
                .orthogonalScrolling(.continuousGroupLeadingBoundary)
                .trackSpacing(10).lineSpacing(10)
                .sectionInsets(Self.cardContentInsets(top: 8, bottom: 12))
                .boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: Self.micTitleKind,
                        size: .init(width: .fractionalWidth(1), height: .absolute(36)), alignment: .top
                    )
                }
                .decorationItems {
                    DecorationItemLayout(
                        kind: Self.micCardKind,
                        backgroundInsets: Self.cardBackgroundInsets(top: 4, bottom: 6)
                    )
                }
        }
    }

    private func micSeatsHeader(version: String) -> ListSectionSupplementary<LiveRoomSection, SectionHeaderView> {
        SectionSupplementary(
            kind: Self.micTitleKind,
            view: SectionHeaderView.self
        ) { view, _ in
            view.configure(title: "Mic seats", detail: "Tap a seat to move speaking focus")
        }
        .refresh(id: version)
    }

    private func makeMessagesSection() -> ListSection<LiveRoomSection> {
        ListSection(.messages) {
            messageRows(state.messages)
        }
        .layout {
            messagesLayout
        }
        .supplementaries {
            messagesHeader(count: state.messages.count)
        }
        .decorations {
            SectionDecoration(LiveSectionBackgroundView.self, kind: Self.cardDecorationKind)
        }
    }

    private func messageRows(_ messages: [LiveMessage]) -> RowGroup {
        ForEach(messages, id: \.id) { message in
            Row(model: message, cell: LiveMessageCell.self) { cell, message, _ in
                cell.configure(message)
            }
            .refresh(id: message.refreshToken, when: .automatic, scope: .visible)
            .contentTransition(.opacity)
            .selectionDisabled()
            .contextMenu { _ in
                UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                    UIMenu(children: [
                        UIAction(title: "Copy text", image: UIImage(systemName: "doc.on.doc")) { _ in }
                    ])
                }
            }
        }
    }

    private var messagesLayout: ListSectionGridLayout {
        GridLayout(tracks: 1)
            .itemMainAxisSize(.estimated(106))
            .trackSpacing(8).lineSpacing(8)
            .sectionInsets(Self.cardContentInsets(top: 8, bottom: 12))
            .boundarySupplementaries {
                BoundarySupplementaryLayout(
                    kind: Self.sectionHeaderKind,
                    size: .init(width: .fractionalWidth(1), height: .absolute(36)),
                    alignment: .top
                )
            }
            .decorationItems {
                DecorationItemLayout(
                    kind: Self.cardDecorationKind,
                    backgroundInsets: Self.cardBackgroundInsets(top: 4, bottom: 6)
                )
            }
    }

    private func messagesHeader(count: Int) -> ListSectionSupplementary<LiveRoomSection, SectionHeaderView> {
        SectionSupplementary(
            kind: Self.sectionHeaderKind,
            view: SectionHeaderView.self
        ) { view, _ in
            view.configure(title: "Live activity", detail: "\(count) messages")
        }
        .refresh(id: count)
    }

    private func makeGiftsSection() -> ListSection<LiveRoomSection> {
        ListSection(.gifts) {
            giftRows()
        }
        .layout {
            giftsLayout
        }
        .supplementaries {
            giftsHeader(selectedGiftID: state.selectedGiftID)
        }
        .decorations {
            SectionDecoration(LiveSectionBackgroundView.self, kind: Self.cardDecorationKind)
        }
        .selectionMode(.single)
    }

    private func giftRows() -> RowGroup {
        ForEach(state.gifts, id: \.id) { gift in
            let row = Row(model: gift, cell: GiftCell.self) { cell, gift, _ in
                cell.configure(gift)
            }
            .refresh(id: gift.refreshToken)
            .selected(gift.isSelected)
            .focusable()
            .selectionFollowsFocus()
            .springLoadingEnabled()
            .onSelect { gift, context in
                context.send(LiveRoomCollectionEvent.selectGift(gift.id))
            }
            .onHighlightChange { highlighted, context in
                guard let cell = context.collectionViewIfAvailable?.cellForItem(at: context.indexPath)
                else { return }
                UIView.animate(withDuration: 0.15) {
                    cell.transform =
                        highlighted
                        ? CGAffineTransform(scaleX: 0.97, y: 0.97)
                        : .identity
                }
            }
            .onCellEvent(
                { cell, trigger in
                    cell.onSend = trigger
                },
                send: { gift in
                    LiveRoomCollectionEvent.sendGift(gift.id)
                })
            if #available(iOS 16.0, *) {
                row.onPrimaryAction { gift, context in
                    context.send(LiveRoomCollectionEvent.selectGift(gift.id))
                }
            } else {
                row
            }
        }
    }

    private var giftsLayout: ListSectionGridLayout {
        GridLayout(tracks: 2)
            .trackSpacing(10).lineSpacing(10)
            .itemMainAxisSize(.fixed(86))
            .sectionInsets(Self.cardContentInsets(top: 8, bottom: 12))
            .boundarySupplementaries {
                BoundarySupplementaryLayout(
                    kind: Self.sectionHeaderKind,
                    size: .init(width: .fractionalWidth(1), height: .absolute(36)),
                    alignment: .top
                )
            }
            .decorationItems {
                DecorationItemLayout(
                    kind: Self.cardDecorationKind,
                    backgroundInsets: Self.cardBackgroundInsets(top: 4, bottom: 6)
                )
            }
    }

    private func giftsHeader(selectedGiftID: String) -> ListSectionSupplementary<LiveRoomSection, SectionHeaderView> {
        SectionSupplementary(
            kind: Self.sectionHeaderKind,
            view: SectionHeaderView.self
        ) { view, _ in
            view.configure(title: "Gift tray", detail: "Selection uses .refresh(id:)")
        }
        .refresh(id: selectedGiftID)
    }

    private func makeDiagnosticsSection() -> ListSection<LiveRoomSection> {
        ListSection(.diagnostics) {
            Row(LiveRoomRowID.diagnostics, model: (), cell: DiagnosticsCell.self) {
                [weak self] cell, _, _ in
                cell.configure(self?.state.diagnostics ?? ApplyDiagnostics())
            }
            .refresh(id: state.diagnostics.refreshVersion, when: .everyApply)
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.estimated(58))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 4, leading: 16, bottom: 20, trailing: 16))
        }
    }

    private func makeConsoleToolbarSection() -> ListSection<LiveRoomSection> {
        let model = toolbarViewModel
        return ListSection(.consoleToolbar) {
            Row(LiveRoomRowID.consoleToolbar, model: model, cell: LiveConsoleToolbarCell.self) {
                cell, model, _ in
                cell.configure(model)
            }
            .refresh(id: model)
            .onCellEvent(
                { cell, trigger in
                    cell.onAddMessage = trigger
                },
                send: { _ in
                    LiveRoomCollectionEvent.addMessage
                }
            )
            .onCellEvent(
                { cell, trigger in
                    cell.onSendGift = trigger
                },
                send: { _ in
                    LiveRoomCollectionEvent.sendSelectedGift
                })
        } layout: {
            GridLayout(tracks: 1)
                .itemMainAxisSize(.fixed(76))
                .trackSpacing(0).lineSpacing(0)
                .sectionInsets(.init(top: 12, leading: 16, bottom: 6, trailing: 16))
        }
    }

    /// 按需追加较早的演示事件，让页眉和页脚能分别滚出屏幕。
    func loadEarlierModerationEvents() {
        let start = state.moderationEvents.count
        for (offset, var event) in LiveRoomState.sample().moderationEvents.enumerated() {
            event.id = UUID().uuidString
            event.detail = "Earlier event · \(start + offset + 1)"
            event.isSelected = false
            state.moderationEvents.append(event)
        }
    }

    func recordSectionTap(_ role: AdminSectionRole) {
        sectionTaps[role, default: 0] += 1
    }

    private func makeModerationSection() -> TableSection<AdminSection> {
        let header = AdminSectionContent(
            role: .header, count: pendingModerationCount, taps: sectionTaps[.header, default: 0])
        let footer = AdminSectionContent(
            role: .footer, count: state.moderationEvents.filter(\.isSelected).count, taps: sectionTaps[.footer, default: 0])
        return TableSection(.moderation) {
            moderationRows()
        }
        .layout {
            TableLayout()
                .rowHeight(.fixed(72))
                .headerHeight(.estimated(48))
                .footerHeight(.estimated(48))
        }
        .supplementaries {
            TableHeader(view: AdminSectionView.self) { view, _ in
                view.configure(header)
            }
            .refresh(id: header)
            .onTapGesture(DemoSupplementaryTap.send)
            .onAppear(DemoDisplayEvent.appeared)
            .onDisappear(DemoDisplayEvent.disappeared)

            TableFooter(view: AdminSectionView.self) { view, _ in
                view.configure(footer)
            }
            .refresh(id: footer)
            .onTapGesture(DemoSupplementaryTap.send)
            .onAppear(DemoDisplayEvent.appeared)
            .onDisappear(DemoDisplayEvent.disappeared)
        }
        .selectionMode(.multiple)
    }

    private func moderationRows() -> TableRowGroup {
        ForEach(state.moderationEvents, id: \.id) { [weak self] event in
            TableRow(model: event, cell: AdminEventTableCell.self) { cell, event, _ in
                cell.configure(event)
            }
            .refresh(id: event.refreshToken, when: .automatic, scope: .visible)
            .contentTransition(.opacity)
            .onAppear(DemoDisplayEvent.appeared)
            .onDisappear(DemoDisplayEvent.disappeared)
            .selected(event.isSelected)
            .focusable()
            .selectionFollowsFocus()
            .springLoadingEnabled()
            .indentWhileEditing(false)
            .onSelectionChange { event, isSelected, context in
                context.send(LiveRoomAdminEvent.selectionChanged(event.id, isSelected))
            }
            .contextMenu { context in
                UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                    UIMenu(children: [
                        UIAction(title: "Resolve event", image: UIImage(systemName: "checkmark.circle")) {
                            _ in
                            context.send(LiveRoomAdminEvent.resolve(event.id))
                        }
                    ])
                }
            }
            .contextMenuPreview(highlighting: { context in
                guard let tableView = context.tableViewIfAvailable,
                    let cell = tableView.cellForRow(at: context.indexPath)
                else { return nil }
                return UITargetedPreview(view: cell)
            })
            .editing(.delete) { event, _, context in
                context.send(LiveRoomAdminEvent.resolve(event.id))
            }
            .onEditingChange { isEditing, context in
                context.tableViewIfAvailable?.cellForRow(at: context.indexPath)?.contentView.alpha =
                    isEditing ? 0.82 : 1
            }
            .trailingSwipeActions { context in
                let action = UIContextualAction(style: .destructive, title: "Mute") { _, _, completion in
                    context.send(LiveRoomAdminEvent.resolve(event.id))
                    completion(true)
                }
                action.image = UIImage(systemName: "mic.slash")
                return UISwipeActionsConfiguration(actions: [action])
            }
            .moveTarget { source, proposed in
                IndexPath(row: proposed.row, section: source.section)
            }
            .onMove { _, source, destination in
                self?.moveModeration(from: source, to: destination)
            }
        }
    }

    func setModerationSelection(_ id: String, isSelected: Bool) {
        guard let index = state.moderationEvents.firstIndex(where: { $0.id == id }),
              state.moderationEvents[index].isSelected != isSelected else { return }
        state.moderationEvents[index].isSelected = isSelected
        state.moderationEvents[index].version += 1
    }

    private func nextMessageText() -> String {
        let messages = [
            "Queue the next guest request.",
            "Moderator action synced.",
            "Audience heat is climbing.",
            "Pinned notice refreshed.",
        ]
        return messages[state.messageSequence % messages.count]
    }
}
