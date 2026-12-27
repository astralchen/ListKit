import UIKit

/// 主动刷新目标。分区由 adapter 的 in 参数限定，省略时匹配所有分区。
public struct ListRefreshTarget: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case all, section, sectionIndexTitles, row, header, footer
        case supplementary(String)
        case itemSupplementary(String)
    }

    let kind: Kind
    let id: AnyListID?

    /// 重载已提交的整份列表。设置 in 或 .visible 时仅重载匹配的分区。
    public static let all = Self(kind: .all, id: nil)

    /// 刷新整份分区索引，不重载分区内容。索引不受 in、scope 或 action 限制。
    /// Table 重新查询标题，Collection 更新自定义索引或系统索引的定位映射。
    public static let sectionIndexTitles = Self(kind: .sectionIndexTitles, id: nil)

    /// 按分区 ID 重载整个分区，包括条目和附属视图。
    public static func section<ID: Hashable & Sendable>(_ id: ID) -> Self {
        Self(kind: .section, id: AnyListID(id))
    }

    /// 匹配具有指定 Row ID 的所有展示变体。
    public static func row<ID: Hashable & Sendable>(_ id: ID) -> Self {
        Self(kind: .row, id: AnyListID(id))
    }

    /// 匹配声明的 Table 页眉或 Collection 标准页眉，包括未指定 id 的视图。
    public static let header = Self(kind: .header, id: nil)

    /// 匹配声明的 Table 页脚或 Collection 标准页脚，包括未指定 id 的视图。
    public static let footer = Self(kind: .footer, id: nil)

    /// 限定页眉的业务元素 ID。
    public static func header<ID: Hashable & Sendable>(_ id: ID) -> Self {
        Self(kind: .header, id: AnyListID(id))
    }

    /// 限定页脚的业务元素 ID。
    public static func footer<ID: Hashable & Sendable>(_ id: ID) -> Self {
        Self(kind: .footer, id: AnyListID(id))
    }

    /// 匹配 Collection 业务 kind 的全部声明，包括边界视图和条目徽标。
    public static func supplementary(kind: String) -> Self {
        Self(kind: .supplementary(kind), id: nil)
    }

    /// 同时限定 Collection 业务 kind 和元素 ID。
    public static func supplementary<ID: Hashable & Sendable>(_ id: ID, kind: String) -> Self {
        Self(kind: .supplementary(kind), id: AnyListID(id))
    }

    /// 按所属 Row ID 刷新 Collection 条目上的附属视图。不会匹配同 kind 的分区边界视图。
    public static func supplementary<ID: Hashable & Sendable>(kind: String, forRowID rowID: ID) -> Self {
        Self(kind: .itemSupplementary(kind), id: AnyListID(rowID))
    }
}

/// 同一声明可以覆盖多个徽标。省略 rowID 时匹配整份声明，指定时只匹配该行的实例。
struct ListSupplementaryRefreshKey: Hashable {
    let identity: AnyListIdentity
    var rowID: AnyListID? = nil
    var sectionID: AnyListID { identity.sectionID }
}

/// 将可匹配的附属视图描述与当前屏幕上的实例分开，徽标的多个实例可共用一个身份。
struct ListRefreshSupplementary {
    let identity: AnyListIdentity
    let kind: ListRefreshTarget.Kind

    var matchingRowIDs: Set<AnyListID> = []

    func matchedKeys(for targets: Set<ListRefreshTarget>) -> [ListSupplementaryRefreshKey] {
        // 同一调用同时选中整个 kind 和某个徽标时，只计整份声明。
        if matchesDeclaration(targets) { return [.init(identity: identity)] }
        guard case .supplementary(let kind) = kind else { return [] }
        return matchingRowIDs.compactMap { rowID in
            guard targets.contains(.init(kind: .itemSupplementary(kind), id: rowID)) else { return nil }
            return ListSupplementaryRefreshKey(identity: identity, rowID: rowID)
        }
    }

