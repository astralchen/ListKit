import Foundation
import OSLog

// MARK: - Shared Apply Core

/// 统一 async mutation 的 continuation、取消先后竞态和 exactly-once 完成。
final class ListAsyncMutationBridge<Result: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelledResult: Result
    private var continuation: CheckedContinuation<Result, Never>?
    private var cancellation: (@Sendable () -> Void)?
    private var wasCancelled = false
    private var isFinished = false
    private var hasCommitted = false

    init(cancelledResult: Result) {
        self.cancelledResult = cancelledResult
    }

    /// 返回 false 表示 cancellation handler 已先执行，此时请求不得注册进 scheduler。
    func register(
        _ continuation: CheckedContinuation<Result, Never>,
        cancellation: @escaping @Sendable () -> Void
    ) -> Bool {
        lock.lock()
        guard !wasCancelled else {
            isFinished = true
            lock.unlock()
            continuation.resume(returning: cancelledResult)
            return false
        }
        self.continuation = continuation
        self.cancellation = cancellation
        lock.unlock()
        return true
    }

    /// 在实际执行入口与取消原子竞争；失败时立即交付取消结果。
    /// 排队中的请求不能提前调用，提交成功后取消只等待真实完成。
    func beginCommit() -> Bool {
        lock.lock()
        guard !wasCancelled, !isFinished else {
            lock.unlock()
            resume(returning: cancelledResult)
            return false
        }
        hasCommitted = true
        lock.unlock()
        return true
    }

    /// 记录取消状态，并在锁外通知已注册的取消处理器；已提交请求等待真实完成。
    func cancel() {
        lock.lock()
        guard !isFinished, !hasCommitted else {
            lock.unlock()
            return
        }
        wasCancelled = true
        let cancellation = cancellation
        lock.unlock()
        cancellation?()
    }

    /// 仅恢复一次等待中的延续，并释放取消处理器；恢复操作在锁外执行。
    func resume(returning result: Result) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        // 取消通知可能通过队列移除、出队检查或被取代回调到达。
        // commit 前已取消时统一返回零实际动作，不能泄露尚未执行的计划指标。
        let resolvedResult = wasCancelled && !hasCommitted ? cancelledResult : result
        isFinished = true
        let continuation = continuation
        self.continuation = nil
        cancellation = nil
        lock.unlock()
        continuation?.resume(returning: resolvedResult)
    }
}

/// 区分普通条目与附属视图，以选择对应的 UIKit 更新路径。
enum ListNodeRole: Hashable, Sendable {
    case row
    case supplementary
}

/// Planner 使用的最小节点快照，不保留 Cell provider 或 UIKit 对象。
struct ListNodeSnapshot: Sendable {
    /// 包含 Section、Row 和展示变体的稳定 identity。
    let identity: AnyListIdentity
    /// 与节点角色匹配的完整刷新规则。
    let refreshRule: ListRefreshRule
    /// 区分普通 Row 与 supplementary，避免两类节点共用快照操作。
    let role: ListNodeRole
}

/// 一个 Section 在 planner 中参与 diff 和刷新判断的不可变输入。
struct ListSectionSnapshot: Sendable {
    /// Section 在跨次 apply 中保持稳定的类型擦除 identity。
    let sectionID: AnyListID
    /// Section 内参与结构 diff 和自动刷新的 Row 节点。
    let rows: [ListNodeSnapshot]
    /// Section 内参与内容版本比较的 supplementary 节点。
    let supplementaries: [ListNodeSnapshot]
}

struct ListSupplementaryReconfiguration {
    let rule: ListRefreshRule
    let idChanged: Bool
}

/// 一次 apply 的结构差异、刷新分组和观测摘要。
struct ListApplyPlan {
    /// Diagnostics 是否允许继续向 diffable data source 提交 snapshot。
    let shouldApplyDiffable: Bool
    /// 使用 `reconfigureItems` 且不要求 ListKit 主动重测量的 identity。
    let snapshotReconfigureItems: [AnyListIdentity]
    /// reconfigure 完成后还需要主动重测量布局的 identity。
    let snapshotLayoutInvalidationItems: [AnyListIdentity]
    /// 使用 `reloadItems` 进入完整 configuration 路径的 identity。
    let snapshotReloadItems: [AnyListIdentity]
    /// 因 supplementary 身份替换或 `.reload` 进入完整 reload 路径的 Section。
    let snapshotReloadSections: [AnyListID]
    /// snapshot 提交后是否还有 Row 或附属视图需要检查可见实例。
    let shouldRunVisibleRefresh: Bool
    /// 内容或顺序发生变化、需要计入 snapshot 动画的 Section 数量。
    let changedSectionCount: Int
    /// mutation 刚提交时即可返回的 `.submitted` 摘要。
    let initialSummary: ListApplySummary
    /// 新旧条目索引供 adapter 的可见刷新阶段查询。
    let oldRowsByIdentity: [AnyListIdentity: ListNodeSnapshot]
    let newRowsByIdentity: [AnyListIdentity: ListNodeSnapshot]
    /// 仅保留触发重配、且未被整个分区重载覆盖的附属视图。
    let supplementaryReconfigurations: [AnyListIdentity: ListSupplementaryReconfiguration]

    var requiresLayoutInvalidation: Bool {
        !snapshotLayoutInvalidationItems.isEmpty || supplementaryReconfigurations.values.contains {
            $0.rule.scope == .allMatching && $0.rule.action == .reconfigure(layout: .invalidate)
        }
    }

    /// 是否存在需要 diffable snapshot 处理的结构或内容变化。
    var hasSnapshotChanges: Bool {
        initialSummary.insertedSectionCount > 0
            || initialSummary.deletedSectionCount > 0
            || initialSummary.movedSectionCount > 0
            || initialSummary.insertedRowCount > 0
            || initialSummary.deletedRowCount > 0
            || initialSummary.movedRowCount > 0
            || initialSummary.refreshMetrics.snapshotReconfiguredRowCount > 0
            || initialSummary.refreshMetrics.reloadedRowCount > 0
            || initialSummary.refreshMetrics.reloadedSectionCount > 0
    }

