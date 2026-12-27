import UIKit

// MARK: - Events

/// 自定义列表事件标记协议。
public protocol ListEvent: Sendable {}

/// Table 和 Collection 共用的附属视图角色。自定义种类保留声明时的业务 kind。
public enum ListSupplementaryRole: Hashable, Sendable {
    /// Table 页眉或 Collection 标准页眉。
    case header
    /// Table 页脚或 Collection 标准页脚。
    case footer
    /// Collection 自定义边界视图或条目附属视图。
    case custom(kind: String)

    init(kind: String) {
        switch kind {
        case UICollectionView.elementKindSectionHeader, "header": self = .header
        case UICollectionView.elementKindSectionFooter, "footer": self = .footer
        default: self = .custom(kind: kind)
        }
    }
}

/// Table 和 Collection 共用的事件上下文。使用 `any ListEventContext` 声明可复用的单击或展示处理函数。
@MainActor
public protocol ListEventContext {
    /// 当前 Row 或附属视图的完整展示身份。
    var identity: AnyListIdentity { get }
    /// 绑定回调时的业务位置。条目附属视图使用所属条目的位置。
    var indexPath: IndexPath { get }
    /// 仅 Collection 离屏测量时为 true。Table 和普通展示回调均为 false。
    var isMeasuring: Bool { get }
    /// 向所属 adapter 发送事件。
    func send<Event: ListEvent>(_ event: Event)
}

public extension ListEventContext {
    /// 默认不进行离屏测量。
    var isMeasuring: Bool { false }

    /// 当前分区 ID。
    var sectionID: AnyListID { identity.sectionID }
    /// Row 或附属视图的 ID。附属视图省略 id 时为 DefaultSupplementaryID。
    var itemID: AnyListID { identity.rowID }
    /// 附属视图的角色。Row 返回 nil。原始业务 kind 见 identity.supplementaryKind。
    var supplementaryRole: ListSupplementaryRole? {
        identity.supplementaryKind.map(ListSupplementaryRole.init(kind:))
    }

    /// 取回强类型 sectionID，避免调用方在事件处理期间维护重复状态。
    ///
    /// - Parameter type: 要恢复的 section id 类型。
    /// - Returns: 类型匹配时返回原始 section id，否则返回 `nil`。
    func section<ID>(as type: ID.Type = ID.self) -> ID? where ID: Hashable & Sendable {
        sectionID.typed(type)
    }

    /// 取回强类型的 Row 或附属视图 ID。
    func item<ID>(as type: ID.Type = ID.self) -> ID? where ID: Hashable & Sendable {
        itemID.typed(type)
    }

    /// `item(as:)` 的 row 语义别名。
    func row<ID>(as type: ID.Type = ID.self) -> ID? where ID: Hashable & Sendable {
        item(as: type)
    }
}

/// 集合视图条目与附属视图的配置和事件上下文。
///
/// - Usage:
/// ```swift
/// Row(model: user, id: \.userID, cell: UserCell.self) { cell, user, context in
///     cell.onAvatarTap = {
///         context.send(UserListEvent.avatarTap(userID: user.userID))
///     }
/// }
/// ```
@MainActor
public struct ListContext: ListEventContext {
    /// 当前 row 或 supplementary 的稳定展示身份。
    public let identity: AnyListIdentity
    /// 创建上下文时保存的业务位置，不会随后续列表更新自动改变。
    /// 条目附属视图使用所属条目的位置；查询实际 UIKit 附属视图地址时使用适配器的地址转换接口。
    /// 若徽章事件需要在重排后找到所属条目，在回调中用 rowIdentity(at:) 保存该条目的身份，之后用 indexPath(for:) 重新定位。
    public let indexPath: IndexPath
    /// 离屏尺寸测量时为 true。配置闭包可能重复执行，可据此跳过图片请求等非布局副作用。
    /// 测量期间 send 不派发事件，框架也不执行展示、预取及交互事件绑定。
    public let isMeasuring: Bool
    private let collectionViewReference: ListCollectionViewReference

    /// 当前 collection view。
    ///
    /// - Important: context 被异步保存且列表已经释放时访问会触发前置条件失败；
    ///   需要容忍释放的代码请使用 `collectionViewIfAvailable`。
    public var collectionView: UICollectionView {
        guard let collectionView = collectionViewReference.collectionView else {
            preconditionFailure("ListKit: ListContext collectionView was released")
        }
        return collectionView
    }

    /// 列表仍存活时返回 collection view。
    public var collectionViewIfAvailable: UICollectionView? {
        collectionViewReference.collectionView
    }

    private let eventDispatcher: @MainActor (any ListEvent, ListContext) -> Void

    /// 创建事件上下文。
    ///
    /// - Parameters:
    ///   - identity: 当前 row 或 supplementary 的稳定展示身份。
    ///   - indexPath: 条目的业务位置；条目附属视图使用所属条目位置，边界视图使用其分区内位置。
    ///   - collectionView: 当前 collection view。
    ///   - eventDispatcher: adapter 持有的事件分发闭包。
    /// - Note: 这个初始化器仅供 ListKit 内部构造 context；调用方通过 row/supplementary 的
    /// configure 或事件闭包接收 `ListContext`。
    init(
        identity: AnyListIdentity,
        indexPath: IndexPath,
        collectionView: UICollectionView,
        isMeasuring: Bool = false,
        eventDispatcher: @escaping @MainActor (any ListEvent, ListContext) -> Void
    ) {
        self.isMeasuring = isMeasuring
        self.identity = identity
        self.indexPath = indexPath
        self.collectionViewReference = ListCollectionViewReference(collectionView)
        self.eventDispatcher = eventDispatcher
    }

    /// 向 adapter 发送列表事件。
    ///
    /// - Parameter event: 遵守 `ListEvent` 的事件值。
    @MainActor public func send<Event>(_ event: Event) where Event: ListEvent {
        guard !isMeasuring else { return }
        eventDispatcher(event, self)
    }
}

@MainActor
private final class ListCollectionViewReference {
    weak var collectionView: UICollectionView?

    init(_ collectionView: UICollectionView) {
        self.collectionView = collectionView
    }
}