    private func matchesDeclaration(_ targets: Set<ListRefreshTarget>) -> Bool {
        func contains(_ kind: ListRefreshTarget.Kind) -> Bool {
            targets.contains(ListRefreshTarget(kind: kind, id: nil))
                || targets.contains(ListRefreshTarget(kind: kind, id: identity.rowID))
        }
        if contains(kind) { return true }
        guard case .supplementary(let kind) = kind else { return false }
        switch ListSupplementaryRole(kind: kind) {
        case .header: return contains(.header)
        case .footer: return contains(.footer)
        case .custom: return false
        }
    }
}

typealias ListRefreshSnapshot = NSDiffableDataSourceSnapshot<AnyListID, AnyListIdentity>

/// UIKit 的快照、可见实例查询和布局提交由各自的 adapter 提供。
@MainActor
protocol ListTargetedRefreshAdapter: AnyObject, Sendable {
    var mutationScheduler: ListMutationScheduler { get }
    var supplementaryRefreshTracker: ListSupplementaryRefreshTracker { get }
    var hasRefreshView: Bool { get }
    var refreshSnapshot: ListRefreshSnapshot { get }
    func prepareFullRefresh(transaction: ListTransaction) -> ListApplySummary
    func performFullRefresh(_ request: ListFullRefreshRequest)
    func updateSectionIndexTitles()
    var visibleRefreshSections: IndexSet { get }
    var visibleRefreshRows: Set<AnyListIdentity> { get }
    func refreshSupplementaries(scope: ListRefreshScope, itemTargets: [String: Set<AnyListID>]) -> [ListRefreshSupplementary]
    func forEachVisibleSupplementary(_ visit: (ListSupplementaryRefreshKey, UIView, ListRefreshView?) -> Void)
    func visibleRefreshCell(_ id: AnyListIdentity) -> ListRefreshView?
    func invalidateRefreshMeasurements(_ ids: Set<AnyListIdentity>)
    func commitRefreshSnapshot(
        _ snapshot: ListRefreshSnapshot, reloading sections: Set<AnyListID>, animated: Bool,
        completion: @escaping @MainActor () -> Void
    )
    func invalidateRefreshLayout(animated: Bool, completion: @escaping @MainActor (Bool) -> Void)
    func performNextPendingMutationIfNeeded()
}

struct ListRefreshView {
    let contentView: UIView
    let transition: ListContentTransition
    let configure: @MainActor () -> Void
    /// 统一执行 Row 和附属视图的原地重配，返回是否启动了过渡。
    @MainActor func perform(
        animated: Bool, allowsTransition: Bool, coordinator: ListAnimationCompletionCoordinator
    ) -> Bool {
        guard animated else {
            UIView.performWithoutAnimation(configure)
            return false
        }
        guard allowsTransition, case .opacity(let duration) = transition.storage, duration > 0 else {
            configure()
            return false
        }
        coordinator.enter()
        UIView.transition(
            with: contentView, duration: duration,
            options: [.transitionCrossDissolve, .beginFromCurrentState, .allowAnimatedContent],
            animations: configure, completion: { _ in coordinator.leave() })
        return true
    }
}

struct ListSupplementaryRefreshResult {
    var reconfiguredCount = 0
    var transitionCount = 0
    var needsLayoutInvalidation = false

    mutating func record(transitioned: Bool) {
        reconfiguredCount += 1
        if transitioned { transitionCount += 1 }
    }

}

private struct ListRefreshMatch {
    var sections = Set<AnyListID>()
    var rows = Set<AnyListIdentity>()
    var supplementaries = Set<ListSupplementaryRefreshKey>()
}