    /// 将执行阶段收集到的可见刷新和动画指标合并成最终摘要。
    func completedSummary(
        visibleReconfiguredRowCount: Int,
        visibleReloadedRowCount: Int,
        visibleReconfiguredSupplementaryCount: Int,
        animation: ListAnimationSummary = ListAnimationSummary(completionState: .completed)
    ) -> ListApplySummary {
        ListApplySummary(
            insertedSectionCount: initialSummary.insertedSectionCount,
            deletedSectionCount: initialSummary.deletedSectionCount,
            movedSectionCount: initialSummary.movedSectionCount,
            keptSectionCount: initialSummary.keptSectionCount,
            insertedRowCount: initialSummary.insertedRowCount,
            deletedRowCount: initialSummary.deletedRowCount,
            movedRowCount: initialSummary.movedRowCount,
            keptRowCount: initialSummary.keptRowCount,
            rowIDChangedCount: initialSummary.rowIDChangedCount,
            supplementaryIDChangedCount: initialSummary.supplementaryIDChangedCount,
            refreshMetrics: ListRefreshMetrics(
                snapshotReconfiguredRowCount: initialSummary.refreshMetrics.snapshotReconfiguredRowCount,
                visibleReconfiguredRowCount: visibleReconfiguredRowCount,
                reloadedRowCount: initialSummary.refreshMetrics.reloadedRowCount
                    + visibleReloadedRowCount,
                visibleReconfiguredSupplementaryCount: visibleReconfiguredSupplementaryCount,
                reloadedSectionCount: initialSummary.refreshMetrics.reloadedSectionCount
            ),
            diagnosticsIssues: initialSummary.diagnosticsIssues,
            animation: animation
        )
    }
}

/// UIKit 可以提前配置附属视图。按实例记录待执行的重配，不持有视图或配置闭包。
@MainActor
final class ListSupplementaryRefreshTracker {
    private final class Entry {
        let key: ListSupplementaryRefreshKey
        var pending = false

        init(_ key: ListSupplementaryRefreshKey) { self.key = key }
    }

    private let entries = NSMapTable<AnyObject, Entry>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    func configured(_ view: AnyObject, identity: AnyListIdentity, rowID: AnyListID? = nil) {
        let key = ListSupplementaryRefreshKey(identity: identity, rowID: rowID)
        if let entry = entries.object(forKey: view), entry.key == key {
            entry.pending = false
        } else {
            entries.setObject(Entry(key), forKey: view)
        }
    }

    func schedule(_ plan: ListApplyPlan) {
        schedule(Set(plan.supplementaryReconfigurations.compactMap {
            $0.value.rule.scope == .allMatching ? ListSupplementaryRefreshKey(identity: $0.key) : nil
        }))
    }

    func schedule(_ identities: Set<ListSupplementaryRefreshKey>) {
        guard !identities.isEmpty else { return }
        let iterator = entries.objectEnumerator()
        while let entry = iterator?.nextObject() as? Entry {
            if identities.contains(entry.key) || identities.contains(.init(identity: entry.key.identity)) {
                entry.pending = true
            }
        }
    }

    /// 快照提交期间可能已经出队新视图，或在 willDisplay 中完成了重配。
    func needsVisibleRefresh(_ view: AnyObject, identity: AnyListIdentity, scope: ListRefreshScope) -> Bool {
        guard scope == .allMatching, let entry = entries.object(forKey: view),
              entry.key.identity == identity else { return true }
        return entry.pending
    }

    /// 已在可见阶段重配或重新出队的视图无需在 willDisplay 时再次配置。
    func consumePending(_ view: AnyObject, identity: AnyListIdentity) -> Bool {
        guard let entry = entries.object(forKey: view), entry.key.identity == identity, entry.pending else {
            return false
        }
        entry.pending = false
        return true
    }
}

/// 等待 coordinator 执行的全量刷新请求。
struct ListFullRefreshRequest {
    /// 全量刷新使用的 mutation 调度与动画配置。
    let transaction: ListTransaction
    /// reloadData 后重配可见内容时使用的过渡方式。
    let transition: ListContentTransition
    var beginCommit: (() -> Bool)? = nil
    /// 内部状态、布局和滚动锚点恢复后调用的最终回调。
    let completion: ((ListApplySummary) -> Void)?
}

/// 在一个 adapter 内串行化所有会提交 UIKit 列表状态的 mutation。
@MainActor
final class ListMutationCoordinator {
    /// 标识当前唯一正在执行的 UIKit mutation，并记录其是否被后续请求逻辑取代。
    final class Token: @unchecked Sendable {
        /// 当前 mutation 的语义类型；只有 apply 允许被后续 apply 标记为 superseded。
        let kind: ListPendingMutationKind
        /// 当前 mutation 使用的排队策略；`.serial` token 不允许被 supersede。
        let updatePolicy: ListUpdatePolicy
        /// mutation 不会被强行取消，但完成时需要报告 `.superseded`。
        var isSuperseded = false

        init(kind: ListPendingMutationKind, updatePolicy: ListUpdatePolicy) {
            self.kind = kind
            self.updatePolicy = updatePolicy
        }
    }

    /// 当前正在操作 UIKit 的 token；非空即表示新请求必须入队。
    private(set) var activeToken: Token?

    /// 是否已有 mutation 占用 UIKit 提交阶段。
    var isExecuting: Bool { activeToken != nil }

    /// 开始一次 UIKit mutation，并验证没有重叠提交。
    func begin(kind: ListPendingMutationKind, updatePolicy: ListUpdatePolicy) -> Token {
        precondition(activeToken == nil, "ListKit attempted to start overlapping UIKit mutations")
        let token = Token(kind: kind, updatePolicy: updatePolicy)
        activeToken = token
        return token
    }

