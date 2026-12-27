import UIKit

// MARK: - Adapter

/// UICollectionView 列表适配器。
///
/// 适配器弱持有列表。列表释放后，新的更新和尚未提交的排队请求以
/// `.cancelledBeforeCommit` 结束；已经提交的更新仍由原 UIKit 完成回调收尾。
///
/// - Usage:
/// ```swift
/// private lazy var adapter = CollectionListAdapter<Section>(collectionView: collectionView)
///
/// adapter.apply(transaction: .disabled) {
///     ListSection(.users) {
///         ForEach(users, id: \.userID) { user in
///             Row(model: user, cell: UserCell.self) { cell, user, context in
///                 cell.configure(user)
///             }
///         }
///     }
/// }
/// ```
@MainActor
public final class CollectionListAdapter<SectionID>: NSObject, UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout, UICollectionViewDataSourcePrefetching
where SectionID: Hashable & Sendable {
    /// 外部指定的布局方向。默认 `.unspecified` 由 UIKit 管理方向和指示器；取消覆盖时恢复原设置。
    /// 修改后在下一次布局周期生效，无需重新创建列表或重新 apply。
    /// ListKit 创建的布局会重建以刷新镜像缓存；后续请通过 collection view 读取当前布局。
    /// 自定义布局仍须遵守 UIKit 的 RTL 布局约定；物理 left/right 边距不会被交换。
    /// 保留内容边距、自动边距设置及指示器显示开关。参见 `verticalScrollIndicatorInsets`。
    public var layoutDirection: UITraitEnvironmentLayoutDirection = .unspecified {
        didSet {
            guard oldValue != layoutDirection, let collectionView else { return }
            verticalIndicatorInsets.isExplicitlyRightToLeft = layoutDirection == .rightToLeft
            let previousDirection = collectionView.effectiveUserInterfaceLayoutDirection
            let contentOffset = collectionView.contentOffset
            let orthogonalOffsets = captureOrthogonalOffsets(in: orthogonalSectionIDs)
            // 先撤销镜像边距，再切换坐标系，让 UIKit 按原始边距初始化新轨道。
            let restoredInsets = verticalIndicatorInsets.restore(in: collectionView)
            directionOverride.apply(layoutDirection, to: collectionView)
            if let layout = collectionView.collectionViewLayout as? ListCollectionLayout {
                collectionView.setCollectionViewLayout(layout.rebuildingForLayoutDirection(), animated: false)
                collectionView.layoutIfNeeded()
                restoreOrthogonalOffsets(orthogonalOffsets)
                // 布局重建可能将偏移吸附到可见行边缘；保持原位置，并限制在新内容范围内。
                let inset = collectionView.adjustedContentInset
                let offset = CGPoint(
                    x: min(max(contentOffset.x, -inset.left), max(-inset.left,
                        collectionView.contentSize.width - collectionView.bounds.width + inset.right)),
                    y: min(max(contentOffset.y, -inset.top), max(-inset.top,
                        collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)))
                collectionView.setContentOffset(offset, animated: false)
            } else {
                collectionView.collectionViewLayout.invalidateLayout()
            }
            directionOverride.refreshScrollIndicators(in: collectionView)
            let needsAutomaticIndicatorRefresh: Bool
            if #available(iOS 26, *) {
                // 全屏自动轨道可能缓存 RTL 的侧边。还原边距后，请 UIKit 在 LTR 坐标系重算。
                needsAutomaticIndicatorRefresh = layoutDirection != .unspecified && restoredInsets &&
                    collectionView.effectiveUserInterfaceLayoutDirection == .leftToRight
            } else if #available(iOS 18, *) {
                // 交回 UIKit 时若方向确实改变，也要清除自动轨道保留的旧侧边。
                let directionChanged = previousDirection != collectionView.effectiveUserInterfaceLayoutDirection
                needsAutomaticIndicatorRefresh = (layoutDirection != .unspecified || directionChanged) &&
                    collectionView.showsVerticalScrollIndicator &&
                    (collectionView.collectionViewLayout as? ListCollectionLayout)?.configuration.scrollDirection == .vertical
            } else {
                needsAutomaticIndicatorRefresh = false
            }
            if needsAutomaticIndicatorRefresh, collectionView.automaticallyAdjustsScrollIndicatorInsets {
                directionOverride.recalculateScrollIndicatorInsets(in: collectionView)
            }
            refreshVerticalIndicatorInsets(in: collectionView)
        }
    }
    private let directionOverride = ListLayoutDirectionOverride()
    private let verticalIndicatorInsets: CollectionVerticalIndicatorInsets

    /// 显式设置 `.rightToLeft` 时，是否补偿 iOS 26 及以后版本的镜像指示器轨道，默认开启。
    /// 关闭会立即恢复原始业务边距。若直接替换为外部布局并立即显示指示器，
    /// 请先关闭；否则适配器会在首次拖动前恢复边距。
    public var correctsRTLVerticalScrollIndicatorPosition: Bool {
        get { verticalIndicatorInsets.isEnabled }
        set {
            guard newValue != verticalIndicatorInsets.isEnabled else { return }
            verticalIndicatorInsets.isEnabled = newValue
            if let collectionView { refreshVerticalIndicatorInsets(in: collectionView) }
        }
    }

    /// 调用方要求的物理竖向指示器边距。默认沿用 collection view 已设置的值。
    /// 在 iOS 26 及以后版本，显式 RTL 的 ListKit 纵向布局可能补偿镜像轨道的水平边距；
    /// 请通过此属性在运行时读写原始业务边距。其他布局直接使用 UIKit 属性。
    public var verticalScrollIndicatorInsets: UIEdgeInsets {
        get {
            guard let collectionView else { return .zero }
            return verticalIndicatorInsets.requested(in: collectionView)
        }
        set {
            guard let collectionView else { return }
            verticalIndicatorInsets.setRequested(newValue, in: collectionView)
            refreshVerticalIndicatorInsets(in: collectionView)
        }
    }

    private func refreshVerticalIndicatorInsets(in collection: UICollectionView) {
        if let layout = collection.collectionViewLayout as? ListCollectionLayout,
           layout.verticalIndicatorInsets === verticalIndicatorInsets {
            layout.updateVerticalIndicatorInsets()
        } else {
            verticalIndicatorInsets.restore(in: collection)
        }
    }

    /// 滚动回调转发对象。
    ///
    /// `CollectionListAdapter` 会接管 `collectionView.delegate`，调用方需要
    /// `scrollViewDidScroll` 等回调时设置此属性。
    public weak var scrollDelegate: UIScrollViewDelegate?

    /// UIKit delegate 逃生口。ListKit 已处理的回调会先执行声明式 Row 行为，再转发到此对象；
    /// 其余可选 delegate 方法会通过 Objective-C forwarding 自动转发。选择或高亮回调
    /// 会参与 `.automatic` 交互能力推断。
    public weak var collectionDelegate: UICollectionViewDelegate? {
        didSet { configureSelectionBehavior() }
    }

    /// 原生 drag/drop 逃生口；设置后直接安装到 collection view。
    public weak var dragDelegate: UICollectionViewDragDelegate? {
        didSet {
            dragDropObservation.observe(dragDelegate)
            collectionView?.dragDelegate = dragDelegate
            configureRowDragDrop()
        }
    }
    /// 原生 drop delegate 逃生口；设置后直接安装到 collection view。
    public weak var dropDelegate: UICollectionViewDropDelegate? {
        didSet {
            dragDropObservation.observe(dropDelegate)
            collectionView?.dropDelegate = dropDelegate
            configureRowDragDrop()
        }
    }

    private lazy var dragDropObservation = ListDragDropDelegateObservation { [weak self] in
        self?.configureRowDragDrop()
    }
    private var rowInteractions: [ObjectIdentifier: CollectionRowDragDrop] = [:]

    /// flow layout 回调转发对象。
    ///
    /// 仅用于仍在使用 `UICollectionViewDelegateFlowLayout` 的调用方；使用
    /// `makeCompositionalLayout()` 时通常不需要它。
    public weak var layoutDelegate: UICollectionViewDelegateFlowLayout?

    /// cell/supplementary 展示回调转发对象。
    public weak var displayDelegate: UICollectionViewDelegate?

    /// 页面托管的可触摸分组索引；默认 `nil`，保留 UIKit 原生索引路径。
    ///
    /// 适配器弱持有控件。绑定后由 ListKit 提供标题、滑动定位与浮动字母提示，
    /// 并停止向 UIKit 提供原生索引，避免双重显示。页面负责控件布局与本地化描述。
    public weak var sectionIndexView: CollectionSectionIndexView? {
        didSet {
            if oldValue !== sectionIndexView { oldValue?.update(titles: [], selection: nil) }
            refreshSectionIndexView()
            collectionView?.collectionViewLayout.invalidateLayout()
        }
    }

    /// 最近一次 `apply` 的摘要。
    ///
    /// 同步 `apply` 提交后会先更新为 `.submitted` 摘要；snapshot、可见刷新、layout
    /// 和滚动处理完成后，会再次更新为最终摘要。DEBUG 下 ListKit 也会输出同一份
    /// summary，便于定位 diff、refreshID 和可见刷新问题。
    public private(set) var lastApplySummary = ListApplySummary()
    /// 最近一次 compositional layout provider/helper 解析的 diagnostics；每次调用替换，成功时为空。
    public private(set) var lastLayoutDiagnostics: [ListDiagnosticsIssue] = []
    private(set) var layoutInvalidationGeneration = 0
    private(set) var outlineAnimationGeneration = 0

    /// adapter 管理的 collection view；弱持有以避免 view -> adapter -> view 环。
    private weak var collectionView: UICollectionView?
    /// 最近一次已接受 apply 的声明式 Section 描述树。
    private var sections: [ListSection<SectionID>] = []
    private var cellMeasurements: ListCellMeasurementCache?
    private var measuredSectionIDs: Set<AnyListID> = []
    /// 用于判断 compositional layout 元数据是否变化的轻量签名。
    // 实际 kind 按模板位置稳定复用；旧地址保留到 Section 移除，保证结束展示回调可解析。
    private var supplementaryAliasKinds: [ListSupplementaryAliasKey: String] = [:]
    private var supplementaryAliases: [String: ListSupplementaryAliasKey] = [:]
    private var activeSupplementaryAliases: [AnyListID: [String: [String]]] = [:]
    private var displayedSupplementaryIndexPaths: [ObjectIdentifier: IndexPath] = [:]
    /// 最近一次成功解析的实际元素种类，包含自定义边界几何。
    private var activeSupplementaryKinds: [AnyListID: ResolvedSupplementaryKinds] = [:]
    /// 最近一次实际 UIKit 布局环境，每次提供者解析此分区时更新。
    private var layoutEnvironments: [AnyListID: any NSCollectionLayoutEnvironment] = [:]
    private weak var resolvedCollectionLayout: UICollectionViewCompositionalLayout?
    private var orthogonalSectionIDs: Set<AnyListID> = []
    private var orthogonalScrollStates: [AnyListID: ListOrthogonalScrollState] = [:]
    private var pendingOrthogonalOffsets: [AnyListID: CGPoint] = [:]
    /// 显式滚动也使执行中的刷新闭包所持有的旧偏移失效，按分区隔离。
    private var explicitScrollRevisions: [AnyListID: UUID] = [:]
    private var isOrthogonalRestorationScheduled = false
    private var layoutSignature: [ListSectionLayoutSignature<SectionID>] = []
    /// 实际持有并提交 diffable snapshot 的 data source。
    private var dataSource: CollectionDiffableDataSource<SectionID>!
    /// 测试和内部生命周期用于判断全局 snapshot 是否仍在提交。
    var isApplyingSnapshot = false
    /// Collection 与 Table 共用同一套 mutation 排队、合并和 UIKit commit gate。
    private let mutationScheduler = ListMutationScheduler()
    private var mutationCoordinator: ListMutationCoordinator { mutationScheduler.coordinator }
    /// 当前描述树按 presentation identity 建立的 Row 查询表。
    private var rowsByIdentity: [AnyListIdentity: AnyListRow] = [:]
    /// 当前描述树按 element kind 和 Section 建立的 supplementary 查询表。
    private var supplementariesByKindAndSection: [SupplementaryKey: AnySupplementary] = [:]
    /// Cell 开始展示时捕获的 Row，确保结束展示回调不受后续 snapshot 复用影响。
    private var displayedRowsByCell: [ObjectIdentifier: AnyListRow] = [:]
    /// reusable view 开始展示时捕获的 supplementary 描述。
    private var displayedSupplementariesByView: [ObjectIdentifier: AnySupplementary] = [:]
    /// 预取开始时捕获的 Row，确保取消预取时仍回调原始对象。
    private var prefetchedRowsByIndexPath: [IndexPath: AnyListRow] = [:]
    /// 每次接受新 apply 时递增，用于拒绝旧异步 completion 写回状态。
    private var applyGeneration = 0
    /// 批量预取和取消预取的 adapter 级回调。
    private var prefetchItemsHandler: (@MainActor ([ListContext]) -> Void)?
    private var cancelPrefetchingItemsHandler: (@MainActor ([ListContext]) -> Void)?
    /// 多选上下文菜单请求的 adapter 级 provider。
    private var contextMenuItemsProvider: (@MainActor ([ListContext], CGPoint) -> UIContextMenuConfiguration?)?
    /// 按配置对象身份保存菜单会话；允许旧菜单消失动画与新菜单交互交错。
    private var contextMenuSessions: [ObjectIdentifier: CollectionContextMenuSession] = [:]
    /// Section index title 到 Section identity 的稳定映射。
    private var indexTitleEntries: [CollectionIndexTitleEntry] = []
    /// 保持可见锚点时临时添加到 contentInset.bottom 的补偿量。
    private var preservedAnchorBottomInsetCompensation: CGFloat = 0
    /// 应用锚点补偿前调用方设置的原始 bottom inset。
    private var temporaryAnchorBaseBottomInset: CGFloat?
    /// 防止 UIKit 尚有未提交更新时重复调度队首请求。
    private var isPendingMutationRetryScheduled = false
    /// 按事件类型保存 adapter 级处理闭包。
    private let eventRouter = ListEventRouter<ListContext>()

    /// 创建 adapter 并接管 collection view 的 data source、delegate 和 prefetch data source。
    ///
    /// - Parameter collectionView: 由 adapter 管理 diffable data source、delegate 和预取回调的 collection view。
    public init(collectionView: UICollectionView) {
        self.collectionView = collectionView
        verticalIndicatorInsets = CollectionVerticalIndicatorInsets(collectionView: collectionView)
        super.init()

        dataSource = CollectionDiffableDataSource<SectionID>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, identity in
            guard let self, let row = self.rowsByIdentity[identity] else {
                return UICollectionViewCell()
            }
            return row.cellProvider(
                collectionView, indexPath, self.context(for: indexPath, identity: identity))
        }
        dataSource.adapter = self

        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard let self else { return nil }
            guard let supplementary = self.supplementary(kind: kind, at: indexPath) else { return nil }
            let itemPath = self.supplementaryItemIndexPath(kind: kind, at: indexPath)
            return supplementary.viewProvider(
                collectionView, kind, indexPath, self.context(for: itemPath, identity: supplementary.identity))
        }

        dataSource.reorderingHandlers.canReorderItem = { [weak self] identity in
            self?.rowsByIdentity[identity]?.moveHandler != nil
        }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            self?.didReorder(transaction)
        }
        dataSource.sectionSnapshotHandlers = makeOutlineInteractionHandlers()

        collectionView.dataSource = dataSource
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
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
            ListUnsafeForwardingTarget(
                forwardingDelegates.first { delegate in
                    (delegate as? NSObjectProtocol)?.responds(to: aSelector) == true
                }
            )
        }
        return target.value
    }

    private var forwardingDelegates: [AnyObject] {
        [collectionDelegate, scrollDelegate, layoutDelegate, displayDelegate].compactMap {
            $0 as AnyObject?
        }
    }

    private var resolvedLayoutDelegate: UICollectionViewDelegateFlowLayout? {
        layoutDelegate ?? (collectionDelegate as? UICollectionViewDelegateFlowLayout)
    }

    /// 提交一次列表更新；需要等待快照、布局和内容过渡处理时使用完成回调或异步重载。
    /// 滚动动画发起后不等待其停止。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        completion: ((ListApplySummary) -> Void)? = nil,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: options, completion: completion, content)
    }

    /// 提交一次列表更新，并立即返回提交摘要。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: options, completion: nil, content)
    }

    /// 以 SwiftUI 风格的 transaction 提交更新。
    @discardableResult
    public func apply(
        transaction: ListTransaction = .automatic,
        completion: ((ListApplySummary) -> Void)? = nil,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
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
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) -> ListApplySummary {
        _apply(options: ListApplyOptions(transaction: transaction), completion: nil, content)
    }

    /// 提交已经构建好的 section 数组。
    @discardableResult
    public func apply(
        _ sections: [ListSection<SectionID>],
        options: ListApplyOptions,
        completion: ((ListApplySummary) -> Void)? = nil
    ) -> ListApplySummary {
        apply(options: options, completion: completion) { sections }
    }

    /// 以 transaction 提交已经构建好的 sections。
    @discardableResult
    public func apply(
        _ sections: [ListSection<SectionID>],
        transaction: ListTransaction = .automatic,
        completion: ((ListApplySummary) -> Void)? = nil
    ) -> ListApplySummary {
        apply(
            sections,
            options: ListApplyOptions(transaction: transaction),
            completion: completion
        )
    }

    /// 将全量重载请求加入更新队列，执行时使用最新已提交的描述树和快照。
    ///
    /// 此方法不依赖 Row 或 supplementary 的 `identity`、`refreshID` 和刷新策略，
    /// 实际执行重载时会重新计算布局。请求可能等待前一个更新或 UIKit 未提交的更新完成，
    /// 因此同步返回不代表重载已经执行。可用于未纳入刷新标识的语言、布局方向或主题变化。
    ///
    /// - Important: 此方法不会重建描述树。配置闭包应在执行时读取最新环境；
    ///   如果本地化文案已作为值保存在旧 model 中，请先更新数据并使用 `apply`。
    /// - Returns: 本次强制刷新的初始结果；最终摘要可从 `lastApplySummary` 获取。
    @discardableResult
    public func reloadAll(
        transaction: ListTransaction = .automatic,
        transition: ListContentTransition = .opacity
    ) -> ListApplySummary {
        _reloadAll(
            transaction: transaction,
            transition: transition,
            completion: nil
        )
    }

    /// 提交全量重载请求，同步返回初始摘要，并通过完成回调交付最终状态。
    /// 请求执行完成、被替代或在提交前取消时均调用完成回调。
    @discardableResult
    public func reloadAll(
        transaction: ListTransaction = .automatic,
        transition: ListContentTransition = .opacity,
        completion: @escaping (ListApplySummary) -> Void
    ) -> ListApplySummary {
        _reloadAll(
            transaction: transaction,
            transition: transition,
            completion: completion
        )
    }

    private func _reloadAll(
        transaction: ListTransaction,
        transition: ListContentTransition,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListApplySummary) -> Void)?
    ) -> ListApplySummary {
        guard collectionView != nil else {
            return cancelApplyBeforeCommit(transaction: transaction, completion: completion)
        }
        let request = ListReloadAllRequest(
            transaction: transaction,
            transition: transition,
            subscriberID: subscriberID,
            beginCommit: beginCommit,
            completion: completion
        )
        let summary = makeReloadAllPlan(transaction: transaction).initialSummary.replacingAnimation(
            ListAnimationSummary(
                reduceMotionApplied: transaction.resolved(
                    reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
                ).reduceMotionApplied
            )
        )
        lastApplySummary = summary

        enqueueReloadAll(request)

        return summary
    }

    /// 提交全量重载请求，等待队列处理并返回最终摘要。
    ///
    /// 正常完成时等待内容过渡与布局处理；提交前取消或被替代时返回对应状态。
    @discardableResult
    public func reloadAll(
        transaction: ListTransaction = .automatic,
        transition: ListContentTransition = .opacity
    ) async -> ListApplySummary {
        let resolved = transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let cancelled = ListApplySummary(
            animation: ListAnimationSummary(
                completionState: .cancelledBeforeCommit,
                reduceMotionApplied: resolved.reduceMotionApplied
            ))
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let subscriberID = UUID()
                guard
                    bridge.register(
                        continuation,
                        cancellation: { [weak self] in
                            Task { @MainActor in
                                guard let self else {
                                    bridge.resume(returning: cancelled)
                                    return
                                }
                                if self.mutationScheduler.cancelSubscriber(subscriberID) {
                                    self.performNextPendingMutationIfNeeded()
                                }
                            }
                        })
                else { return }
                _ = _reloadAll(
                    transaction: transaction,
                    transition: transition,
                    subscriberID: subscriberID,
                    beginCommit: bridge.beginCommit,
                    completion: { bridge.resume(returning: $0) }
                )
            }
        } onCancel: {
            bridge.cancel()
        }
    }

    /// 保留现有 Cell，并重配单个 Row ID 对应的展示 identity。
    ///
    /// - Parameters:
    ///   - rowID: Row 的业务稳定 ID。
    ///   - sectionID: 可选的 Section 过滤条件；传入 `nil` 时允许跨 Section 匹配。
    ///   - scope: 刷新全部匹配 identity，或只刷新当前可见目标。
    ///   - layout: 重配完成后是否由 ListKit 主动请求布局重测量。
    ///   - transaction: snapshot、布局动画和 mutation 排队策略。
    ///   - completion: mutation 完成、被替代或提交前取消后的最终摘要。
    /// - Returns: 已正常入队时返回 `.submitted` 摘要；最终结果以 completion 为准。
    @discardableResult
    public func reconfigureRows<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        layout: ListRefreshLayoutPolicy = .none,
        transaction: ListTransaction = .automatic,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary where RowID: Hashable & Sendable {
        reconfigureRows(
            forRowIDs: [rowID],
            in: sectionID,
            scope: scope,
            layout: layout,
            transaction: transaction,
            completion: completion
        )
    }

    /// 重配单个 Row，并等待配置和布局处理完成。
    ///
    /// - Returns: mutation 完成、被替代或提交前取消后的最终摘要。
    public func reconfigureRows<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        layout: ListRefreshLayoutPolicy = .none,
        transaction: ListTransaction = .automatic
    ) async -> ListRefreshSummary where RowID: Hashable & Sendable {
        await reconfigureRows(
            forRowIDs: [rowID],
            in: sectionID,
            scope: scope,
            layout: layout,
            transaction: transaction
        )
    }

    /// 保留现有 Cell，并批量重配匹配 Row ID 的展示 identity。
    ///
    /// 输入 ID 会先去重；请求真正出队时再从最新已提交 snapshot 解析目标，因此排队
    /// 期间发生的 apply 不会留下陈旧 index path。空输入或零匹配也会在下一次
    /// MainActor turn 调用一次 completion。
    ///
    /// - Parameters:
    ///   - rowIDs: 要刷新的 Row ID；同一 ID 可以匹配多个 Section 或展示变体。
    ///   - sectionID: 可选的 Section 过滤条件。
    ///   - scope: 刷新全部匹配 identity，或只刷新当前可见目标。
    ///   - layout: 重配后是否主动请求布局重测量。
    ///   - transaction: snapshot、布局动画和 mutation 排队策略。
    ///   - completion: mutation 的最终摘要。
    /// - Returns: 包含去重输入数量的 `.submitted` 摘要。
    @discardableResult
    public func reconfigureRows<RowID>(
        forRowIDs rowIDs: [RowID],
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        layout: ListRefreshLayoutPolicy = .none,
        transaction: ListTransaction = .automatic,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary where RowID: Hashable & Sendable {
        refreshRows(
            matching: rowIDs.map(AnyListID.init),
            in: sectionID.map(AnyListID.init),
            scope: scope,
            action: .reconfigure(layout: layout),
            transaction: transaction,
            completion: completion
        )
    }

    /// 重配匹配 Row，并等待配置和布局处理完成。
    ///
    /// - Returns: 包含最终匹配、可见重配、布局和 completion state 的摘要。
    public func reconfigureRows<RowID>(
        forRowIDs rowIDs: [RowID],
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        layout: ListRefreshLayoutPolicy = .none,
        transaction: ListTransaction = .automatic
    ) async -> ListRefreshSummary where RowID: Hashable & Sendable {
        await awaitRowRefresh(
            rowIDs: rowIDs.map(AnyListID.init),
            sectionID: sectionID.map(AnyListID.init),
            scope: scope,
            action: .reconfigure(layout: layout),
            transaction: transaction
        )
    }

    /// 通过完整 reload/configuration 路径刷新单个 Row ID。
    ///
    /// reload 会请求 UIKit 重新执行 provider/configuration，但不保证最终 Cell 对象
    /// 地址发生变化。Cell 类型变化必须改用 presentation identity 的 delete + insert。
    ///
    /// - Returns: 已正常入队时返回 `.submitted` 摘要；最终结果以 completion 为准。
    @discardableResult
    public func reloadRows<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        transaction: ListTransaction = .automatic,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary where RowID: Hashable & Sendable {
        reloadRows(
            forRowIDs: [rowID],
            in: sectionID,
            scope: scope,
            transaction: transaction,
            completion: completion
        )
    }

    /// Reload 单个 Row，并等待 UIKit 更新完成。
    ///
    /// - Returns: mutation 的最终摘要。
    public func reloadRows<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        transaction: ListTransaction = .automatic
    ) async -> ListRefreshSummary where RowID: Hashable & Sendable {
        await reloadRows(
            forRowIDs: [rowID],
            in: sectionID,
            scope: scope,
            transaction: transaction
        )
    }

    /// 通过完整 reload/configuration 路径批量刷新匹配 Row ID 的展示 identity。
    ///
    /// 输入 ID 会去重，scope 和 Section 过滤在请求真正执行时应用。
    ///
    /// - Parameters:
    ///   - rowIDs: 要 reload 的 Row ID。
    ///   - sectionID: 可选的 Section 过滤条件。
    ///   - scope: reload 全部匹配 identity，或只 reload 当前可见目标。
    ///   - transaction: snapshot 动画和 mutation 排队策略。
    ///   - completion: mutation 的最终摘要。
    /// - Returns: 包含去重输入数量的 `.submitted` 摘要。
    @discardableResult
    public func reloadRows<RowID>(
        forRowIDs rowIDs: [RowID],
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        transaction: ListTransaction = .automatic,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary where RowID: Hashable & Sendable {
        refreshRows(
            matching: rowIDs.map(AnyListID.init),
            in: sectionID.map(AnyListID.init),
            scope: scope,
            action: .reload,
            transaction: transaction,
            completion: completion
        )
    }

    /// Reload 匹配 Row，并等待 UIKit 更新完成。
    ///
    /// - Returns: 包含最终匹配和 reload 数量的摘要。
    public func reloadRows<RowID>(
        forRowIDs rowIDs: [RowID],
        in sectionID: SectionID? = nil,
        scope: ListRefreshScope = .allMatching,
        transaction: ListTransaction = .automatic
    ) async -> ListRefreshSummary where RowID: Hashable & Sendable {
        await awaitRowRefresh(
            rowIDs: rowIDs.map(AnyListID.init),
            sectionID: sectionID.map(AnyListID.init),
            scope: scope,
            action: .reload,
            transaction: transaction
        )
    }

    /// 使用 diffable `reloadSections` 刷新指定 Section。
    ///
    /// Section reload 会同时刷新其中的 Row 和 supplementary；不存在或重复的
    /// section id 会被安全忽略。
    ///
    /// - Parameters:
    ///   - sectionIDs: 要 reload 的 Section ID；重复值只计作一个请求目标。
    ///   - transaction: snapshot 动画和 mutation 排队策略。
    ///   - completion: mutation 的最终摘要。
    /// - Returns: 包含去重输入数量的 `.submitted` 摘要。
    @discardableResult
    public func reloadSections(
        _ sectionIDs: [SectionID],
        transaction: ListTransaction = .automatic,
        completion: ((ListRefreshSummary) -> Void)? = nil
    ) -> ListRefreshSummary {
        refreshSections(
            sectionIDs.map(AnyListID.init),
            transaction: transaction,
            completion: completion
        )
    }

    /// Reload 指定 Section，并等待 UIKit 更新完成。
    ///
    /// - Returns: 包含最终匹配、reload 数量和 completion state 的摘要。
    public func reloadSections(
        _ sectionIDs: [SectionID],
        transaction: ListTransaction = .automatic
    ) async -> ListRefreshSummary {
        let ids = sectionIDs.map(AnyListID.init)
        let cancelled = ListRefreshSummary(
            requestedTargetCount: Set(ids).count,
            animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
        )
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        let subscriberID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard
                    bridge.register(
                        continuation,
                        cancellation: { [weak self] in
                            Task { @MainActor in
                                guard let self else { return }
                                _ = self.mutationScheduler.cancelSubscriber(subscriberID)
                                self.performNextPendingMutationIfNeeded()
                            }
                        })
                else { return }
                _ = refreshSections(
                    ids,
                    transaction: transaction,
                    subscriberID: subscriberID,
                    beginCommit: bridge.beginCommit,
                    completion: { bridge.resume(returning: $0) }
                )
            }
        } onCancel: {
            bridge.cancel()
        }
    }

    private func awaitRowRefresh(
        rowIDs: [AnyListID],
        sectionID: AnyListID?,
        scope: ListRefreshScope,
        action: ListRowRefreshAction,
        transaction: ListTransaction
    ) async -> ListRefreshSummary {
        let cancelled = ListRefreshSummary(
            requestedTargetCount: Set(rowIDs).count,
            animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
        )
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        let subscriberID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard
                    bridge.register(
                        continuation,
                        cancellation: { [weak self] in
                            Task { @MainActor in
                                guard let self else { return }
                                _ = self.mutationScheduler.cancelSubscriber(subscriberID)
                                self.performNextPendingMutationIfNeeded()
                            }
                        })
                else { return }
                _ = refreshRows(
                    matching: rowIDs,
                    in: sectionID,
                    scope: scope,
                    action: action,
                    transaction: transaction,
                    subscriberID: subscriberID,
                    beginCommit: bridge.beginCommit,
                    completion: { bridge.resume(returning: $0) }
                )
            }
        } onCancel: {
            bridge.cancel()
        }
    }

    /// 执行一次描述树提交；coordinator 忙碌时保存描述树并返回初始 `.submitted` 摘要。
    private func _apply(
        options: ListApplyOptions,
        isDequeued: Bool = false,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListApplySummary) -> Void)?,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) -> ListApplySummary {
        // 只在本次同步提交期间强持有视图；不把页面生命周期延长到异步动画完成后。
        guard let collectionView else {
            return cancelApplyBeforeCommit(transaction: options.transaction, completion: completion)
        }
        let newSections = content()
        let resolvedTransaction = options.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let diagnosticsIssues = ListDiagnostics.validate(newSections)
        // completion 可以重入；即使当前 token 已释放，也不能越过先前排队的请求。
        if mutationCoordinator.isExecuting || (!isDequeued && mutationScheduler.hasPendingRequests) {
            let deferredPlan = ListApplyPlanner.makePlan(
                old: Self.makeCoreSnapshots(from: sections),
                new: Self.makeCoreSnapshots(from: newSections),
                options: options,
                diagnosticsIssues: diagnosticsIssues
            )
            let deferredSummary = deferredPlan.initialSummary.replacingAnimation(
                ListAnimationSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
            )
            lastApplySummary = deferredSummary
            ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)
            enqueuePendingMutation(
                ListPendingMutationRequest(
                    kind: .apply,
                    updatePolicy: resolvedTransaction.updatePolicy,
                    requiresCommittedUpdates: options.applicationMode == .reloadData,
                    subscriberID: subscriberID,
                    onCancel: {
                        completion?(
                            deferredSummary.replacingAnimation(
                                ListAnimationSummary(
                                    completionState: .cancelledBeforeCommit,
                                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                                ), refreshMetrics: .zero))
                    },
                    start: { [weak self] in
                        guard let self else {
                            completion?(
                                deferredSummary.replacingAnimation(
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
                        completion?(
                            deferredSummary.replacingAnimation(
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

        // 布局解析和附属视图注册都可能调用业务闭包，重入更新从这里开始排队。
        let mutationToken = mutationCoordinator.begin(
            kind: .apply,
            updatePolicy: resolvedTransaction.updatePolicy
        )

        let newLayoutSignature = Self.makeLayoutSignature(
            from: newSections, usesListKitLayout: collectionView.collectionViewLayout is ListCollectionLayout)
        var shouldInvalidateLayout =
            options.applicationMode == .reloadData
            || layoutSignature != newLayoutSignature
        // UIKit 通过元素种类与索引路径定位附属视图，无法直接识别 ListKit 的内容身份。
        // 几何未变化时，仅使布局失效可能留下旧视图或旧内容。只重载保留的分区中
        // 已有元素种类改为表示其他业务身份或展示类型的分区。
        // 比较元素种类前，先根据当前描述树解析尚未处理的边界或环境变化。
        if let resolvedCollectionLayout, resolvedCollectionLayout !== collectionView.collectionViewLayout {
            clearResolvedLayoutState()
        }
        collectionView.layoutIfNeeded()
        let supplementaryReplacementSections = newSections.compactMap { section -> AnyListID? in
            let sectionID = AnyListID(section.id)
            let replacesIdentity = section.supplementaries.contains { supplementary in
                let key = SupplementaryKey(kind: supplementary.kind, sectionID: sectionID)
                guard let previous = supplementariesByKindAndSection[key] else { return false }
                return previous.identity != supplementary.identity
                    && supplementaryIsEnabled(supplementary.kind, in: section)
            }
            return replacesIdentity ? sectionID : nil
        }
        let applyPlan = ListApplyPlanner.makePlan(
            old: Self.makeCoreSnapshots(from: sections),
            new: Self.makeCoreSnapshots(from: newSections),
            options: options,
            diagnosticsIssues: diagnosticsIssues,
            supplementaryReplacementSections: supplementaryReplacementSections
        )
        shouldInvalidateLayout =
            shouldInvalidateLayout
            || !applyPlan.snapshotLayoutInvalidationItems.isEmpty
        let previousDataSourceSnapshot = dataSource.snapshot()
        let previousOutlineStates: [AnyListID: ListOutlineExpansionState] = Dictionary(
            uniqueKeysWithValues: newSections.compactMap {
                section -> (AnyListID, ListOutlineExpansionState)? in
                let sectionID = AnyListID(section.id)
                guard section.hasOutlineHierarchy,
                    previousDataSourceSnapshot.sectionIdentifiers.contains(sectionID)
                else { return nil }
                let snapshot = dataSource.snapshot(for: sectionID)
                return (
                    sectionID,
                    ListOutlineExpansionState(
                        existingItems: Set(snapshot.items),
                        expandedItems: Set(snapshot.items.filter { snapshot.isExpanded($0) })
                    )
                )
            }
        )
        let outlineSectionsNeedingAnimation = Set(
            newSections.compactMap { section -> AnyListID? in
                guard section.hasOutlineHierarchy else { return nil }
                let sectionID = AnyListID(section.id)
                guard previousDataSourceSnapshot.sectionIdentifiers.contains(sectionID) else {
                    return sectionID
                }
                let previousOutline = dataSource.snapshot(for: sectionID)
                let nextOutline = Self.makeOutlineSnapshot(from: section.outlineRoots)
                return Self.outlineSnapshotsAreEquivalent(previousOutline, nextOutline) ? nil : sectionID
            })

        if !applyPlan.shouldApplyDiffable {
            let summary = applyPlan.initialSummary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .completed,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            lastApplySummary = summary
            ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)
            ListApplyLogger.logApplySummary(summary, options: options)
            mutationCoordinator.finish(mutationToken)
            completion?(summary)
            // 诊断拒绝也结束了当前队首请求；completion 重入后继续推进剩余队列。
            performNextPendingMutationIfNeeded()
            return summary
        }

        let visibleAnchor: ListVisibleRowAnchor?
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
        let orthogonalOffsets = captureOrthogonalOffsets(in: Set(applyPlan.snapshotReloadSections))

        applyGeneration += 1
        let generation = applyGeneration
        let measuredSections = newSections.filter { section in
            switch section.layoutSource {
            case .builtIn(.waterfallConfiguration): true
            case .environment: measuredSectionIDs.contains(AnyListID(section.id))
            default: false
            }
        }
        let measuredContentChanged = measuredSections.contains { next in
            guard let previous = sections.first(where: { $0.id == next.id }),
                previous.rows.count == next.rows.count else { return true }
            return zip(previous.rows, next.rows).contains { old, new in
                old.identity != new.identity || new.remeasuresOnEveryApply || old.refreshID != new.refreshID
                    || old.isSelected != new.isSelected
            }
        }
        shouldInvalidateLayout = shouldInvalidateLayout || measuredContentChanged
        cellMeasurements?.synchronize(rows: measuredSections.flatMap(\.rows),
            reload: options.applicationMode == .reloadData)
        sections = newSections
        let activeSectionIDs = Set(newSections.map { AnyListID($0.id) })
        measuredSectionIDs.formIntersection(activeSectionIDs)
        activeSupplementaryAliases = activeSupplementaryAliases.filter { activeSectionIDs.contains($0.key) }
        supplementaryAliasKinds = supplementaryAliasKinds.filter { activeSectionIDs.contains($0.key.sectionID) }
        supplementaryAliases = supplementaryAliases.filter { activeSectionIDs.contains($0.value.sectionID) }
        activeSupplementaryKinds = activeSupplementaryKinds.filter { activeSectionIDs.contains($0.key) }
        layoutEnvironments = layoutEnvironments.filter { activeSectionIDs.contains($0.key) }
        orthogonalSectionIDs.formIntersection(activeSectionIDs)
        orthogonalScrollStates = orthogonalScrollStates.filter { activeSectionIDs.contains($0.key) }
        pendingOrthogonalOffsets = pendingOrthogonalOffsets.filter { activeSectionIDs.contains($0.key) }
        explicitScrollRevisions = explicitScrollRevisions.filter { activeSectionIDs.contains($0.key) }
        layoutSignature = newLayoutSignature
        rebuildLookupTables(in: collectionView)
        configureRowDragDrop()
        registerDecorationsIfNeeded()
        configureSelectionBehavior()

        var snapshot = NSDiffableDataSourceSnapshot<AnyListID, AnyListIdentity>()
        for section in newSections {
            let sectionID = AnyListID(section.id)
            snapshot.appendSections([sectionID])
            if section.hasOutlineHierarchy {
                guard previousDataSourceSnapshot.sectionIdentifiers.contains(sectionID) else { continue }
                let newIdentities = Set(section.rows.map(\.identity))
                let retainedIdentities =
                    previousDataSourceSnapshot
                    .itemIdentifiers(inSection: sectionID)
                    .filter(newIdentities.contains)
                if !retainedIdentities.isEmpty {
                    snapshot.appendItems(retainedIdentities, toSection: sectionID)
                }
            } else {
                snapshot.appendItems(section.rows.map(\.identity), toSection: sectionID)
            }
        }

        // planner 已保证 action 分组互斥；这里再次与新 snapshot 求交集，避免对已由
        // 结构 diff 删除的 identity 调用 reconfigureItems 或 reloadItems。
        let snapshotItems = Set(snapshot.itemIdentifiers)
        let reconfigureItems = applyPlan.snapshotReconfigureItems.filter(snapshotItems.contains)
        let reloadItems = applyPlan.snapshotReloadItems.filter(snapshotItems.contains)
        let snapshotSectionIDs = Set(snapshot.sectionIdentifiers)
        let reloadSections = applyPlan.snapshotReloadSections.filter(snapshotSectionIDs.contains)
        if !reconfigureItems.isEmpty {
            snapshot.reconfigureItems(reconfigureItems)
        }
        if !reloadItems.isEmpty {
            snapshot.reloadItems(reloadItems)
        }
        if !reloadSections.isEmpty {
            snapshot.reloadSections(reloadSections)
        }

        let summary = applyPlan.initialSummary.replacingAnimation(
            ListAnimationSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
        )
        lastApplySummary = summary
        ListApplyLogger.logDiagnostics(issues: diagnosticsIssues, options: options)

        let completeAsSuperseded: @MainActor () -> Void = {
            let supersededSummary = summary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .superseded,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            ListApplyLogger.logApplySummary(supersededSummary, options: options)
            completion?(supersededSummary)
        }

        isApplyingSnapshot = true
        let completionBox = completion.map(ListApplySummaryCompletionBox.init)
        let snapshotAnimated =
            options.applicationMode == .differences
            && resolvedTransaction.snapshotAnimation
            && applyPlan.hasSnapshotChanges
        let hasOutlineHierarchy = newSections.contains(where: \.hasOutlineHierarchy)
        let metrics = CollectionApplyAnimationMetrics()
        var didSynchronizeVisualState = false

        let synchronizeVisualStateIfImmediate: @MainActor () -> Void = { [weak self] in
            guard
                let self,
                !hasOutlineHierarchy,
                !snapshotAnimated,
                !resolvedTransaction.contentAnimation,
                !resolvedTransaction.layoutAnimation,
                !self.hasVisibleRowReload(applyPlan: applyPlan)
            else { return }

            self.restoreSelection(for: selectedItemIdentities)
            self.synchronizeControlledSelection()
            self.reconcileSelection()
            self.rebindVisibleSupplementaryTapHandlers()

            metrics.layoutInvalidated = shouldInvalidateLayout
            let immediateCoordinator = ListAnimationCompletionCoordinator {}
            if applyPlan.shouldRunVisibleRefresh {
                let refresh = self.refreshVisibleRowsIfNeeded(
                    applyPlan: applyPlan,
                    animatingContent: false,
                    coordinator: immediateCoordinator
                )
                let supplementaryRefresh = self.refreshVisibleSupplementariesIfNeeded(
                    applyPlan: applyPlan
                )
                metrics.visibleReconfiguredRowCount = refresh.reconfiguredCount
                metrics.visibleReloadedRowCount = refresh.reloadedCount
                metrics.contentTransitionCount = refresh.transitionCount
                metrics.visibleReconfiguredSupplementaryCount = supplementaryRefresh.reconfiguredCount
                metrics.layoutInvalidated =
                    metrics.layoutInvalidated
                    || refresh.needsLayoutInvalidation
                    || supplementaryRefresh.needsLayoutInvalidation
            }
            immediateCoordinator.finishScheduling()
            if metrics.layoutInvalidated {
                self.performLayoutUpdate(
                    invalidating: true,
                    animated: false
                ) { layoutAnimated in
                    metrics.layoutAnimated = layoutAnimated
                }
            }
            didSynchronizeVisualState = true
        }

        let finishAsSuperseded: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.isApplyingSnapshot = false
            self.mutationCoordinator.finish(mutationToken)
            completeAsSuperseded()
            self.performNextPendingMutationIfNeeded()
        }
        let finishApply: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            // 已提交的描述树已经成为下次 diff 的基线；即使结果被取代，
            // 仍须完成其可见刷新和布局，否则相同 refreshID 的后续请求会漏更新。
            guard self.applyGeneration == generation else {
                finishAsSuperseded()
                return
            }
            self.isApplyingSnapshot = false
            self.refreshSectionIndexView()
            if !didSynchronizeVisualState {
                self.restoreSelection(for: selectedItemIdentities)
                self.synchronizeControlledSelection()
                self.reconcileSelection()
            }
            let completeAnimation: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                guard self.applyGeneration == generation else {
                    finishAsSuperseded()
                    return
                }
                let completedSummary = applyPlan.completedSummary(
                    visibleReconfiguredRowCount: metrics.visibleReconfiguredRowCount,
                    visibleReloadedRowCount: metrics.visibleReloadedRowCount,
                    visibleReconfiguredSupplementaryCount: metrics.visibleReconfiguredSupplementaryCount,
                    animation: ListAnimationSummary(
                        completionState: mutationToken.isSuperseded ? .superseded : .completed,
                        snapshotAnimated: snapshotAnimated,
                        animatedSectionCount: snapshotAnimated ? applyPlan.changedSectionCount : 0,
                        outlineAnimatedSectionCount: resolvedTransaction.outlineAnimation
                            ? outlineSectionsNeedingAnimation.count
                            : 0,
                        contentTransitionCount: metrics.contentTransitionCount,
                        layoutInvalidated: metrics.layoutInvalidated,
                        layoutAnimated: metrics.layoutAnimated,
                        scrollAnimated: metrics.scrollOutcome.animated,
                        anchorCompensation: metrics.scrollOutcome.anchorCompensation,
                        reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                    )
                )
                self.lastApplySummary = completedSummary
                ListApplyLogger.logApplySummary(completedSummary, options: options)
                self.mutationCoordinator.finish(mutationToken)
                completionBox?.call(with: completedSummary)
                self.performNextPendingMutationIfNeeded()
            }
            let finalAnimationBox = ListMainActorCallbackBox(completeAnimation)
            let animationCoordinator = ListAnimationCompletionCoordinator {
                finalAnimationBox.call()
            }
            let performFinalScroll: @MainActor () -> Void = { [weak self] in
                guard let self, self.applyGeneration == generation else { return }
                self.restoreOrthogonalOffsets(orthogonalOffsets)
                guard !mutationToken.isSuperseded else { return }
                metrics.scrollOutcome = self.performScrollBehavior(
                    resolvedTransaction.scrollBehavior,
                    visibleAnchor: visibleAnchor,
                    animated: resolvedTransaction.scrollAnimation
                )
            }

            if didSynchronizeVisualState {
                performFinalScroll()
                animationCoordinator.finishScheduling()
                return
            }

            self.rebindVisibleSupplementaryTapHandlers()
            metrics.layoutInvalidated = shouldInvalidateLayout
            if applyPlan.shouldRunVisibleRefresh {
                let refresh = self.refreshVisibleRowsIfNeeded(
                    applyPlan: applyPlan,
                    animatingContent: resolvedTransaction.contentAnimation,
                    coordinator: animationCoordinator
                )
                let supplementaryRefresh = self.refreshVisibleSupplementariesIfNeeded(
                    applyPlan: applyPlan
                )
                metrics.visibleReconfiguredRowCount = refresh.reconfiguredCount
                metrics.visibleReloadedRowCount = refresh.reloadedCount
                metrics.contentTransitionCount = refresh.transitionCount
                metrics.visibleReconfiguredSupplementaryCount = supplementaryRefresh.reconfiguredCount
                metrics.layoutInvalidated =
                    metrics.layoutInvalidated
                    || refresh.needsLayoutInvalidation
                    || supplementaryRefresh.needsLayoutInvalidation
            }
            if metrics.layoutInvalidated {
                animationCoordinator.enter()
                self.performLayoutUpdate(
                    invalidating: true,
                    animated: resolvedTransaction.layoutAnimation
                ) { layoutAnimated in
                    metrics.layoutAnimated = layoutAnimated
                    performFinalScroll()
                    animationCoordinator.leave()
                }
            } else {
                performFinalScroll()
            }
            animationCoordinator.finishScheduling()
        }
        let finishApplyBox = ListMainActorCallbackBox(finishApply)
        // UIKit 可能在全局 snapshot apply 尚未完全退出内部 diff 栈时调用 completion。
        // 将 outline 阶段延迟到新的 MainActor turn，避免重入提交 section snapshot。
        let didApplyBox = ListMainActorCallbackBox { [weak self] in
            guard let self else { return }
            guard self.applyGeneration == generation else {
                finishApplyBox.call()
                return
            }
            self.applyOutlineSnapshots(
                generation: generation,
                previousExpansionStates: previousOutlineStates,
                animatedSectionIDs: resolvedTransaction.outlineAnimation
                    ? outlineSectionsNeedingAnimation
                    : [],
                completion: { finishApplyBox.call() }
            )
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

    /// 使用当前描述树生成 reloadAll summary，不重新执行调用方 builder。
    private func makeReloadAllPlan(transaction: ListTransaction) -> ListApplyPlan {
        let currentSnapshots = Self.makeCoreSnapshots(from: sections)
        let options = ListApplyOptions(
            transaction: transaction,
            applicationMode: .reloadData
        )
        return ListApplyPlanner.makePlan(
            old: currentSnapshots,
            new: currentSnapshots,
            options: options,
            diagnosticsIssues: ListDiagnostics.validate(sections)
        )
    }

    /// 在真正执行时根据 Row ID、Section 和 scope 解析当前 snapshot 中的目标 identity。
    private func refreshRows(
        matching rowIDs: [AnyListID],
        in sectionID: AnyListID?,
        scope: ListRefreshScope,
        action: ListRowRefreshAction,
        transaction: ListTransaction,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListRefreshSummary) -> Void)?
    ) -> ListRefreshSummary {
        let requestedTargetCount = Set(rowIDs).count
        guard collectionView != nil else {
            return cancelRefreshBeforeCommit(
                requestedTargetCount: requestedTargetCount, completion: completion)
        }
        let subscriber = ListRowRefreshSubscriber(
            id: subscriberID,
            rowIDs: Set(rowIDs),
            action: action,
            beginCommit: beginCommit,
            completion: completion
        )
        if mutationCoordinator.isExecuting || mutationScheduler.hasPendingRequests {
            enqueuePendingMutation(
                ListPendingMutationRequest(
                    rowIDs: rowIDs,
                    sectionID: sectionID,
                    scope: scope,
                    action: action,
                    transaction: transaction,
                    subscriberID: subscriberID,
                    beginCommit: beginCommit,
                    completion: completion,
                    execute: { [weak self] subscribers, sectionID, scope, transaction in
                        guard let self else {
                            subscribers.forEach { subscriber in
                                subscriber.completion?(
                                    ListRefreshSummary(
                                        requestedTargetCount: subscriber.rowIDs.count,
                                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                                    ))
                            }
                            return
                        }
                        _ = self.refreshRows(
                            subscribers,
                            in: sectionID,
                            scope: scope,
                            transaction: transaction
                        )
                    }
                ))
            return ListRefreshSummary(requestedTargetCount: requestedTargetCount)
        }

        return refreshRows([subscriber], in: sectionID, scope: scope, transaction: transaction)
    }

    /// 从最新 snapshot 解析合并 subscriber，并只在相同 identity 上消解最强 action。
    private func refreshRows(
        _ subscribers: [ListRowRefreshSubscriber],
        in sectionID: AnyListID?,
        scope: ListRefreshScope,
        transaction: ListTransaction
    ) -> ListRefreshSummary {
        let subscribers = subscribers.filter { $0.beginCommit?() != false }
        guard !subscribers.isEmpty else {
            performNextPendingMutationIfNeeded()
            return ListRefreshSummary(
                animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
            )
        }
        var snapshot = dataSource.snapshot()
        let visibleIdentities = Set(
            collectionView?.indexPathsForVisibleItems.compactMap { row(at: $0)?.identity } ?? [])
        var matchedBySubscriber: [Set<AnyListIdentity>] = []
        var resolvedActions: [AnyListIdentity: ListRowRefreshAction] = [:]
        for subscriber in subscribers {
            let matched = Set(
                snapshot.itemIdentifiers.filter { identity in
                    subscriber.rowIDs.contains(identity.rowID)
                        && (sectionID.map { identity.sectionID == $0 } ?? true)
                        && rowsByIdentity[identity] != nil
                        && (scope == .allMatching || visibleIdentities.contains(identity))
                })
            matchedBySubscriber.append(matched)
            for identity in matched {
                resolvedActions[identity] =
                    resolvedActions[identity].map {
                        ListRowRefreshAction.stronger($0, subscriber.action)
                    } ?? subscriber.action
            }
        }
        guard !resolvedActions.isEmpty else {
            ListMainActorCallbackBox { [weak self] in
                subscribers.forEach { subscriber in
                    subscriber.completion?(
                        ListRefreshSummary(
                            requestedTargetCount: subscriber.rowIDs.count,
                            animation: ListAnimationSummary(completionState: .completed)
                        ))
                }
                self?.performNextPendingMutationIfNeeded()
            }.schedule()
            return ListRefreshSummary(requestedTargetCount: subscribers.first?.rowIDs.count ?? 0)
        }
        if let cellMeasurements {
            let resized = resolvedActions.filter { $0.value != .reconfigure(layout: .none) }
            if !resized.isEmpty {
                cellMeasurements.invalidate { resized[$0] != nil }
            }
        }
        if scope == .visible {
            return refreshVisibleRows(
                subscribers,
                matchedBySubscriber: matchedBySubscriber,
                resolvedActions: resolvedActions,
                transaction: transaction
            )
        }
        let reconfigureItems = resolvedActions.compactMap { identity, action -> AnyListIdentity? in
            if case .reconfigure = action { return identity }
            return nil
        }
        let reloadItems = resolvedActions.compactMap { identity, action -> AnyListIdentity? in
            action == .reload ? identity : nil
        }
        let invalidatesLayout = resolvedActions.values.contains {
            $0 == .reconfigure(layout: .invalidate)
        }
        snapshot.reconfigureItems(reconfigureItems)
        snapshot.reloadItems(reloadItems)

        let mutationToken = mutationCoordinator.begin(
            kind: .rowRefresh,
            updatePolicy: transaction.updatePolicy
        )
        let resolvedTransaction = transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let finish = { [weak self] in
            guard let self else {
                subscribers.enumerated().forEach { index, subscriber in
                    subscriber.completion?(
                        Self.makeRefreshSummary(
                            subscriber: subscriber,
                            matched: matchedBySubscriber[index],
                            resolvedActions: resolvedActions,
                            scope: scope,
                            layoutInvalidated: invalidatesLayout,
                            completionState: .completed
                        ))
                }
                return
            }
            // 先恢复内部可执行状态，再调用外部 completion，使 completion 内发起的
            // 下一次刷新不会与当前 UIKit mutation 重叠。
            self.mutationCoordinator.finish(mutationToken)
            subscribers.enumerated().forEach { index, subscriber in
                subscriber.completion?(
                    Self.makeRefreshSummary(
                        subscriber: subscriber,
                        matched: matchedBySubscriber[index],
                        resolvedActions: resolvedActions,
                        scope: scope,
                        layoutInvalidated: invalidatesLayout,
                        completionState: .completed
                    ))
            }
            self.performNextPendingMutationIfNeeded()
        }
        let didRefreshBox = ListMainActorCallbackBox { [weak self] in
            guard let self, invalidatesLayout else {
                finish()
                return
            }
            self.performLayoutUpdate(
                invalidating: true,
                animated: resolvedTransaction.layoutAnimation,
                completion: { _ in finish() }
            )
        }
        dataSource.apply(
            snapshot,
            animatingDifferences: resolvedTransaction.snapshotAnimation
        ) {
            didRefreshBox.schedule()
        }
        return ListRefreshSummary(requestedTargetCount: subscribers.first?.rowIDs.count ?? 0)
    }

    private static func makeRefreshSummary(
        subscriber: ListRowRefreshSubscriber,
        matched: Set<AnyListIdentity>,
        resolvedActions: [AnyListIdentity: ListRowRefreshAction],
        scope: ListRefreshScope,
        layoutInvalidated: Bool,
        completionState: ListApplyCompletionState
    ) -> ListRefreshSummary {
        let reconfigured = matched.filter {
            if case .reconfigure = resolvedActions[$0] { return true }
            return false
        }.count
        let reloaded = matched.filter { resolvedActions[$0] == .reload }.count
        return ListRefreshSummary(
            requestedTargetCount: subscriber.rowIDs.count,
            matchedTargetCount: matched.count,
            refreshMetrics: ListRefreshMetrics(
                snapshotReconfiguredRowCount: scope == .allMatching ? reconfigured : 0,
                visibleReconfiguredRowCount: scope == .visible ? reconfigured : 0,
                reloadedRowCount: reloaded
            ),
            animation: ListAnimationSummary(
                completionState: completionState,
                layoutInvalidated: layoutInvalidated
            )
        )
    }

    /// 可见范围的重配直接配置现有单元格；重载仍通过差异快照提交。
    private func refreshVisibleRows(
        _ subscribers: [ListRowRefreshSubscriber],
        matchedBySubscriber: [Set<AnyListIdentity>],
        resolvedActions: [AnyListIdentity: ListRowRefreshAction],
        transaction: ListTransaction
    ) -> ListRefreshSummary {
        guard let collectionView else {
            subscribers.forEach { subscriber in
                subscriber.completion?(
                    ListRefreshSummary(
                        requestedTargetCount: subscriber.rowIDs.count,
                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                    ))
            }
            return ListRefreshSummary(requestedTargetCount: subscribers.first?.rowIDs.count ?? 0)
        }
        let resolvedTransaction = transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let mutationToken = mutationCoordinator.begin(
            kind: .rowRefresh,
            updatePolicy: transaction.updatePolicy
        )
        var reloadIndexPaths: [IndexPath] = []
        var needsLayoutInvalidation = false
        var contentTransitionCount = 0
        let animationCoordinator = ListAnimationCompletionCoordinator { [weak self] in
            guard let self else { return }
            self.performLayoutUpdate(
                invalidating: needsLayoutInvalidation,
                animated: resolvedTransaction.layoutAnimation
            ) { layoutAnimated in
                self.mutationCoordinator.finish(mutationToken)
                subscribers.enumerated().forEach { index, subscriber in
                    let matched = matchedBySubscriber[index]
                    let reconfigured = matched.filter {
                        if case .reconfigure = resolvedActions[$0] { return true }
                        return false
                    }.count
                    let reloaded = matched.filter { resolvedActions[$0] == .reload }.count
                    let subscriberInvalidatesLayout = matched.contains {
                        resolvedActions[$0] == .reconfigure(layout: .invalidate)
                    }
                    subscriber.completion?(
                        ListRefreshSummary(
                            requestedTargetCount: subscriber.rowIDs.count,
                            matchedTargetCount: matched.count,
                            refreshMetrics: ListRefreshMetrics(
                                visibleReconfiguredRowCount: reconfigured,
                                reloadedRowCount: reloaded
                            ),
                            animation: ListAnimationSummary(
                                completionState: .completed,
                                contentTransitionCount: contentTransitionCount,
                                layoutInvalidated: subscriberInvalidatesLayout,
                                layoutAnimated: subscriberInvalidatesLayout && layoutAnimated,
                                reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                            )
                        ))
                }
                self.performNextPendingMutationIfNeeded()
            }
        }
        for (identity, action) in resolvedActions {
            guard
                let indexPath = dataSource.indexPath(for: identity),
                let row = rowsByIdentity[identity],
                let cell = collectionView.cellForItem(at: indexPath)
            else { continue }
            switch action {
            case .reload:
                reloadIndexPaths.append(indexPath)
            case .reconfigure(let layout):
                let configure = {
                    row.configureVisibleCell(cell, self.context(for: indexPath, identity: identity))
                }
                if resolvedTransaction.contentAnimation,
                    case .opacity(let duration) = row.contentTransition.storage,
                    duration > 0
                {
                    animationCoordinator.enter()
                    UIView.transition(
                        with: cell.contentView,
                        duration: duration,
                        options: [.transitionCrossDissolve, .beginFromCurrentState, .allowAnimatedContent],
                        animations: configure,
                        completion: { _ in animationCoordinator.leave() }
                    )
                    contentTransitionCount += 1
                } else if resolvedTransaction.contentAnimation {
                    configure()
                } else {
                    UIView.performWithoutAnimation(configure)
                }
                needsLayoutInvalidation = needsLayoutInvalidation || layout == .invalidate
            }
        }
        if !reloadIndexPaths.isEmpty {
            var snapshot = dataSource.snapshot()
            let reloadIdentities = reloadIndexPaths.compactMap {
                dataSource.itemIdentifier(for: $0)
            }
            if !reloadIdentities.isEmpty {
                snapshot.reloadItems(reloadIdentities)
                animationCoordinator.enter()
                let didReloadBox = ListMainActorCallbackBox {
                    animationCoordinator.leave()
                }
                dataSource.apply(
                    snapshot,
                    animatingDifferences: resolvedTransaction.contentAnimation
                ) {
                    didReloadBox.schedule()
                }
                if resolvedTransaction.contentAnimation {
                    contentTransitionCount += reloadIdentities.count
                }
            }
        }
        animationCoordinator.finishScheduling()
        return ListRefreshSummary(requestedTargetCount: subscribers.first?.rowIDs.count ?? 0)
    }

    /// 在执行时过滤并去重当前 snapshot 中仍存在的 Section，然后提交 reloadSections。
    private func refreshSections(
        _ sectionIDs: [AnyListID],
        transaction: ListTransaction,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListRefreshSummary) -> Void)?
    ) -> ListRefreshSummary {
        guard collectionView != nil else {
            return cancelRefreshBeforeCommit(
                requestedTargetCount: Set(sectionIDs).count, completion: completion)
        }
        let subscriber = ListSectionReloadSubscriber(
            id: subscriberID,
            sectionIDs: Set(sectionIDs),
            beginCommit: beginCommit,
            completion: completion
        )
        if mutationCoordinator.isExecuting || mutationScheduler.hasPendingRequests {
            enqueuePendingMutation(
                ListPendingMutationRequest(
                    sectionIDs: sectionIDs,
                    transaction: transaction,
                    subscriberID: subscriberID,
                    beginCommit: beginCommit,
                    completion: completion,
                    execute: { [weak self] subscribers, transaction in
                        guard let self else {
                            subscribers.forEach { subscriber in
                                subscriber.completion?(
                                    ListRefreshSummary(
                                        requestedTargetCount: subscriber.sectionIDs.count,
                                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                                    ))
                            }
                            return
                        }
                        _ = self.refreshSections(subscribers, transaction: transaction)
                    }
                ))
            return ListRefreshSummary(requestedTargetCount: subscriber.sectionIDs.count)
        }
        return refreshSections([subscriber], transaction: transaction)
    }

    private func refreshSections(
        _ subscribers: [ListSectionReloadSubscriber],
        transaction: ListTransaction
    ) -> ListRefreshSummary {
        let subscribers = subscribers.filter { $0.beginCommit?() != false }
        guard !subscribers.isEmpty else {
            performNextPendingMutationIfNeeded()
            return ListRefreshSummary(
                animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
            )
        }
        var snapshot = dataSource.snapshot()
        let currentSectionIDs = Set(snapshot.sectionIdentifiers)
        let matchedBySubscriber = subscribers.map { $0.sectionIDs.intersection(currentSectionIDs) }
        let refreshSectionIDs = Set(matchedBySubscriber.flatMap { $0 })
        guard !refreshSectionIDs.isEmpty else {
            ListMainActorCallbackBox { [weak self] in
                subscribers.forEach { subscriber in
                    subscriber.completion?(
                        ListRefreshSummary(
                            requestedTargetCount: subscriber.sectionIDs.count,
                            animation: ListAnimationSummary(completionState: .completed)
                        ))
                }
                self?.performNextPendingMutationIfNeeded()
            }.schedule()
            return ListRefreshSummary(requestedTargetCount: subscribers.first?.sectionIDs.count ?? 0)
        }
        let orderedRefreshSectionIDs = snapshot.sectionIdentifiers.filter(refreshSectionIDs.contains)
        let selectedItemIdentities = captureSelectedItemIdentities()
        let orthogonalOffsets = captureOrthogonalOffsets(in: refreshSectionIDs)

        let outlineApplications = orderedRefreshSectionIDs.compactMap {
            sectionID -> ListOutlineSnapshotApplication? in
            guard
                sections.contains(where: {
                    AnyListID($0.id) == sectionID && $0.hasOutlineHierarchy
                })
            else { return nil }
            return ListOutlineSnapshotApplication(
                sectionID: sectionID,
                snapshot: dataSource.snapshot(for: sectionID),
                animatingDifferences: false
            )
        }
        cellMeasurements?.invalidate { refreshSectionIDs.contains($0.sectionID) }
        snapshot.reloadSections(orderedRefreshSectionIDs)
        isApplyingSnapshot = true
        let mutationToken = mutationCoordinator.begin(
            kind: .sectionReload,
            updatePolicy: transaction.updatePolicy
        )
        let resolvedTransaction = transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let finishRefresh: @MainActor () -> Void = { [weak self] in
            guard let self else {
                subscribers.enumerated().forEach { index, subscriber in
                    subscriber.completion?(
                        ListRefreshSummary(
                            requestedTargetCount: subscriber.sectionIDs.count,
                            matchedTargetCount: matchedBySubscriber[index].count,
                            refreshMetrics: ListRefreshMetrics(
                                reloadedSectionCount: matchedBySubscriber[index].count
                            ),
                            animation: ListAnimationSummary(
                                completionState: .completed,
                                layoutInvalidated: true
                            )
                        ))
                }
                return
            }
            self.isApplyingSnapshot = false
            self.restoreSelection(for: selectedItemIdentities)
            self.synchronizeControlledSelection()
            self.reconcileSelection()
            self.rebindVisibleSupplementaryTapHandlers()
            self.restoreOrthogonalOffsets(orthogonalOffsets)
            self.mutationCoordinator.finish(mutationToken)
            subscribers.enumerated().forEach { index, subscriber in
                subscriber.completion?(
                    ListRefreshSummary(
                        requestedTargetCount: subscriber.sectionIDs.count,
                        matchedTargetCount: matchedBySubscriber[index].count,
                        refreshMetrics: ListRefreshMetrics(
                            reloadedSectionCount: matchedBySubscriber[index].count
                        ),
                        animation: ListAnimationSummary(
                            completionState: .completed,
                            layoutInvalidated: true
                        )
                    ))
            }
            self.performNextPendingMutationIfNeeded()
        }
        let didRefreshBox = ListMainActorCallbackBox { [weak self] in
            guard let self else {
                finishRefresh()
                return
            }
            guard !outlineApplications.isEmpty else {
                finishRefresh()
                return
            }
            self.applyOutlineSnapshots(
                outlineApplications,
                at: 0,
                generation: self.applyGeneration,
                completion: finishRefresh
            )
        }
        dataSource.apply(
            snapshot,
            animatingDifferences: resolvedTransaction.snapshotAnimation
        ) {
            didRefreshBox.schedule()
        }
        return ListRefreshSummary(requestedTargetCount: subscribers.first?.sectionIDs.count ?? 0)
    }

    /// 执行完整 reloadData、布局、selection、supplementary 和滚动锚点恢复流程。
    private func performReloadAll(_ request: ListReloadAllRequest) {
        guard request.beginCommit?() != false else {
            performNextPendingMutationIfNeeded()
            return
        }
        let resolvedTransaction = request.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let options = ListApplyOptions(
            transaction: request.transaction,
            applicationMode: .reloadData
        )
        let applyPlan = makeReloadAllPlan(transaction: request.transaction)
        let summary = applyPlan.initialSummary.replacingAnimation(
            ListAnimationSummary(reduceMotionApplied: resolvedTransaction.reduceMotionApplied)
        )
        lastApplySummary = summary
        ListApplyLogger.logDiagnostics(issues: summary.diagnosticsIssues, options: options)

        guard let collectionView else {
            let completedSummary = applyPlan.completedSummary(
                visibleReconfiguredRowCount: 0,
                visibleReloadedRowCount: 0,
                visibleReconfiguredSupplementaryCount: 0,
                animation: ListAnimationSummary(
                    completionState: .completed,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            lastApplySummary = completedSummary
            ListApplyLogger.logApplySummary(completedSummary, options: options)
            request.completion?(completedSummary)
            performNextPendingMutationIfNeeded()
            return
        }

        let visibleAnchor: ListVisibleRowAnchor?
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
        cellMeasurements?.clear()
        isApplyingSnapshot = true
        let mutationToken = mutationCoordinator.begin(
            kind: .reloadAll,
            updatePolicy: request.transaction.updatePolicy
        )
        let metrics = CollectionApplyAnimationMetrics()

        let completeAsSuperseded = {
            let supersededSummary = summary.replacingAnimation(
                ListAnimationSummary(
                    completionState: .superseded,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            ListApplyLogger.logApplySummary(supersededSummary, options: options)
            request.completion?(supersededSummary)
        }

        let completeReload = { [weak self] (layoutAnimated: Bool, transitionCount: Int) in
            guard let self else { return }
            guard self.applyGeneration == generation else {
                completeAsSuperseded()
                return
            }

            metrics.layoutAnimated = layoutAnimated
            metrics.contentTransitionCount = transitionCount
            let completedSummary = applyPlan.completedSummary(
                visibleReconfiguredRowCount: metrics.visibleReconfiguredRowCount,
                visibleReloadedRowCount: 0,
                visibleReconfiguredSupplementaryCount: metrics.visibleReconfiguredSupplementaryCount,
                animation: ListAnimationSummary(
                    completionState: .completed,
                    contentTransitionCount: metrics.contentTransitionCount,
                    layoutInvalidated: true,
                    layoutAnimated: metrics.layoutAnimated,
                    scrollAnimated: metrics.scrollOutcome.animated,
                    anchorCompensation: metrics.scrollOutcome.anchorCompensation,
                    reduceMotionApplied: resolvedTransaction.reduceMotionApplied
                )
            )
            self.lastApplySummary = completedSummary
            self.mutationCoordinator.finish(mutationToken)
            ListApplyLogger.logApplySummary(completedSummary, options: options)
            request.completion?(completedSummary)
            self.performNextPendingMutationIfNeeded()
        }

        let finishReloadedLayout = { [weak self] in
            guard let self else { return }
            guard self.applyGeneration == generation else { return }
            self.restoreSelection(for: selectedItemIdentities)
            self.synchronizeControlledSelection()
            self.reconcileSelection()
            self.rebindVisibleSupplementaryTapHandlers()
            self.refreshSectionIndexView()
            metrics.visibleReconfiguredRowCount = collectionView.indexPathsForVisibleItems.count
            metrics.visibleReconfiguredSupplementaryCount = self.visibleSupplementaryTargets().count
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

        if let opacityDuration {
            UIView.transition(
                with: collectionView,
                duration: opacityDuration,
                options: [.transitionCrossDissolve, .beginFromCurrentState, .allowAnimatedContent]
            ) {
                self.performSynchronousReloadMutation {
                    self.layoutInvalidationGeneration += 1
                    collectionView.reloadData()
                    collectionView.collectionViewLayout.invalidateLayout()
                    collectionView.layoutIfNeeded()
                    finishReloadedLayout()
                }
            } completion: { _ in
                completeReload(false, 1)
            }
            isApplyingSnapshot = false
        } else {
            performSynchronousReloadMutation {
                collectionView.reloadData()
                layoutInvalidationGeneration += 1
                UIView.performWithoutAnimation {
                    collectionView.collectionViewLayout.invalidateLayout()
                    collectionView.layoutIfNeeded()
                }
                finishReloadedLayout()
            }
            isApplyingSnapshot = false
            completeReload(false, 0)
        }
    }

    private func performSynchronousReloadMutation(_ mutation: () -> Void) {
        mutation()
    }

    /// 将 mutation 放入共享队列，并按 `.coalesceLatest` 规则合并或替代旧请求。
    private func enqueuePendingMutation(_ request: ListPendingMutationRequest) {
        mutationScheduler.enqueue(request)
    }

    /// reloadAll 作为普通队列节点；UIKit 有未提交更新时保持在队首重试。
    private func enqueueReloadAll(_ request: ListReloadAllRequest) {
        let resolved = request.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let supersededSummary = makeReloadAllPlan(transaction: request.transaction)
            .initialSummary
            .replacingAnimation(
                ListAnimationSummary(
                    completionState: .superseded,
                    reduceMotionApplied: resolved.reduceMotionApplied
                ), refreshMetrics: .zero)
        let cancelledSummary = ListApplySummary(
            animation: ListAnimationSummary(
                completionState: .cancelledBeforeCommit,
                reduceMotionApplied: resolved.reduceMotionApplied
            ))
        mutationScheduler.enqueue(
            ListPendingMutationRequest(
                kind: .reloadAll,
                updatePolicy: request.transaction.updatePolicy,
                requiresCommittedUpdates: true,
                subscriberID: request.subscriberID,
                onCancel: { request.completion?(cancelledSummary) },
                start: { [weak self] in
                    guard let self else {
                        request.completion?(cancelledSummary)
                        return
                    }
                    self.performReloadAll(request)
                },
                supersede: { request.completion?(supersededSummary) }
            ))
        performNextPendingMutationIfNeeded()
    }

    /// 列表已释放时，拒绝新的 apply 或 reloadAll，并完成尚未提交的排队请求。
    private func cancelApplyBeforeCommit(
        transaction: ListTransaction,
        completion: ((ListApplySummary) -> Void)?
    ) -> ListApplySummary {
        let summary = ListApplySummary(
            animation: ListAnimationSummary(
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

    /// 列表已释放时，保留刷新请求的目标数量并以取消状态完成回调。
    private func cancelRefreshBeforeCommit(
        requestedTargetCount: Int,
        completion: ((ListRefreshSummary) -> Void)?
    ) -> ListRefreshSummary {
        let summary = ListRefreshSummary(
            requestedTargetCount: requestedTargetCount,
            animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
        )
        mutationScheduler.cancelPendingRequests()
        completion?(summary)
        return summary
    }

    /// scheduler 空闲且列表仍存在时启动队首节点；列表释放后取消全部待提交请求。
    private func performNextPendingMutationIfNeeded() {
        guard let collectionView else {
            mutationScheduler.cancelPendingRequests()
            return
        }
        let hasUncommittedUpdates = collectionView.hasUncommittedUpdates
        if mutationScheduler.startNext(hasUncommittedUpdates: hasUncommittedUpdates) { return }
        if !mutationScheduler.isExecuting,
            mutationScheduler.hasPendingRequests,
            hasUncommittedUpdates
        {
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

    /// 重建描述树并等待 snapshot、outline、layout 和内容过渡完成。
    @discardableResult
    public func apply(
        options: ListApplyOptions,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) async -> ListApplySummary {
        guard collectionView != nil else {
            return cancelApplyBeforeCommit(transaction: options.transaction, completion: nil)
        }
        let builtSections = content()
        let resolved = options.transaction.resolved(
            reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled
        )
        let cancelled = ListApplySummary(
            animation: ListAnimationSummary(
                completionState: .cancelledBeforeCommit,
                reduceMotionApplied: resolved.reduceMotionApplied
            ))
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let subscriberID = UUID()
                guard
                    bridge.register(
                        continuation,
                        cancellation: { [weak self] in
                            Task { @MainActor in
                                guard let self else {
                                    bridge.resume(returning: cancelled)
                                    return
                                }
                                if self.mutationScheduler.cancelSubscriber(subscriberID) {
                                    self.performNextPendingMutationIfNeeded()
                                }
                            }
                        })
                else { return }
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

    /// 提交 transaction，并等待 snapshot、outline、layout 和内容过渡完成。
    @discardableResult
    public func apply(
        transaction: ListTransaction = .automatic,
        @ListSectionBuilder<SectionID> _ content: () -> [ListSection<SectionID>]
    ) async -> ListApplySummary {
        await apply(options: ListApplyOptions(transaction: transaction), content)
    }

    /// 绑定自定义列表事件。
    ///
    /// 事件可以从 row、header 或 footer 的 configure 闭包中通过 `context.send(...)`
    /// 发出，再由调用方在 adapter 上集中处理。
    /// - Parameters:
    ///   - eventType: 要接收的事件类型。
    ///   - handler: 主线程回调的事件处理闭包。
    /// - Returns: 当前 adapter，便于链式配置。
    @discardableResult
    @MainActor public func onEvent<Event>(
        _ eventType: Event.Type = Event.self,
        handler: @escaping @MainActor (Event, ListContext) -> Void
    ) -> Self where Event: ListEvent {
        eventRouter.on(eventType, handler: handler)
        return self
    }

    /// 监听 UIKit 一次批量预取请求。
    @discardableResult
    public func onPrefetchItems(_ handler: @escaping @MainActor ([ListContext]) -> Void) -> Self {
        prefetchItemsHandler = handler
        return self
    }

    /// 监听 UIKit 一次批量取消预取请求。
    @discardableResult
    public func onCancelPrefetchingItems(_ handler: @escaping @MainActor ([ListContext]) -> Void)
        -> Self
    {
        cancelPrefetchingItemsHandler = handler
        return self
    }

    /// 为 iOS 16+ 多选 item 提供一个批量 context menu。
    @available(iOS 16.0, tvOS 17.0, *)
    @discardableResult
    public func contextMenuForItems(
        _ provider: @escaping @MainActor ([ListContext], CGPoint) -> UIContextMenuConfiguration?
    ) -> Self {
        contextMenuItemsProvider = provider
        return self
    }

    // MARK: - UIKit Protocol Witnesses

    // 以下公开方法实现 UICollectionView data source、delegate、prefetch 与 scroll
    // delegate 契约。方法签名沿用 UIKit 文档；注释重点放在 ListKit 增加的 identity
    // 解析、生命周期捕获、事件转发和 selection 同步逻辑上，避免重复解释系统参数。

    /// 返回当前已接受描述树中的 Section 数量。
    public func numberOfSections(in collectionView: UICollectionView) -> Int {
        sections.count
    }

    /// 返回当前分区的条目数量；分区索引无效时返回 0。
    public func collectionView(
        _ collectionView: UICollectionView, numberOfItemsInSection section: Int
    ) -> Int {
        guard dataSource.snapshot().sectionIdentifiers.indices.contains(section) else { return 0 }
        return dataSource.collectionView(collectionView, numberOfItemsInSection: section)
    }

    /// 通过条目提供者创建并配置单元格，配置上下文包含条目的稳定身份。
    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell
    {
        guard let row = row(at: indexPath) else { return UICollectionViewCell() }
        return row.cellProvider(
            collectionView, indexPath, context(for: indexPath, identity: row.identity))
    }

    /// 处理条目选择，协调单选或层级展开状态，并分发条目事件与代理通知。
    public func collectionView(
        _ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath
    ) {
        guard let row = row(at: indexPath) else { return }
        if toggleOutlineDisclosureIfNeeded(for: row, at: indexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            let context = context(for: indexPath, identity: row.identity)
            row.selectHandler?(context)
            collectionDelegate?.collectionView?(collectionView, didSelectItemAt: indexPath)
            return
        }
        if selectionMode(at: indexPath) == .single {
            deselectOtherItems(in: indexPath.section, keeping: indexPath, collectionView: collectionView)
        }
        let context = context(for: indexPath, identity: row.identity)
        row.selectHandler?(context)
        row.selectionChangeHandler?(true, context)
        collectionDelegate?.collectionView?(collectionView, didSelectItemAt: indexPath)
    }

    /// 通知条目取消选择并更新选择状态回调，然后转发代理通知。
    public func collectionView(
        _ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath
    ) {
        guard let row = row(at: indexPath) else { return }
        let context = context(for: indexPath, identity: row.identity)
        row.deselectHandler?(context)
        row.selectionChangeHandler?(false, context)
        collectionDelegate?.collectionView?(collectionView, didDeselectItemAt: indexPath)
    }

    /// 根据分区选择模式、条目禁用状态和外部代理判断是否允许选择。
    public func collectionView(
        _ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath
    ) -> Bool {
        guard selectionMode(at: indexPath) != .none, row(at: indexPath)?.isSelectionDisabled != true
        else {
            return false
        }
        return collectionDelegate?.collectionView?(collectionView, shouldSelectItemAt: indexPath)
            ?? true
    }

    /// 根据分区选择模式、条目禁用状态和外部代理判断是否允许取消选择。
    public func collectionView(
        _ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath
    ) -> Bool {
        guard selectionMode(at: indexPath) != .none, row(at: indexPath)?.isSelectionDisabled != true
        else {
            return false
        }
        return collectionDelegate?.collectionView?(collectionView, shouldDeselectItemAt: indexPath)
            ?? true
    }

    /// 根据条目的交互配置与外部代理判断是否允许高亮。
    public func collectionView(
        _ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath
    ) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        let allowsListKitHighlight =
            row.hasAutomaticHighlightIntent
            || (!row.isSelectionDisabled && selectionMode(at: indexPath) != .none)
        guard allowsListKitHighlight || collectionDelegateHasHighlightIntent else { return false }
        return collectionDelegate?.collectionView?(collectionView, shouldHighlightItemAt: indexPath)
            ?? true
    }

    /// 将高亮状态通知条目，并转发外部代理。
    public func collectionView(
        _ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath
    ) {
        if let row = row(at: indexPath) {
            row.highlightChangeHandler?(true, context(for: indexPath, identity: row.identity))
        }
        collectionDelegate?.collectionView?(collectionView, didHighlightItemAt: indexPath)
    }

    /// 将取消高亮状态通知条目，并转发外部代理。
    public func collectionView(
        _ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath
    ) {
        if let row = row(at: indexPath) {
            row.highlightChangeHandler?(false, context(for: indexPath, identity: row.identity))
        }
        collectionDelegate?.collectionView?(collectionView, didUnhighlightItemAt: indexPath)
    }

    /// 显式按行判断 primary action，避免 UIKit 把普通多选点击视为独占选择。
    /// 外部代理的显式判断优先；未指定时根据 Row 或代理是否提供动作推断。
    @available(iOS 16.0, tvOS 16.0, *)
    public func collectionView(
        _ collectionView: UICollectionView, canPerformPrimaryActionForItemAt indexPath: IndexPath
    ) -> Bool {
        guard let row = row(at: indexPath) else { return false }
        if let allowed = collectionDelegate?.collectionView?(
            collectionView, canPerformPrimaryActionForItemAt: indexPath)
        {
            return allowed
        }
        return row.primaryActionHandler != nil
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:performPrimaryActionForItemAt:)))
    }

    /// 执行条目的主要操作处理器，并转发外部代理。
    @available(iOS 16.0, tvOS 16.0, *)
    public func collectionView(
        _ collectionView: UICollectionView, performPrimaryActionForItemAt indexPath: IndexPath
    ) {
        if let row = row(at: indexPath) {
            row.primaryActionHandler?(context(for: indexPath, identity: row.identity))
        }
        collectionDelegate?.collectionView?(collectionView, performPrimaryActionForItemAt: indexPath)
    }

    /// 优先使用条目的焦点配置，再查询外部代理；未指定时允许获取焦点。
    public func collectionView(
        _ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath
    ) -> Bool {
        row(at: indexPath)?.isFocusable
            ?? collectionDelegate?.collectionView?(collectionView, canFocusItemAt: indexPath)
            ?? true
    }

    /// 按条目配置、外部代理和集合视图设置的顺序解析焦点是否带动选择。
    @available(iOS 15.0, tvOS 15.0, *)
    public func collectionView(
        _ collectionView: UICollectionView, selectionFollowsFocusForItemAt indexPath: IndexPath
    ) -> Bool {
        row(at: indexPath)?.selectionFollowsFocus
            ?? collectionDelegate?.collectionView?(
                collectionView, selectionFollowsFocusForItemAt: indexPath)
            ?? collectionView.selectionFollowsFocus
    }

    /// 优先使用条目的弹簧加载配置，再查询外部代理；未指定时返回 `true`。
    public func collectionView(
        _ collectionView: UICollectionView,
        shouldSpringLoadItemAt indexPath: IndexPath,
        with context: any UISpringLoadedInteractionContext
    ) -> Bool {
        row(at: indexPath)?.isSpringLoadingEnabled
            ?? collectionDelegate?.collectionView?(
                collectionView, shouldSpringLoadItemAt: indexPath, with: context)
            ?? true
    }

    /// 检查分区是否启用多选交互、处于多选模式且条目可选，再查询外部代理。
    public func collectionView(
        _ collectionView: UICollectionView,
        shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) -> Bool {
        guard
            sections[safe: indexPath.section]?.allowsMultipleSelectionInteraction == true,
            selectionMode(at: indexPath) == .multiple,
            row(at: indexPath)?.isSelectionDisabled != true
        else { return false }
        return collectionDelegate?.collectionView?(
            collectionView,
            shouldBeginMultipleSelectionInteractionAt: indexPath
        ) ?? true
    }

    /// 向外部代理转发多选交互开始通知。
    public func collectionView(
        _ collectionView: UICollectionView,
        didBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) {
        collectionDelegate?.collectionView?(
            collectionView, didBeginMultipleSelectionInteractionAt: indexPath)
    }

    /// 向外部代理转发多选交互结束通知。
    public func collectionViewDidEndMultipleSelectionInteraction(_ collectionView: UICollectionView) {
        collectionDelegate?.collectionViewDidEndMultipleSelectionInteraction?(collectionView)
    }

    /// 保存正在显示的条目描述，并分发显示事件。
    public func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        scheduleOrthogonalOffsetRestoration()
        if let row = row(at: indexPath) {
            displayedRowsByCell[ObjectIdentifier(cell)] = row
            configureRowDragDrop(on: cell, row: row)
            row.displayHandler?(cell, context(for: indexPath, identity: row.identity))
        }
        displayDelegate?.collectionView?(collectionView, willDisplay: cell, forItemAt: indexPath)
        if !sameObject(displayDelegate, collectionDelegate) {
            collectionDelegate?.collectionView?(collectionView, willDisplay: cell, forItemAt: indexPath)
        }
    }

    /// 优先使用显示时保存的条目描述分发结束显示事件，避免位置变化后关联到其他条目。
    public func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        configureRowDragDrop(on: cell, row: nil)
        let row = displayedRowsByCell.removeValue(forKey: ObjectIdentifier(cell)) ?? row(at: indexPath)
        if let row {
            row.endDisplayHandler?(cell, context(for: indexPath, identity: row.identity))
        }
        displayDelegate?.collectionView?(collectionView, didEndDisplaying: cell, forItemAt: indexPath)
        if !sameObject(displayDelegate, collectionDelegate) {
            collectionDelegate?.collectionView?(
                collectionView, didEndDisplaying: cell, forItemAt: indexPath)
        }
    }

    /// 保存附属视图的描述与业务条目位置，并分发显示事件。
    ///
    /// 业务回调使用所属条目的位置，UIKit 代理继续收到实际附属视图地址。
    public func collectionView(
        _ collectionView: UICollectionView,
        willDisplaySupplementaryView view: UICollectionReusableView,
        forElementKind elementKind: String,
        at indexPath: IndexPath
    ) {
        if let supplementary = supplementary(kind: elementKind, at: indexPath) {
            displayedSupplementariesByView[ObjectIdentifier(view)] = supplementary
            let itemPath = supplementaryItemIndexPath(kind: elementKind, at: indexPath)
            displayedSupplementaryIndexPaths[ObjectIdentifier(view)] = itemPath
            supplementary.displayHandler?(view, context(for: itemPath, identity: supplementary.identity))
        }
        displayDelegate?.collectionView?(
            collectionView,
            willDisplaySupplementaryView: view,
            forElementKind: elementKind,
            at: indexPath
        )
        if !sameObject(displayDelegate, collectionDelegate) {
            collectionDelegate?.collectionView?(
                collectionView,
                willDisplaySupplementaryView: view,
                forElementKind: elementKind,
                at: indexPath
            )
        }
    }

    /// 使用显示时保存的附属视图描述和业务位置分发结束显示事件，并清理记录。
    public func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplayingSupplementaryView view: UICollectionReusableView,
        forElementOfKind elementKind: String,
        at indexPath: IndexPath
    ) {
        let supplementary =
            displayedSupplementariesByView.removeValue(forKey: ObjectIdentifier(view))
            ?? supplementary(kind: elementKind, at: indexPath)
        let itemPath = displayedSupplementaryIndexPaths.removeValue(forKey: ObjectIdentifier(view))
            ?? supplementaryItemIndexPath(kind: elementKind, at: indexPath)
        if let supplementary {
            supplementary.endDisplayHandler?(
                view, context(for: itemPath, identity: supplementary.identity))
        }
        displayDelegate?.collectionView?(
            collectionView,
            didEndDisplayingSupplementaryView: view,
            forElementOfKind: elementKind,
            at: indexPath
        )
        if !sameObject(displayDelegate, collectionDelegate) {
            collectionDelegate?.collectionView?(
                collectionView,
                didEndDisplayingSupplementaryView: view,
                forElementOfKind: elementKind,
                at: indexPath
            )
        }
    }

    /// 保存预取条目的描述，并依次调用条目级与批量预取处理器。
    public func collectionView(
        _ collectionView: UICollectionView,
        prefetchItemsAt indexPaths: [IndexPath]
    ) {
        var contexts: [ListContext] = []
        for indexPath in indexPaths {
            guard let row = row(at: indexPath) else { continue }
            prefetchedRowsByIndexPath[indexPath] = row
            let rowContext = context(for: indexPath, identity: row.identity)
            contexts.append(rowContext)
            row.prefetchHandler?(rowContext)
        }
        if !contexts.isEmpty { prefetchItemsHandler?(contexts) }
    }

    /// 使用预取时保存的条目描述分发取消事件，并清理对应记录。
    public func collectionView(
        _ collectionView: UICollectionView,
        cancelPrefetchingForItemsAt indexPaths: [IndexPath]
    ) {
        var contexts: [ListContext] = []
        for indexPath in indexPaths {
            guard let row = prefetchedRowsByIndexPath.removeValue(forKey: indexPath) ?? row(at: indexPath)
            else {
                continue
            }
            let rowContext = context(for: indexPath, identity: row.identity)
            contexts.append(rowContext)
            row.cancelPrefetchHandler?(rowContext)
        }
        if !contexts.isEmpty { cancelPrefetchingItemsHandler?(contexts) }
    }

    /// 优先使用条目的菜单配置，再查询外部代理，并记录菜单关联的条目身份。
    @available(iOS, introduced: 13.0, deprecated: 16.0)
    public func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        pruneContextMenuSessions()
        let target = row(at: indexPath).map {
            CollectionContextMenuTarget(row: $0, indexPath: indexPath)
        }
        let configuration =
            target.flatMap {
                $0.row.contextMenuProvider?(context(for: indexPath, identity: $0.row.identity), point)
            }
            ?? collectionDelegate?.collectionView?(
                collectionView, contextMenuConfigurationForItemAt: indexPath, point: point
            )
        registerContextMenu(configuration, targets: target.map { [$0] } ?? [])
        return configuration
    }

    /// 依次尝试批量菜单提供者、首个条目提供者及外部代理，并记录菜单会话。
    ///
    /// 外部代理实现多项配置回调时，保留其返回值，包括用于阻止菜单交互的 `nil`。
    /// 仅在未实现该回调且存在目标位置时，查询旧版单项配置回调。
    @available(iOS 16.0, tvOS 17.0, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        pruneContextMenuSessions()
        let targets = indexPaths.compactMap { indexPath in
            row(at: indexPath).map { CollectionContextMenuTarget(row: $0, indexPath: indexPath) }
        }
        // 按优先级惰性求值，未采用的 provider 不应创建配置或产生副作用。
        var configuration =
            contextMenuItemsProvider?(
                targets.map {
                    context(for: $0.indexPath, identity: $0.row.identity)
                }, point) ?? targets.first.flatMap {
                $0.row.contextMenuProvider?(context(for: $0.indexPath, identity: $0.row.identity), point)
            }
        if configuration == nil {
            if let provider = collectionDelegate?.collectionView(_:contextMenuConfigurationForItemsAt:point:) {
                configuration = provider(collectionView, indexPaths, point)
            } else {
                configuration = indexPaths.first.flatMap {
                    collectionDelegate?.collectionView?(
                        collectionView, contextMenuConfigurationForItemAt: $0, point: point
                    )
                }
            }
        }
        registerContextMenu(configuration, targets: targets)
        return configuration
    }

    /// 返回菜单会话中指定条目的高亮预览，未提供时查询外部代理。
    ///
    /// 代理实现逐项预览回调时，原样返回其结果；`nil` 表示交由系统处理。
    /// 仅在未实现逐项回调时查询旧版预览回调。
    @available(iOS 16.0, tvOS 17.0, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        if let preview = contextMenuPreview(configuration, indexPath: indexPath, highlighting: true) {
            return preview
        }
        if let provider = collectionDelegate?.collectionView(_:contextMenuConfiguration:highlightPreviewForItemAt:) {
            return provider(collectionView, configuration, indexPath)
        }
        return collectionDelegate?.collectionView?(
            collectionView, previewForHighlightingContextMenuWithConfiguration: configuration
        )
    }

    /// 返回菜单会话中指定条目的收起预览，未提供时查询外部代理。
    ///
    /// 代理实现逐项预览回调时，原样返回其结果；`nil` 表示交由系统处理。
    /// 仅在未实现逐项回调时查询旧版预览回调。
    @available(iOS 16.0, tvOS 17.0, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        if let preview = contextMenuPreview(configuration, indexPath: indexPath, highlighting: false) {
            return preview
        }
        if let provider = collectionDelegate?.collectionView(_:contextMenuConfiguration:dismissalPreviewForItemAt:) {
            return provider(collectionView, configuration, indexPath)
        }
        return collectionDelegate?.collectionView?(
            collectionView, previewForDismissingContextMenuWithConfiguration: configuration
        )
    }

    /// 分发菜单预览提交事件，并将系统动画协调器传给处理器与外部代理。
    @available(iOS 13.0, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating
    ) {
        if let target = contextMenuSession(for: configuration)?.targets.first,
            let indexPath = dataSource.indexPath(for: target.row.identity)
        {
            target.row.contextMenuCommitHandler?(
                context(for: indexPath, identity: target.row.identity), configuration, animator
            )
        }
        collectionDelegate?.collectionView?(
            collectionView, willPerformPreviewActionForMenuWith: configuration, animator: animator
        )
    }

    /// 返回当前菜单关联条目的高亮预览，未提供时查询外部代理。
    @available(iOS, introduced: 13.0, deprecated: 16.0)
    public func collectionView(
        _ collectionView: UICollectionView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        contextMenuPreview(configuration, highlighting: true)
            ?? collectionDelegate?.collectionView?(
                collectionView, previewForHighlightingContextMenuWithConfiguration: configuration
            )
    }

    /// 返回当前菜单关联条目的收起预览，未提供时查询外部代理。
    @available(iOS, introduced: 13.0, deprecated: 16.0)
    public func collectionView(
        _ collectionView: UICollectionView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        contextMenuPreview(configuration, highlighting: false)
            ?? collectionDelegate?.collectionView?(
                collectionView, previewForDismissingContextMenuWithConfiguration: configuration
            )
    }

    /// 分发即将显示通知；已删除的行仍使用原始上下文参与生命周期收尾。
    @available(iOS 13.2, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        if let target = contextMenuSession(for: configuration)?.targets.first {
            target.row.contextMenuWillDisplayHandler?(
                contextMenuContext(for: target), configuration, animator)
        }
        collectionDelegate?.collectionView?(
            collectionView, willDisplayContextMenu: configuration, animator: animator
        )
    }

    /// 分发即将结束通知，并在消失动画完成后仅移除本次会话。
    @available(iOS 13.2, *)
    public func collectionView(
        _ collectionView: UICollectionView,
        willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let session = contextMenuSession(for: configuration)
        if let target = session?.targets.first {
            target.row.contextMenuWillEndHandler?(
                contextMenuContext(for: target), configuration, animator)
        }
        collectionDelegate?.collectionView?(
            collectionView, willEndContextMenuInteraction: configuration, animator: animator
        )
        guard let session else { return }
        let key = ObjectIdentifier(configuration)
        let token = session.token
        // 不捕获 configuration 或 Row；旧动画 completion 不得清理重入创建的新会话。
        let cleanup: @MainActor () -> Void = { [weak self] in
            guard self?.contextMenuSessions[key]?.token == token else { return }
            self?.contextMenuSessions.removeValue(forKey: key)
        }
        if let animator {
            animator.addCompletion(cleanup)
        } else {
            cleanup()
        }
    }

    /// 清扫创建后未展示、且已由 UIKit 释放配置的会话。
    private func pruneContextMenuSessions() {
        contextMenuSessions = contextMenuSessions.filter { $0.value.configuration != nil }
    }

    /// 以配置对象身份关联捕获的 Row，不读取或修改业务 identifier。
    private func registerContextMenu(
        _ configuration: UIContextMenuConfiguration?, targets: [CollectionContextMenuTarget]
    ) {
        guard let configuration else { return }
        contextMenuSessions[ObjectIdentifier(configuration)] = CollectionContextMenuSession(
            configuration: configuration, targets: targets
        )
    }

    /// 校验弱引用以拒绝已释放对象地址复用产生的错误匹配。
    private func contextMenuSession(for configuration: UIContextMenuConfiguration)
        -> CollectionContextMenuSession?
    {
        guard let session = contextMenuSessions[ObjectIdentifier(configuration)],
            session.configuration === configuration
        else { return nil }
        return session
    }

    /// 生命周期优先使用稳定身份对应的当前位置；删除后保留原始位置供业务清理。
    private func contextMenuContext(for target: CollectionContextMenuTarget) -> ListContext {
        context(
            for: dataSource.indexPath(for: target.row.identity) ?? target.indexPath,
            identity: target.row.identity
        )
    }

    /// 预览只使用本次会话捕获且仍存在的 Row，避免复用后的 cell 触发其他行的闭包。
    private func contextMenuPreview(
        _ configuration: UIContextMenuConfiguration,
        indexPath: IndexPath? = nil,
        highlighting: Bool
    ) -> UITargetedPreview? {
        guard let session = contextMenuSession(for: configuration) else { return nil }
        let target: CollectionContextMenuTarget?
        if let indexPath {
            target = session.targets.first { dataSource.indexPath(for: $0.row.identity) == indexPath }
        } else {
            target = session.targets.first
        }
        guard let target, let currentIndexPath = dataSource.indexPath(for: target.row.identity) else {
            return nil
        }
        let provider =
            highlighting
            ? target.row.contextMenuHighlightPreviewProvider
            : target.row.contextMenuDismissalPreviewProvider
        return provider?(context(for: currentIndexPath, identity: target.row.identity), configuration)
    }

    /// 返回条目逻辑起始侧的滑动操作配置，未提供时返回 `nil`。
    public func collectionView(
        _ collectionView: UICollectionView,
        leadingSwipeActionsConfigurationForItemAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let row = row(at: indexPath) else { return nil }
        return row.leadingSwipeActionsProvider?(context(for: indexPath, identity: row.identity))
    }

    /// 返回条目逻辑结束侧的滑动操作配置，未提供时返回 `nil`。
    public func collectionView(
        _ collectionView: UICollectionView,
        trailingSwipeActionsConfigurationForItemAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let row = row(at: indexPath) else { return nil }
        return row.trailingSwipeActionsProvider?(context(for: indexPath, identity: row.identity))
    }

    /// 转发滚动位置变化通知；滚动代理与列表代理为同一对象时仅通知一次。
    ///
    /// 应用快照期间忽略此通知。
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isApplyingSnapshot else { return }
        scrollDelegate?.scrollViewDidScroll?(scrollView)
        if !sameObject(scrollDelegate, collectionDelegate) {
            collectionDelegate?.scrollViewDidScroll?(scrollView)
        }
    }

    /// 转发即将开始拖动通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if let collectionView, scrollView === collectionView {
            refreshVerticalIndicatorInsets(in: collectionView)
        }
        scrollDelegate?.scrollViewWillBeginDragging?(scrollView)
        if !sameObject(scrollDelegate, collectionDelegate) {
            collectionDelegate?.scrollViewWillBeginDragging?(scrollView)
        }
    }

    /// 转发拖动结束及是否继续减速通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        scrollDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
        if !sameObject(scrollDelegate, collectionDelegate) {
            collectionDelegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
        }
    }

    /// 转发减速结束通知；滚动代理与列表代理为同一对象时仅通知一次。
    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        scrollDelegate?.scrollViewDidEndDecelerating?(scrollView)
        if !sameObject(scrollDelegate, collectionDelegate) {
            collectionDelegate?.scrollViewDidEndDecelerating?(scrollView)
        }
    }

    /// 返回系统分区索引标题；已使用自定义索引控件或没有有效标题时返回 `nil`。
    public func indexTitles(for collectionView: UICollectionView) -> [String]? {
        guard sectionIndexView == nil else { return nil }
        indexTitleEntries = makeIndexTitleEntries()
        let titles = indexTitleEntries.map(\.title)
        return titles.isEmpty ? nil : titles
    }

    /// 将索引标题解析为当前快照中的条目位置；原记录失效时重新查找。
    public func collectionView(
        _ collectionView: UICollectionView,
        indexPathForIndexTitle title: String,
        at index: Int
    ) -> IndexPath {
        if let entry = indexTitleEntries[safe: index],
            entry.title == title,
            let indexPath = dataSource.indexPath(for: entry.identity)
        {
            return indexPath
        }

        indexTitleEntries = makeIndexTitleEntries()
        if let entry = indexTitleEntries.first(where: { $0.title == title }),
            let indexPath = dataSource.indexPath(for: entry.identity)
        {
            return indexPath
        }

        return firstVisibleItemIndexPath() ?? IndexPath(item: 0, section: 0)
    }

    private func refreshSectionIndexView() {
        guard let sectionIndexView else { return }
        let entries = makeIndexTitleEntries()
        sectionIndexView.update(titles: entries.map(\.title)) { [weak self] index in
            guard let self, let collectionView = self.collectionView,
                !self.isApplyingSnapshot, let entry = entries[safe: index],
                let path = self.dataSource.indexPath(for: entry.identity)
            else { return }
            collectionView.layoutIfNeeded()
            let header = collectionView.collectionViewLayout.layoutAttributesForSupplementaryView(
                ofKind: UICollectionView.elementKindSectionHeader,
                at: IndexPath(item: 0, section: path.section)
            )
            guard let item = collectionView.layoutAttributesForItem(at: path) else { return }
            let top = min(header?.frame.minY ?? item.frame.minY, item.frame.minY)
            let minimum = -collectionView.adjustedContentInset.top
            let maximum = max(
                minimum,
                collectionView.contentSize.height - collectionView.bounds.height
                    + collectionView.adjustedContentInset.bottom)
            collectionView.setContentOffset(
                CGPoint(
                    x: collectionView.contentOffset.x,
                    y: min(maximum, max(minimum, top - collectionView.adjustedContentInset.top))),
                animated: false)
        }
    }

    private func makeIndexTitleEntries() -> [CollectionIndexTitleEntry] {
        sections.compactMap { section in
            guard let title = section.indexTitle,
                let row = section.rows.first,
                dataSource.indexPath(for: row.identity) != nil
            else { return nil }
            return CollectionIndexTitleEntry(title: title, identity: row.identity)
        }
    }

    private func firstVisibleItemIndexPath() -> IndexPath? {
        for section in sections {
            for row in section.rows {
                if let indexPath = dataSource.indexPath(for: row.identity) {
                    return indexPath
                }
            }
        }
        return nil
    }

    /// 返回布局代理提供的条目尺寸，否则使用流式布局尺寸或自动尺寸。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, sizeForItemAt: indexPath)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize
            ?? UICollectionViewFlowLayout.automaticSize
    }

    /// 返回布局代理提供的分区内边距，否则使用流式布局内边距或零。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        insetForSectionAt section: Int
    ) -> UIEdgeInsets {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, insetForSectionAt: section)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.sectionInset
            ?? .zero
    }

    /// 返回布局代理提供的最小行间距，否则使用流式布局行间距或零。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        minimumLineSpacingForSectionAt section: Int
    ) -> CGFloat {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, minimumLineSpacingForSectionAt: section)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.minimumLineSpacing
            ?? 0
    }

    /// 返回布局代理提供的最小条目间距，否则使用流式布局间距或零。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        minimumInteritemSpacingForSectionAt section: Int
    ) -> CGFloat {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, minimumInteritemSpacingForSectionAt: section)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.minimumInteritemSpacing
            ?? 0
    }

    /// 返回布局代理提供的页眉参考尺寸，否则使用流式布局设置或零尺寸。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        referenceSizeForHeaderInSection section: Int
    ) -> CGSize {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, referenceSizeForHeaderInSection: section)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.headerReferenceSize
            ?? .zero
    }

    /// 返回布局代理提供的页脚参考尺寸，否则使用流式布局设置或零尺寸。
    public func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        referenceSizeForFooterInSection section: Int
    ) -> CGSize {
        resolvedLayoutDelegate?.collectionView?(
            collectionView, layout: collectionViewLayout, referenceSizeForFooterInSection: section)
            ?? (collectionViewLayout as? UICollectionViewFlowLayout)?.footerReferenceSize
            ?? .zero
    }

    /// 返回指定 section index 当前对应的 section id。
    ///
    /// - Parameter sectionIndex: section 在当前 snapshot 中的位置。
    /// - Returns: 越界时返回 `nil`。
    public func sectionIdentifier(at sectionIndex: Int) -> SectionID? {
        sections[safe: sectionIndex]?.id
    }

    /// 返回指定 section index 当前 row 数量，越界时返回 0。
    ///
    /// - Parameter sectionIndex: section 在当前 snapshot 中的位置。
    /// - Returns: section 内 row 数量；越界时返回 0。
    public func sectionItemsCount(at sectionIndex: Int) -> Int {
        sections[safe: sectionIndex]?.rows.count ?? 0
    }

    /// 返回指定 section 当前的 row 数量。
    ///
    /// - Parameter sectionID: 要查询的 section id。
    /// - Returns: section 内 row 数量；不存在时返回 0。
    public func itemCount(in sectionID: SectionID) -> Int {
        sections.first { $0.id == sectionID }?.rows.count ?? 0
    }

    /// 返回 section 当前所在位置。
    public func sectionIndex(for sectionID: SectionID) -> Int? {
        sections.firstIndex { $0.id == sectionID }
    }

    /// 返回当前位置对应的稳定展示身份。
    public func itemIdentity(at indexPath: IndexPath) -> AnyListIdentity? {
        row(at: indexPath)?.identity
    }

    /// 返回当前位置对应的强类型 row id。
    public func rowIdentifier<RowID>(
        at indexPath: IndexPath,
        as type: RowID.Type = RowID.self
    ) -> RowID? where RowID: Hashable & Sendable {
        itemIdentity(at: indexPath)?.rowID.typed(type)
    }

    /// 根据完整展示身份查询当前快照中的可见位置；折叠隐藏的后代返回 nil。
    public func indexPath(for identity: AnyListIdentity) -> IndexPath? {
        dataSource.indexPath(for: identity)
    }

    /// 判断当前描述树是否仍包含指定展示身份。
    public func contains(_ identity: AnyListIdentity) -> Bool {
        rowsByIdentity[identity] != nil
    }

    /// 根据 row id 查询当前 indexPath。
    ///
    /// - Parameters:
    ///   - rowID: row 的稳定 id。
    ///   - sectionID: 可选的 section id；为 `nil` 时查询所有 section。
    /// - Returns: 当前快照中匹配 row id 的位置，折叠隐藏的后代不包含在内。
    public func indexPaths<RowID>(
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil
    ) -> [IndexPath] where RowID: Hashable & Sendable {
        let targetRowID = AnyListID(rowID)
        let targetSectionID = sectionID.map(AnyListID.init)
        let snapshot = dataSource.snapshot()
        return snapshot.itemIdentifiers.compactMap { identity in
            guard identity.rowID == targetRowID,
                targetSectionID == nil || snapshot.sectionIdentifier(containingItem: identity) == targetSectionID
            else { return nil }
            return dataSource.indexPath(for: identity)
        }
    }

    /// 滚动到指定 section 或全列表的最后一个 row。
    ///
    /// - Parameters:
    ///   - sectionID: 可选的 section id；为 `nil` 时滚动到全列表最后一项。
    ///   - scrollPosition: 目标 item 在 collection view 中的滚动位置。
    ///   - animated: 是否使用滚动动画。
    /// - Returns: 找到可滚动目标并发起滚动时返回 `true`。
    @discardableResult
    public func scrollToLastItem(
        in sectionID: SectionID? = nil,
        at scrollPosition: UICollectionView.ScrollPosition = .bottom,
        animated: Bool = true
    ) -> Bool {
        guard let indexPath = lastItemIndexPath(inAnySectionID: sectionID.map(AnyListID.init)) else { return false }
        return performExplicitScroll(to: indexPath, at: scrollPosition, animated: animated)
    }

    /// 解析业务 kind 和所属 item 位置，得到实际 UIKit supplementary 地址。
    /// measured 多 line Grid 中，同一业务 kind 对应多个实际 kind，且各自独立编号。
    /// 返回值只适用于当前已解析布局；布局、方向或数据改变后应重新查询。未启用的 kind 返回 nil。
    /// item 徽章要求所属条目存在；边界只接受第 0 项的位置，包括空分区。
    public func supplementaryElement(ofKind kind: String, at indexPath: IndexPath) -> ListSupplementaryElement? {
        guard indexPath.count == 2, let section = sections[safe: indexPath.section], indexPath.item >= 0,
            section.supplementaries.contains(where: { $0.kind == kind }) else { return nil }
        let sectionID = AnyListID(section.id)
        guard let collectionView, resolvedCollectionLayout === collectionView.collectionViewLayout,
            indexPath.section < collectionView.numberOfSections,
            let activeKinds = activeSupplementaryKinds[sectionID] else { return nil }
        if activeKinds.boundaries.contains(kind) {
            return indexPath.item == 0 ? .init(elementKind: kind, indexPath: indexPath) : nil
        }
        guard indexPath.item < collectionView.numberOfItems(inSection: indexPath.section) else { return nil }
        // 自定义 group 内手工安装的徽章没有声明元数据，当前可见的 UIKit 视图可确认其实际地址。
        if !activeKinds.items.contains(kind) {
            guard activeKinds.isCustom,
                collectionView.supplementaryView(forElementKind: kind, at: indexPath) != nil else { return nil }
        }
        if let aliases = activeSupplementaryAliases[sectionID]?[kind] {
            for actual in aliases {
                if let path = supplementaryAliases[actual]?.supplementaryIndexPath(for: indexPath) {
                    return .init(elementKind: actual, indexPath: path)
                }
            }
            return nil
        }
        return .init(elementKind: kind, indexPath: indexPath)
    }

    /// 轻量重配当前可见 supplementary view。
    ///
    /// - Parameters:
    ///   - kind: 业务 supplementary kind；映射布局会匹配该 kind 的所有实际 UIKit 地址。
    ///   - sectionID: 可选的 section id；为 `nil` 时匹配所有 section。
    /// - Returns: 实际重配的可见 supplementary view 数量。
    @discardableResult
    public func reconfigureVisibleSupplementaries(
        ofKind kind: String,
        in sectionID: SectionID? = nil
    ) -> Int {
        reconfigureVisibleSupplementaries(ofKind: kind, in: sectionID, matchingIndexPaths: nil)
    }

    /// 轻量重配当前可见 item-level supplementary view。
    ///
    /// - Parameters:
    ///   - kind: 业务 supplementary kind；映射布局会匹配该 kind 的所有实际 UIKit 地址。
    ///   - rowID: row 的稳定 id。
    ///   - sectionID: 可选的 section id；为 `nil` 时匹配所有 section。
    /// - Returns: 实际重配的可见 supplementary view 数量。
    @discardableResult
    public func reconfigureVisibleSupplementaries<RowID>(
        ofKind kind: String,
        forRowID rowID: RowID,
        in sectionID: SectionID? = nil
    ) -> Int where RowID: Hashable & Sendable {
        let targetIndexPaths = Set(indexPaths(forRowID: rowID, in: sectionID))
        guard !targetIndexPaths.isEmpty else { return 0 }
        return reconfigureVisibleSupplementaries(
            ofKind: kind,
            in: sectionID,
            matchingIndexPaths: targetIndexPaths
        )
    }

    /// 创建由当前 Section 值驱动的布局。apply 后无需重新赋值 layout。
    ///
    /// Grid 自动跟随 configuration 的方向；显式 orthogonalScrolling 后内容方向与外层垂直。
    /// 分区解析返回 `nil` 时，使用默认单轨道估算网格作为回退。
    public func makeCompositionalLayout(
        configuration: ListCompositionalLayoutConfiguration = .init(),
        diagnostics: ListDiagnosticsOptions = .debugDefault
    ) -> UICollectionViewCompositionalLayout {
        lastLayoutDiagnostics = []
        let direction = ListLayoutDirectionSource(initial: configuration.scrollDirection ?? .vertical)
        let layout = ListCollectionLayout(
            listSectionProvider: { [weak self] index, environment in
                MainActor.assumeIsolated {
                    self?.makeCompositionalSection(
                        for: index, environment: environment,
                        scrollDirection: direction.current, diagnostics: diagnostics)
                        ?? ListSectionLayout.defaultLayout.makeCompositionalSection(
                            environment: environment, itemSupplementaries: [],
                            scrollDirection: direction.current)
                }
            }, configuration: configuration.makeConfiguration(),
            verticalIndicatorInsets: verticalIndicatorInsets)
        direction.layout = layout
        layout.directionSource = direction
        registerDecorations(on: layout, sections: sections)
        return layout
    }

    /// 所有来源共用的解析入口。必须传入本次 provider 的真实环境，不能缓存 UIKit section。
    /// 自行创建外层 layout 时，typed decoration 仍须注册到该 layout；adapter.apply 会注册到当前 layout。
    ///
    /// - Parameters:
    ///   - sectionIndex: 当前数据中的 Section 索引。
    ///   - environment: 本次 section provider 收到的真实布局环境。
    ///   - scrollDirection: 外层 collection layout 的实际滚动方向，默认 `.vertical`。
    ///     此参数用于解析与校验，不会修改外层 layout；自行创建横向 layout 时必须传入 `.horizontal`。
    ///     Grid 根据此方向及自身的正交配置解析实际内容方向。
    ///   - diagnostics: 诊断处理方式。尺寸约束等错误按此配置处理；`.disabled` 不记录诊断，
    ///     但仍拒绝无效布局，`.assertion` 会调用 `assertionFailure`。
    /// - Returns: 解析后的 Section；索引不存在或布局无效时返回 `nil`。
    public func makeCompositionalSection(
        for sectionIndex: Int,
        environment: any NSCollectionLayoutEnvironment,
        scrollDirection: ListAxis = .vertical,
        diagnostics: ListDiagnosticsOptions = .debugDefault
    ) -> NSCollectionLayoutSection? {
        lastLayoutDiagnostics = []
        guard let section = sections[safe: sectionIndex] else { return nil }
        let environment: any NSCollectionLayoutEnvironment = layoutDirection == .unspecified
            ? environment : ListDirectionLayoutEnvironment(environment, direction: layoutDirection)
        let currentLayout = collectionView?.collectionViewLayout as? UICollectionViewCompositionalLayout
        if resolvedCollectionLayout !== currentLayout {
            clearResolvedLayoutState()
            resolvedCollectionLayout = currentLayout
        }
        activeSupplementaryAliases[AnyListID(section.id)] = [:]
        activeSupplementaryKinds[AnyListID(section.id)] = .init(items: [], boundaries: [], isCustom: false)
        layoutEnvironments[AnyListID(section.id)] = environment
        var source = section.layoutSource
        var depth = 0
        while case .environment(let selector) = source {
            guard depth < 32 else {
                recordLayoutDiagnostics(
                    [
                        .init(kind: .invalidLayout, message: "ListKit: environment layout recursion exceeds 32")
                    ], options: diagnostics)
                return nil
            }
            source = selector.resolve(environment) ?? .builtIn(.defaultLayout)
            depth += 1
        }
        guard let options = source.options else { return nil }
        if case .builtIn(.waterfallConfiguration) = source {
            measuredSectionIDs.insert(AnyListID(section.id))
        } else {
            measuredSectionIDs.remove(AnyListID(section.id))
        }
        let isCustom: Bool
        if case .custom = source { isCustom = true } else { isCustom = false }
        var issues = options.issues(in: section, custom: isCustom)
        let kinds = Set(section.supplementaries.map(\.kind))
        let containerSize = environment.container.effectiveContentSize
        if !containerSize.width.isFinite || !containerSize.height.isFinite {
            issues.append(
                .init(kind: .invalidLayout, message: "ListKit: layout environment requires finite container dimensions")
            )
        }
        if !issues.isEmpty {
            recordLayoutDiagnostics(issues, options: diagnostics)
            return nil
        }
        let itemSupplementaries: [NSCollectionLayoutSupplementaryItem] = options.items.compactMap { rule in
            kinds.contains(rule.kind) ? rule.makeItem() : nil
        }
        let layoutSection: NSCollectionLayoutSection
        switch source {
        case .environment: preconditionFailure("ListKit: unresolved environment layout")
        case .custom(let custom):
            layoutSection = custom.makeSection(
                .init(
                    section: section, sectionIndex: sectionIndex,
                    environment: environment, sectionInsets: options.sectionInsets,
                    itemSupplementaries: itemSupplementaries))
            if let requested = options.sectionInsets,
                layoutSection.contentInsets != requested.directionalEdgeInsets
            {
                recordLayoutDiagnostics(
                    [
                        .init(
                            kind: .invalidLayout,
                            message:
                                "ListKit: CustomLayout must use context.sectionInsets before building geometry")
                    ], options: diagnostics)
                return nil
            }
        case .builtIn(let layout):
            issues += ListDiagnostics.invalidSectionLayoutIssues(layout, sectionID: AnyListID(section.id))
            if case .gridConfiguration(let grid) = layout {
                if issues.isEmpty {
                    issues += grid.environmentValidationErrors(
                        in: environment, scrollDirection: scrollDirection
                    ).map {
                        .init(kind: .invalidLayout, message: "ListKit: section \(section.id): \($0)")
                    }
                }
                if issues.isEmpty && !itemSupplementaries.isEmpty
                    && !grid.supportsItemSupplementaries(in: environment, scrollDirection: scrollDirection)
                {
                    issues.append(
                        .init(
                            kind: .invalidLayout,
                            message:
                                "ListKit: heterogeneous grid tracks do not support repeated item supplementary kinds"
                        ))
                }
            }
            if let grid = layout.gridLayout, grid.itemMainAxisSize.isSelfSizing,
                case .count(let lines, _) = grid.grouping, lines > 1 {
                for content in section.supplementaries where itemSupplementaries.contains(where: { $0.elementKind == content.kind }) && !content.supportsElementKindMapping {
                    issues.append(.init(kind: .invalidLayout, message:
                        "ListKit: provider for \(content.kind) must accept elementKind and the UIKit indexPath for measured multi-line badges"))
                }
            }
            if layout.uiKitListLayout != nil && !itemSupplementaries.isEmpty {
                issues.append(
                    .init(
                        kind: .invalidLayout,
                        message: "ListKit: UIKitListLayout does not support item supplementaries"))
            }
            if !issues.isEmpty {
                recordLayoutDiagnostics(issues, options: diagnostics)
                return nil
            }
            if case .waterfallConfiguration(let waterfall) = layout {
                do {
                    guard !section.hasOutlineHierarchy, itemSupplementaries.isEmpty,
                        section.rows.allSatisfy({ $0.measurement != nil }) else {
                        throw ListWaterfallError("requires flat typed Rows without item supplementaries")
                    }
                    guard let collectionView else { return nil }
                    if cellMeasurements == nil { cellMeasurements = ListCellMeasurementCache() }
                    guard let cellMeasurements else { return nil }
                    layoutSection = try waterfall.makeSection(environment: environment,
                        scrollDirection: scrollDirection, itemCount: section.rows.count) { item, cross, axis in
                        let row = section.rows[item]
                        let context = ListContext(identity: row.identity,
                            indexPath: IndexPath(item: item, section: sectionIndex),
                            collectionView: collectionView, isMeasuring: true,
                            eventDispatcher: { _, _ in })
                        return try cellMeasurements.extent(for: row, crossExtent: cross,
                            axis: axis, context: context, environment: environment)
                    }
                } catch {
                    recordLayoutDiagnostics([.init(kind: .invalidLayout,
                        message: "ListKit: section \(section.id): \(error)")], options: diagnostics)
                    return nil
                }
            } else if let list = layout.uiKitListLayout {
                var configuration = list.makeConfiguration()
                configuration.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    guard let self, let collectionView = self.collectionView else { return nil }
                    return self.collectionView(
                        collectionView,
                        leadingSwipeActionsConfigurationForItemAt: indexPath
                    )
                }
                configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    guard let self, let collectionView = self.collectionView else { return nil }
                    return self.collectionView(
                        collectionView,
                        trailingSwipeActionsConfigurationForItemAt: indexPath
                    )
                }
                layoutSection = NSCollectionLayoutSection.list(
                    using: configuration, layoutEnvironment: environment)
            } else if let grid = layout.gridLayout, grid.itemMainAxisSize.isSelfSizing,
                case .count(let lines, _) = grid.grouping, lines > 1, !itemSupplementaries.isEmpty {
                let geometry = try! grid.geometry(in: environment, scrollDirection: scrollDirection)
                let rules = options.items.filter { kinds.contains($0.kind) }
                var aliases: [String: [String]] = [:]
                let perLine = (0..<lines).map { line in
                    rules.map { rule in
                        let content = section.supplementaries.first { $0.kind == rule.kind }!
                        let key = ListSupplementaryAliasKey(sectionID: AnyListID(section.id), kind: rule.kind,
                            presentationID: content.identity.presentationID, line: line,
                            lines: lines, tracks: geometry.tracks.count)
                        let actualKind: String
                        if let existing = supplementaryAliasKinds[key] { actualKind = existing }
                        else {
                            actualKind = "ListKit.ItemSupplementary.\(UUID().uuidString)"
                            supplementaryAliasKinds[key] = actualKind
                            supplementaryAliases[actualKind] = key
                        }
                        if let collectionView { content.register(collectionView, actualKind) }
                        aliases[rule.kind, default: []].append(actualKind)
                        return rule.makeItem(elementKind: actualKind)
                    }
                }
                activeSupplementaryAliases[AnyListID(section.id)] = aliases
                layoutSection = grid.makeSection(environment: environment,
                    itemSupplementaries: itemSupplementaries, scrollDirection: scrollDirection,
                    lineSupplementaries: perLine)
            } else {
                layoutSection = layout.makeCompositionalSection(
                    environment: environment, itemSupplementaries: itemSupplementaries,
                    scrollDirection: scrollDirection)
            }
        }
        if !isCustom, let insets = options.sectionInsets {
            layoutSection.contentInsets = insets.directionalEdgeInsets
        }
        for rule in options.boundaries {
            guard kinds.contains(rule.kind) else { continue }
            let kind = rule.kind
            let existing = layoutSection.boundarySupplementaryItems.filter { $0.elementKind == kind }
            if rule.geometry == nil {
                guard existing.count == 1 else {
                    recordLayoutDiagnostics(
                        [
                            .init(
                                kind: .invalidLayout,
                                message:
                                    "ListKit: CustomLayout must provide exactly one boundary for kind \(rule.kind)"
                            )
                        ], options: diagnostics)
                    return nil
                }
            } else {
                guard existing.isEmpty else {
                    recordLayoutDiagnostics(
                        [
                            .init(
                                kind: .conflictingSupplementaryLayout,
                                message: "ListKit: duplicate boundary geometry for kind \(rule.kind)")
                        ], options: diagnostics)
                    return nil
                }
                if let message = rule.resolutionError(environment: environment, insets: layoutSection.contentInsets) {
                    recordLayoutDiagnostics([
                        .init(kind: .invalidLayout, message: "ListKit: section \(section.id), boundary kind \(rule.kind): \(message)")
                    ], options: diagnostics)
                    return nil
                }
                if let item = rule.makeItem(
                    environment: environment, insets: layoutSection.contentInsets)
                {
                    layoutSection.boundarySupplementaryItems.append(item)
                }
            }
        }
        for rule in options.decorationRules(section.decorations) {
            guard let content = section.decorations.first(where: { $0.kind == rule.kind }) else {
                continue
            }
            guard !layoutSection.decorationItems.contains(where: {
                $0.elementKind == content.elementKind
            })
            else {
                recordLayoutDiagnostics(
                    [
                        .init(
                            kind: .invalidLayout,
                            message: "ListKit: section \(section.id): duplicate decoration elementKind \(content.elementKind) for kind \(rule.kind) (provider and framework)")
                    ], options: diagnostics)
                return nil
            }
            layoutSection.decorationItems.append(rule.makeItem(kind: content.elementKind))
        }
        activeSupplementaryKinds[AnyListID(section.id)] = ResolvedSupplementaryKinds(
            items: Set(itemSupplementaries.map(\.elementKind)),
            boundaries: Set(layoutSection.boundarySupplementaryItems.map(\.elementKind)),
            isCustom: isCustom)
        if layoutSection.orthogonalScrollingBehavior == .none {
            orthogonalSectionIDs.remove(AnyListID(section.id))
            orthogonalScrollStates.removeValue(forKey: AnyListID(section.id))
            pendingOrthogonalOffsets.removeValue(forKey: AnyListID(section.id))
        } else {
            orthogonalSectionIDs.insert(AnyListID(section.id))
        }
        if section.visibleItemsInvalidationHandler != nil {
            layoutSection.visibleItemsInvalidationHandler = { [weak self] items, offset, environment in
                MainActor.assumeIsolated {
                    self?.sections[safe: sectionIndex]?.visibleItemsInvalidationHandler?(
                        items, offset, environment)
                }
            }
        }
        return layoutSection
    }

    private func recordLayoutDiagnostics(
        _ issues: [ListDiagnosticsIssue],
        options: ListDiagnosticsOptions
    ) {
        guard !issues.isEmpty, options.mode != .disabled else { return }
        lastLayoutDiagnostics.append(contentsOf: issues)
        ListApplyLogger.logDiagnostics(issues: issues, options: options)

        if options.mode == .assertion {
            assertionFailure(issues.map(\.message).joined(separator: "\n"))
        }
    }

    private func rebuildLookupTables(in collectionView: UICollectionView) {
        rowsByIdentity = [:]
        supplementariesByKindAndSection = [:]

        for section in sections {
            let sectionID = AnyListID(section.id)
            for row in section.rows {
                row.register(collectionView)
                rowsByIdentity[row.identity] = row
            }
            for supplementary in section.supplementaries {
                supplementary.register(collectionView, supplementary.kind)
                supplementariesByKindAndSection[
                    SupplementaryKey(kind: supplementary.kind, sectionID: sectionID)] = supplementary
            }
        }
    }

    private func registerDecorationsIfNeeded() {
        guard let layout = collectionView?.collectionViewLayout else { return }
        registerDecorations(on: layout, sections: sections)
    }

    private func didReorder(
        _ transaction: NSDiffableDataSourceTransaction<AnyListID, AnyListIdentity>
    ) {
        let initialSnapshot = transaction.initialSnapshot
        let finalSnapshot = transaction.finalSnapshot
        let movedIdentities = transaction.difference.compactMap { change -> AnyListIdentity? in
            guard case .remove(_, let identity, associatedWith: let destination) = change,
                destination != nil
            else { return nil }
            return identity
        }
        let moves = movedIdentities.compactMap { identity -> (AnyListRow, IndexPath, IndexPath)? in
            guard
                let row = rowsByIdentity[identity],
                let source = Self.indexPath(for: identity, in: initialSnapshot),
                let destination = Self.indexPath(for: identity, in: finalSnapshot),
                source != destination
            else { return nil }
            return (row, source, destination)
        }

        for sectionIndex in sections.indices {
            let sectionID = AnyListID(sections[sectionIndex].id)
            sections[sectionIndex].rows = finalSnapshot.itemIdentifiers(inSection: sectionID).compactMap {
                rowsByIdentity[$0]
            }
        }
        moves.forEach { row, source, destination in
            row.moveHandler?(source, destination)
        }
    }

    private func applyOutlineSnapshots(
        generation: Int,
        previousExpansionStates: [AnyListID: ListOutlineExpansionState],
        animatedSectionIDs: Set<AnyListID>,
        completion: @escaping @MainActor () -> Void
    ) {
        let applications = sections.compactMap { section -> ListOutlineSnapshotApplication? in
            guard section.hasOutlineHierarchy else { return nil }
            let sectionID = AnyListID(section.id)
            let snapshot = Self.makeOutlineSnapshot(
                from: section.outlineRoots,
                previousExpansionState: previousExpansionStates[sectionID]
            )
            guard !Self.outlineSnapshotsAreEquivalent(dataSource.snapshot(for: sectionID), snapshot)
            else {
                return nil
            }
            return ListOutlineSnapshotApplication(
                sectionID: sectionID,
                snapshot: snapshot,
                animatingDifferences: animatedSectionIDs.contains(sectionID)
            )
        }
        guard !applications.isEmpty else {
            completion()
            return
        }
        applyOutlineSnapshots(
            applications,
            at: 0,
            generation: generation,
            completion: completion
        )
    }

    private func applyOutlineSnapshots(
        _ applications: [ListOutlineSnapshotApplication],
        at index: Int,
        generation: Int,
        completion: @escaping @MainActor () -> Void
    ) {
        guard applyGeneration == generation, let application = applications[safe: index] else {
            completion()
            return
        }
        // 每个分区快照的回调返回后，才能开始下一个分区更新。
        let nextApply = ListMainActorCallbackBox { [weak self] in
            guard let self else {
                completion()
                return
            }
            self.applyOutlineSnapshots(
                applications,
                at: index + 1,
                generation: generation,
                completion: completion
            )
        }
        if application.animatingDifferences {
            outlineAnimationGeneration += 1
        }
        dataSource.apply(
            application.snapshot,
            to: application.sectionID,
            animatingDifferences: application.animatingDifferences
        ) {
            nextApply.schedule()
        }
    }

    private static func makeOutlineSnapshot(
        from roots: [AnyListOutlineNode],
        previousExpansionState: ListOutlineExpansionState? = nil
    ) -> NSDiffableDataSourceSectionSnapshot<AnyListIdentity> {
        var snapshot = NSDiffableDataSourceSectionSnapshot<AnyListIdentity>()

        func append(_ nodes: [AnyListOutlineNode], to parent: AnyListIdentity?) {
            let identities = nodes.map { $0.row.identity }
            snapshot.append(identities, to: parent)
            for node in nodes where !node.children.isEmpty {
                append(node.children, to: node.row.identity)
                let identity = node.row.identity
                let shouldExpand: Bool
                if let previousExpansionState,
                    previousExpansionState.existingItems.contains(identity)
                {
                    shouldExpand = previousExpansionState.expandedItems.contains(identity)
                } else {
                    shouldExpand = node.isExpanded
                }
                if shouldExpand { snapshot.expand([identity]) }
            }
        }
        append(roots, to: nil)
        return snapshot
    }

    private static func outlineSnapshotsAreEquivalent(
        _ lhs: NSDiffableDataSourceSectionSnapshot<AnyListIdentity>,
        _ rhs: NSDiffableDataSourceSectionSnapshot<AnyListIdentity>
    ) -> Bool {
        guard lhs.items == rhs.items, lhs.rootItems == rhs.rootItems else { return false }
        return rhs.items.allSatisfy { identity in
            lhs.parent(of: identity) == rhs.parent(of: identity)
                && lhs.isExpanded(identity) == rhs.isExpanded(identity)
        }
    }

    /// UIKit 按钮交互先结束原生回调，再通过共享队列提交展开状态。
    func makeOutlineInteractionHandlers() -> UICollectionViewDiffableDataSource<AnyListID, AnyListIdentity>.SectionSnapshotHandlers<AnyListIdentity> {
        var outlineHandlers = UICollectionViewDiffableDataSource<AnyListID, AnyListIdentity>.SectionSnapshotHandlers<AnyListIdentity>()
        outlineHandlers.shouldExpandItem = { [weak self] identity in
            Task { @MainActor [weak self] in self?.enqueueOutlineChange(for: identity, isExpanded: true) }
            return false
        }
        outlineHandlers.shouldCollapseItem = { [weak self] identity in
            Task { @MainActor [weak self] in self?.enqueueOutlineChange(for: identity, isExpanded: false) }
            return false
        }
        return outlineHandlers
    }

    private func notifyExpansionChange(identity: AnyListIdentity, isExpanded: Bool) {
        guard let section = sections.first(where: { AnyListID($0.id) == identity.sectionID }) else {
            return
        }
        section.expansionChangeHandler?(identity, isExpanded)
    }

    private func toggleOutlineDisclosureIfNeeded(
        for row: AnyListRow,
        at indexPath: IndexPath
    ) -> Bool {
        guard row.showsOutlineDisclosure,
            let section = sections[safe: indexPath.section],
            section.hasOutlineHierarchy
        else { return false }

        // 叶子行仍走普通选择流程；真正执行时还要重新检查排队期间变化的快照。
        let snapshot = dataSource.snapshot(for: AnyListID(section.id))
        guard snapshot.contains(row.identity),
            !snapshot.snapshot(of: row.identity).items.isEmpty
        else { return false }

        enqueueOutlineChange(for: row.identity)
        return true
    }

    /// 展开状态与 apply 共用队列，执行时重新读取快照，避免重入回调恢复已删除的分区。
    private func enqueueOutlineChange(for identity: AnyListIdentity, isExpanded: Bool? = nil) {
        enqueuePendingMutation(ListPendingMutationRequest(
            kind: .outlineChange,
            updatePolicy: .serial,
            start: { [weak self] in self?.performOutlineChange(for: identity, isExpanded: isExpanded) },
            supersede: {}
        ))
        performNextPendingMutationIfNeeded()
    }

    private func performOutlineChange(for identity: AnyListIdentity, isExpanded: Bool?) {
        guard collectionView != nil, let row = rowsByIdentity[identity],
            let sectionID = dataSource.snapshot().sectionIdentifier(containingItem: identity)
        else {
            performNextPendingMutationIfNeeded()
            return
        }
        var snapshot = dataSource.snapshot(for: sectionID)
        guard snapshot.contains(identity), !snapshot.snapshot(of: identity).items.isEmpty else {
            performNextPendingMutationIfNeeded()
            return
        }
        let expanded = isExpanded ?? !snapshot.isExpanded(identity)
        guard expanded != snapshot.isExpanded(identity) else {
            performNextPendingMutationIfNeeded()
            return
        }
        let token = mutationCoordinator.begin(kind: .outlineChange, updatePolicy: .serial)
        isApplyingSnapshot = true
        if expanded {
            snapshot.expand([identity])
        } else {
            snapshot.collapse([identity])
        }
        let animated = ListTransaction(outlineAnimation: row.outlineAnimation)
            .resolved(reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled)
            .outlineAnimation
        if animated { outlineAnimationGeneration += 1 }
        notifyExpansionChange(identity: identity, isExpanded: expanded)
        let finished = ListMainActorCallbackBox { [weak self] in
            guard let self else { return }
            self.isApplyingSnapshot = false
            self.mutationCoordinator.finish(token)
            self.performNextPendingMutationIfNeeded()
        }
        dataSource.apply(snapshot, to: sectionID, animatingDifferences: animated) {
            finished.schedule()
        }
    }

    private static func indexPath(
        for identity: AnyListIdentity,
        in snapshot: NSDiffableDataSourceSnapshot<AnyListID, AnyListIdentity>
    ) -> IndexPath? {
        guard
            let sectionID = snapshot.sectionIdentifier(containingItem: identity),
            let section = snapshot.indexOfSection(sectionID),
            let item = snapshot.itemIdentifiers(inSection: sectionID).firstIndex(of: identity)
        else { return nil }
        return IndexPath(item: item, section: section)
    }

    private func registerDecorations(
        on layout: UICollectionViewLayout,
        sections: [ListSection<SectionID>]
    ) {
        for section in sections {
            section.decorations.forEach { $0.register(on: layout) }
        }
    }

    private static func makeLayoutSignature(
        from sections: [ListSection<SectionID>], usesListKitLayout: Bool
    ) -> [ListSectionLayoutSignature<SectionID>] {
        sections.map { section in
            let content: [AnySupplementary]
            if usesListKitLayout, case .builtIn(let layout) = section.layoutSource, !section.supplementaries.isEmpty {
                // 几何顺序已包含在 layoutSource 中；内容仅按启用的 kind 匹配。
                let options = layout.options
                let kinds = Set(options.boundaries.map(\.kind) + options.items.map(\.kind))
                content = section.supplementaries.filter { kinds.contains($0.kind) }.sorted { $0.kind < $1.kind }
            } else {
                content = section.supplementaries
            }
            return ListSectionLayoutSignature(
                sectionID: AnyListID(section.id),
                source: section.layoutSource,
                hasVisibleItemsInvalidationHandler: section.visibleItemsInvalidationHandler != nil,
                supplementarySignatures: content.map { supplementary in
                    ListSupplementaryLayoutSignature(
                        identity: supplementary.identity,
                        kind: supplementary.kind
                    )
                },
                decorations: section.decorations
            )
        }
    }

    private static func makeCoreSnapshots(from sections: [ListSection<SectionID>])
        -> [ListSectionSnapshot]
    {
        sections.map { section in
            ListSectionSnapshot(
                sectionID: AnyListID(section.id),
                rows: section.rows.map { row in
                    ListNodeSnapshot(
                        identity: row.identity,
                        refreshID: row.refreshID,
                        refreshRule: .row(row.refreshRule),
                        role: .row
                    )
                },
                supplementaries: section.supplementaries.map { supplementary in
                    ListNodeSnapshot(
                        identity: supplementary.identity,
                        refreshID: supplementary.refreshID,
                        refreshRule: .supplementary(supplementary.refreshRule),
                        role: .supplementary
                    )
                }
            )
        }
    }

    /// 按 transaction 决定是否动画执行 Collection 布局失效，并报告动画是否完成。
    private func performLayoutUpdate(
        invalidating shouldInvalidate: Bool,
        animated: Bool,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard shouldInvalidate, let collectionView else {
            completion(false)
            return
        }

        layoutInvalidationGeneration += 1
        if animated {
            collectionView.performBatchUpdates {
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.layoutIfNeeded()
                for cell in collectionView.visibleCells {
                    cell.layoutIfNeeded()
                }
            } completion: { finished in
                completion(finished)
            }
        } else {
            UIView.performWithoutAnimation {
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.layoutIfNeeded()
                for cell in collectionView.visibleCells {
                    cell.layoutIfNeeded()
                }
            }
            completion(false)
        }
    }

    private func hasVisibleRowReload(applyPlan: ListApplyPlan) -> Bool {
        guard applyPlan.shouldRunVisibleRefresh, let collectionView else { return false }
        return collectionView.indexPathsForVisibleItems.contains { indexPath in
            guard
                let row = row(at: indexPath),
                let rowSnapshot = applyPlan.newRowsByIdentity[row.identity],
                let oldRowSnapshot = applyPlan.oldRowsByIdentity[row.identity],
                !applyPlan.snapshotReloadSections.contains(row.identity.sectionID),
                ListApplyPlanner.shouldRefreshVisibleRow(
                    rowSnapshot,
                    oldRow: oldRowSnapshot
                ),
                collectionView.cellForItem(at: indexPath) != nil,
                case .row(let refreshRule) = rowSnapshot.refreshRule,
                case .reload = refreshRule.action
            else { return false }
            return true
        }
    }

    /// 根据 planner policy/action 重配或 reload 当前可见 Row，并汇总布局需求。
    private func refreshVisibleRowsIfNeeded(
        applyPlan: ListApplyPlan,
        animatingContent: Bool,
        coordinator: ListAnimationCompletionCoordinator
    ) -> ListVisibleRefreshResult {
        guard let collectionView else { return ListVisibleRefreshResult() }
        var reconfiguredCount = 0
        var reloadedCount = 0
        var transitionCount = 0
        var needsLayoutInvalidation = false
        var reloadIndexPaths: [IndexPath] = []
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let row = row(at: indexPath),
                let rowSnapshot = applyPlan.newRowsByIdentity[row.identity],
                let oldRowSnapshot = applyPlan.oldRowsByIdentity[row.identity],
                !applyPlan.snapshotReloadSections.contains(row.identity.sectionID),
                ListApplyPlanner.shouldRefreshVisibleRow(
                    rowSnapshot,
                    oldRow: oldRowSnapshot
                )
            else { continue }

            if let cell = collectionView.cellForItem(at: indexPath) {
                guard case .row(let refreshRule) = rowSnapshot.refreshRule else { continue }
                switch refreshRule.action {
                case .reload:
                    reloadIndexPaths.append(indexPath)
                    reloadedCount += 1
                case .reconfigure(let layout):
                    let context = context(for: indexPath, identity: row.identity)
                    if animatingContent,
                        oldRowSnapshot.refreshID != rowSnapshot.refreshID,
                        case .opacity(let duration) = row.contentTransition.storage,
                        duration > 0
                    {
                        coordinator.enter()
                        UIView.transition(
                            with: cell.contentView,
                            duration: duration,
                            options: [.transitionCrossDissolve, .beginFromCurrentState, .allowAnimatedContent]
                        ) {
                            row.configureVisibleCell(cell, context)
                        } completion: { _ in
                            coordinator.leave()
                        }
                        transitionCount += 1
                    } else if animatingContent {
                        row.configureVisibleCell(cell, context)
                    } else {
                        UIView.performWithoutAnimation {
                            row.configureVisibleCell(cell, context)
                        }
                    }
                    needsLayoutInvalidation = needsLayoutInvalidation || layout == .invalidate
                    reconfiguredCount += 1
                }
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
                let didReloadBox = ListMainActorCallbackBox { coordinator.leave() }
                dataSource.apply(snapshot, animatingDifferences: animatingContent) {
                    didReloadBox.schedule()
                }
                if animatingContent {
                    transitionCount += reloadIdentities.count
                }
            }
        }
        return ListVisibleRefreshResult(
            reconfiguredCount: reconfiguredCount,
            reloadedCount: reloadedCount,
            transitionCount: transitionCount,
            needsLayoutInvalidation: needsLayoutInvalidation
        )
    }

    private func refreshVisibleSupplementariesIfNeeded(
        applyPlan: ListApplyPlan
    ) -> ListVisibleRefreshResult {
        var reconfiguredCount = 0
        var needsLayoutInvalidation = false
        for target in visibleSupplementaryTargets() {
            guard
                let supplementary = supplementary(kind: target.kind, at: target.indexPath),
                let supplementarySnapshot = applyPlan.newSupplementariesByIdentity[supplementary.identity],
                let oldSupplementarySnapshot = applyPlan.oldSupplementariesByIdentity[
                    supplementary.identity],
                !applyPlan.snapshotReloadSections.contains(supplementary.identity.sectionID),
                ListApplyPlanner.shouldRefreshVisibleSupplementary(
                    supplementarySnapshot,
                    oldSupplementary: oldSupplementarySnapshot
                )
            else { continue }

            reconfiguredCount += reconfigureVisibleSupplementary(target, supplementary: supplementary)
            if case .supplementary(let rule) = supplementarySnapshot.refreshRule,
                rule.action == .reconfigureVisible(layout: .invalidate)
            {
                needsLayoutInvalidation = true
            }
        }
        return ListVisibleRefreshResult(
            reconfiguredCount: reconfiguredCount,
            needsLayoutInvalidation: needsLayoutInvalidation
        )
    }

    private func reconfigureVisibleSupplementaries(
        ofKind kind: String,
        in sectionID: SectionID?,
        matchingIndexPaths: Set<IndexPath>?
    ) -> Int {
        var refreshedCount = 0
        for target in visibleSupplementaryTargets(
            ofKind: kind,
            in: sectionID,
            matchingIndexPaths: matchingIndexPaths
        ) {
            guard let supplementary = supplementary(kind: kind, at: target.indexPath) else { continue }
            refreshedCount += reconfigureVisibleSupplementary(target, supplementary: supplementary)
        }
        return refreshedCount
    }

    private func reconfigureVisibleSupplementary(
        _ target: VisibleSupplementaryTarget,
        supplementary: AnySupplementary
    ) -> Int {
        let context = context(for: target.indexPath, identity: supplementary.identity)
        guard let configureVisibleView = supplementary.configureVisibleView else { return 0 }
        configureVisibleView(target.view, context)
        return 1
    }

    private func rebindVisibleSupplementaryTapHandlers() {
        for target in visibleSupplementaryTargets() {
            guard let supplementary = supplementary(kind: target.kind, at: target.indexPath) else {
                continue
            }
            let context = context(for: target.indexPath, identity: supplementary.identity)
            ListTapHandlerInstaller.install(
                on: target.view,
                context: context,
                handler: supplementary.tapHandler
            )
        }
    }

    private func visibleSupplementaryTargets(
        ofKind kind: String? = nil,
        in sectionID: SectionID? = nil,
        matchingIndexPaths: Set<IndexPath>? = nil
    ) -> [VisibleSupplementaryTarget] {
        guard let collectionView else { return [] }
        let visibleRect = CGRect(origin: collectionView.contentOffset, size: collectionView.bounds.size)
        let targetSectionID = sectionID.map(AnyListID.init)
        let attributes =
            collectionView.collectionViewLayout.layoutAttributesForElements(in: visibleRect) ?? []

        return attributes.compactMap { attributes -> VisibleSupplementaryTarget? in
            guard
                attributes.representedElementCategory == .supplementaryView,
                let elementKind = attributes.representedElementKind,
                attributes.indexPath.count == 2
            else { return nil }
            let indexPath = attributes.indexPath
            let logicalKind = supplementaryAliases[elementKind]?.kind ?? elementKind
            let itemPath = supplementaryItemIndexPath(kind: elementKind, at: indexPath)
            if let kind, logicalKind != kind {
                return nil
            }
            if let targetSectionID, self.sectionID(at: indexPath.section) != targetSectionID {
                return nil
            }
            if let matchingIndexPaths {
                guard matchingIndexPaths.contains(itemPath),
                    isVisibleItemSupplementary(kind: logicalKind, at: itemPath)
                else {
                    return nil
                }
            }
            guard let view = collectionView.supplementaryView(forElementKind: elementKind, at: indexPath)
            else {
                return nil
            }
            return VisibleSupplementaryTarget(kind: logicalKind, indexPath: itemPath, view: view)
        }
        .sorted { lhs, rhs in
            lhs.indexPath.section == rhs.indexPath.section
                ? lhs.indexPath.item < rhs.indexPath.item
                : lhs.indexPath.section < rhs.indexPath.section
        }
    }

    /// 仅对 UIKit 已返回 supplementary attributes 的地址调用。
    private func isVisibleItemSupplementary(kind: String, at indexPath: IndexPath) -> Bool {
        guard let section = sections[safe: indexPath.section] else { return false }
        let sectionID = AnyListID(section.id)
        if let resolvedCollectionLayout, resolvedCollectionLayout === collectionView?.collectionViewLayout,
           let activeKinds = activeSupplementaryKinds[sectionID] {
            // activeKinds 已包含此分区的全部边界。未登记但有实际 attributes 的 kind 来自自定义 group。
            return activeKinds.items.contains(kind) || (activeKinds.isCustom && !activeKinds.boundaries.contains(kind))
        }
        return section.layoutSource.options?.items.contains { $0.kind == kind } == true
    }

    private func clearResolvedLayoutState() {
        activeSupplementaryAliases.removeAll()
        activeSupplementaryKinds.removeAll()
        layoutEnvironments.removeAll()
        orthogonalSectionIDs.removeAll()
        orthogonalScrollStates.removeAll()
        pendingOrthogonalOffsets.removeAll()
        resolvedCollectionLayout = nil
    }

    /// 仅已存在且启用几何的元素种类可能有待替换的旧附属视图。
    /// 解析结果为空集合时仍有意义：内容声明可以保留，但其几何已关闭。
    private func supplementaryIsEnabled(_ kind: String, in section: ListSection<SectionID>) -> Bool {
        // 流式布局和独立提供的布局不一定使用分区声明中的几何。
        // 仅在解析元数据属于当前安装的布局时使用它。
        guard let resolvedCollectionLayout,
            resolvedCollectionLayout === collectionView?.collectionViewLayout else { return true }
        var source = section.layoutSource
        if let environment = layoutEnvironments[AnyListID(section.id)] {
            var depth = 0
            while case .environment(let selector) = source, depth < 32 {
                source = selector.resolve(environment) ?? .builtIn(.defaultLayout)
                depth += 1
            }
        }
        if case .builtIn(let layout) = source {
            let options = layout.options
            guard options.boundaries.contains(where: { $0.kind == kind })
                || options.items.contains(where: { $0.kind == kind }) else { return false }
        }
        // UIKit 不公开分区的组结构，自定义提供者可能安装自己的条目附属视图，
        // 而未使用上下文提供的附属视图。已经显示的视图可以直接证明
        // 对应元素种类已启用，仍需参与身份替换。
        if displayedSupplementariesByView.values.contains(where: {
            $0.identity.sectionID == AnyListID(section.id) && $0.kind == kind
        }) { return true }
        if let active = activeSupplementaryKinds[AnyListID(section.id)] {
            return active.items.contains(kind) || active.boundaries.contains(kind)
        }
        // 未通过 makeCompositionalSection 提供的独立布局没有对应解析元数据。
        // 沿用这些布局的身份替换行为，不通过当前屏幕可见性推断是否替换。
        return true
    }

    /// 通过滚动容器中的单元格，将 UIKit 滚动容器与分区身份关联。
    /// 遍历遇到单元格或内嵌集合视图时停止，避免修改业务自有的嵌套滚动视图。
    /// 仅使用 UIView 和 UIScrollView 接口，不依赖私有类名或键值编码。
    private func orthogonalScrollViewsBySection() -> [AnyListID: UIScrollView] {
        guard let collectionView else { return [:] }
        var result: [AnyListID: UIScrollView] = [:]
        func visit(_ view: UIView) {
            if let cell = view as? UICollectionViewCell {
                guard let indexPath = collectionView.indexPath(for: cell),
                    let identity = dataSource.itemIdentifier(for: indexPath) else { return }
                var ancestor = cell.superview
                while let current = ancestor, current !== collectionView {
                    if let scrollView = current as? UIScrollView {
                        result[identity.sectionID] = scrollView
                        break
                    }
                    ancestor = current.superview
                }
                return
            }
            if view is UICollectionView { return }
            for child in view.subviews { visit(child) }
        }
        for child in collectionView.subviews { visit(child) }
        return result
    }

    @discardableResult
    private func bindOrthogonalScrollViews() -> [AnyListID: UIScrollView] {
        let views = orthogonalScrollViewsBySection()
        for (sectionID, scrollView) in views {
            if orthogonalScrollStates[sectionID]?.scrollView !== scrollView {
                orthogonalScrollStates[sectionID] = ListOrthogonalScrollState(scrollView)
            }
        }
        return views
    }

    /// 新出现的容器可能尚未恢复，不能用它的初始偏移覆盖屏幕外保留的目标。
    /// pending 在真正恢复后移除，此后的用户滚动继续以观察到的偏移为准。
    private func captureOrthogonalOffsets(in sectionIDs: Set<AnyListID>) -> [AnyListID: ListOrthogonalOffsetSnapshot] {
        bindOrthogonalScrollViews()
        let offsets = orthogonalScrollStates.mapValues(\.offset)
            .merging(pendingOrthogonalOffsets) { _, pending in pending }
            .filter { sectionIDs.contains($0.key) }
        return Dictionary(uniqueKeysWithValues: offsets.map { sectionID, offset in
            (sectionID, ListOrthogonalOffsetSnapshot(
                offset: offset, scrollRevision: explicitScrollRevisions[sectionID]))
        })
    }

    private func scheduleOrthogonalOffsetRestoration() {
        guard !isOrthogonalRestorationScheduled else { return }
        isOrthogonalRestorationScheduled = true
        // 显示回调可能早于 UIKit 将单元格加入滚动容器的时刻。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isOrthogonalRestorationScheduled = false
            guard !self.isApplyingSnapshot else { return }
            self.restoreOrthogonalOffsets([:])
        }
    }

    private func restoreOrthogonalOffsets(_ offsets: [AnyListID: ListOrthogonalOffsetSnapshot]) {
        guard let collectionView else { return }
        // 不能把已被显式滚动取代的闭包快照重新放回 pending。
        let validOffsets = offsets.filter {
            orthogonalSectionIDs.contains($0.key)
                && $0.value.scrollRevision == explicitScrollRevisions[$0.key]
        }.mapValues(\.offset)
        pendingOrthogonalOffsets.merge(validOffsets) { _, new in new }
        collectionView.layoutIfNeeded()
        for (sectionID, scrollView) in bindOrthogonalScrollViews() {
            guard let offset = pendingOrthogonalOffsets.removeValue(forKey: sectionID) else { continue }
            let insets = scrollView.adjustedContentInset
            let target = CGPoint(
                x: min(max(offset.x, -insets.left), max(-insets.left,
                    scrollView.contentSize.width - scrollView.bounds.width + insets.right)),
                y: min(max(offset.y, -insets.top), max(-insets.top,
                    scrollView.contentSize.height - scrollView.bounds.height + insets.bottom)))
            if scrollView.contentOffset != target {
                scrollView.setContentOffset(target, animated: false)
                scrollView.layoutIfNeeded()
            }
        }
        collectionView.layoutIfNeeded()
    }

    private func configureRowDragDrop() {
        // 读取 visibleCells 可能触发布局。没有拖放声明或待清理交互时跳过。
        guard let collectionView, !rowInteractions.isEmpty || rowsByIdentity.values.contains(where: {
            $0.dragProvider != nil || $0.dropTarget != nil
        }) else { return }
        for cell in collectionView.visibleCells {
            let identity = displayedRowsByCell[ObjectIdentifier(cell)]?.identity
            configureRowDragDrop(on: cell, row: identity.flatMap { rowsByIdentity[$0] })
        }
    }

    private func configureRowDragDrop(on cell: UICollectionViewCell, row: AnyListRow?) {
        let key = ObjectIdentifier(cell)
        let provider = collectionView?.dragDelegate == nil ? row?.dragProvider : nil
        let target = collectionView?.dropDelegate == nil ? row?.dropTarget : nil
        if rowInteractions[key]?.identity != row?.identity || (provider == nil && target == nil) {
            rowInteractions.removeValue(forKey: key)?.configure(provider: nil, target: nil)
        }
        guard let row, provider != nil || target != nil else { return }
        let interactions = rowInteractions[key] ?? CollectionRowDragDrop(cell: cell, identity: row.identity)
        rowInteractions[key] = interactions
        interactions.configure(provider: provider, target: target, reorderable: row.moveHandler != nil)
    }

    private func configureSelectionBehavior() {
        guard let collectionView else { return }
        let selectionSections = sections.compactMap {
            section -> (ListSection<SectionID>, ResolvedListSelectionMode)? in
            let mode = selectionMode(for: section)
            return mode == .none ? nil : (section, mode)
        }
        let allowsRowSelection = sections.contains(where: sectionAllowsUserSelection)
        let allowsHighlight =
            collectionDelegateHasHighlightIntent
            || sections.contains { $0.rows.contains(where: \.hasAutomaticHighlightIntent) }
        collectionView.allowsSelection = allowsRowSelection || allowsHighlight
        collectionView.allowsMultipleSelection =
            selectionSections.contains { $0.1 == .multiple }
            || selectionSections.count > 1
    }

    private func captureSelectedItemIdentities() -> [AnyListIdentity] {
        guard let collectionView else { return [] }
        return (collectionView.indexPathsForSelectedItems ?? []).compactMap {
            dataSource.itemIdentifier(for: $0)
        }
    }

    private func restoreSelection(for identities: [AnyListIdentity]) {
        guard let collectionView else { return }
        for identity in identities {
            guard
                rowsByIdentity[identity]?.isSelected == nil,
                let indexPath = dataSource.indexPath(for: identity)
            else { continue }
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    private func synchronizeControlledSelection() {
        guard let collectionView else { return }
        for section in sections {
            for row in section.rows {
                guard
                    let isSelected = row.isSelected,
                    let indexPath = dataSource.indexPath(for: row.identity)
                else { continue }
                if isSelected, selectionMode(at: indexPath) != .none {
                    collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                } else {
                    collectionView.deselectItem(at: indexPath, animated: false)
                }
            }
        }
    }

    private func reconcileSelection() {
        guard let collectionView else { return }
        let selectedIndexPaths = (collectionView.indexPathsForSelectedItems ?? []).sorted {
            if $0.section != $1.section { return $0.section < $1.section }
            let lhsIsControlled = row(at: $0)?.isSelected == true
            let rhsIsControlled = row(at: $1)?.isSelected == true
            if lhsIsControlled != rhsIsControlled { return lhsIsControlled }
            return $0.item < $1.item
        }
        var selectedSingleSections = Set<Int>()

        for indexPath in selectedIndexPaths {
            switch selectionMode(at: indexPath) {
            case .none:
                collectionView.deselectItem(at: indexPath, animated: false)
            case .single:
                if !selectedSingleSections.insert(indexPath.section).inserted {
                    collectionView.deselectItem(at: indexPath, animated: false)
                }
            case .multiple:
                break
            }
        }
    }

    private func deselectOtherItems(
        in section: Int,
        keeping selectedIndexPath: IndexPath,
        collectionView: UICollectionView
    ) {
        let indexPaths = collectionView.indexPathsForSelectedItems ?? []
        for indexPath in indexPaths where indexPath.section == section && indexPath != selectedIndexPath {
            collectionView.deselectItem(at: indexPath, animated: false)
            self.collectionView(collectionView, didDeselectItemAt: indexPath)
        }
    }

    private func selectionMode(for section: ListSection<SectionID>) -> ResolvedListSelectionMode {
        section.selectionMode.resolved(
            automaticSelectionEnabled: collectionDelegateHasSelectionIntent
                || section.rows.contains { $0.hasAutomaticSelectionIntent }
        )
    }

    private func selectionMode(at indexPath: IndexPath) -> ResolvedListSelectionMode {
        guard let section = sections[safe: indexPath.section] else { return .none }
        return section.selectionMode.resolved(
            automaticSelectionEnabled: collectionDelegateHasSelectionIntent
                || row(at: indexPath)?.hasAutomaticSelectionIntent == true
        )
    }

    private func sectionAllowsUserSelection(_ section: ListSection<SectionID>) -> Bool {
        switch section.selectionMode {
        case .automatic:
            return section.rows.contains { row in
                !row.isSelectionDisabled
                    && (row.hasAutomaticSelectionIntent || collectionDelegateHasSelectionIntent)
            }
        case .none:
            return false
        case .single, .multiple:
            return true
        }
    }

    private var collectionDelegateHasSelectionIntent: Bool {
        collectionDelegateResponds(
            to: #selector(UICollectionViewDelegate.collectionView(_:shouldSelectItemAt:)))
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:didSelectItemAt:)))
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:shouldDeselectItemAt:)))
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:didDeselectItemAt:)))
    }

    private var collectionDelegateHasHighlightIntent: Bool {
        collectionDelegateResponds(
            to: #selector(UICollectionViewDelegate.collectionView(_:shouldHighlightItemAt:)))
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:didHighlightItemAt:)))
            || collectionDelegateResponds(
                to: #selector(UICollectionViewDelegate.collectionView(_:didUnhighlightItemAt:)))
    }

    private func collectionDelegateResponds(to selector: Selector) -> Bool {
        collectionDelegate?.responds(to: selector) == true
    }

    private func row(at indexPath: IndexPath) -> AnyListRow? {
        guard let identity = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return rowsByIdentity[identity]
    }

    private func captureVisibleRowAnchor(for target: ListScrollTarget) -> ListVisibleRowAnchor? {
        guard let collectionView else { return nil }
        collectionView.layoutIfNeeded()

        let visibleIndexPaths = Set(collectionView.indexPathsForVisibleItems)
        guard
            let indexPath = indexPaths(for: target)
                .first(where: visibleIndexPaths.contains),
            let identity = dataSource.itemIdentifier(for: indexPath),
            let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)
        else { return nil }

        return ListVisibleRowAnchor(
            identity: identity,
            viewportMinY: attributes.frame.minY - collectionView.contentOffset.y,
            horizontalContentOffset: collectionView.contentOffset.x,
            baseBottomInset: temporaryAnchorBaseBottomInset
                ?? collectionView.contentInset.bottom - preservedAnchorBottomInsetCompensation
        )
    }

    private func reserveScrollRange(for anchor: ListVisibleRowAnchor) {
        guard let collectionView else { return }
        temporaryAnchorBaseBottomInset = anchor.baseBottomInset
        let systemBottomInset =
            collectionView.adjustedContentInset.bottom - collectionView.contentInset.bottom
        let bottomInsetKeepingCurrentOffset =
            collectionView.contentOffset.y
            + collectionView.bounds.height
            - systemBottomInset
        UIView.performWithoutAnimation {
            collectionView.contentInset.bottom = max(
                collectionView.contentInset.bottom,
                bottomInsetKeepingCurrentOffset,
                anchor.baseBottomInset
            )
        }
    }

    private func cancelTemporaryAnchorReservation() {
        guard let collectionView, let baseBottomInset = temporaryAnchorBaseBottomInset else { return }
        UIView.performWithoutAnimation {
            collectionView.contentInset.bottom = baseBottomInset + preservedAnchorBottomInsetCompensation
        }
        temporaryAnchorBaseBottomInset = nil
    }

    private func restoreVisibleRowAnchor(_ anchor: ListVisibleRowAnchor) -> CGFloat {
        guard let collectionView else { return 0 }
        collectionView.layoutIfNeeded()

        guard
            let indexPath = dataSource.indexPath(for: anchor.identity),
            let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(at: indexPath)
        else {
            preservedAnchorBottomInsetCompensation = 0
            UIView.performWithoutAnimation {
                collectionView.contentInset.bottom = anchor.baseBottomInset
            }
            temporaryAnchorBaseBottomInset = nil
            return 0
        }

        let minimumOffsetY = -collectionView.adjustedContentInset.top
        let desiredOffsetY = max(minimumOffsetY, attributes.frame.minY - anchor.viewportMinY)
        let systemBottomInset =
            collectionView.adjustedContentInset.bottom - collectionView.contentInset.bottom
        let maximumOffsetWithoutCompensation = max(
            minimumOffsetY,
            collectionView.contentSize.height
                - collectionView.bounds.height
                + systemBottomInset
                + anchor.baseBottomInset
        )
        let compensation = max(0, desiredOffsetY - maximumOffsetWithoutCompensation)

        preservedAnchorBottomInsetCompensation = compensation
        temporaryAnchorBaseBottomInset = nil
        UIView.performWithoutAnimation {
            collectionView.contentInset.bottom = anchor.baseBottomInset + compensation
            collectionView.layoutIfNeeded()
            collectionView.setContentOffset(
                CGPoint(x: anchor.horizontalContentOffset, y: desiredOffsetY),
                animated: false
            )
        }
        return compensation
    }

    private func normalizeAnchorCompensation() -> CGFloat {
        guard let collectionView else { return 0 }
        guard temporaryAnchorBaseBottomInset != nil || preservedAnchorBottomInsetCompensation > 0 else {
            return 0
        }
        cancelTemporaryAnchorReservation()
        let baseBottomInset =
            collectionView.contentInset.bottom - preservedAnchorBottomInsetCompensation
        let systemBottomInset =
            collectionView.adjustedContentInset.bottom - collectionView.contentInset.bottom
        let minimumOffsetY = -collectionView.adjustedContentInset.top
        let maximumOffsetWithoutCompensation = max(
            minimumOffsetY,
            collectionView.contentSize.height
                - collectionView.bounds.height
                + systemBottomInset
                + baseBottomInset
        )
        let compensation = max(0, collectionView.contentOffset.y - maximumOffsetWithoutCompensation)
        preservedAnchorBottomInsetCompensation = compensation
        UIView.performWithoutAnimation {
            collectionView.contentInset.bottom = baseBottomInset + compensation
        }
        return compensation
    }

    /// 只有实际找到的滚动目标可以取代该分区的延迟恢复；其他分区继续保留位置。
    @discardableResult
    private func performExplicitScroll(
        to indexPath: IndexPath,
        at position: UICollectionView.ScrollPosition,
        animated: Bool
    ) -> Bool {
        guard let collectionView, let identity = dataSource.itemIdentifier(for: indexPath) else {
            return false
        }
        explicitScrollRevisions[identity.sectionID] = UUID()
        pendingOrthogonalOffsets.removeValue(forKey: identity.sectionID)
        collectionView.scrollToItem(at: indexPath, at: position, animated: animated)
        return true
    }

    private func performScrollBehavior(
        _ behavior: ListScrollBehavior,
        visibleAnchor: ListVisibleRowAnchor?,
        animated: Bool
    ) -> ListScrollOutcome {
        guard let collectionView else { return ListScrollOutcome() }
        collectionView.layoutIfNeeded()

        switch behavior.storage {
        case .none:
            return ListScrollOutcome(anchorCompensation: normalizeAnchorCompensation())
        case .preserveVisiblePosition:
            guard let visibleAnchor else {
                return ListScrollOutcome(anchorCompensation: normalizeAnchorCompensation())
            }
            return ListScrollOutcome(anchorCompensation: restoreVisibleRowAnchor(visibleAnchor))
        case .scrollTo(let target, let position):
            let compensation = normalizeAnchorCompensation()
            guard let indexPath = indexPaths(for: target).first else {
                return ListScrollOutcome(anchorCompensation: compensation)
            }
            let didScroll = performExplicitScroll(
                to: indexPath,
                at: position.collectionViewPosition,
                animated: animated
            )
            return ListScrollOutcome(animated: didScroll && animated, anchorCompensation: compensation)
        case .scrollToLast(let sectionID, let position):
            let compensation = normalizeAnchorCompensation()
            guard let indexPath = lastItemIndexPath(inAnySectionID: sectionID) else {
                return ListScrollOutcome(anchorCompensation: compensation)
            }
            let didScroll = performExplicitScroll(
                to: indexPath,
                at: position.collectionViewPosition,
                animated: animated
            )
            return ListScrollOutcome(animated: didScroll && animated, anchorCompensation: compensation)
        }
    }

    private func indexPaths(for target: ListScrollTarget) -> [IndexPath] {
        let snapshot = dataSource.snapshot()
        return snapshot.itemIdentifiers.compactMap { identity in
            guard identity.rowID == target.rowID,
                target.sectionID == nil || identity.sectionID == target.sectionID
            else { return nil }
            return dataSource.indexPath(for: identity)
        }
    }

    private func lastItemIndexPath(inAnySectionID sectionID: AnyListID?) -> IndexPath? {
        let snapshot = dataSource.snapshot()
        for identity in snapshot.itemIdentifiers.reversed() {
            if let sectionID, snapshot.sectionIdentifier(containingItem: identity) != sectionID { continue }
            if let path = dataSource.indexPath(for: identity) { return path }
        }
        return nil
    }

    private func visibleIndexPaths<RowID>(
        matching rowID: RowID,
        in sectionID: SectionID?
    ) -> [IndexPath] where RowID: Hashable & Sendable {
        guard let collectionView else { return [] }
        let targetIndexPaths = Set(indexPaths(forRowID: rowID, in: sectionID))
        return collectionView.indexPathsForVisibleItems
            .filter { targetIndexPaths.contains($0) }
            .sorted { lhs, rhs in
                lhs.section == rhs.section ? lhs.item < rhs.item : lhs.section < rhs.section
            }
    }

    private func supplementaryItemIndexPath(kind: String, at indexPath: IndexPath) -> IndexPath {
        supplementaryAliases[kind]?.itemIndexPath(for: indexPath) ?? indexPath
    }

    private func supplementary(kind: String, at indexPath: IndexPath) -> AnySupplementary? {
        let sectionID = sectionID(at: indexPath.section)
        let alias = supplementaryAliases[kind]
        return supplementariesByKindAndSection[SupplementaryKey(kind: alias?.kind ?? kind,
            sectionID: alias?.sectionID ?? sectionID)]
    }

    private func sectionID(at sectionIndex: Int) -> AnyListID {
        guard let section = sections[safe: sectionIndex] else {
            return AnyListID(sectionIndex)
        }
        return AnyListID(section.id)
    }

    private func context(for indexPath: IndexPath, identity: AnyListIdentity) -> ListContext {
        guard let collectionView else {
            fatalError("CollectionListAdapter collectionView was released")
        }
        return ListContext(identity: identity, indexPath: indexPath, collectionView: collectionView) {
            [weak self] event, context in
            self?.dispatch(event, context: context)
        }
    }

    private func dispatch(_ event: any ListEvent, context: ListContext) {
        eventRouter.dispatch(event, context: context)
    }

    private func sameObject(_ lhs: AnyObject?, _ rhs: AnyObject?) -> Bool {
        guard let lhs, let rhs else { return false }
        return lhs === rhs
    }
}