/// 出队时解析身份，按身份合并动作。分区重载覆盖同区的全部条目和附属视图。
@MainActor
private final class ListTargetedRefreshPlan {
    let subscribers: [ListRefreshSubscriber]
    let scope: ListRefreshScope
    private(set) var rows: [AnyListIdentity: ListRefreshAction] = [:]
    private(set) var supplementaries: [ListSupplementaryRefreshKey: ListRefreshAction] = [:]
    private(set) var reloadSections = Set<AnyListID>()
    private var matches: [ListRefreshMatch] = []
    var transitions = Set<AnyListIdentity>()
    var counts: [ListSupplementaryRefreshKey: ListSupplementaryRefreshResult] = [:]

    init(
        _ subscribers: [ListRefreshSubscriber], sectionID: AnyListID?, scope: ListRefreshScope,
        sectionIDs: [AnyListID], rowIDs: [AnyListIdentity], supplementaries: [ListRefreshSupplementary]
    ) {
        self.subscribers = subscribers
        self.scope = scope
        for subscriber in subscribers {
            var match = ListRefreshMatch()
            for id in sectionIDs where sectionID == nil || sectionID == id {
                if subscriber.targets.contains(.all) || subscriber.targets.contains(.init(kind: .section, id: id)) {
                    match.sections.insert(id)
                    reloadSections.insert(id)
                }
            }
            for id in rowIDs where sectionID == nil || sectionID == id.sectionID {
                guard subscriber.targets.contains(ListRefreshTarget(kind: .row, id: id.rowID)) else { continue }
                match.rows.insert(id)
                rows[id] = .stronger(rows[id] ?? subscriber.action, subscriber.action)
            }
            for element in supplementaries where sectionID == nil || sectionID == element.identity.sectionID {
                for key in element.matchedKeys(for: subscriber.targets) {
                    match.supplementaries.insert(key)
                    if subscriber.action == .reload { reloadSections.insert(key.sectionID) }
                    self.supplementaries[key] = .stronger(self.supplementaries[key] ?? subscriber.action, subscriber.action)
                }
            }
            matches.append(match)
        }
        if !reloadSections.isEmpty {
            rows = rows.filter { !reloadSections.contains($0.key.sectionID) }
            self.supplementaries = self.supplementaries.filter { !reloadSections.contains($0.key.sectionID) }
        }
    }

    var invalidatesLayout: Bool {
        rows.values.contains(.reconfigure(layout: .invalidate))
            || supplementaries.values.contains(.reconfigure(layout: .invalidate))
    }

    func complete(layoutAnimated: Bool = false, reduceMotionApplied: Bool = false) {
        for (subscriber, match) in zip(subscribers, matches) {
            let covered = Set(match.supplementaries.map(\.sectionID) + match.rows.map(\.sectionID))
                .intersection(reloadSections).union(match.sections)
            let actions = match.rows.compactMap { rows[$0] }
            let reloads = actions.filter { $0 == .reload }.count
            let reconfigured = actions.count - reloads
            let invalidates = actions.contains(.reconfigure(layout: .invalidate))
                || match.supplementaries.contains { supplementaries[$0] == .reconfigure(layout: .invalidate) }
            subscriber.completion?(ListRefreshSummary(
                requestedTargetCount: subscriber.targets.count,
                matchedTargetCount: match.sections.count + match.rows.count + match.supplementaries.count
                    + (subscriber.targets.contains(.sectionIndexTitles) ? 1 : 0),
                refreshMetrics: ListRefreshMetrics(
                    snapshotReconfiguredRowCount: scope == .allMatching ? reconfigured : 0,
                    visibleReconfiguredRowCount: scope == .visible ? reconfigured : 0,
                    reloadedRowCount: reloads,
                    visibleReconfiguredSupplementaryCount: match.supplementaries.reduce(0) { $0 + (counts[$1]?.reconfiguredCount ?? 0) },
                    reloadedSectionCount: covered.count
                ),
                animation: ListAnimationSummary(
                    completionState: .completed,
                    contentTransitionCount: transitions.intersection(match.rows).count
                        + match.supplementaries.reduce(0) { $0 + (counts[$1]?.transitionCount ?? 0) },
                    layoutInvalidated: invalidates || !covered.isEmpty,
                    layoutAnimated: invalidates && layoutAnimated,
                    reduceMotionApplied: reduceMotionApplied
                )
            ))
        }
    }
}