    /// 将正在执行的 `.coalesceLatest` mutation 标记为已被更新请求取代。
    ///
    /// 已提交给 UIKit 的工作仍会自然结束；adapter 在完成边界读取 token 并返回
    /// `.superseded`，避免尝试取消无法安全撤回的 diffable 更新。
    func supersedeActiveApply() {
        guard activeToken?.kind == .apply,
              activeToken?.updatePolicy == .coalesceLatest else { return }
        activeToken?.isSuperseded = true
    }

    /// 释放当前 mutation。传入非当前 token 表示 adapter 的完成时序发生错误。
    func finish(_ token: Token) {
        precondition(activeToken === token, "ListKit finished a mutation that was not active")
        activeToken = nil
    }
}

/// pending 队列中可合并或可替代的 mutation 类型。
enum ListPendingMutationKind: Equatable {
    case outlineChange
    case rowMove
    case apply
    case targetedRefresh
    case fullRefresh
}

@MainActor
final class ListPendingMutationRequest {
    enum State: Equatable {
        case queued
        case starting
        case committed
        case finished
    }

    /// 请求类型决定队列合并和全量刷新覆盖规则。
    let kind: ListPendingMutationKind
    /// `.serial` 保留每个请求；`.coalesceLatest` 允许合并或替代。
    let updatePolicy: ListUpdatePolicy
    /// 请求执行前是否必须等待 UIKit 完成未提交的更新。
    let requiresCommittedUpdates: Bool
    private(set) var state: State = .queued
    /// apply 等不可结构化合并请求的实际执行入口。
    private let startHandler: () -> Void
    /// 请求尚未执行即被替代时使用的最终回调。
    private let supersedeHandler: () -> Void
    /// 非合并请求的 async subscriber；completion/fire-and-forget 不设置。
    private let subscriberID: UUID?
    private let cancellationHandler: (() -> Void)?
    /// 相邻的定向刷新请求可合并。
    private var targetedRefresh: RefreshPayload?

    init(
        kind: ListPendingMutationKind,
        updatePolicy: ListUpdatePolicy,
        requiresCommittedUpdates: Bool = false,
        subscriberID: UUID? = nil,
        onCancel: (() -> Void)? = nil,
        start: @escaping () -> Void,
        supersede: @escaping () -> Void
    ) {
        self.kind = kind
        self.updatePolicy = updatePolicy
        self.requiresCommittedUpdates = requiresCommittedUpdates
        self.subscriberID = subscriberID
        self.cancellationHandler = onCancel
        self.startHandler = start
        self.supersedeHandler = supersede
    }

    init(
        targets: [ListRefreshTarget],
        sectionID: AnyListID?,
        scope: ListRefreshScope,
        action: ListRefreshAction,
        transaction: ListTransaction,
        subscriberID: UUID? = nil,
        beginCommit: (() -> Bool)? = nil,
        completion: ((ListRefreshSummary) -> Void)?,
        execute: @escaping (
            [ListRefreshSubscriber],
            AnyListID?,
            ListRefreshScope,
            ListTransaction,
        ) -> Void
    ) {
        self.kind = .targetedRefresh
        self.updatePolicy = transaction.updatePolicy
        self.requiresCommittedUpdates = false
        self.subscriberID = nil
        self.cancellationHandler = nil
        self.startHandler = {}
        self.supersedeHandler = {}
        self.targetedRefresh = RefreshPayload(
            sectionID: sectionID,
            scope: scope,
            transaction: transaction,
            subscribers: [ListRefreshSubscriber(
                id: subscriberID,
                targets: Set(targets),
                action: action,
                beginCommit: beginCommit,
                completion: completion
            )],
            execute: execute
        )
    }

    /// 执行最终合并后的请求，并把同一次执行结果分别映射回原始调用方。
    func start() {
        precondition(state == .queued)
        state = .starting
        if let targetedRefresh {
            targetedRefresh.execute(
                targetedRefresh.subscribers,
                targetedRefresh.sectionID,
                targetedRefresh.scope,
                targetedRefresh.transaction
            )
            return
        }
        startHandler()
    }

    /// 在请求开始前以 `.superseded` 完成所有原始调用方。
    func supersede() {
        guard state == .queued else { return }
        state = .finished
        if let targetedRefresh {
            for subscriber in targetedRefresh.subscribers {
                subscriber.completion?(ListRefreshSummary(
                    requestedTargetCount: subscriber.targets.count,
                    animation: ListAnimationSummary(completionState: .superseded)
                ))
            }
            return
        }
        supersedeHandler()
    }

    func markCommitted() {
        guard state == .starting else { return }
        state = .committed
    }

    func markFinished() {
        state = .finished
    }

    /// 合并兼容的定向刷新；action 冲突按 reload > invalidate > reconfigure 升级。
    ///
    /// Section、scope 或 transaction 不同会影响目标和动画语义，因此不允许合并。
    func mergeCompatibleRefresh(_ request: ListPendingMutationRequest) -> Bool {
        guard updatePolicy == .coalesceLatest,
              request.updatePolicy == .coalesceLatest,
              var current = targetedRefresh,
              let incoming = request.targetedRefresh,
              current.sectionID == incoming.sectionID,
              current.scope == incoming.scope,
              current.transaction == incoming.transaction else { return false }

        current.subscribers.append(contentsOf: incoming.subscribers)
        targetedRefresh = current
        return true
    }

    private struct RefreshPayload {
        /// 可选 Section 过滤条件；不同过滤条件的请求不能合并。
        let sectionID: AnyListID?
        /// 执行前解析目标时使用的可见性范围。
        let scope: ListRefreshScope
        /// 动画和队列语义；仅完全相同的 transaction 可以合并。
        let transaction: ListTransaction
        /// 每个原始请求保留自己的目标、action、取消标识和 completion。
        var subscribers: [ListRefreshSubscriber]
        /// 由具体 adapter 提供的执行入口，出队时才解析 snapshot identity。
        let execute: (
            [ListRefreshSubscriber],
            AnyListID?,
            ListRefreshScope,
            ListTransaction
        ) -> Void
    }

    struct CancellationResult {
        let matched: Bool
        let shouldRemoveRequest: Bool
        let callbacks: [() -> Void]
    }

