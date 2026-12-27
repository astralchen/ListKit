import UIKit

// MARK: - Table Adapter

/// UITableView 列表适配器。
///
/// 适配器弱持有列表。列表释放后，新的更新和尚未提交的排队请求以
/// `.cancelledBeforeCommit` 结束；已经提交的更新仍由原 UIKit 完成回调收尾。
///
/// `TableListAdapter` 使用独立的 Table DSL 描述内容，并复用 ListKit 的 identity、
/// refresh、diagnostics、apply options 和事件语义。
///
/// ```swift
/// adapter.apply {
///     TableSection(.messages) {
///         ForEach(messages, id: \.id) { message in
///             TableRow(model: message, cell: MessageCell.self) { cell, message, _ in
///                 cell.configure(message)
///             }
///             .refresh(id: message.version)
///         }
///     }
/// }
/// ```
@MainActor
public final class TableListAdapter<SectionID>: NSObject, UITableViewDelegate, UITableViewDataSource, UITableViewDataSourcePrefetching
where SectionID: Hashable & Sendable {
    /// 外部指定的布局方向。默认 `.unspecified` 不改变 UIKit 环境；取消覆盖时恢复原设置。
    /// 修改后在下一次布局周期生效，无需重新创建列表或重新 apply。
    /// 使用 leading/trailing 约束与方向性边距；物理 left/right 边距不会被交换。
    public var layoutDirection: UITraitEnvironmentLayoutDirection = .unspecified {
        didSet {
            guard oldValue != layoutDirection, let tableView else { return }
            hasConfiguredLayoutDirection = true
            directionOverride.apply(layoutDirection, to: tableView)
            tableView.visibleCells.forEach(refreshCellLayoutDirection)
            directionOverride.refreshScrollIndicators(in: tableView)
        }
    }
    private let directionOverride = ListLayoutDirectionOverride()
    private var hasConfiguredLayoutDirection = false

    private func refreshCellLayoutDirection(_ cell: UITableViewCell) {
        if #available(iOS 17.0, *) { cell.updateTraitsIfNeeded() }
        // UIKit 的原生附件缓存创建时的方向；移除后重新安装才能更新其位置。
        // 保留业务 accessoryView、cell 实例和编辑状态，不触发内容重载。
        let accessory = cell.accessoryType
        let editingAccessory = cell.editingAccessoryType
        if cell.accessoryView == nil { cell.accessoryType = .none }
        if cell.editingAccessoryView == nil { cell.editingAccessoryType = .none }
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        cell.accessoryType = accessory
        cell.editingAccessoryType = editingAccessory
        cell.setNeedsLayout()
    }

    /// 滚动回调转发对象。
    public weak var scrollDelegate: UIScrollViewDelegate?

    /// table delegate 转发对象；选择或高亮回调会参与 `.automatic` 交互能力推断。
    ///
    /// 选择交互启用时，`willSelectRowAt` 和 `willDeselectRowAt` 的返回值原样传递给 UIKit；
    /// 返回 `nil` 可分别阻止选择或取消选择。
    public weak var tableDelegate: UITableViewDelegate? {
        didSet {
            if oldValue !== tableDelegate { delegateViews.removeAll() }
            configureSelectionBehavior()
        }
    }

    /// UIKit data source 逃生口，仅用于 ListKit 未声明的可选能力。
    public weak var tableDataSource: UITableViewDataSource?

    /// 原生 drag/drop 逃生口；设置后直接安装到 table view。
    public weak var dragDelegate: UITableViewDragDelegate? {
        didSet {
            dragDropObservation.observe(dragDelegate)
            tableView?.dragDelegate = dragDelegate
            configureRowDragDrop()
        }
    }
    /// 原生 drop delegate 逃生口；设置后直接安装到 table view。
    public weak var dropDelegate: UITableViewDropDelegate? {
        didSet {
            dragDropObservation.observe(dropDelegate)
            tableView?.dropDelegate = dropDelegate
            configureRowDragDrop()
        }
    }

    private lazy var dragDropObservation = ListDragDropDelegateObservation { [weak self] in
        self?.configureRowDragDrop()
    }
    private let rowInteractions = ListRowDragDropBindings()

    /// 最近一次 `apply` 的摘要。
    ///
    /// 同步 `apply` 提交后会先更新为 `.submitted` 摘要；snapshot、可见刷新、layout
    /// 和滚动处理完成后，会再次更新为最终摘要。
    public private(set) var lastApplySummary = ListApplySummary()

    /// Table diffable data source 在差异提交时使用的默认行动画。
    public var defaultRowAnimation: UITableView.RowAnimation {
        get { dataSource.defaultRowAnimation }
        set { dataSource.defaultRowAnimation = newValue }
    }

    /// adapter 管理的 table view；弱持有以避免 view -> adapter -> view 环。
    private weak var tableView: UITableView?
    /// 最近一次已接受 apply 的声明式 Section 描述树。
    private var sections: [TableSection<SectionID>] = []
    /// 实际持有并提交 diffable snapshot 的 data source。
    private var dataSource: TableDiffableDataSource<SectionID>!
    /// 当前描述树按 presentation identity 建立的 Row 查询表。
    private var rowsByIdentity: [AnyListIdentity: AnyTableRow] = [:]
    /// 当前快照中已声明的行高，同时供实际高度和估算高度查询。
    private var rowHeightsByIdentity: [AnyListIdentity: TableHeight] = [:]
    private let rowDisplays = ListDisplayTracker<UITableViewCell, TableListContext>()
    let supplementaryRefreshTracker = ListSupplementaryRefreshTracker()
    /// header/footer 开始展示时捕获的 supplementary 描述。
    private let supplementaryDisplays = ListDisplayTracker<UITableViewHeaderFooterView, TableListContext>()
    /// UIKit 最近实际从外部代理取得视图的分区和角色。比较描述时不额外调用视图提供者。
    private var delegateViews: [SectionID: Set<TableSectionSupplementaryKind>] = [:]
    /// 预取开始时捕获的 Row，确保取消预取时仍回调原始对象。
    private var prefetchedRowsByIndexPath: [IndexPath: AnyTableRow] = [:]
    /// 每次接受新 apply 时递增，用于拒绝旧异步 completion 写回状态。
    private var applyGeneration = 0
    /// 批量预取和取消预取的 adapter 级回调。
    private var prefetchRowsHandler: (@MainActor ([TableListContext]) -> Void)?
    private var cancelPrefetchRowsHandler: (@MainActor ([TableListContext]) -> Void)?
    private let contextMenuSessions = ListMenuSessions<AnyTableRow>()
    /// 保持可见锚点时临时添加到 contentInset.bottom 的补偿量。
    private var preservedAnchorBottomInsetCompensation: CGFloat = 0
    /// 应用锚点补偿前调用方设置的原始 bottom inset。
    private var temporaryAnchorBaseBottomInset: CGFloat?
    /// Collection 与 Table 共用同一套 mutation 排队、合并和 UIKit commit gate。
    let mutationScheduler = ListMutationScheduler()
    private var mutationCoordinator: ListMutationCoordinator { mutationScheduler.coordinator }
    /// 防止 UIKit 尚有未提交更新时重复调度队首请求。
    private var isPendingMutationRetryScheduled = false
    /// 按事件类型保存 adapter 级处理闭包。
    private let eventRouter = ListEventRouter<TableListContext>()

    /// 创建 adapter 并接管 table view 的 data source、delegate 和 prefetch data source。
    ///
    /// - Parameter tableView: 由 adapter 管理 diffable data source、delegate 和预取回调的 table view。
    public init(tableView: UITableView) {
        self.tableView = tableView
        super.init()

        dataSource = TableDiffableDataSource<SectionID>(
            tableView: tableView
        ) { [weak self] tableView, indexPath, identity in
            guard let self, let row = self.rowsByIdentity[identity] else {
                return UITableViewCell()
            }
            return row.cellProvider(tableView, indexPath, self.context(for: indexPath, identity: identity))
        }
        dataSource.adapter = self

        tableView.dataSource = dataSource
        tableView.delegate = self
        tableView.prefetchDataSource = self
    }

    /// 同时报告 adapter 和已配置转发 delegate 支持的 Objective-C selector。
    public override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return MainActor.assumeIsolated {
            forwardingDelegates.contains { delegate in
                (delegate as? NSObjectProtocol)?.responds(to: aSelector) == true
            }
        }
    }

    /// 将 ListKit 未实现的可选 UIKit delegate selector 转发给第一个匹配对象。
    public override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if super.responds(to: aSelector) { return super.forwardingTarget(for: aSelector) }
        let target = MainActor.assumeIsolated {
            TableUnsafeForwardingTarget(
                forwardingDelegates.first { delegate in
                    (delegate as? NSObjectProtocol)?.responds(to: aSelector) == true
                }
            )
        }
        return target.value
    }

    private var forwardingDelegates: [AnyObject] {
        [tableDelegate, tableDataSource, scrollDelegate].compactMap { $0 as AnyObject? }
    }

    /// 提交一次表格更新；需要等待快照、布局和内容过渡处理时使用完成回调或异步重载。
    /// 滚动动画发起后不等待其停止。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        completion: ((ListApplySummary) -> Void)? = nil,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: options, completion: completion, content)
    }

    /// 提交一次 table 更新，并立即返回提交摘要。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: options, completion: nil, content)
    }

    /// 以 SwiftUI 风格的 transaction 提交更新。
    @discardableResult
    public func apply(
        transaction: ListTransaction = .automatic,
        completion: ((ListApplySummary) -> Void)? = nil,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> ListApplySummary {
        apply(
            options: ListApplyOptions(transaction: transaction),
            completion: completion,
            content
        )
    }

    /// 以 SwiftUI 风格的 transaction 提交更新，并立即返回提交摘要。
    @discardableResult
    public func apply(
        transaction: ListTransaction = .automatic,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: ListApplyOptions(transaction: transaction), completion: nil, content)
    }

    /// 提交已经构建好的 table sections。
    @discardableResult
    public func apply(
        _ sections: [TableSection<SectionID>],
        options: ListApplyOptions,
        completion: ((ListApplySummary) -> Void)? = nil
    ) -> ListApplySummary {
        apply(options: options, completion: completion) { sections }
    }

    /// 以 transaction 提交已经构建好的 sections。
    @discardableResult
    public func apply(
        _ sections: [TableSection<SectionID>],
        transaction: ListTransaction = .automatic,
        completion: ((ListApplySummary) -> Void)? = nil
    ) -> ListApplySummary {
        apply(
            sections,
            options: ListApplyOptions(transaction: transaction),
            completion: completion
        )
    }

    /// 主动刷新当前描述树。分区目标重载整个分区，整表目标保留现有快照并重新布局。
    /// action 只用于 Row 和附属视图，transition 只控制整表刷新的内容过渡。
    @discardableResult
    public func refresh(
        _ target: ListRefreshTarget, in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching, action: ListRefreshAction = .reconfigure(layout: .none),
        transaction: ListTransaction = .automatic, transition: ListContentTransition = .opacity,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary {
        refresh([target], in: sectionID, scope: scope, action: action,
                transaction: transaction, transition: transition, completion: completion)
    }

    /// 主动刷新一个目标，等待配置和布局处理完成。
    @discardableResult
    public func refresh(
        _ target: ListRefreshTarget, in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching, action: ListRefreshAction = .reconfigure(layout: .none),
        transaction: ListTransaction = .automatic, transition: ListContentTransition = .opacity
    ) async -> ListRefreshSummary {
        await refresh([target], in: sectionID, scope: scope, action: action,
                      transaction: transaction, transition: transition)
    }

    /// 出队时匹配最新描述。整表刷新覆盖其他目标，分区重载覆盖区内的逐项刷新。
    /// 附属视图的 reload 会重载所属分区，覆盖其中的 Row 刷新。最终计数通过 completion 返回。
    @discardableResult
    public func refresh(
        _ targets: [ListRefreshTarget], in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching, action: ListRefreshAction = .reconfigure(layout: .none),
        transaction: ListTransaction = .automatic, transition: ListContentTransition = .opacity,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary {
        submitRefresh(targets, in: sectionID.map(AnyListID.init), scope: scope, action: action,
                      transaction: transaction, transition: transition, completion: completion)
    }

    /// 批量刷新匹配目标，返回去重后的匹配数量与实际执行的刷新指标。
    @discardableResult
    public func refresh(
        _ targets: [ListRefreshTarget], in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching, action: ListRefreshAction = .reconfigure(layout: .none),
        transaction: ListTransaction = .automatic, transition: ListContentTransition = .opacity
    ) async -> ListRefreshSummary {
        await awaitRefresh(targets, in: sectionID.map(AnyListID.init), scope: scope, action: action,
                           transaction: transaction, transition: transition)
    }

    /// 执行一次描述树提交；coordinator 忙碌时保存描述树并返回初始 `.submitted` 摘要。
    private func _apply(
        options: ListApplyOptions,
        isDequeued: Bool = false,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListApplySummary) -> Void)?,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> ListApplySummary {
        // 只在本次同步提交期间强持有视图，不延长到异步动画完成之后。
        guard let tableView else {
            return cancelApplyBeforeCommit(transaction: options.transaction, completion: completion)
        }
        let newSections = content()
        let resolvedTransaction = options.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let newSnapshots = newSections.map(\.coreSnapshot)
        let diagnosticsIssues = ListDiagnostics.validate(newSnapshots)
        // completion 可以重入；即使当前 token 已释放，也不能越过先前排队的请求。
        if mutationCoordinator.isExecuting || (!isDequeued && mutationScheduler.hasPendingRequests) {
            let deferredPlan = ListApplyPlanner.makePlan(
                old: sections.map(\.coreSnapshot),
                new: newSnapshots,
                options: options,
                diagnosticsIssues: diagnosticsIssues
            )
            let deferredSummary = deferredPlan.initialSummary.replacingAnimation(
                ListAnimationSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
            )
            lastApplySummary = deferredSummary
            ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)
            enqueuePendingMutation(ListPendingMutationRequest(
                kind: .apply,
                updatePolicy: resolvedTransaction.updatePolicy,
                requiresCommittedUpdates: options.applicationMode == .reloadData,
                subscriberID: subscriberID,
                onCancel: {
                    completion?(deferredSummary.replacingAnimation(
                        ListAnimationSummary(
                            completionState: .cancelledBeforeCommit,
                            reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                        ), refreshMetrics: .zero))
                },
                start: { [weak self] in
                    guard let self else {
                        completion?(deferredSummary.replacingAnimation(
                            ListAnimationSummary(
                                completionState: .cancelledBeforeCommit,
                                reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                            ), refreshMetrics: .zero))
                        return
                    }
                    _ = self._apply(
                        options: options, isDequeued: true, beginCommit: beginCommit, completion: completion
                    ) { newSections }
                },
                supersede: {
                    completion?(deferredSummary.replacingAnimation(
                        ListAnimationSummary(
                            completionState: .superseded,
                            reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                        ), refreshMetrics: .zero))
                }
            ))
            return deferredSummary
        }

        guard beginCommit?() != false else {
            performNextPendingMutationIfNeeded()
            return ListApplySummary(animation: ListAnimationSummary(
                completionState: .cancelledBeforeCommit,
                reduceMotionApplied: resolvedTransaction.reduceMotionApplied
            ))
        }

        // UITableView 按 section/角色持有 header/footer；仅替换描述树不会重新请求视图。
        // 自定义视图的身份或系统标题发生变化时，重新请求该分区的视图。
        let previousSections = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
        let supplementaryReplacementSections = newSections.compactMap { section -> AnyListID? in
            guard let previous = previousSections[section.id] else { return nil }
            let maskedTitles = tableDelegate == nil ? nil : delegateViews[section.id]
            let headerChanged = previous.header?.identity != section.header?.identity
                || (section.header == nil && previous.headerTitle != section.headerTitle
                    && maskedTitles?.contains(.header) != true)
            let footerChanged = previous.footer?.identity != section.footer?.identity
                || (section.footer == nil && previous.footerTitle != section.footerTitle
                    && maskedTitles?.contains(.footer) != true)
            return headerChanged || footerChanged ? AnyListID(section.id) : nil
        }
        let applyPlan = ListApplyPlanner.makePlan(
            old: sections.map(\.coreSnapshot),
            new: newSnapshots,
            options: options,
            diagnosticsIssues: diagnosticsIssues,
            supplementaryReplacementSections: supplementaryReplacementSections,
            visibleSupplementaries: supplementaryDisplays.visibleIdentities
        )

        if !applyPlan.shouldApplyDiffable {
            let summary = applyPlan.initialSummary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .completed,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            lastApplySummary = summary
            ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)
            ListApplyLogger.logApplySummary(summary, options: options, prefix: "ListKit table apply summary")
            completion?(summary)
            // 诊断拒绝也结束了当前队首请求；completion 重入后继续推进剩余队列。
            performNextPendingMutationIfNeeded()
            return summary
        }

        // 行高闭包可以同步发起下一次 apply；先占用提交阶段，让重入请求进入现有队列。
        let mutationToken = mutationCoordinator.begin(
            kind: .apply,
            updatePolicy: resolvedTransaction.updatePolicy
        )

        // 高度规则独立于内容刷新；复用本次 apply 的布局更新来重测已有内容。
        let supplementaryHeightsChanged = newSections.contains { section in
            guard let previous = previousSections[section.id] else { return false }
            return previous.effectiveHeaderHeight != section.effectiveHeaderHeight
                || previous.effectiveFooterHeight != section.effectiveFooterHeight
        }

        let visibleAnchor: TableVisibleRowAnchor?
        switch resolvedTransaction.scrollBehavior.storage {
        case .preserveVisiblePosition(let target):
            visibleAnchor = captureVisibleRowAnchor(for: target)
            if let visibleAnchor {
                reserveScrollRange(for: visibleAnchor)
            }
        case .none, .scrollTo, .scrollToLast:
            visibleAnchor = nil
            cancelTemporaryAnchorReservation()
        }
        let selectedItemIdentities = captureSelectedItemIdentities()

        applyGeneration += 1
        let generation = applyGeneration
        supplementaryRefreshTracker.schedule(applyPlan)
        if options.applicationMode == .reloadData {
            endSupplementaryDisplays { _ in true }
        } else if applyPlan.initialSummary.deletedSectionCount > 0 || !applyPlan.snapshotReloadSections.isEmpty {
            let retained = Set(newSections.map { AnyListID($0.id) }).subtracting(applyPlan.snapshotReloadSections)
            endSupplementaryDisplays { !retained.contains($0) }
        }
        sections = newSections
        if !delegateViews.isEmpty {
            let retainedIDs = Set(newSections.map(\.id))
            delegateViews = delegateViews.filter { retainedIDs.contains($0.key) }
        }
        let rowHeightsChanged = rebuildLookupTables(in: tableView)
        configureRowDragDrop()
        configureSelectionBehavior()

        var snapshot = NSDiffableDataSourceSnapshot<AnyListID, AnyListIdentity>()
        for section in newSections {
            let sectionID = AnyListID(section.id)
            snapshot.appendSections([sectionID])
            snapshot.appendItems(section.rows.map(\.identity), toSection: sectionID)
        }

        // planner 已保证 reconfigure 与 reload 分组互斥；presentation identity 变化
        // 已由结构 diff 处理，不会进入以下内容刷新路径。
        if !applyPlan.snapshotReconfigureItems.isEmpty {
            snapshot.reconfigureItems(applyPlan.snapshotReconfigureItems)
        }
        if !applyPlan.snapshotReloadItems.isEmpty {
            snapshot.reloadItems(applyPlan.snapshotReloadItems)
        }
        if !applyPlan.snapshotReloadSections.isEmpty {
            snapshot.reloadSections(applyPlan.snapshotReloadSections)
        }

        let summary = applyPlan.initialSummary.replacingAnimation(
            ListAnimationSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
        )
        lastApplySummary = summary
        ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)

        let completeAsSuperseded = {
            let supersededSummary = summary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .superseded,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            ListApplyLogger.logApplySummary(
                supersededSummary,
                options: options,
                prefix: "ListKit table apply summary"
            )
            completion?(supersededSummary)
        }
        let finishAsSuperseded = { [weak self] in
            guard let self else { return }
            self.mutationCoordinator.finish(mutationToken)
            completeAsSuperseded()
            self.performNextPendingMutationIfNeeded()
        }

        let snapshotAnimated = options.applicationMode == .differences
            && resolvedTransaction.snapshotAnimation
            && applyPlan.hasSnapshotChanges
        let metrics = TableApplyAnimationMetrics()
        var didSynchronizeVisualState = false

        let synchronizeVisualStateIfImmediate: @MainActor () -> Void = { [weak self] in
            guard
                let self,
                !snapshotAnimated,
                !resolvedTransaction.contentAnimation,
                !resolvedTransaction.layoutAnimation,
                !self.hasVisibleRowReload(applyPlan: applyPlan)
            else { return }

            self.restoreSelection(for: selectedItemIdentities)
            self.synchronizeControlledSelection()
            self.reconcileSelection()
            self.rebindVisibleSupplementaryTapHandlers()

            var needsLayoutInvalidation =
                rowHeightsChanged
                || supplementaryHeightsChanged
                || options.applicationMode == .reloadData
                || applyPlan.requiresLayoutInvalidation
            let immediateCoordinator = ListAnimationCompletionCoordinator {}
            if applyPlan.shouldRunVisibleRefresh {
                let refresh = self.refreshVisibleRowsIfNeeded(
                    applyPlan: applyPlan,
                    animatingContent: false,
                    coordinator: immediateCoordinator
                )
                metrics.visibleReconfiguredRowCount = refresh.reconfiguredCount
                metrics.visibleReloadedRowCount = refresh.reloadedCount
                let supplementaryRefresh = self.refreshVisibleSupplementariesIfNeeded(
                    applyPlan: applyPlan, animatingContent: false, coordinator: immediateCoordinator
                )
                metrics.contentTransitionCount = refresh.transitionCount + supplementaryRefresh.transitionCount
                metrics.visibleReconfiguredSupplementaryCount = supplementaryRefresh.reconfiguredCount
                needsLayoutInvalidation = needsLayoutInvalidation
                    || refresh.needsLayoutInvalidation
                    || supplementaryRefresh.needsLayoutInvalidation
            }
            metrics.layoutInvalidated = needsLayoutInvalidation
            metrics.layoutAnimated = self.performLayoutUpdate(
                invalidating: metrics.layoutInvalidated,
                animated: false,
                coordinator: immediateCoordinator
            )
            immediateCoordinator.finishScheduling()
            didSynchronizeVisualState = true
        }

        // 将 UIKit 的 diffable completion 统一延迟到新的 MainActor turn，避免在
        // UIKit 尚未退出内部提交栈时继续执行选择、布局或下一次 mutation。
        let didApplyBox = TableMainActorCallbackBox { [weak self] in
            guard let self else { return }
            // 已提交的描述树已经成为下次 diff 的基线；即使结果被取代，
            // 仍须完成其可见刷新和布局，否则相同内容版本 的后续请求会漏更新。
            guard self.applyGeneration == generation else {
                finishAsSuperseded()
                return
            }
            self.updateSectionIndexTitles()
            if !didSynchronizeVisualState {
                self.restoreSelection(for: selectedItemIdentities)
                self.synchronizeControlledSelection()
                self.reconcileSelection()
                self.rebindVisibleSupplementaryTapHandlers()
            }
            let animationCoordinator = ListAnimationCompletionCoordinator { [weak self] in
                guard let self else { return }
                guard self.applyGeneration == generation else {
                    finishAsSuperseded()
                    return
                }
                let scrollOutcome = mutationToken.isSuperseded
                    ? TableScrollOutcome()
                    : self.performScrollBehavior(
                        resolvedTransaction.scrollBehavior,
                        visibleAnchor: visibleAnchor,
                        animated: resolvedTransaction.scrollAnimation
                    )
                let completedSummary = applyPlan.completedSummary(
                    visibleReconfiguredRowCount: metrics.visibleReconfiguredRowCount,
                    visibleReloadedRowCount: metrics.visibleReloadedRowCount,
                    visibleReconfiguredSupplementaryCount: metrics.visibleReconfiguredSupplementaryCount,
                    animation: ListAnimationSummary(
                        completionState: mutationToken.isSuperseded ? .superseded : .completed,
                        snapshotAnimated: snapshotAnimated,
                        animatedSectionCount: snapshotAnimated ? applyPlan.changedSectionCount : 0,
                        contentTransitionCount: metrics.contentTransitionCount,
                        layoutInvalidated: metrics.layoutInvalidated,
                        layoutAnimated: metrics.layoutAnimated,
                        scrollAnimated: scrollOutcome.animated,
                        anchorCompensation: scrollOutcome.anchorCompensation,
                        reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                    )
                )
                self.lastApplySummary = completedSummary
                self.mutationCoordinator.finish(mutationToken)
                ListApplyLogger.logApplySummary(
                    completedSummary,
                    options: options,
                    prefix: "ListKit table apply summary"
                )
                completion?(completedSummary)
                self.performNextPendingMutationIfNeeded()
            }

            if didSynchronizeVisualState {
                animationCoordinator.finishScheduling()
                return
            }

            var needsLayoutInvalidation = rowHeightsChanged || supplementaryHeightsChanged || options.applicationMode == .reloadData
                || applyPlan.requiresLayoutInvalidation
            if applyPlan.shouldRunVisibleRefresh {
                let refresh = self.refreshVisibleRowsIfNeeded(
                    applyPlan: applyPlan,
                    animatingContent: resolvedTransaction.contentAnimation,
                    coordinator: animationCoordinator
                )
                metrics.visibleReconfiguredRowCount = refresh.reconfiguredCount
                metrics.visibleReloadedRowCount = refresh.reloadedCount
                let supplementaryRefresh = self.refreshVisibleSupplementariesIfNeeded(
                    applyPlan: applyPlan, animatingContent: resolvedTransaction.contentAnimation, coordinator: animationCoordinator
                )
                metrics.contentTransitionCount = refresh.transitionCount + supplementaryRefresh.transitionCount
                metrics.visibleReconfiguredSupplementaryCount = supplementaryRefresh.reconfiguredCount
                needsLayoutInvalidation = needsLayoutInvalidation
                    || refresh.needsLayoutInvalidation
                    || supplementaryRefresh.needsLayoutInvalidation
            }
            metrics.layoutInvalidated = needsLayoutInvalidation
            metrics.layoutAnimated = self.performLayoutUpdate(
                invalidating: metrics.layoutInvalidated,
                animated: resolvedTransaction.layoutAnimation,
                coordinator: animationCoordinator
            )
            animationCoordinator.finishScheduling()
        }
        let didApply = { didApplyBox.schedule() }

        switch options.applicationMode {
        case .differences:
            if snapshotAnimated {
                dataSource.apply(
                    snapshot,
                    animatingDifferences: true,
                    completion: didApply
                )
            } else {
                dataSource.apply(
                    snapshot,
                    animatingDifferences: false,
                    completion: nil
                )
                synchronizeVisualStateIfImmediate()
                didApply()
            }
        case .reloadData:
            dataSource.applySnapshotUsingReloadData(snapshot, completion: nil)
            synchronizeVisualStateIfImmediate()
            didApply()
        }

        return summary
    }

    /// 整表刷新保留现有结构，不执行 apply 的逐项刷新规则。
    private func makeFullRefreshSummary(reduceMotionApplied: Bool) -> ListApplySummary {
        ListApplySummary(
            keptSectionCount: sections.count,
            keptRowCount: sections.reduce(0) { $0 + $1.rows.count },
            diagnosticsIssues: ListDiagnostics.validate(sections.map(\.coreSnapshot)),
            animation: ListAnimationSummary(reduceMotionApplied: reduceMotionApplied)
        )
    }

    /// 执行完整 reloadData、布局、selection、supplementary 和滚动锚点恢复流程。
    func performFullRefresh(_ request: ListFullRefreshRequest) {
        guard request.beginCommit?() != false else {
            performNextPendingMutationIfNeeded()
            return
        }
        guard let tableView else {
            _ = cancelApplyBeforeCommit(transaction: request.transaction, completion: request.completion)
            return
        }
        let resolvedTransaction = request.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let options = ListApplyOptions(
            transaction: request.transaction,
            applicationMode: .reloadData
        )
        let summary = makeFullRefreshSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
        lastApplySummary = summary
        ListApplyLogger.logDiagnostics(issues: summary.diagnosticsIssues, options: options)

        let mutationToken = mutationCoordinator.begin(
            kind: .fullRefresh,
            updatePolicy: request.transaction.updatePolicy
        )

        let visibleAnchor: TableVisibleRowAnchor?
        switch resolvedTransaction.scrollBehavior.storage {
        case .preserveVisiblePosition(let target):
            visibleAnchor = captureVisibleRowAnchor(for: target)
            if let visibleAnchor {
                reserveScrollRange(for: visibleAnchor)
            }
        case .none, .scrollTo, .scrollToLast:
            visibleAnchor = nil
            cancelTemporaryAnchorReservation()
        }
        let selectedItemIdentities = captureSelectedItemIdentities()

        applyGeneration += 1
        let generation = applyGeneration
        rowHeightsByIdentity = resolveRowHeights()
        let metrics = TableApplyAnimationMetrics()

        let completeAsSuperseded = {
            let supersededSummary = summary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .superseded,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            ListApplyLogger.logApplySummary(
                supersededSummary,
                options: options,
                prefix: "ListKit table reload summary"
            )
            request.completion?(supersededSummary)
        }

        let completeReload = { [weak self] (layoutAnimated: Bool, transitionCount: Int) in
            guard let self else { return }
            guard self.applyGeneration == generation else {
                completeAsSuperseded()
                return
            }

            metrics.layoutInvalidated = true
            metrics.layoutAnimated = layoutAnimated
            metrics.contentTransitionCount = transitionCount
            let completedSummary = summary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .completed,
                    contentTransitionCount: metrics.contentTransitionCount,
                    layoutInvalidated: true,
                    layoutAnimated: metrics.layoutAnimated,
                    scrollAnimated: metrics.scrollOutcome.animated,
                    anchorCompensation: metrics.scrollOutcome.anchorCompensation,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                ),
                refreshMetrics: ListRefreshMetrics(
                    visibleReconfiguredRowCount: metrics.visibleReconfiguredRowCount,
                    visibleReconfiguredSupplementaryCount: metrics.visibleReconfiguredSupplementaryCount
                )
            )
            self.lastApplySummary = completedSummary
            self.mutationCoordinator.finish(mutationToken)
            ListApplyLogger.logApplySummary(
                completedSummary,
                options: options,
                prefix: "ListKit table reload summary"
            )
            request.completion?(completedSummary)
            self.performNextPendingMutationIfNeeded()
        }

        let finishReloadedLayout = { [weak self] in
            guard let self, self.applyGeneration == generation else { return }
            self.restoreSelection(for: selectedItemIdentities)
            self.synchronizeControlledSelection()
            self.reconcileSelection()
            self.rebindVisibleSupplementaryTapHandlers()
            metrics.visibleReconfiguredRowCount = tableView.indexPathsForVisibleRows?.count ?? 0
            metrics.visibleReconfiguredSupplementaryCount = self.visibleTableSupplementaryCount()
            metrics.scrollOutcome = self.performScrollBehavior(
                resolvedTransaction.scrollBehavior,
                visibleAnchor: visibleAnchor,
                animated: resolvedTransaction.scrollAnimation
            )
        }

        let opacityDuration: TimeInterval?
        switch request.transition.storage {
        case .opacity(let duration) where resolvedTransaction.contentAnimation && duration > 0:
            opacityDuration = duration
        case .identity, .opacity:
            opacityDuration = nil
        }

        endSupplementaryDisplays { _ in true }
        if let opacityDuration {
            UIView.transition(
                with: tableView,
                duration: opacityDuration,
                options: [.transitionCrossDissolve, .beginFromCurrentState, .allowAnimatedContent]
            ) {
                self.performSynchronousReloadMutation {
                    tableView.reloadData()
                    tableView.reloadSectionIndexTitles()
                    tableView.beginUpdates()
                    tableView.endUpdates()
                    tableView.layoutIfNeeded()
                    finishReloadedLayout()
                }
            } completion: { _ in
                completeReload(false, 1)
            }
        } else {
            performSynchronousReloadMutation {
                tableView.reloadData()
                tableView.reloadSectionIndexTitles()
                UIView.performWithoutAnimation {
                    tableView.beginUpdates()
                    tableView.endUpdates()
                    tableView.layoutIfNeeded()
                }
                finishReloadedLayout()
            }
            completeReload(false, 0)
        }
    }

    private func performSynchronousReloadMutation(_ mutation: () -> Void) {
        mutation()
    }

    private func visibleTableSupplementaryCount() -> Int {
        guard let tableView else { return 0 }
        return sections.indices.reduce(into: 0) { count, section in
            if tableView.headerView(forSection: section) != nil { count += 1 }
            if tableView.footerView(forSection: section) != nil { count += 1 }
        }
    }

    /// 将 mutation 放入共享队列，并按 `.coalesceLatest` 规则合并或替代旧请求。
    private func enqueuePendingMutation(_ request: ListPendingMutationRequest) {
        mutationScheduler.enqueue(request)
    }

    /// 列表已释放时，拒绝新的 apply 或全量刷新，并完成尚未提交的排队请求。
    private func cancelApplyBeforeCommit(
        transaction: ListTransaction,
        completion: ((ListApplySummary) -> Void)?
    ) -> ListApplySummary {
        let summary = ListApplySummary(animation: ListAnimationSummary(
            completionState: .cancelledBeforeCommit,
            reduceMotionApplied: transaction.resolved(
                reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
            ).reduceMotionApplied
        ))
        lastApplySummary = summary
        mutationScheduler.cancelPendingRequests()
        completion?(summary)
        return summary
    }

    /// scheduler 空闲且列表仍存在时启动队首节点；列表释放后取消全部待提交请求。
    func performNextPendingMutationIfNeeded() {
        guard let tableView else {
            mutationScheduler.cancelPendingRequests()
            return
        }
        let hasUncommittedUpdates = tableView.hasUncommittedUpdates
        if mutationScheduler.startNext(hasUncommittedUpdates: hasUncommittedUpdates) { return }
        if !mutationScheduler.isExecuting,
           mutationScheduler.hasPendingRequests,
           hasUncommittedUpdates {
            schedulePendingMutationRetry()
        }
    }

    /// UIKit 正在提交内部更新时短暂退避，避免 reloadData 与未完成更新交错。
    private func schedulePendingMutationRetry() {
        guard !isPendingMutationRetryScheduled else { return }
        isPendingMutationRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPendingMutationRetryScheduled = false
                self.performNextPendingMutationIfNeeded()
            }
        }
    }

    /// 重建描述树并等待 snapshot、layout 和内容过渡完成。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) async -> ListApplySummary {
        guard tableView != nil else {
            return cancelApplyBeforeCommit(transaction: options.transaction, completion: nil)
        }
        let builtSections = content()
        let resolved = options.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let cancelled = ListApplySummary(animation: ListAnimationSummary(
            completionState: .cancelledBeforeCommit,
            reduceMotionApplied: resolved.reduceMotionApplied
        ))
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let subscriberID = UUID()
                guard bridge.register(continuation, cancellation: { [weak self] in
                    Task { @MainActor in
                        guard let self else {
                            bridge.resume(returning: cancelled)
                            return
                        }
                        if self.mutationScheduler.cancelSubscriber(subscriberID) {
                            self.performNextPendingMutationIfNeeded()
                        }
                    }
                }) else { return }
                _ = _apply(
                    options: options,
                    subscriberID: subscriberID,
                    beginCommit: bridge.beginCommit,
                    completion: { bridge.resume(returning: $0) }
                ) {
                    builtSections
                }
            }
        } onCancel: {
            bridge.cancel()
        }
    }

    /// 提交 transaction，并等待 snapshot、layout 和内容过渡完成。
    @discardableResult
    public func apply(
        transaction: ListTransaction = .automatic,
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) async -> ListApplySummary {
        await apply(options: ListApplyOptions(transaction: transaction), content)
    }

    /// 绑定自定义列表事件。
    ///
    /// - Parameters:
    ///   - eventType: 事件类型。
    ///   - handler: 事件处理闭包。
    /// - Returns: 当前 adapter，便于链式调用。
    @discardableResult
    public func onEvent<Event>(
        _ eventType: Event.Type = Event.self,
        handler: @escaping @MainActor (Event, TableListContext) -> Void
    ) -> Self where Event: ListEvent {
        eventRouter.on(eventType, handler: handler)
        return self
    }

    /// 监听 UIKit 一次批量预取请求。
    @discardableResult
    public func onPrefetch(_ handler: @escaping @MainActor ([TableListContext]) -> Void) -> Self {
        prefetchRowsHandler = handler
        return self
    }

    /// 监听 UIKit 一次批量取消预取请求。
    @discardableResult
    public func onCancelPrefetch(_ handler: @escaping @MainActor ([TableListContext]) -> Void) -> Self {
        cancelPrefetchRowsHandler = handler
        return self
    }

    // MARK: - UIKit Protocol Witnesses

    // 以下公开方法实现 UITableView data source、delegate、prefetch 与 scroll delegate
    // 契约。方法签名沿用 UIKit 文档；注释重点放在 ListKit 增加的 identity 解析、
    // 生命周期捕获、事件转发、编辑和 selection 同步逻辑上。

    /// 返回当前已接受描述树中的 Section 数量。
    public func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    /// 返回当前分区的条目数量；分区索引无效时返回 0。
    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[safe: section]?.rows.count ?? 0
    }

    /// 通过条目提供者创建并配置单元格，配置上下文包含条目的稳定身份。
    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let row = row(at: indexPath) else { return UITableViewCell() }
        return row.cellProvider(tableView, indexPath, context(for: indexPath, identity: row.identity))
    }

    /// 处理条目选择，协调分区内单选状态，并分发条目事件与代理通知。
    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let row = row(at: indexPath) else { return }
        if selectionMode(at: indexPath) == .single {
            deselectOtherRows(in: indexPath.section, keeping: indexPath, tableView: tableView)
        }
        let context = context(for: indexPath, identity: row.identity)
        row.selectHandler?(context)
        row.selectionChangeHandler?(true, context)
        tableDelegate?.tableView?(tableView, didSelectRowAt: indexPath)
    }

    /// 通知条目取消选择并更新选择状态回调，然后转发代理通知。
    public func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        guard let row = row(at: indexPath) else { return }
        let context = context(for: indexPath, identity: row.identity)
        row.deselectHandler?(context)
        row.selectionChangeHandler?(false, context)
        tableDelegate?.tableView?(tableView, didDeselectRowAt: indexPath)
    }

    /// 返回将要选择的位置；选择被禁用时返回 `nil`。
    ///
    /// 外部代理未实现此回调时返回原位置；已实现时返回代理指定的位置，或返回 `nil` 阻止选择。
    public func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        guard selectionMode(at: indexPath) != .none, row(at: indexPath)?.isSelectionDisabled != true else {
            return nil
        }
        guard let willSelect = tableDelegate?.tableView(_:willSelectRowAt:) else {
            return indexPath
        }
        return willSelect(tableView, indexPath)
    }

    /// 返回将要取消选择的位置；选择被禁用时返回 `nil`。
    ///
    /// 外部代理未实现此回调时返回原位置；已实现时返回代理指定的位置，或返回 `nil` 阻止取消选择。
    public func tableView(_ tableView: UITableView, willDeselectRowAt indexPath: IndexPath) -> IndexPath? {
        guard selectionMode(at: indexPath) != .none, row(at: indexPath)?.isSelectionDisabled != true else {
            return nil
        }
        guard let willDeselect = tableDelegate?.tableView(_:willDeselectRowAt:) else {
            return indexPath
        }
        return willDeselect(tableView, indexPath)
    }

    /// 根据条目的交互配置与外部代理判断是否允许高亮。
    public func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        let allowsListKitHighlight = row.hasAutomaticHighlightIntent
            || (!row.isSelectionDisabled && selectionMode(at: indexPath) != .none)
        guard allowsListKitHighlight || tableDelegateHasHighlightIntent else { return false }
        return tableDelegate?.tableView?(tableView, shouldHighlightRowAt: indexPath) ?? true
    }

    /// 将高亮状态通知条目，并转发外部代理。
    public func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        if let row = row(at: indexPath) {
            row.highlightChangeHandler?(true, context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, didHighlightRowAt: indexPath)
    }

    /// 将取消高亮状态通知条目，并转发外部代理。
    public func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        if let row = row(at: indexPath) {
            row.highlightChangeHandler?(false, context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, didUnhighlightRowAt: indexPath)
    }

    /// 按行判断主要操作，避免 UIKit 将普通多选点击当作独占选择。
    /// 外部代理的显式判断优先；未指定时根据 Row 或代理是否提供动作推断。
    @available(iOS 16.0, tvOS 16.0, *)
    public func tableView(_ tableView: UITableView, canPerformPrimaryActionForRowAt indexPath: IndexPath) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        if let allowed = tableDelegate?.tableView?(tableView, canPerformPrimaryActionForRowAt: indexPath) {
            return allowed
        }
        return row.primaryActionHandler != nil
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:performPrimaryActionForRowAt:)))
    }

    /// 执行条目的主要操作处理器，并转发外部代理。
    @available(iOS 16.0, tvOS 16.0, *)
    public func tableView(_ tableView: UITableView, performPrimaryActionForRowAt indexPath: IndexPath) {
        if let row = row(at: indexPath) {
            row.primaryActionHandler?(context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, performPrimaryActionForRowAt: indexPath)
    }

    /// 优先使用条目的焦点配置，再查询外部代理；未指定时允许获取焦点。
    public func tableView(_ tableView: UITableView, canFocusRowAt indexPath: IndexPath) -> Bool {
        row(at: indexPath)?.isFocusable
            ?? tableDelegate?.tableView?(tableView, canFocusRowAt: indexPath)
            ?? true
    }

    /// 按条目配置、外部代理和表格视图设置的顺序解析焦点是否带动选择。
    @available(iOS 15.0, tvOS 15.0, *)
    public func tableView(_ tableView: UITableView, selectionFollowsFocusForRowAt indexPath: IndexPath) -> Bool {
        row(at: indexPath)?.selectionFollowsFocus
            ?? tableDelegate?.tableView?(tableView, selectionFollowsFocusForRowAt: indexPath)
            ?? tableView.selectionFollowsFocus
    }

    /// 优先使用条目的弹簧加载配置，再查询外部代理；未指定时返回 `true`。
    public func tableView(
        _ tableView: UITableView,
        shouldSpringLoadRowAt indexPath: IndexPath,
        with context: any UISpringLoadedInteractionContext
    ) -> Bool {
        row(at: indexPath)?.isSpringLoadingEnabled
            ?? tableDelegate?.tableView?(tableView, shouldSpringLoadRowAt: indexPath, with: context)
            ?? true
    }

    /// 检查分区是否启用多选交互、处于多选模式且条目可选，再查询外部代理。
    public func tableView(
        _ tableView: UITableView,
        shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) -> Bool {
        guard
            sections[safe: indexPath.section]?.allowsMultipleSelectionInteraction == true,
            selectionMode(at: indexPath) == .multiple,
            row(at: indexPath)?.isSelectionDisabled != true
        else { return false }
        return tableDelegate?.tableView?(
            tableView,
            shouldBeginMultipleSelectionInteractionAt: indexPath
        ) ?? true
    }

    /// 向外部代理转发多选交互开始通知。
    public func tableView(
        _ tableView: UITableView,
        didBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) {
        tableDelegate?.tableView?(tableView, didBeginMultipleSelectionInteractionAt: indexPath)
    }

    /// 向外部代理转发多选交互结束通知。
    public func tableViewDidEndMultipleSelectionInteraction(_ tableView: UITableView) {
        tableDelegate?.tableViewDidEndMultipleSelectionInteraction?(tableView)
    }

    /// 记录本轮展示的上下文，并分发显示事件。
    public func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if hasConfiguredLayoutDirection { refreshCellLayoutDirection(cell) }
        if let row = row(at: indexPath) {
            configureRowDragDrop(on: cell, row: row)
            rowDisplays.begin(
                cell, context: context(for: indexPath, identity: row.identity),
                onAppear: row.displayHandler, onDisappear: row.endDisplayHandler
            )
        }
        tableDelegate?.tableView?(tableView, willDisplay: cell, forRowAt: indexPath)
    }

    /// 使用开始显示时的上下文和回调结束本轮展示。
    public func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        configureRowDragDrop(on: cell, row: nil)
        rowDisplays.end(cell)
        tableDelegate?.tableView?(tableView, didEndDisplaying: cell, forRowAt: indexPath)
    }

    private func beginDisplaying(_ element: AnyTableSupplementary?, view: UIView, section: Int) {
        guard let element, let view = view as? UITableViewHeaderFooterView,
              let kind = element.identity.supplementaryKind else { return }
        let context = context(for: IndexPath(row: 0, section: section), identity: element.identity)
        if supplementaryRefreshTracker.consumePending(view, identity: element.identity) {
            element.configureVisibleView(view, context)
        }
        supplementaryDisplays.begin(
            view, kind: kind, context: context, tap: element.tapHandler,
            onAppear: element.displayHandler, onDisappear: element.endDisplayHandler)
    }

    /// 保存页眉的展示上下文并分发展示事件。
    public func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        beginDisplaying(sections[safe: section]?.header, view: view, section: section)
        tableDelegate?.tableView?(tableView, willDisplayHeaderView: view, forSection: section)
    }

    /// 保存页脚的展示上下文并分发展示事件。
    public func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        beginDisplaying(sections[safe: section]?.footer, view: view, section: section)
        tableDelegate?.tableView?(tableView, willDisplayFooterView: view, forSection: section)
    }

    /// 使用页眉开始展示时的上下文分发结束事件。
    public func tableView(_ tableView: UITableView, didEndDisplayingHeaderView view: UIView, forSection section: Int) {
        if let view = view as? UITableViewHeaderFooterView {
            supplementaryDisplays.end(view, kind: "header")
        }
        tableDelegate?.tableView?(tableView, didEndDisplayingHeaderView: view, forSection: section)
    }

    /// 使用页脚开始展示时的上下文分发结束事件。
    public func tableView(_ tableView: UITableView, didEndDisplayingFooterView view: UIView, forSection section: Int) {
        if let view = view as? UITableViewHeaderFooterView {
            supplementaryDisplays.end(view, kind: "footer")
        }
        tableDelegate?.tableView?(tableView, didEndDisplayingFooterView: view, forSection: section)
    }

    /// 保存预取条目的描述，并依次调用条目级与批量预取处理器。
    public func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        var contexts: [TableListContext] = []
        for indexPath in indexPaths {
            guard let row = row(at: indexPath) else { continue }
            prefetchedRowsByIndexPath[indexPath] = row
            let rowContext = context(for: indexPath, identity: row.identity)
            contexts.append(rowContext)
            row.prefetchHandler?(rowContext)
        }
        if !contexts.isEmpty { prefetchRowsHandler?(contexts) }
    }

    /// 使用预取时保存的条目描述分发取消事件，并清理对应记录。
    public func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        var contexts: [TableListContext] = []
        for indexPath in indexPaths {
            guard let row = prefetchedRowsByIndexPath.removeValue(forKey: indexPath) ?? row(at: indexPath) else {
                continue
            }
            let rowContext = context(for: indexPath, identity: row.identity)
            contexts.append(rowContext)
            row.cancelPrefetchHandler?(rowContext)
        }
        if !contexts.isEmpty { cancelPrefetchRowsHandler?(contexts) }
    }

    /// 返回分区声明的页眉视图；未声明时查询外部代理。
    public func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let header = sections[safe: section]?.header else {
            return delegateSupplementaryView(.header, in: section, tableView: tableView)
        }
        let context = context(for: IndexPath(row: 0, section: section), identity: header.identity)
        let view = header.viewProvider(tableView, context)
        ListTapHandlerInstaller.install(on: view, context: context, handler: header.tapHandler)
        supplementaryRefreshTracker.configured(view, identity: header.identity)
        return view
    }

    /// 返回分区声明的页脚视图；未声明时查询外部代理。
    public func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard let footer = sections[safe: section]?.footer else {
            return delegateSupplementaryView(.footer, in: section, tableView: tableView)
        }
        let context = context(for: IndexPath(row: 0, section: section), identity: footer.identity)
        let view = footer.viewProvider(tableView, context)
        ListTapHandlerInstaller.install(on: view, context: context, handler: footer.tapHandler)
        supplementaryRefreshTracker.configured(view, identity: footer.identity)
        return view
    }

    private func delegateSupplementaryView(
        _ role: TableSectionSupplementaryKind, in section: Int, tableView: UITableView
    ) -> UIView? {
        let view: UIView?
        switch role {
        case .header: view = tableDelegate?.tableView?(tableView, viewForHeaderInSection: section)
        case .footer: view = tableDelegate?.tableView?(tableView, viewForFooterInSection: section)
        }
        if let id = sections[safe: section]?.id {
            if view != nil {
                delegateViews[id, default: []].insert(role)
            } else {
                delegateViews[id]?.remove(role)
                if delegateViews[id]?.isEmpty == true { delegateViews.removeValue(forKey: id) }
            }
        }
        return view
    }

    /// 返回分区页眉标题，未声明时查询外部数据源；存在自定义页眉时返回 `nil`。
    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard sections[safe: section]?.header == nil else { return nil }
        return sections[safe: section]?.headerTitle
            ?? tableDataSource?.tableView?(tableView, titleForHeaderInSection: section)
    }

    /// 返回分区页脚标题，未声明时查询外部数据源；存在自定义页脚时返回 `nil`。
    public func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard sections[safe: section]?.footer == nil else { return nil }
        return sections[safe: section]?.footerTitle
            ?? tableDataSource?.tableView?(tableView, titleForFooterInSection: section)
    }

    /// 返回分区声明的索引标题；没有声明时查询外部数据源。
    public func sectionIndexTitles(for tableView: UITableView) -> [String]? {
        let titles = sections.compactMap(\.indexTitle)
        return titles.isEmpty ? tableDataSource?.sectionIndexTitles?(for: tableView) : titles
    }

    /// 将索引标题的位置映射到分区；无匹配时查询外部数据源，最终回退到分区 0。
    public func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
        let titledSections = sections.indices.filter { sections[$0].indexTitle != nil }
        return titledSections[safe: index]
            ?? tableDataSource?.tableView?(tableView, sectionForSectionIndexTitle: title, at: index)
            ?? 0
    }

    private func rowHeight(at indexPath: IndexPath) -> TableHeight? {
        guard let row = row(at: indexPath) else { return nil }
        return rowHeightsByIdentity[row.identity]
    }

    /// 按分区规则、外部代理和表格默认行高的顺序返回行高。
    public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        rowHeight(at: indexPath)?.resolvedHeight
            ?? tableDelegate?.tableView?(tableView, heightForRowAt: indexPath)
            ?? tableView.rowHeight
    }

    /// 实际高度和估算高度共用同一条规则，省略时分别查询对应的 delegate 方法。
    public func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        rowHeight(at: indexPath)?.resolvedEstimatedHeight
            ?? tableDelegate?.tableView?(tableView, estimatedHeightForRowAt: indexPath)
            ?? tableView.estimatedRowHeight
    }

    /// 按页眉高度规则、外部代理和表格默认页眉高度的顺序返回高度。
    public func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        sections[safe: section]?.effectiveHeaderHeight?.resolvedHeight
            ?? tableDelegate?.tableView?(tableView, heightForHeaderInSection: section)
            ?? tableView.sectionHeaderHeight
    }

    /// 按页眉估算规则、外部代理和表格默认估算页眉高度的顺序返回高度。
    public func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        sections[safe: section]?.effectiveHeaderHeight?.resolvedEstimatedHeight
            ?? tableDelegate?.tableView?(tableView, estimatedHeightForHeaderInSection: section)
            ?? tableView.estimatedSectionHeaderHeight
    }

    /// 按页脚高度规则、外部代理和表格默认页脚高度的顺序返回高度。
    public func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        sections[safe: section]?.effectiveFooterHeight?.resolvedHeight
            ?? tableDelegate?.tableView?(tableView, heightForFooterInSection: section)
            ?? tableView.sectionFooterHeight
    }

    /// 按页脚估算规则、外部代理和表格默认估算页脚高度的顺序返回高度。
    public func tableView(_ tableView: UITableView, estimatedHeightForFooterInSection section: Int) -> CGFloat {
        sections[safe: section]?.effectiveFooterHeight?.resolvedEstimatedHeight
            ?? tableDelegate?.tableView?(tableView, estimatedHeightForFooterInSection: section)
            ?? tableView.estimatedSectionFooterHeight
    }

    /// 返回条目或外部代理提供的菜单配置，并保存当前菜单的条目上下文。
    public func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        contextMenuSessions.prune()
        let target = row(at: indexPath).map {
            ListMenuTarget<AnyTableRow>(row: $0, indexPath: indexPath)
        }
        let configuration =
            target.flatMap {
                $0.row.contextMenuProvider?(context(for: indexPath, identity: $0.row.identity), point)
            }
            ?? tableDelegate?.tableView?(
                tableView, contextMenuConfigurationForRowAt: indexPath, point: point
            )
        contextMenuSessions.register(configuration, targets: target.map { [$0] } ?? [])
        return configuration
    }

    /// 分发菜单预览提交事件，并将系统动画协调器传给处理器与外部代理。
    public func tableView(
        _ tableView: UITableView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating
    ) {
        if let target = contextMenuSessions.session(for: configuration)?.targets.first,
            let indexPath = dataSource.indexPath(for: target.row.identity)
        {
            target.row.contextMenuCommitHandler?(
                context(for: indexPath, identity: target.row.identity), configuration, animator
            )
        }
        tableDelegate?.tableView?(
            tableView, willPerformPreviewActionForMenuWith: configuration, animator: animator
        )
    }

    /// 返回当前菜单关联条目的高亮预览，未提供时查询外部代理。
    public func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        contextMenuPreview(configuration, highlighting: true)
            ?? tableDelegate?.tableView?(
                tableView, previewForHighlightingContextMenuWithConfiguration: configuration
            )
    }

    /// 返回当前菜单关联条目的收起预览，未提供时查询外部代理。
    public func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        contextMenuPreview(configuration, highlighting: false)
            ?? tableDelegate?.tableView?(
                tableView, previewForDismissingContextMenuWithConfiguration: configuration
            )
    }

    /// 分发即将显示通知；已删除的行仍使用原始上下文参与生命周期收尾。
    public func tableView(
        _ tableView: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        if let target = contextMenuSessions.session(for: configuration)?.targets.first {
            target.row.contextMenuWillDisplayHandler?(
                contextMenuContext(for: target), configuration, animator)
        }
        tableDelegate?.tableView?(
            tableView, willDisplayContextMenu: configuration, animator: animator
        )
    }

    /// 分发即将结束通知，并在消失动画完成后仅移除本次会话。
    public func tableView(
        _ tableView: UITableView,
        willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let session = contextMenuSessions.session(for: configuration)
        if let target = session?.targets.first {
            target.row.contextMenuWillEndHandler?(
                contextMenuContext(for: target), configuration, animator)
        }
        tableDelegate?.tableView?(
            tableView, willEndContextMenuInteraction: configuration, animator: animator
        )
        contextMenuSessions.end(session, for: configuration, animator: animator)
    }

    /// 生命周期优先使用稳定身份对应的当前位置；删除后保留原始位置供业务清理。
    private func contextMenuContext(for target: ListMenuTarget<AnyTableRow>) -> TableListContext {
        context(
            for: dataSource.indexPath(for: target.row.identity) ?? target.indexPath,
            identity: target.row.identity
        )
    }

    /// 预览只使用本次会话捕获且仍存在的 Row，避免复用后的 cell 触发其他行的闭包。
    private func contextMenuPreview(
        _ configuration: UIContextMenuConfiguration,
        highlighting: Bool
    ) -> UITargetedPreview? {
        guard let target = contextMenuSessions.session(for: configuration)?.targets.first,
            let currentIndexPath = dataSource.indexPath(for: target.row.identity)
        else {
            return nil
        }
        let provider =
            highlighting
            ? target.row.contextMenuHighlightPreviewProvider
            : target.row.contextMenuDismissalPreviewProvider
        return provider?(context(for: currentIndexPath, identity: target.row.identity), configuration)
    }

    /// 编辑模式下允许移动、提交编辑或提供滑动操作的行。
    public func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        return row.commitEditingHandler != nil
            || row.moveHandler != nil
            || row.leadingSwipeActionsProvider != nil
            || row.trailingSwipeActionsProvider != nil
            || tableDataSource?.tableView?(tableView, canEditRowAt: indexPath) == true
    }

    /// 优先使用条目的编辑样式，再查询外部代理；未指定时返回 `none`。
    public func tableView(
        _ tableView: UITableView,
        editingStyleForRowAt indexPath: IndexPath
    ) -> UITableViewCell.EditingStyle {
        row(at: indexPath)?.editingStyle
            ?? tableDelegate?.tableView?(tableView, editingStyleForRowAt: indexPath)
            ?? .none
    }

    /// 将系统提交的编辑操作通知条目处理器和外部数据源。
    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard let row = row(at: indexPath) else { return }
        row.commitEditingHandler?(editingStyle, context(for: indexPath, identity: row.identity))
        tableDataSource?.tableView?(tableView, commit: editingStyle, forRowAt: indexPath)
    }

    /// 根据条目的移动处理器或外部数据源判断是否支持交互式重排。
    public func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        return row.moveHandler != nil || tableDataSource?.tableView?(tableView, canMoveRowAt: indexPath) == true
    }

    /// 更新内部条目顺序，并将移动前后的位置通知条目处理器和外部数据源。
    public func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard let movedRow = row(at: sourceIndexPath) else { return }
        // 跨分区时，行高闭包、onMove 和外部数据源必须观察同一次移动。
        let needsMoveToken = sourceIndexPath.section != destinationIndexPath.section && !mutationCoordinator.isExecuting
        let moveToken = needsMoveToken ? mutationCoordinator.begin(kind: .rowMove, updatePolicy: .serial) : nil
        defer {
            if let moveToken {
                mutationCoordinator.finish(moveToken)
                if mutationScheduler.hasPendingRequests {
                    Task { @MainActor [weak self] in self?.performNextPendingMutationIfNeeded() }
                }
            }
        }
        moveRowDescription(from: sourceIndexPath, to: destinationIndexPath)
        movedRow.moveHandler?(sourceIndexPath, destinationIndexPath)
        tableDataSource?.tableView?(tableView, moveRowAt: sourceIndexPath, to: destinationIndexPath)
    }

    /// 按条目处理器、外部代理和系统建议位置的顺序确定移动目标。
    public func tableView(
        _ tableView: UITableView,
        targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
        toProposedIndexPath proposedDestinationIndexPath: IndexPath
    ) -> IndexPath {
        row(at: sourceIndexPath)?.moveTargetProvider?(sourceIndexPath, proposedDestinationIndexPath)
            ?? tableDelegate?.tableView?(
                tableView,
                targetIndexPathForMoveFromRowAt: sourceIndexPath,
                toProposedIndexPath: proposedDestinationIndexPath
            )
            ?? proposedDestinationIndexPath
    }

    /// 分发条目附件按钮的点击事件，并转发外部代理。
    public func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        if let row = row(at: indexPath) {
            row.accessoryButtonHandler?(context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, accessoryButtonTappedForRowWith: indexPath)
    }

    /// 通知条目进入编辑状态，并转发外部代理。
    public func tableView(_ tableView: UITableView, willBeginEditingRowAt indexPath: IndexPath) {
        if let row = row(at: indexPath) {
            row.editingChangeHandler?(true, context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, willBeginEditingRowAt: indexPath)
    }

    /// 通知对应条目结束编辑，并转发外部代理；位置为空时仅转发代理。
    public func tableView(_ tableView: UITableView, didEndEditingRowAt indexPath: IndexPath?) {
        if let indexPath, let row = row(at: indexPath) {
            row.editingChangeHandler?(false, context(for: indexPath, identity: row.identity))
        }
        tableDelegate?.tableView?(tableView, didEndEditingRowAt: indexPath)
    }

    /// 返回条目逻辑起始侧的滑动操作配置，未提供时查询外部代理。
    public func tableView(
        _ tableView: UITableView,
        leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let row = row(at: indexPath) else { return nil }
        return row.leadingSwipeActionsProvider?(context(for: indexPath, identity: row.identity))
            ?? tableDelegate?.tableView?(tableView, leadingSwipeActionsConfigurationForRowAt: indexPath)
    }

    /// 返回条目逻辑结束侧的滑动操作配置，未提供时查询外部代理。
    public func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let row = row(at: indexPath) else { return nil }
        return row.trailingSwipeActionsProvider?(context(for: indexPath, identity: row.identity))
            ?? tableDelegate?.tableView?(tableView, trailingSwipeActionsConfigurationForRowAt: indexPath)
    }

    /// 转发滚动位置变化通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        scrollDelegate?.scrollViewDidScroll?(scrollView)
        if !sameObject(scrollDelegate, tableDelegate) { tableDelegate?.scrollViewDidScroll?(scrollView) }
    }

    /// 转发即将开始拖动通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        scrollDelegate?.scrollViewWillBeginDragging?(scrollView)
        if !sameObject(scrollDelegate, tableDelegate) { tableDelegate?.scrollViewWillBeginDragging?(scrollView) }
    }

    /// 转发拖动结束及是否继续减速通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        scrollDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
        if !sameObject(scrollDelegate, tableDelegate) {
            tableDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
        }
    }

    /// 转发减速结束通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        scrollDelegate?.scrollViewDidEndDecelerating?(scrollView)
        if !sameObject(scrollDelegate, tableDelegate) { tableDelegate?.scrollViewDidEndDecelerating?(scrollView) }
    }

    /// 返回指定 section index 当前对应的 section id。
    ///
    /// - Parameter sectionIndex: 当前 table section index。
    /// - Returns: 匹配的 section id；越界时返回 `nil`。
    public func sectionIdentifier(at sectionIndex: Int) -> SectionID? {
        sections[safe: sectionIndex]?.id
    }

    /// 返回指定 section index 当前 row 数量，越界时返回 0。
    ///
    /// - Parameter sectionIndex: section 在当前 snapshot 中的位置。
    /// - Returns: section 内 row 数量；越界时返回 0。
    public func rowCount(at sectionIndex: Int) -> Int {
        sections[safe: sectionIndex]?.rows.count ?? 0
    }

    /// 返回指定 section 当前的 row 数量。
    ///
    /// - Parameter sectionID: section 的稳定 id。
    /// - Returns: 当前 row 数量。
    public func rowCount(in sectionID: SectionID) -> Int {
        sections.first { $0.id == sectionID }?.rows.count ?? 0
    }

    /// 返回 section 当前所在位置。
    public func sectionIndex(for sectionID: SectionID) -> Int? {
        sections.firstIndex { $0.id == sectionID }
    }

    /// 返回当前位置对应的稳定展示身份。
    public func rowIdentity(at indexPath: IndexPath) -> AnyListIdentity? {
        row(at: indexPath)?.identity
    }

    /// 返回当前位置对应的强类型 row id。
    public func rowIdentifier<RowID>(
        at indexPath: IndexPath,
        as type: RowID.Type = RowID.self
    ) -> RowID? where RowID: Hashable & Sendable {
        rowIdentity(at: indexPath)?.rowID.typed(type)
    }

    /// 根据完整展示身份查询当前位置。
    public func indexPath(for identity: AnyListIdentity) -> IndexPath? {
        guard
            let sectionIndex = sections.firstIndex(where: { AnyListID($0.id) == identity.sectionID }),
            let rowIndex = sections[sectionIndex].rows.firstIndex(where: { $0.identity == identity })
        else { return nil }
        return IndexPath(row: rowIndex, section: sectionIndex)
    }

    /// 判断当前描述树是否仍包含指定展示身份。
    public func contains(_ identity: AnyListIdentity) -> Bool {
        indexPath(for: identity) != nil
    }

    /// 根据 row id 查询当前 indexPath。
    ///
    /// - Parameters:
    ///   - rowID: row 的稳定 id。
    ///   - sectionID: 可选 section 范围。
    /// - Returns: 当前匹配的 index path 列表。
    public func indexPaths<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil
    ) -> [IndexPath] where RowID: Hashable & Sendable {
        let targetRowID = AnyListID(rowID)
        let targetSectionID = sectionID.map(AnyListID.init)
        var indexPaths: [IndexPath] = []

        for (sectionIndex, section) in sections.enumerated() {
            let currentSectionID = AnyListID(section.id)
            if let targetSectionID, currentSectionID != targetSectionID {
                continue
            }
            for (rowIndex, row) in section.rows.enumerated() where row.identity.rowID == targetRowID {
                indexPaths.append(IndexPath(row: rowIndex, section: sectionIndex))
            }
        }

        return indexPaths
    }

    /// 滚动到指定 section 或全 table 的最后一个 row。
    ///
    /// - Parameters:
    ///   - sectionID: 可选 section 范围；为 `nil` 时使用全 table。
    ///   - scrollPosition: UITableView 滚动位置。
    ///   - animated: 是否启用滚动动画。
    /// - Returns: 找到并触发滚动时返回 `true`。
    @discardableResult
    public func scrollToLastRow(
        in sectionID: SectionID? = nil,
        at scrollPosition: UITableView.ScrollPosition = .bottom,
        animated: Bool = true
    ) -> Bool {
        guard let tableView, let indexPath = lastRowIndexPath(in: sectionID) else {
            return false
        }
        tableView.scrollToRow(at: indexPath, at: scrollPosition, animated: animated)
        return true
    }

    /// apply 和全量刷新共用同一轮求值，随后 UIKit 的所有高度查询都读取该轮结果。
    private func resolveRowHeights() -> [AnyListIdentity: TableHeight] {
        var heights: [AnyListIdentity: TableHeight] = [:]
        for section in sections {
            for row in section.rows {
                heights[row.identity] = section.layout.height(for: row.identity.rowID)
            }
        }
        return heights
    }

    /// 重建已接受快照的查询表，并返回已有行是否需要按新的高度规则重新测量。
    private func rebuildLookupTables(in tableView: UITableView) -> Bool {
        var rows: [AnyListIdentity: AnyTableRow] = [:]
        let heights = resolveRowHeights()
        var heightsChanged = false
        for section in sections {
            section.header?.register(tableView)
            section.footer?.register(tableView)
            for row in section.rows {
                row.register(tableView)
                rows[row.identity] = row
                if rowHeightsByIdentity[row.identity] != heights[row.identity], rowsByIdentity[row.identity] != nil {
                    heightsChanged = true
                }
            }
        }
        rowsByIdentity = rows
        rowHeightsByIdentity = heights
        return heightsChanged
    }

    private func refreshVisibleRowsIfNeeded(
        applyPlan: ListApplyPlan,
        animatingContent: Bool,
        coordinator: ListAnimationCompletionCoordinator
    ) -> TableVisibleRefreshResult {
        guard let tableView else { return TableVisibleRefreshResult() }
        var reconfiguredCount = 0
        var reloadedCount = 0
        var transitionCount = 0
        var needsLayoutInvalidation = false
        var reloadIndexPaths: [IndexPath] = []
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard
                let row = row(at: indexPath),
                let rowSnapshot = applyPlan.newRowsByIdentity[row.identity],
                let oldRowSnapshot = applyPlan.oldRowsByIdentity[row.identity],
                !applyPlan.snapshotReloadSections.contains(row.identity.sectionID),
                ListApplyPlanner.shouldRefreshVisibleRow(
                    rowSnapshot,
                    oldRow: oldRowSnapshot
                ),
                let cell = tableView.cellForRow(at: indexPath)
            else { continue }

            switch rowSnapshot.refreshRule.action {
            case .reload:
                reloadIndexPaths.append(indexPath)
                reloadedCount += 1
            case .reconfigure(let layout):
                let context = context(for: indexPath, identity: row.identity)
                let content = ListRefreshView(contentView: cell.contentView, transition: row.contentTransition) {
                    row.configureVisibleCell(cell, context)
                }
                if content.perform(
                    animated: animatingContent, allowsTransition: oldRowSnapshot.refreshRule.id != rowSnapshot.refreshRule.id,
                    coordinator: coordinator
                ) { transitionCount += 1 }
                needsLayoutInvalidation = needsLayoutInvalidation || layout == .invalidate
                reconfiguredCount += 1
            }
        }
        if !reloadIndexPaths.isEmpty {
            var snapshot = dataSource.snapshot()
            let reloadIdentities = reloadIndexPaths.compactMap {
                dataSource.itemIdentifier(for: $0)
            }
            if !reloadIdentities.isEmpty {
                snapshot.reloadItems(reloadIdentities)
                coordinator.enter()
                let didReloadBox = TableMainActorCallbackBox { coordinator.leave() }
                dataSource.apply(snapshot, animatingDifferences: animatingContent) {
                    didReloadBox.schedule()
                }
                if animatingContent {
                    transitionCount += reloadIdentities.count
                }
            }
        }
        return TableVisibleRefreshResult(
            reconfiguredCount: reconfiguredCount,
            reloadedCount: reloadedCount,
            transitionCount: transitionCount,
            needsLayoutInvalidation: needsLayoutInvalidation
        )
    }

    /// 按 transaction 决定是否动画触发 Table 自适应尺寸重测量。
    private func performLayoutUpdate(
        invalidating shouldInvalidate: Bool,
        animated: Bool,
        coordinator: ListAnimationCompletionCoordinator
    ) -> Bool {
        guard shouldInvalidate, let tableView else { return false }
        if animated {
            coordinator.enter()
            tableView.performBatchUpdates(nil) { _ in
                coordinator.leave()
            }
            return true
        }
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            tableView.endUpdates()
            tableView.layoutIfNeeded()
            for cell in tableView.visibleCells {
                cell.layoutIfNeeded()
            }
        }
        return false
    }

    private func hasVisibleRowReload(applyPlan: ListApplyPlan) -> Bool {
        guard applyPlan.shouldRunVisibleRefresh, let tableView else { return false }
        return (tableView.indexPathsForVisibleRows ?? []).contains { indexPath in
            guard
                let row = row(at: indexPath),
                let rowSnapshot = applyPlan.newRowsByIdentity[row.identity],
                let oldRowSnapshot = applyPlan.oldRowsByIdentity[row.identity],
                !applyPlan.snapshotReloadSections.contains(row.identity.sectionID),
                ListApplyPlanner.shouldRefreshVisibleRow(
                    rowSnapshot,
                    oldRow: oldRowSnapshot
                ),
                tableView.cellForRow(at: indexPath) != nil,
                rowSnapshot.refreshRule.action == .reload
            else { return false }
            return true
        }
    }

    /// 删除或重载整个分区时，UITableView 可能不向旧页眉、页脚发送结束显示回调。
    private func endSupplementaryDisplays(where shouldEnd: (AnyListID) -> Bool) {
        guard let tableView else { return }
        for (index, section) in sections.enumerated() where shouldEnd(AnyListID(section.id)) {
            if section.header != nil, let view = tableView.headerView(forSection: index) {
                supplementaryDisplays.end(view, kind: "header")
            }
            if section.footer != nil, let view = tableView.footerView(forSection: index) {
                supplementaryDisplays.end(view, kind: "footer")
            }
        }
    }

    /// 即使刷新规则跳过内容重配，交互也应使用最新描述。
    private func rebindVisibleSupplementaryTapHandlers() {
        guard let tableView else { return }
        for (index, section) in sections.enumerated() {
            func rebind(_ element: AnyTableSupplementary?, _ view: @autoclosure () -> UITableViewHeaderFooterView?) {
                guard let element, let view = view() else { return }
                let context = self.context(for: IndexPath(row: 0, section: index), identity: element.identity)
                ListTapHandlerInstaller.install(on: view, context: context, handler: element.tapHandler)
            }
            rebind(section.header, tableView.headerView(forSection: index))
            rebind(section.footer, tableView.footerView(forSection: index))
        }
    }

    private func configureRowDragDrop() {
        // 读取 visibleCells 可能触发布局。没有拖放声明或待清理交互时跳过。
        guard let tableView, !rowInteractions.isEmpty || rowsByIdentity.values.contains(where: {
            $0.dragProvider != nil || $0.dropTarget != nil
        }) else { return }
        for cell in tableView.visibleCells {
            let identity = rowDisplays.identity(for: cell)
            configureRowDragDrop(on: cell, row: identity.flatMap { rowsByIdentity[$0] })
        }
    }

    private func configureRowDragDrop(on cell: UITableViewCell, row: AnyTableRow?) {
        rowInteractions.configure(
            on: cell, row: row, allowsDrag: tableView?.dragDelegate == nil,
            allowsDrop: tableView?.dropDelegate == nil
        )
    }

    private func configureSelectionBehavior() {
        guard let tableView else { return }
        let selectionSections = sections.compactMap { section -> (TableSection<SectionID>, ResolvedListSelectionMode)? in
            let mode = selectionMode(for: section)
            return mode == .none ? nil : (section, mode)
        }
        let allowsRowSelection = sections.contains(where: sectionAllowsUserSelection)
        let allowsHighlight = tableDelegateHasHighlightIntent
            || sections.contains { $0.rows.contains(where: \.hasAutomaticHighlightIntent) }
        tableView.allowsSelection = allowsRowSelection || allowsHighlight
        tableView.allowsMultipleSelection = selectionSections.contains { $0.1 == .multiple }
            || selectionSections.count > 1
    }

    private func captureSelectedItemIdentities() -> [AnyListIdentity] {
        guard let tableView else { return [] }
        return (tableView.indexPathsForSelectedRows ?? []).compactMap {
            dataSource.itemIdentifier(for: $0)
        }
    }

    private func restoreSelection(for identities: [AnyListIdentity]) {
        guard let tableView else { return }
        for identity in identities {
            guard
                rowsByIdentity[identity]?.isSelected == nil,
                let indexPath = dataSource.indexPath(for: identity)
            else { continue }
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        }
    }

    private func synchronizeControlledSelection() {
        guard let tableView else { return }
        for section in sections {
            for row in section.rows {
                guard
                    let isSelected = row.isSelected,
                    let indexPath = dataSource.indexPath(for: row.identity)
                else { continue }
                if isSelected, selectionMode(at: indexPath) != .none {
                    tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                } else {
                    tableView.deselectRow(at: indexPath, animated: false)
                }
            }
        }
    }

    private func reconcileSelection() {
        guard let tableView else { return }
        let selectedIndexPaths = (tableView.indexPathsForSelectedRows ?? []).sorted {
            if $0.section != $1.section { return $0.section < $1.section }
            let lhsIsControlled = row(at: $0)?.isSelected == true
            let rhsIsControlled = row(at: $1)?.isSelected == true
            if lhsIsControlled != rhsIsControlled { return lhsIsControlled }
            return $0.row < $1.row
        }
        var selectedSingleSections = Set<Int>()

        for indexPath in selectedIndexPaths {
            switch selectionMode(at: indexPath) {
            case .none:
                tableView.deselectRow(at: indexPath, animated: false)
            case .single:
                if !selectedSingleSections.insert(indexPath.section).inserted {
                    tableView.deselectRow(at: indexPath, animated: false)
                }
            case .multiple:
                break
            }
        }
    }

    private func deselectOtherRows(
        in section: Int,
        keeping selectedIndexPath: IndexPath,
        tableView: UITableView
    ) {
        let indexPaths = tableView.indexPathsForSelectedRows ?? []
        for indexPath in indexPaths where indexPath.section == section && indexPath != selectedIndexPath {
            tableView.deselectRow(at: indexPath, animated: false)
            self.tableView(tableView, didDeselectRowAt: indexPath)
        }
    }

    private func selectionMode(for section: TableSection<SectionID>) -> ResolvedListSelectionMode {
        section.selectionMode.resolved(
            automaticSelectionEnabled: tableDelegateHasSelectionIntent
                || section.rows.contains { $0.hasAutomaticSelectionIntent }
        )
    }

    private func selectionMode(at indexPath: IndexPath) -> ResolvedListSelectionMode {
        guard let section = sections[safe: indexPath.section] else { return .none }
        return section.selectionMode.resolved(
            automaticSelectionEnabled: tableDelegateHasSelectionIntent
                || row(at: indexPath)?.hasAutomaticSelectionIntent == true
        )
    }

    private func sectionAllowsUserSelection(_ section: TableSection<SectionID>) -> Bool {
        switch section.selectionMode {
        case .automatic:
            return section.rows.contains { row in
                !row.isSelectionDisabled
                    && (row.hasAutomaticSelectionIntent || tableDelegateHasSelectionIntent)
            }
        case .none:
            return false
        case .single, .multiple:
            return true
        }
    }

    private var tableDelegateHasSelectionIntent: Bool {
        tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:willSelectRowAt:)))
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:didSelectRowAt:)))
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:willDeselectRowAt:)))
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:didDeselectRowAt:)))
    }

    private var tableDelegateHasHighlightIntent: Bool {
        tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:shouldHighlightRowAt:)))
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:didHighlightRowAt:)))
            || tableDelegateResponds(to: #selector(UITableViewDelegate.tableView(_:didUnhighlightRowAt:)))
    }

    private func tableDelegateResponds(to selector: Selector) -> Bool {
        tableDelegate?.responds(to: selector) == true
    }

    private func moveRowDescription(from source: IndexPath, to destination: IndexPath) {
        guard
            sections.indices.contains(source.section),
            sections[source.section].rows.indices.contains(source.row),
            sections.indices.contains(destination.section)
        else { return }
        let movedRow = sections[source.section].rows.remove(at: source.row)
        let insertionIndex = min(destination.row, sections[destination.section].rows.count)
        sections[destination.section].rows.insert(movedRow, at: insertionIndex)
        guard source.section != destination.section else { return }
        rowHeightsByIdentity[movedRow.identity] = sections[destination.section].layout.height(for: movedRow.identity.rowID)
    }

    private func row(at indexPath: IndexPath) -> AnyTableRow? {
        sections[safe: indexPath.section]?.rows[safe: indexPath.row]
    }

    private func captureVisibleRowAnchor(for target: ListScrollTarget) -> TableVisibleRowAnchor? {
        guard let tableView else { return nil }
        tableView.layoutIfNeeded()
        let visibleIndexPaths = Set(tableView.indexPathsForVisibleRows ?? [])
        guard let indexPath = indexPaths(for: target).first(where: visibleIndexPaths.contains),
              let identity = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return TableVisibleRowAnchor(
            identity: identity,
            viewportMinY: tableView.rectForRow(at: indexPath).minY - tableView.contentOffset.y,
            horizontalContentOffset: tableView.contentOffset.x,
            baseBottomInset: temporaryAnchorBaseBottomInset
                ?? tableView.contentInset.bottom - preservedAnchorBottomInsetCompensation
        )
    }

    private func reserveScrollRange(for anchor: TableVisibleRowAnchor) {
        guard let tableView else { return }
        temporaryAnchorBaseBottomInset = anchor.baseBottomInset
        let systemBottomInset = tableView.adjustedContentInset.bottom - tableView.contentInset.bottom
        let bottomInsetKeepingCurrentOffset = tableView.contentOffset.y
            + tableView.bounds.height
            - systemBottomInset
        UIView.performWithoutAnimation {
            tableView.contentInset.bottom = max(
                tableView.contentInset.bottom,
                bottomInsetKeepingCurrentOffset,
                anchor.baseBottomInset
            )
        }
    }

    private func cancelTemporaryAnchorReservation() {
        guard let tableView, let baseBottomInset = temporaryAnchorBaseBottomInset else { return }
        UIView.performWithoutAnimation {
            tableView.contentInset.bottom = baseBottomInset + preservedAnchorBottomInsetCompensation
        }
        temporaryAnchorBaseBottomInset = nil
    }

    private func restoreVisibleRowAnchor(_ anchor: TableVisibleRowAnchor) -> CGFloat {
        guard let tableView else { return 0 }
        tableView.layoutIfNeeded()
        let snapshot = dataSource.snapshot()
        guard let indexPath = Self.indexPath(for: anchor.identity, in: snapshot) else {
            preservedAnchorBottomInsetCompensation = 0
            temporaryAnchorBaseBottomInset = nil
            UIView.performWithoutAnimation {
                tableView.contentInset.bottom = anchor.baseBottomInset
            }
            return 0
        }

        let minimumOffsetY = -tableView.adjustedContentInset.top
        let desiredOffsetY = max(
            minimumOffsetY,
            tableView.rectForRow(at: indexPath).minY - anchor.viewportMinY
        )
        let systemBottomInset = tableView.adjustedContentInset.bottom - tableView.contentInset.bottom
        let maximumOffsetWithoutCompensation = max(
            minimumOffsetY,
            tableView.contentSize.height
                - tableView.bounds.height
                + systemBottomInset
                + anchor.baseBottomInset
        )
        let compensation = max(0, desiredOffsetY - maximumOffsetWithoutCompensation)

        preservedAnchorBottomInsetCompensation = compensation
        temporaryAnchorBaseBottomInset = nil
        UIView.performWithoutAnimation {
            tableView.contentInset.bottom = anchor.baseBottomInset + compensation
            tableView.layoutIfNeeded()
            tableView.setContentOffset(
                CGPoint(x: anchor.horizontalContentOffset, y: desiredOffsetY),
                animated: false
            )
        }
        return compensation
    }

    private func normalizeAnchorCompensation() -> CGFloat {
        guard let tableView else { return 0 }
        guard temporaryAnchorBaseBottomInset != nil || preservedAnchorBottomInsetCompensation > 0 else {
            return 0
        }
        cancelTemporaryAnchorReservation()
        let baseBottomInset = tableView.contentInset.bottom - preservedAnchorBottomInsetCompensation
        let systemBottomInset = tableView.adjustedContentInset.bottom - tableView.contentInset.bottom
        let minimumOffsetY = -tableView.adjustedContentInset.top
        let maximumOffsetWithoutCompensation = max(
            minimumOffsetY,
            tableView.contentSize.height
                - tableView.bounds.height
                + systemBottomInset
                + baseBottomInset
        )
        let compensation = max(0, tableView.contentOffset.y - maximumOffsetWithoutCompensation)
        preservedAnchorBottomInsetCompensation = compensation
        UIView.performWithoutAnimation {
            tableView.contentInset.bottom = baseBottomInset + compensation
        }
        return compensation
    }

    private func performScrollBehavior(
        _ behavior: ListScrollBehavior,
        visibleAnchor: TableVisibleRowAnchor?,
        animated: Bool
    ) -> TableScrollOutcome {
        guard let tableView else { return TableScrollOutcome() }
        tableView.layoutIfNeeded()

        switch behavior.storage {
        case .none:
            return TableScrollOutcome(anchorCompensation: normalizeAnchorCompensation())
        case .preserveVisiblePosition:
            guard let visibleAnchor else {
                return TableScrollOutcome(anchorCompensation: normalizeAnchorCompensation())
            }
            return TableScrollOutcome(anchorCompensation: restoreVisibleRowAnchor(visibleAnchor))
        case .scrollTo(let target, let position):
            let compensation = normalizeAnchorCompensation()
            guard let indexPath = indexPaths(for: target).first else {
                return TableScrollOutcome(anchorCompensation: compensation)
            }
            tableView.scrollToRow(at: indexPath, at: position.tableViewPosition, animated: animated)
            return TableScrollOutcome(animated: animated, anchorCompensation: compensation)
        case .scrollToLast(let sectionID, let position):
            let compensation = normalizeAnchorCompensation()
            guard let indexPath = lastRowIndexPath(inAnySectionID: sectionID) else {
                return TableScrollOutcome(anchorCompensation: compensation)
            }
            tableView.scrollToRow(at: indexPath, at: position.tableViewPosition, animated: animated)
            return TableScrollOutcome(animated: animated, anchorCompensation: compensation)
        }
    }

    private func indexPaths(for target: ListScrollTarget) -> [IndexPath] {
        let snapshot = dataSource.snapshot()
        return snapshot.itemIdentifiers.compactMap { identity in
            guard identity.rowID == target.rowID,
                  target.sectionID == nil || identity.sectionID == target.sectionID else { return nil }
            return Self.indexPath(for: identity, in: snapshot)
        }
    }

    private func lastRowIndexPath(in sectionID: SectionID?) -> IndexPath? {
        if let sectionID {
            guard
                let sectionIndex = sections.firstIndex(where: { $0.id == sectionID }),
                let rowIndex = sections[sectionIndex].rows.indices.last
            else { return nil }
            return IndexPath(row: rowIndex, section: sectionIndex)
        }

        for sectionIndex in sections.indices.reversed() {
            guard let rowIndex = sections[sectionIndex].rows.indices.last else { continue }
            return IndexPath(row: rowIndex, section: sectionIndex)
        }
        return nil
    }

    private func lastRowIndexPath(inAnySectionID sectionID: AnyListID?) -> IndexPath? {
        let snapshot = dataSource.snapshot()
        if let sectionID {
            guard let section = snapshot.indexOfSection(sectionID),
                  let item = snapshot.itemIdentifiers(inSection: sectionID).indices.last
            else { return nil }
            return IndexPath(row: item, section: section)
        }
        guard let identity = snapshot.itemIdentifiers.last else { return nil }
        return Self.indexPath(for: identity, in: snapshot)
    }

    private static func indexPath(
        for identity: AnyListIdentity,
        in snapshot: NSDiffableDataSourceSnapshot<AnyListID, AnyListIdentity>
    ) -> IndexPath? {
        guard let sectionID = snapshot.sectionIdentifier(containingItem: identity),
              let section = snapshot.indexOfSection(sectionID),
              let row = snapshot.itemIdentifiers(inSection: sectionID).firstIndex(of: identity)
        else { return nil }
        return IndexPath(row: row, section: section)
    }

    private func visibleIndexPaths<RowID>(
        matching rowID: RowID,
        in sectionID: SectionID?
    ) -> [IndexPath] where RowID: Hashable & Sendable {
        let targetIndexPaths = Set(indexPaths(forRowID: rowID, in: sectionID))
        guard let tableView else { return [] }
        let visibleRows = tableView.indexPathsForVisibleRows ?? []
        let candidates = visibleRows.isEmpty && tableView.window == nil
            ? Array(targetIndexPaths)
            : visibleRows

        return candidates
            .filter { targetIndexPaths.contains($0) }
            .sorted { lhs, rhs in
                lhs.section == rhs.section ? lhs.row < rhs.row : lhs.section < rhs.section
            }
    }

    private func context(for indexPath: IndexPath, identity: AnyListIdentity) -> TableListContext {
        guard let tableView else {
            fatalError("TableListAdapter tableView was released")
        }
        return TableListContext(identity: identity, indexPath: indexPath, tableView: tableView) { [weak self] event, context in
            self?.dispatch(event, context: context)
        }
    }

    private func dispatch(_ event: any ListEvent, context: TableListContext) {
        eventRouter.dispatch(event, context: context)
    }

    private func sameObject(_ lhs: AnyObject?, _ rhs: AnyObject?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs === rhs
    }
}