/// 菜单创建时捕获的行描述及原始位置，跨 snapshot 保留同一组业务闭包。
private struct CollectionContextMenuTarget {
    let row: AnyListRow
    let indexPath: IndexPath
}

/// 主线程拥有的菜单会话；弱持有配置以允许回收未展示的交互。
@MainActor
private final class CollectionContextMenuSession {
    weak var configuration: UIContextMenuConfiguration?
    let token = UUID()
    let targets: [CollectionContextMenuTarget]

    init(configuration: UIContextMenuConfiguration, targets: [CollectionContextMenuTarget]) {
        self.configuration = configuration
        self.targets = targets
    }
}

/// 即使 UIKit 移除不可见分区的滚动容器，也保留该分区最近的偏移量。
/// 绑定仅适用于当前有效分区身份，观察回调弱引用其所有者。
@MainActor
private final class ListOrthogonalScrollState {
    weak var scrollView: UIScrollView?
    private(set) var offset: CGPoint
    private var observation: NSKeyValueObservation?

    init(_ scrollView: UIScrollView) {
        self.scrollView = scrollView
        offset = scrollView.contentOffset
        observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, change in
            MainActor.assumeIsolated {
                if let offset = change.newValue { self?.offset = offset }
            }
        }
    }
}

private struct ListOrthogonalOffsetSnapshot {
    let offset: CGPoint
    let scrollRevision: UUID?
}