    /// 只允许 queued subscriber 被移除；starting/committed 后必须等待真实 UIKit 结果。
    func cancelSubscriber(_ id: UUID) -> CancellationResult {
        guard state == .queued else {
            return CancellationResult(matched: false, shouldRemoveRequest: false, callbacks: [])
        }
        if subscriberID == id {
            state = .finished
            return CancellationResult(
                matched: true,
                shouldRemoveRequest: true,
                callbacks: cancellationHandler.map { [$0] } ?? []
            )
        }
        if var targetedRefresh,
           let index = targetedRefresh.subscribers.firstIndex(where: { $0.id == id }) {
            let subscriber = targetedRefresh.subscribers.remove(at: index)
            self.targetedRefresh = targetedRefresh
            return CancellationResult(
                matched: true,
                shouldRemoveRequest: targetedRefresh.subscribers.isEmpty,
                callbacks: subscriber.completion.map { completion in
                    [{ completion(ListRefreshSummary(
                        requestedTargetCount: subscriber.targets.count,
                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                    )) }]
                } ?? []
            )
        }
        return CancellationResult(matched: false, shouldRemoveRequest: false, callbacks: [])
    }

    /// 列表或 adapter 释放时，结束尚未进入 commit gate 的全部 subscriber。
    func cancelBeforeCommitCallbacks() -> [() -> Void] {
        guard state == .queued else { return [] }
        state = .finished
        if let targetedRefresh {
            return targetedRefresh.subscribers.compactMap { subscriber in
                subscriber.completion.map { completion in
                    { completion(ListRefreshSummary(
                        requestedTargetCount: subscriber.targets.count,
                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                    )) }
                }
            }
        }
        return cancellationHandler.map { [$0] } ?? []
    }
}

struct ListRefreshSubscriber {
    let id: UUID?
    let targets: Set<ListRefreshTarget>
    let action: ListRefreshAction
    /// async subscriber 在真正执行时检查取消；返回 false 已恢复其 continuation。
    var beginCommit: (() -> Bool)? = nil
    let completion: ((ListRefreshSummary) -> Void)?
}

/// Collection 与 Table 共用的 mutation 排队器。UIKit 执行仍留在各 adapter，
/// 这里只维护单一 FIFO、相邻合并和未提交 apply 的替代规则。
@MainActor
final class ListMutationScheduler {
    let coordinator = ListMutationCoordinator()
    private var pending: [ListPendingMutationRequest] = []

    var isExecuting: Bool { coordinator.isExecuting }
    var hasPendingRequests: Bool { !pending.isEmpty }

    isolated deinit {
        pending.flatMap { $0.cancelBeforeCommitCallbacks() }.forEach { $0() }
    }

    func enqueue(_ request: ListPendingMutationRequest) {
        if request.kind == .targetedRefresh,
           pending.last?.mergeCompatibleRefresh(request) == true {
            return
        }

        var superseded: ListPendingMutationRequest?
        if request.updatePolicy == .coalesceLatest,
           request.kind == .apply,
           pending.last?.kind == .apply,
           pending.last?.updatePolicy == .coalesceLatest {
            superseded = pending.removeLast()
            coordinator.supersedeActiveApply()
        } else if request.updatePolicy == .coalesceLatest,
                  request.kind == .apply {
            coordinator.supersedeActiveApply()
        } else if request.updatePolicy == .coalesceLatest,
                  request.kind == .fullRefresh,
                  pending.last?.kind == .fullRefresh,
                  pending.last?.updatePolicy == .coalesceLatest {
            superseded = pending.removeLast()
        }

        pending.append(request)
        superseded?.supersede()
    }

    /// 队首请求需要等待 UIKit 时保留其位置，调用方稍后重试。
    @discardableResult
    func startNext(hasUncommittedUpdates: Bool) -> Bool {
        guard !coordinator.isExecuting, let first = pending.first else { return false }
        guard !(first.requiresCommittedUpdates && hasUncommittedUpdates) else { return false }
        pending.removeFirst().start()
        return true
    }

    /// 取消所有尚未提交的请求，并逐一完成原始 subscriber 的取消回调。
    ///
    /// 先移除队列并提取全部回调，再通知调用方，避免回调重入时启动待取消请求，
    /// 或重复完成已经取消的 subscriber。正在执行的请求仍由其 UIKit completion 收尾。
    func cancelPendingRequests() {
        let requests = pending
        pending.removeAll()
        let callbacks = requests.flatMap { $0.cancelBeforeCommitCallbacks() }
        callbacks.forEach { $0() }
    }

    /// 取消一个尚未进入 commit gate 的 async subscriber。
    @discardableResult
    func cancelSubscriber(_ id: UUID) -> Bool {
        for index in pending.indices {
            let result = pending[index].cancelSubscriber(id)
            guard result.matched else { continue }
            if result.shouldRemoveRequest { pending.remove(at: index) }
            result.callbacks.forEach { $0() }
            return true
        }
        return false
    }
}

extension ListRefreshAction {
    /// 返回生命周期影响更强的 action，用于合并重复 presentation identity。
    static func stronger(_ lhs: Self, _ rhs: Self) -> Self {
        func rank(_ action: Self) -> Int {
            switch action {
            case .reconfigure(layout: .none): 0
            case .reconfigure(layout: .invalidate): 1
            case .reload: 2
            }
        }
        return rank(lhs) >= rank(rhs) ? lhs : rhs
    }
}

private extension ListRefreshSummary {
    func replacingRequestedTargetCount(_ requestedTargetCount: Int) -> Self {
        ListRefreshSummary(
            requestedTargetCount: requestedTargetCount,
            matchedTargetCount: matchedTargetCount,
            refreshMetrics: refreshMetrics,
            animation: animation
        )
    }
}