private struct TableVisibleRowAnchor {
    let identity: AnyListIdentity
    let viewportMinY: CGFloat
    let horizontalContentOffset: CGFloat
    let baseBottomInset: CGFloat
}

private struct TableVisibleRefreshResult {
    var reconfiguredCount = 0
    var reloadedCount = 0
    var transitionCount = 0
    var needsLayoutInvalidation = false
}

private struct TableScrollOutcome {
    var animated = false
    var anchorCompensation: CGFloat = 0
}

@MainActor
private final class TableApplyAnimationMetrics {
    var visibleReconfiguredRowCount = 0
    var visibleReloadedRowCount = 0
    var visibleReconfiguredSupplementaryCount = 0
    var contentTransitionCount = 0
    var layoutInvalidated = false
    var layoutAnimated = false
    var scrollOutcome = TableScrollOutcome()
}

private extension ListScrollPosition {
    var tableViewPosition: UITableView.ScrollPosition {
        switch self {
        case .top: .top
        case .center: .middle
        case .bottom: .bottom
        case .nearest: .none
        }
    }
}

private final class TableDiffableDataSource<SectionID>: UITableViewDiffableDataSource<AnyListID, AnyListIdentity>
where SectionID: Hashable & Sendable {
    weak var adapter: TableListAdapter<SectionID>?

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        adapter?.tableView(tableView, titleForHeaderInSection: section)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        adapter?.tableView(tableView, titleForFooterInSection: section)
    }

    override func sectionIndexTitles(for tableView: UITableView) -> [String]? {
        adapter?.sectionIndexTitles(for: tableView)
    }

    override func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
        adapter?.tableView(tableView, sectionForSectionIndexTitle: title, at: index) ?? 0
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        adapter?.tableView(tableView, canEditRowAt: indexPath) ?? false
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        adapter?.tableView(tableView, commit: editingStyle, forRowAt: indexPath)
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        adapter?.tableView(tableView, canMoveRowAt: indexPath) ?? false
    }

    override func tableView(
        _ tableView: UITableView,
        moveRowAt sourceIndexPath: IndexPath,
        to destinationIndexPath: IndexPath
    ) {
        adapter?.tableView(tableView, moveRowAt: sourceIndexPath, to: destinationIndexPath)
    }
}