private struct ResolvedSupplementaryKinds {
    let items: Set<String>
    let boundaries: Set<String>
    let isCustom: Bool
}

private struct SupplementaryKey: Hashable {
    let kind: String
    let sectionID: AnyListID
}

private struct VisibleSupplementaryTarget {
    let kind: String
    let indexPath: IndexPath
    let view: UICollectionReusableView
}

private struct ListVisibleRowAnchor {
    let identity: AnyListIdentity
    let viewportMinY: CGFloat
    let horizontalContentOffset: CGFloat
    let baseBottomInset: CGFloat
}

private struct ListVisibleRefreshResult {
    var reconfiguredCount = 0
    var reloadedCount = 0
    var transitionCount = 0
    var needsLayoutInvalidation = false
}

private struct ListScrollOutcome {
    var animated = false
    var anchorCompensation: CGFloat = 0
}

@MainActor
private final class CollectionApplyAnimationMetrics {
    var visibleReconfiguredRowCount = 0
    var visibleReloadedRowCount = 0
    var visibleReconfiguredSupplementaryCount = 0
    var contentTransitionCount = 0
    var layoutInvalidated = false
    var layoutAnimated = false
    var scrollOutcome = ListScrollOutcome()
}

extension ListScrollPosition {
    fileprivate var collectionViewPosition: UICollectionView.ScrollPosition {
        switch self {
        case .top: .top
        case .center: .centeredVertically
        case .bottom: .bottom
        case .nearest: []
        }
    }
}