private struct ListSnapshotRefreshPlan {
    /// 使用 `reconfigureItems` 的 identity；与 `reloadItems` 互斥。
    var reconfigureItems: [AnyListIdentity] = []
    /// `reconfigureItems` 中还需在完成后主动重新测量布局的 identity。
    var layoutInvalidationItems: [AnyListIdentity] = []
    /// 使用 `reloadItems` 的 identity；冲突时优先级高于 reconfigure。
    var reloadItems: [AnyListIdentity] = []
    /// supplementary reload 触发的 Section；覆盖其中所有 Row 与 supplementary 刷新。
    var reloadSections: [AnyListID] = []
}

extension ListRefreshTrigger {
    /// 在 presentation identity 保持不变时，按新旧内容版本解析本次 apply 是否刷新。
    func shouldRefresh(newID: AnyListID?, oldID: AnyListID?) -> Bool {
        switch self {
        case .automatic:
            return newID == nil || newID != oldID
        case .idChanges:
            return newID != oldID
        case .everyApply:
            return true
        case .never:
            return false
        }
    }
}

/// 根据不可变描述快照规划差异更新和刷新动作，不直接操作 UIKit 视图。
enum ListApplyPlanner {
    /// 根据新旧描述树生成结构 diff、刷新分组和初始 summary。
    static func makePlan(
        old oldSections: [ListSectionSnapshot],
        new newSections: [ListSectionSnapshot],
        options: ListApplyOptions,
        diagnosticsIssues: [ListDiagnosticsIssue],
        supplementaryReplacementSections: [AnyListID] = [],
        visibleSupplementaries: @autoclosure () -> Set<AnyListIdentity> = []
    ) -> ListApplyPlan {
        let oldRows = oldSections.flatMap(\.rows)
        let newRows = newSections.flatMap(\.rows)
        let oldSupplementaries = oldSections.flatMap(\.supplementaries)
        let newSupplementaries = newSections.flatMap(\.supplementaries)
        let movedRowCount = inferredRowMoveCount(old: oldSections, new: newSections)
        let sectionChanges = sectionChanges(old: oldSections, new: newSections)
        let oldRowsByIdentity = lookup(from: oldRows)
        let newRowsByIdentity = lookup(from: newRows)
        let oldSupplementariesByIdentity = lookup(from: oldSupplementaries)
        let newSupplementariesByIdentity = lookup(from: newSupplementaries)

        let shouldApplyDiffable = !shouldStopBeforeDiffableApply(
            issues: diagnosticsIssues,
            options: options
        )
        let snapshotRefresh = shouldApplyDiffable
            ? snapshotRefreshPlan(
                oldRowsByIdentity: oldRowsByIdentity,
                newRows: newRows,
                oldSupplementariesByIdentity: oldSupplementariesByIdentity,
                newSupplementaries: newSupplementaries,
                supplementaryReplacementSections: supplementaryReplacementSections,
                visibleSupplementaries: visibleSupplementaries
            )
            : ListSnapshotRefreshPlan()
        let reloadedSectionIDs = Set(snapshotRefresh.reloadSections)
        var supplementaryReconfigurations: [AnyListIdentity: ListSupplementaryReconfiguration] = [:]
        if shouldApplyDiffable {
            for node in newSupplementaries {
                guard !reloadedSectionIDs.contains(node.identity.sectionID),
                      let old = oldSupplementariesByIdentity[node.identity],
                      shouldReconfigureSupplementary(node, oldSupplementary: old) else { continue }
                supplementaryReconfigurations[node.identity] = ListSupplementaryReconfiguration(
                    rule: node.refreshRule, idChanged: old.refreshRule.id != node.refreshRule.id
                )
            }
        }
        let initialSummary = makeSummary(
            oldRowsByIdentity: oldRowsByIdentity,
            newRowsByIdentity: newRowsByIdentity,
            oldSupplementariesByIdentity: oldSupplementariesByIdentity,
            newSupplementariesByIdentity: newSupplementariesByIdentity,
            refreshMetrics: ListRefreshMetrics(
                snapshotReconfiguredRowCount: snapshotRefresh.reconfigureItems.count,
                reloadedRowCount: snapshotRefresh.reloadItems.count,
                reloadedSectionCount: snapshotRefresh.reloadSections.count
            ),
            diagnosticsIssues: diagnosticsIssues,
            movedRowCount: movedRowCount,
            sectionChanges: sectionChanges
        )

        return ListApplyPlan(
            shouldApplyDiffable: shouldApplyDiffable,
            snapshotReconfigureItems: snapshotRefresh.reconfigureItems,
            snapshotLayoutInvalidationItems: snapshotRefresh.layoutInvalidationItems,
            snapshotReloadItems: snapshotRefresh.reloadItems,
            snapshotReloadSections: snapshotRefresh.reloadSections,
            shouldRunVisibleRefresh: !supplementaryReconfigurations.isEmpty || newRows.contains { row in
                guard !reloadedSectionIDs.contains(row.identity.sectionID),
                      let old = oldRowsByIdentity[row.identity] else { return false }
                return shouldRefreshVisibleRow(row, oldRow: old)
            },
            changedSectionCount: sectionChanges.changedCount,
            initialSummary: initialSummary,
            oldRowsByIdentity: oldRowsByIdentity,
            newRowsByIdentity: newRowsByIdentity,
            supplementaryReconfigurations: supplementaryReconfigurations
        )
    }

    /// 判断 kept Row 是否应在 snapshot 提交后进行可见原地重配。
    static func shouldRefreshVisibleRow(
        _ row: ListNodeSnapshot,
        oldRow: ListNodeSnapshot
    ) -> Bool {
        let rule = row.refreshRule
        guard row.role == .row, rule.scope == .visible else { return false }
        return rule.when.shouldRefresh(
            newID: row.refreshRule.id,
            oldID: oldRow.refreshRule.id
        )
    }

    /// 判断附属视图是否触发重配。执行阶段再按 scope 处理已配置的视图。
    static func shouldReconfigureSupplementary(
        _ supplementary: ListNodeSnapshot,
        oldSupplementary: ListNodeSnapshot
    ) -> Bool {
        let rule = supplementary.refreshRule
        guard supplementary.role == .supplementary, case .reconfigure = rule.action else { return false }
        return rule.when.shouldRefresh(
            newID: supplementary.refreshRule.id,
            oldID: oldSupplementary.refreshRule.id
        )
    }