private final class TableUnsafeForwardingTarget: @unchecked Sendable {
    /// 仅用于 Objective-C 消息转发的弱 delegate 快照。
    let value: AnyObject?

    /// 在 MainActor 上捕获 selector 对应的转发目标。
    @MainActor
    init(_ value: AnyObject?) {
        MainActor.preconditionIsolated()
        self.value = value
    }
}

/// UIKit/Dispatch completion 可能从非主队列触发；这个私有盒子只负责把回调重新排到 MainActor 执行。
private final class TableMainActorCallbackBox: @unchecked Sendable {
    /// 已在 MainActor 创建、只能回到主线程执行的原始回调。
    private let callback: () -> Void

    /// 捕获一个当前 MainActor 隔离的完成回调。
    @MainActor
    init(_ callback: @escaping () -> Void) {
        self.callback = callback
    }

    /// 从任意完成队列异步切回主队列，再恢复 MainActor 隔离。
    nonisolated func schedule() {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                callback()
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Targeted refresh

extension TableListAdapter: ListTargetedRefreshAdapter {
    var hasRefreshView: Bool { tableView != nil }
    var refreshSnapshot: ListRefreshSnapshot { dataSource.snapshot() }

    func updateSectionIndexTitles() {
        tableView?.reloadSectionIndexTitles()
    }

    func prepareFullRefresh(transaction: ListTransaction) -> ListApplySummary {
        guard hasRefreshView else { return cancelApplyBeforeCommit(transaction: transaction, completion: nil) }
        let summary = makeFullRefreshSummary(reduceMotionApplied: transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        ).reduceMotionApplied)
        lastApplySummary = summary
        return summary
    }

    var visibleRefreshSections: IndexSet {
        guard let tableView else { return [] }
        return IndexSet(sections.indices.filter { tableView.rect(forSection: $0).intersects(tableView.bounds) })
    }

    var visibleRefreshRows: Set<AnyListIdentity> {
        Set((tableView?.indexPathsForVisibleRows ?? []).compactMap { row(at: $0)?.identity })
    }

    func visibleRefreshCell(_ id: AnyListIdentity) -> ListRefreshView? {
        guard let path = dataSource.indexPath(for: id), let row = rowsByIdentity[id],
              let cell = tableView?.cellForRow(at: path) else { return nil }
        let context = context(for: path, identity: id)
        return ListRefreshView(contentView: cell.contentView, transition: row.contentTransition) {
            row.configureVisibleCell(cell, context)
        }
    }

    func refreshSupplementaries(scope: ListRefreshScope, itemTargets: [String: Set<AnyListID>]) -> [ListRefreshSupplementary] {
        var result: [ListRefreshSupplementary] = []
        for (index, section) in sections.enumerated() {
            if let header = section.header, scope == .allMatching || tableView?.headerView(forSection: index) != nil {
                result.append(.init(identity: header.identity, kind: .header))
            }
            if let footer = section.footer, scope == .allMatching || tableView?.footerView(forSection: index) != nil {
                result.append(.init(identity: footer.identity, kind: .footer))
            }
        }
        return result
    }

    func forEachVisibleSupplementary(
        _ visit: (ListSupplementaryRefreshKey, UIView, ListRefreshView?) -> Void
    ) {
        guard let tableView else { return }
        for (index, section) in sections.enumerated() {
            func resolve(_ element: AnyTableSupplementary?, _ view: @autoclosure () -> UITableViewHeaderFooterView?) {
                guard let element, let view = view() else { return }
                let context = self.context(for: IndexPath(row: 0, section: index), identity: element.identity)
                let content = ListRefreshView(contentView: view.contentView, transition: element.contentTransition) {
                    element.configureVisibleView(view, context)
                }
                visit(.init(identity: element.identity), view, content)
            }
            resolve(section.header, tableView.headerView(forSection: index))
            resolve(section.footer, tableView.footerView(forSection: index))
        }
    }

    func invalidateRefreshMeasurements(_ ids: Set<AnyListIdentity>) {}

    func invalidateRefreshLayout(animated: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        var didAnimate = false
        let coordinator = ListAnimationCompletionCoordinator { completion(didAnimate) }
        didAnimate = performLayoutUpdate(invalidating: true, animated: animated, coordinator: coordinator)
        coordinator.finishScheduling()
    }

    func commitRefreshSnapshot(
        _ snapshot: ListRefreshSnapshot, reloading sectionIDs: Set<AnyListID>, animated: Bool,
        completion: @escaping @MainActor () -> Void
    ) {
        if !sectionIDs.isEmpty {
            endSupplementaryDisplays(where: sectionIDs.contains)
        }
        let box = TableMainActorCallbackBox { [weak self] in
            if !sectionIDs.isEmpty { self?.rebindVisibleSupplementaryTapHandlers() }
            completion()
        }
        dataSource.apply(snapshot, animatingDifferences: animated) { box.schedule() }
    }
}