extension ListTargetedRefreshAdapter {
    func refreshVisibleSupplementariesIfNeeded(
        applyPlan: ListApplyPlan, animatingContent: Bool, coordinator: ListAnimationCompletionCoordinator
    ) -> ListSupplementaryRefreshResult {
        var result = ListSupplementaryRefreshResult()
        guard !applyPlan.supplementaryReconfigurations.isEmpty else { return result }
        forEachVisibleSupplementary { key, view, content in
            guard let update = applyPlan.supplementaryReconfigurations[key.identity],
                  supplementaryRefreshTracker.needsVisibleRefresh(
                    view, identity: key.identity, scope: update.rule.scope)
            else { return }
            if update.rule.action == .reconfigure(layout: .invalidate) { result.needsLayoutInvalidation = true }
            guard let content else { return }
            let transitioned = content.perform(
                animated: animatingContent, allowsTransition: update.rule.scope == .visible && update.idChanged,
                coordinator: coordinator)
            supplementaryRefreshTracker.configured(view, identity: key.identity, rowID: key.rowID)
            result.record(transitioned: transitioned)
        }
        return result
    }

    func awaitRefresh(
        _ targets: [ListRefreshTarget], in sectionID: AnyListID?, scope: ListRefreshScope,
        action: ListRefreshAction, transaction: ListTransaction, transition: ListContentTransition
    ) async -> ListRefreshSummary {
        let cancelled = ListRefreshSummary(
            requestedTargetCount: Set(targets).count,
            animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
        )
        let bridge = ListAsyncMutationBridge(cancelledResult: cancelled)
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard bridge.register(continuation, cancellation: { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        _ = self.mutationScheduler.cancelSubscriber(id)
                        self.performNextPendingMutationIfNeeded()
                    }
                }) else { return }
                _ = submitRefresh(
                    targets, in: sectionID, scope: scope, action: action, transaction: transaction,
                    transition: transition, subscriberID: id, beginCommit: bridge.beginCommit,
                    completion: { bridge.resume(returning: $0) }
                )
            }
        } onCancel: {
            bridge.cancel()
        }
    }

    func submitRefresh(
        _ targets: [ListRefreshTarget], in sectionID: AnyListID?, scope: ListRefreshScope,
        action: ListRefreshAction, transaction: ListTransaction, transition: ListContentTransition,
        subscriberID: UUID? = nil, beginCommit: (() -> Bool)? = nil,
        completion: ((ListRefreshSummary) -> Void)?
    ) -> ListRefreshSummary {
        let count = Set(targets).count
        if sectionID == nil, scope == .allMatching, targets.contains(.all) {
            return submitFullRefresh(
                requestedCount: count, transaction: transaction, transition: transition,
                subscriberID: subscriberID, beginCommit: beginCommit, completion: completion)
        }
        guard hasRefreshView else {
            let result = ListRefreshSummary(
                requestedTargetCount: count, animation: ListAnimationSummary(completionState: .cancelledBeforeCommit))
            mutationScheduler.cancelPendingRequests()
            completion?(result)
            return result
        }
        let request = ListPendingMutationRequest(
            targets: targets, sectionID: sectionID, scope: scope, action: action, transaction: transaction,
            subscriberID: subscriberID, beginCommit: beginCommit, completion: completion
        ) { [weak self] subscribers, sectionID, scope, transaction in
            guard let self, self.hasRefreshView else {
                for subscriber in subscribers {
                    subscriber.completion?(ListRefreshSummary(
                        requestedTargetCount: subscriber.targets.count,
                        animation: ListAnimationSummary(completionState: .cancelledBeforeCommit)
                    ))
                }
                self?.performNextPendingMutationIfNeeded()
                return
            }
            self.executeRefresh(subscribers, in: sectionID, scope: scope, transaction: transaction)
        }
        if mutationScheduler.isExecuting || mutationScheduler.hasPendingRequests {
            mutationScheduler.enqueue(request)
        } else {
            request.start()
        }
        return ListRefreshSummary(requestedTargetCount: count)
    }

    /// 整表刷新保留独立的排队边界，在 UIKit 完成未提交更新后重载当时的描述树。
    private func submitFullRefresh(
        requestedCount: Int, transaction: ListTransaction, transition: ListContentTransition,
        subscriberID: UUID?, beginCommit: (() -> Bool)?, completion: ((ListRefreshSummary) -> Void)?
    ) -> ListRefreshSummary {
        let initial = prepareFullRefresh(transaction: transaction)
        func result(_ summary: ListApplySummary) -> ListRefreshSummary {
            ListRefreshSummary(
                requestedTargetCount: requestedCount,
                matchedTargetCount: summary.animation.completionState == .completed ? 1 : 0,
                refreshMetrics: summary.refreshMetrics, animation: summary.animation)
        }
        let submission = result(initial)
        guard initial.animation.completionState == .submitted else {
            completion?(submission)
            return submission
        }
        func finishWithoutCommit(_ state: ListApplyCompletionState) {
            completion?(ListRefreshSummary(
                requestedTargetCount: requestedCount,
                animation: ListAnimationSummary(
                    completionState: state, reduceMotionApplied: initial.animation.reduceMotionApplied)))
        }
        let request = ListFullRefreshRequest(
            transaction: transaction, transition: transition, beginCommit: beginCommit,
            completion: { completion?(result($0)) })
        mutationScheduler.enqueue(ListPendingMutationRequest(
            kind: .fullRefresh, updatePolicy: transaction.updatePolicy,
            requiresCommittedUpdates: true, subscriberID: subscriberID,
            onCancel: { finishWithoutCommit(.cancelledBeforeCommit) },
            start: { [weak self] in
                guard let self else { return finishWithoutCommit(.cancelledBeforeCommit) }
                self.performFullRefresh(request)
            },
            supersede: { finishWithoutCommit(.superseded) }
        ))
        performNextPendingMutationIfNeeded()
        return submission
    }

    private func executeRefresh(
        _ subscribers: [ListRefreshSubscriber], in sectionID: AnyListID?,
        scope: ListRefreshScope, transaction: ListTransaction
    ) {
        let subscribers = subscribers.filter { $0.beginCommit?() != false }
        guard !subscribers.isEmpty else {
            performNextPendingMutationIfNeeded()
            return
        }
        var hasRows = false
        var hasSections = false
        var hasIndexTitles = false
        var hasSupplementaries = false
        var itemTargets: [String: Set<AnyListID>] = [:]
        for subscriber in subscribers {
            for target in subscriber.targets {
                switch target.kind {
                case .all, .section: hasSections = true
                case .sectionIndexTitles: hasIndexTitles = true
                case .row: hasRows = true
                case .header, .footer, .supplementary: hasSupplementaries = true
                case .itemSupplementary(let kind):
                    hasSupplementaries = true
                    if let id = target.id { itemTargets[kind, default: []].insert(id) }
                }
            }
        }
        var snapshot = refreshSnapshot
        var sectionIDs = hasSections ? snapshot.sectionIdentifiers : []
        if hasSections, scope == .visible {
            let visible = visibleRefreshSections
            sectionIDs = sectionIDs.enumerated().compactMap { visible.contains($0.offset) ? $0.element : nil }
        }
        let plan = ListTargetedRefreshPlan(
            subscribers, sectionID: sectionID, scope: scope, sectionIDs: sectionIDs,
            rowIDs: hasRows ? (scope == .allMatching ? snapshot.itemIdentifiers : Array(visibleRefreshRows)) : [],
            supplementaries: hasSupplementaries ? refreshSupplementaries(scope: scope, itemTargets: itemTargets) : []
        )
        let updatesIndex = hasIndexTitles || !plan.reloadSections.isEmpty
        guard updatesIndex || !plan.rows.isEmpty || !plan.supplementaries.isEmpty else {
            Task { @MainActor [weak self] in
                plan.complete()
                self?.performNextPendingMutationIfNeeded()
            }
            return
        }
        let token = mutationScheduler.coordinator.begin(kind: .targetedRefresh, updatePolicy: transaction.updatePolicy)
        let resolved = transaction.resolved(reduceMotionEnabled: UIAccessibility.isReduceMotionEnabled)
        let reloads = plan.rows.compactMap { $0.value == .reload ? $0.key : nil }
        let reconfigures = plan.rows.compactMap { $0.value != .reload ? $0.key : nil }
        let supplementaryIDs = Set(plan.supplementaries.keys)
        let resized = Set(plan.rows.compactMap { $0.value != .reconfigure(layout: .none) ? $0.key : nil })
        if !resized.isEmpty { invalidateRefreshMeasurements(resized) }
        if scope == .allMatching {
            supplementaryRefreshTracker.schedule(supplementaryIDs)
            snapshot.reconfigureItems(reconfigures)
        }
        snapshot.reloadItems(reloads)
        if !plan.reloadSections.isEmpty {
            snapshot.reloadSections(snapshot.sectionIdentifiers.filter(plan.reloadSections.contains))
        }

        let finish: @MainActor (Bool) -> Void = { [weak self] animated in
            // 分区重载本身也会刷新索引，合并显式请求后只更新一次。
            if updatesIndex { self?.updateSectionIndexTitles() }
            self?.mutationScheduler.coordinator.finish(token)
            plan.complete(layoutAnimated: animated, reduceMotionApplied: resolved.reduceMotionApplied)
            self?.performNextPendingMutationIfNeeded()
        }
        let coordinator = ListAnimationCompletionCoordinator { [weak self] in
            guard let self, plan.invalidatesLayout else { return finish(false) }
            self.invalidateRefreshLayout(animated: resolved.layoutAnimation, completion: finish)
        }
        if scope == .visible {
            for id in reconfigures {
                guard let cell = visibleRefreshCell(id) else { continue }
                if cell.perform(animated: resolved.contentAnimation, allowsTransition: true, coordinator: coordinator) {
                    plan.transitions.insert(id)
                }
            }
            if resolved.contentAnimation { plan.transitions.formUnion(reloads) }
        }
        if !supplementaryIDs.isEmpty {
            forEachVisibleSupplementary { key, view, content in
                let declaration = ListSupplementaryRefreshKey(identity: key.identity)
                guard let content, supplementaryIDs.contains(declaration) || supplementaryIDs.contains(key),
                      supplementaryRefreshTracker.needsVisibleRefresh(view, identity: key.identity, scope: scope)
                else { return }
                let transitioned = content.perform(
                    animated: resolved.contentAnimation, allowsTransition: scope == .visible, coordinator: coordinator)
                supplementaryRefreshTracker.configured(view, identity: key.identity, rowID: key.rowID)
                // 整份声明和其中一个徽标可由不同订阅者同时命中。只配置一次，分开计数。
                if supplementaryIDs.contains(declaration) {
                    plan.counts[declaration, default: .init()].record(transitioned: transitioned)
                }
                if key != declaration, supplementaryIDs.contains(key) {
                    plan.counts[key, default: .init()].record(transitioned: transitioned)
                }
            }
        }
        if !plan.reloadSections.isEmpty || !reloads.isEmpty || (scope == .allMatching && !reconfigures.isEmpty) {
            coordinator.enter()
            let animated = scope == .visible && plan.reloadSections.isEmpty
                ? resolved.contentAnimation : resolved.snapshotAnimation
            commitRefreshSnapshot(snapshot, reloading: plan.reloadSections, animated: animated) {
                coordinator.leave()
            }
        }
        coordinator.finishScheduling()
    }
}