    /// 根据 diagnostics 模式决定结构问题是否阻止本次 diffable 提交。
    private static func shouldStopBeforeDiffableApply(
        issues: [ListDiagnosticsIssue],
        options: ListApplyOptions
    ) -> Bool {
        guard !issues.isEmpty else { return false }

        switch options.diagnostics.mode {
        case .disabled:
            return false
        case .warning:
            return true
        case .assertion:
            assertionFailure(issues.map(\.message).joined(separator: "\n"))
            return true
        }
    }

    /// 对 kept Row 解析 snapshot 级 action，并按生命周期强度消解 identity 冲突。
    private static func snapshotRefreshPlan(
        oldRowsByIdentity: [AnyListIdentity: ListNodeSnapshot],
        newRows: [ListNodeSnapshot],
        oldSupplementariesByIdentity: [AnyListIdentity: ListNodeSnapshot],
        newSupplementaries: [ListNodeSnapshot],
        supplementaryReplacementSections: [AnyListID],
        visibleSupplementaries: () -> Set<AnyListIdentity>
    ) -> ListSnapshotRefreshPlan {
        // 身份替换属于结构变化，不受内容版本或 .never 刷新策略影响。
        // 先确定分区重载，再解析条目动作，避免同一分区同时参与分区重载与条目刷新。
        var reloadedSectionIDs: Set<AnyListID> = []
        var orderedReloadSectionIDs = supplementaryReplacementSections.filter {
            reloadedSectionIDs.insert($0).inserted
        }
        var visibleIDs: Set<AnyListIdentity>?
        for supplementary in newSupplementaries {
            let rule = supplementary.refreshRule
            guard let oldSupplementary = oldSupplementariesByIdentity[supplementary.identity],
                  supplementary.role == .supplementary,
                  rule.action == .reload,
                  rule.when.shouldRefresh(
                    newID: supplementary.refreshRule.id,
                    oldID: oldSupplementary.refreshRule.id
                  ) else { continue }
            // 分区重载必须随快照提交，按提交前真正显示的附属视图筛选，不能仅判断分区可见。
            if rule.scope == .visible {
                if visibleIDs == nil { visibleIDs = visibleSupplementaries() }
                guard visibleIDs?.contains(supplementary.identity) == true else { continue }
            }
            if reloadedSectionIDs.insert(supplementary.identity.sectionID).inserted {
                orderedReloadSectionIDs.append(supplementary.identity.sectionID)
            }
        }

        // 同一 presentation identity 可能由重复展示描述命中。先按 identity 汇总最强
        // action，再统一输出，保证三类 snapshot 操作互斥且不会重复提交。
        var resolvedActions: [AnyListIdentity: ListRefreshAction] = [:]
        for row in newRows {
            let rule = row.refreshRule
            guard !reloadedSectionIDs.contains(row.identity.sectionID),
                  let oldRow = oldRowsByIdentity[row.identity],
                  row.role == .row,
                  rule.scope == .allMatching,
                  rule.when.shouldRefresh(
                    newID: row.refreshRule.id,
                    oldID: oldRow.refreshRule.id
                  ) else { continue }

            if let existing = resolvedActions[row.identity] {
                resolvedActions[row.identity] = ListRefreshAction.stronger(existing, rule.action)
            } else {
                resolvedActions[row.identity] = rule.action
            }
        }

        var result = ListSnapshotRefreshPlan(reloadSections: orderedReloadSectionIDs)
        var emitted: Set<AnyListIdentity> = []
        for row in newRows {
            guard emitted.insert(row.identity).inserted,
                  let action = resolvedActions[row.identity] else { continue }
            switch action {
            case .reconfigure(let layout):
                result.reconfigureItems.append(row.identity)
                if layout == .invalidate {
                    result.layoutInvalidationItems.append(row.identity)
                }
            case .reload:
                result.reloadItems.append(row.identity)
            }
        }
        return result
    }

    /// 将结构集合差异与刷新指标汇总为同步提交阶段的 summary。
    private static func makeSummary(
        oldRowsByIdentity: [AnyListIdentity: ListNodeSnapshot],
        newRowsByIdentity: [AnyListIdentity: ListNodeSnapshot],
        oldSupplementariesByIdentity: [AnyListIdentity: ListNodeSnapshot],
        newSupplementariesByIdentity: [AnyListIdentity: ListNodeSnapshot],
        refreshMetrics: ListRefreshMetrics,
        diagnosticsIssues: [ListDiagnosticsIssue],
        movedRowCount: Int,
        sectionChanges: ListSectionChanges
    ) -> ListApplySummary {
        let oldIDs = Set(oldRowsByIdentity.keys)
        let newIDs = Set(newRowsByIdentity.keys)
        let keptIDs = oldIDs.intersection(newIDs)
        let rowIDChangedCount = keptIDs.reduce(into: 0) { count, identity in
            guard oldRowsByIdentity[identity]?.refreshRule.id != newRowsByIdentity[identity]?.refreshRule.id else { return }
            count += 1
        }

        let oldSupplementaryIDs = Set(oldSupplementariesByIdentity.keys)
        let newSupplementaryIDs = Set(newSupplementariesByIdentity.keys)
        let keptSupplementaryIDs = oldSupplementaryIDs.intersection(newSupplementaryIDs)
        let supplementaryIDChangedCount = keptSupplementaryIDs.reduce(into: 0) { count, identity in
            guard oldSupplementariesByIdentity[identity]?.refreshRule.id != newSupplementariesByIdentity[identity]?.refreshRule.id else { return }
            count += 1
        }

        return ListApplySummary(
            insertedSectionCount: sectionChanges.insertedCount,
            deletedSectionCount: sectionChanges.deletedCount,
            movedSectionCount: sectionChanges.movedCount,
            keptSectionCount: sectionChanges.keptCount,
            insertedRowCount: newIDs.subtracting(oldIDs).count,
            deletedRowCount: oldIDs.subtracting(newIDs).count,
            movedRowCount: movedRowCount,
            keptRowCount: keptIDs.count,
            rowIDChangedCount: rowIDChangedCount,
            supplementaryIDChangedCount: supplementaryIDChangedCount,
            refreshMetrics: refreshMetrics,
            diagnosticsIssues: diagnosticsIssues
        )
    }