private struct ListSectionLayoutSignature<SectionID>: Hashable
where SectionID: Hashable & Sendable {
    let sectionID: AnyListID
    let source: ListSectionLayoutSource<SectionID>
    let hasVisibleItemsInvalidationHandler: Bool
    let supplementarySignatures: [ListSupplementaryLayoutSignature]
    let decorations: [SectionDecoration]
}

private struct ListSupplementaryLayoutSignature: Hashable {
    let identity: AnyListIdentity
    let kind: String
}

private struct ListOutlineSnapshotApplication: Sendable {
    let sectionID: AnyListID
    let snapshot: NSDiffableDataSourceSectionSnapshot<AnyListIdentity>
    let animatingDifferences: Bool
}

private struct ListOutlineExpansionState: Sendable {
    let existingItems: Set<AnyListIdentity>
    let expandedItems: Set<AnyListIdentity>
}

/// UIKit/Dispatch completion 可能从非主队列触发；这个私有盒子只负责把回调重新排到 MainActor 执行。
private final class ListMainActorCallbackBox: @unchecked Sendable {
    /// 已在 MainActor 创建、只能回到主线程执行的原始回调。
    private let callback: () -> Void

    /// 捕获一个当前 MainActor 隔离的完成回调。
    @MainActor
    init(_ callback: @escaping () -> Void) {
        self.callback = callback
    }