    /// 通过 CollectionDifference 的 move association 计算稳定 identity 的移动集合。
    private static func inferredMovedIdentities<ID>(old: [ID], new: [ID]) -> Set<ID>
    where ID: Hashable {
        new.difference(from: old)
            .inferringMoves()
            .reduce(into: Set<ID>()) { identities, change in
                guard case .insert(_, let identity, associatedWith: .some) = change else { return }
                identities.insert(identity)
            }
    }

    /// 统计同一 Section 内的 Row 移动；跨 Section 迁移由删除和插入表示。
    private static func inferredRowMoveCount(
        old: [ListSectionSnapshot],
        new: [ListSectionSnapshot]
    ) -> Int {
        let oldRowsBySection = old.reduce(into: [AnyListID: [AnyListIdentity]]()) { result, section in
            result[section.sectionID] = section.rows.map(\.identity)
        }
        let newRowsBySection = new.reduce(into: [AnyListID: [AnyListIdentity]]()) { result, section in
            result[section.sectionID] = section.rows.map(\.identity)
        }
        return Set(oldRowsBySection.keys).intersection(newRowsBySection.keys).reduce(into: 0) { count, sectionID in
            count += inferredMovedIdentities(
                old: oldRowsBySection[sectionID] ?? [],
                new: newRowsBySection[sectionID] ?? []
            ).count
        }
    }

    /// 计算 Section 的插入、删除、移动、保留和内容变化数量。
    private static func sectionChanges(
        old: [ListSectionSnapshot],
        new: [ListSectionSnapshot]
    ) -> ListSectionChanges {
        let oldIDs = old.map(\.sectionID)
        let newIDs = new.map(\.sectionID)
        let oldIDSet = Set(oldIDs)
        let newIDSet = Set(newIDs)
        let movedIDs = inferredMovedIdentities(old: oldIDs, new: newIDs)
        let oldFingerprints = sectionFingerprints(from: old)
        let newFingerprints = sectionFingerprints(from: new)
        let contentChangedIDs = Set(oldFingerprints.keys).union(newFingerprints.keys).filter { sectionID in
            oldFingerprints[sectionID] != newFingerprints[sectionID]
        }
        return ListSectionChanges(
            insertedCount: newIDSet.subtracting(oldIDSet).count,
            deletedCount: oldIDSet.subtracting(newIDSet).count,
            movedCount: movedIDs.count,
            keptCount: oldIDSet.intersection(newIDSet).count,
            changedCount: contentChangedIDs.union(movedIDs).count
        )
    }

    /// 为每个 Section 生成轻量内容指纹，供 changed section 统计使用。
    ///
    /// Diagnostics 可能因重复 Section ID 主动阻止 apply，因此这里先生成可覆盖的
    /// 字典以完成 summary，而不在 planner 内再次触发异常。
    private static func sectionFingerprints(
        from sections: [ListSectionSnapshot]
    ) -> [AnyListID: ListSectionChangeFingerprint] {
        sections.reduce(into: [:]) { fingerprints, section in
            fingerprints[section.sectionID] = ListSectionChangeFingerprint(section: section)
        }
    }

    /// 将节点数组转换为按 presentation identity 查询的最新值字典。
    private static func lookup(from nodes: [ListNodeSnapshot]) -> [AnyListIdentity: ListNodeSnapshot] {
        nodes.reduce(into: [:]) { result, node in
            result[node.identity] = node
        }
    }
}

private struct ListSectionChangeFingerprint: Equatable {
    /// 保留 Row 顺序的内容指纹。
    let rows: [ListNodeChangeFingerprint]
    /// 保留 supplementary 顺序的内容指纹。
    let supplementaries: [ListNodeChangeFingerprint]

    /// 从 planner 的 Section 快照提取结构与内容版本指纹。
    init(section: ListSectionSnapshot) {
        rows = section.rows.map(ListNodeChangeFingerprint.init)
        supplementaries = section.supplementaries.map(ListNodeChangeFingerprint.init)
    }
}

private struct ListSectionChanges {
    /// 新增 Section 数量。
    let insertedCount: Int
    /// 删除 Section 数量。
    let deletedCount: Int
    /// 保持 identity 但顺序变化的 Section 数量。
    let movedCount: Int
    /// 新旧描述树中均存在的 Section 数量。
    let keptCount: Int
    /// 内容指纹变化或发生移动、需要计入动画观测的 Section 数量。
    let changedCount: Int
}

private struct ListNodeChangeFingerprint: Equatable {
    /// 节点的 presentation identity。
    let identity: AnyListIdentity
    /// 调用方提供的内容版本标识。
    let version: AnyListID?

    /// 从 planner 节点提取内容变化所需的最小字段。
    init(node: ListNodeSnapshot) {
        identity = node.identity
        version = node.refreshRule.id
    }
}

@MainActor
final class ListAnimationCompletionCoordinator {
    /// 初始哨兵表示“调度阶段尚未结束”，防止同步动画提前触发最终 completion。
    private var pendingCount = 1
    /// 回调仅由本 MainActor 协调器持有和调用，不跨隔离域传递。
    private let completion: () -> Void

    /// 创建带初始调度哨兵的完成协调器。
    init(completion: @escaping () -> Void) {
        self.completion = completion
    }

    /// 登记一个异步内容或布局动画。
    func enter() {
        pendingCount += 1
    }

    /// 完成一个已登记任务；计数归零时只调用一次最终 completion。
    func leave() {
        pendingCount -= 1
        if pendingCount == 0 {
            completion()
        }
    }

    /// 释放初始哨兵，表示本轮不会再登记新的动画任务。
    func finishScheduling() {
        leave()
    }
}