    /// 已位于 MainActor 时立即调用回调。
    @MainActor func call() {
        callback()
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

/// 将 apply 的外部结果回调安全保存在 MainActor 上，避免跨 UIKit completion 发送闭包。
private final class ListApplySummaryCompletionBox: @unchecked Sendable {
    private let callback: (ListApplySummary) -> Void

    @MainActor
    init(_ callback: @escaping (ListApplySummary) -> Void) {
        self.callback = callback
    }

    @MainActor
    func call(with summary: ListApplySummary) {
        callback(summary)
    }
}

private final class ListUnsafeForwardingTarget: @unchecked Sendable {
    /// 仅用于 Objective-C 消息转发的弱 delegate 快照。
    let value: AnyObject?

    /// 在 MainActor 上捕获 selector 对应的转发目标。
    @MainActor
    init(_ value: AnyObject?) {
        MainActor.preconditionIsolated()
        self.value = value
    }
}

private struct CollectionIndexTitleEntry {
    let title: String
    let identity: AnyListIdentity
}

private final class CollectionDiffableDataSource<SectionID>:
    UICollectionViewDiffableDataSource<AnyListID, AnyListIdentity>
where SectionID: Hashable & Sendable {
    weak var adapter: CollectionListAdapter<SectionID>?

    override func indexTitles(for collectionView: UICollectionView) -> [String]? {
        adapter?.indexTitles(for: collectionView)
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        indexPathForIndexTitle title: String,
        at index: Int
    ) -> IndexPath {
        adapter?.collectionView(collectionView, indexPathForIndexTitle: title, at: index)
            ?? IndexPath(item: 0, section: 0)
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