extension TableSection {
    var coreSnapshot: ListSectionSnapshot {
        ListSectionSnapshot(
            sectionID: AnyListID(id),
            rows: rows.map { ListNodeSnapshot(identity: $0.identity, refreshRule: $0.refreshRule, role: .row) },
            supplementaries: supplementaries.map {
                ListNodeSnapshot(identity: $0.identity, refreshRule: $0.refreshRule, role: .supplementary)
            }
        )
    }
}

extension ListDiagnostics {
    /// 检查 Section、Row 和 supplementary presentation identity 是否重复。
    static func validate(_ sections: [ListSectionSnapshot]) -> [ListDiagnosticsIssue] {
        var issues: [ListDiagnosticsIssue] = []
        var seenSections: Set<AnyListID> = []
        var seenRows: Set<AnyListIdentity> = []
        var seenSupplementaries: Set<AnyListIdentity> = []

        for section in sections {
            if !seenSections.insert(section.sectionID).inserted {
                issues.append(
                    ListDiagnosticsIssue(
                        kind: .duplicateSection,
                        message: "ListKit: duplicate section identity \(section.sectionID)"
                    )
                )
            }

            for row in section.rows where !seenRows.insert(row.identity).inserted {
                issues.append(
                    ListDiagnosticsIssue(
                        kind: .duplicateRow,
                        message: "ListKit: duplicate row identity in section \(section.sectionID), row \(row.identity.rowID)"
                    )
                )
            }

            var kindCounts: [String: Int] = [:]
            for supplementary in section.supplementaries {
                if let kind = supplementary.identity.supplementaryKind {
                    kindCounts[kind, default: 0] += 1
                }
                guard !seenSupplementaries.insert(supplementary.identity).inserted else { continue }
                issues.append(
                    ListDiagnosticsIssue(
                        kind: .duplicateSupplementary,
                        message: "ListKit: duplicate supplementary identity in section \(section.sectionID)"
                    )
                )
            }
            for (kind, count) in kindCounts where count > 1 {
                issues.append(ListDiagnosticsIssue(
                    kind: .duplicateSupplementaryKind,
                    message: "ListKit: section \(section.sectionID) declares \(count) supplementary views for kind \(kind); each kind must identify one declaration within a section"
                ))
            }
        }

        return issues
    }
}

enum ListApplyLogger {
    private static let applyLogger = Logger(subsystem: "ListKit", category: "Apply")
    private static let diagnosticsLogger = Logger(subsystem: "ListKit", category: "Diagnostics")

    /// DEBUG 下按 diagnostics 配置输出结构问题。
    static func logDiagnostics(issues: [ListDiagnosticsIssue], options: ListApplyOptions) {
        logDiagnostics(issues: issues, options: options.diagnostics)
    }

    /// DEBUG 下统一输出结构与布局诊断警告。
    static func logDiagnostics(issues: [ListDiagnosticsIssue], options: ListDiagnosticsOptions) {
        #if DEBUG
        guard options.mode != .disabled else { return }
        for issue in issues {
            diagnosticsLogger.warning("\(issue.message, privacy: .public)")
        }
        #endif
    }

    /// DEBUG 下设置 -ListKitLogApplySummary true 后，按配置输出一次 apply 的统计。
    static func logApplySummary(
        _ summary: ListApplySummary,
        options: ListApplyOptions,
        prefix: String = "ListKit apply summary"
    ) {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard options.diagnostics.logsApplySummary,
              let argumentIndex = arguments.firstIndex(of: "-ListKitLogApplySummary"),
              argumentIndex + 1 < arguments.count,
              arguments[argumentIndex + 1] == "true" else { return }
        let message = (
            "\(prefix): sectionInserted=\(summary.insertedSectionCount), sectionDeleted=\(summary.deletedSectionCount), sectionMoved=\(summary.movedSectionCount), sectionKept=\(summary.keptSectionCount), rowInserted=\(summary.insertedRowCount), rowDeleted=\(summary.deletedRowCount), rowMoved=\(summary.movedRowCount), rowKept=\(summary.keptRowCount), rowIDChanged=\(summary.rowIDChangedCount), snapshotReconfiguredRows=\(summary.refreshMetrics.snapshotReconfiguredRowCount), visibleReconfiguredRows=\(summary.refreshMetrics.visibleReconfiguredRowCount), reloadedRows=\(summary.refreshMetrics.reloadedRowCount), supplementaryIDChanged=\(summary.supplementaryIDChangedCount), visibleReconfiguredSupplementaries=\(summary.refreshMetrics.visibleReconfiguredSupplementaryCount), reloadedSections=\(summary.refreshMetrics.reloadedSectionCount), animation=\(summary.animation.completionState), snapshotAnimated=\(summary.animation.snapshotAnimated), outlineAnimated=\(summary.animation.outlineAnimatedSectionCount), contentTransitions=\(summary.animation.contentTransitionCount), layoutAnimated=\(summary.animation.layoutAnimated), scrollAnimated=\(summary.animation.scrollAnimated), anchorCompensation=\(summary.animation.anchorCompensation), reduceMotion=\(summary.animation.reduceMotionApplied), diagnostics=\(summary.diagnosticsIssues.count)"
        )
        applyLogger.debug("\(message, privacy: .public)")
        #endif
    }
}

@MainActor
final class ListEventRouter<Context> {
    /// 事件具体类型到类型安全处理闭包的擦除映射。
    private var handlers: [ObjectIdentifier: @MainActor (any ListEvent, Context) -> Void] = [:]

    /// 注册或替换一种事件类型的 adapter 级处理闭包。
    func on<Event>(
        _ eventType: Event.Type = Event.self,
        handler: @escaping @MainActor (Event, Context) -> Void
    ) where Event: ListEvent {
        handlers[ObjectIdentifier(eventType)] = { event, context in
            guard let typedEvent = event as? Event else { return }
            handler(typedEvent, context)
        }
    }

    /// 按事件的动态类型分发，原样传递调用方提供的上下文。
    func dispatch(_ event: any ListEvent, context: Context) {
        handlers[ObjectIdentifier(type(of: event))]?(event, context)
    }
}
