import UIKit
import UniformTypeIdentifiers

// MARK: - Row Model

/// 相同 identity 的可见 Row 在内容刷新时使用的过渡。
public struct ListContentTransition: Equatable, Sendable {
    enum Storage: Equatable, Sendable {
        case identity
        case opacity(duration: TimeInterval)
    }

    let storage: Storage

    private init(storage: Storage) {
        self.storage = storage
    }

    /// 直接更新内容，不额外创建动画。
    public static let identity = ListContentTransition(storage: .identity)
    /// 使用 0.2 秒系统淡入淡出更新内容。
    public static let opacity = ListContentTransition(storage: .opacity(duration: 0.2))

    /// 使用指定时长的淡入淡出更新内容，负时长按零处理。
    public static func opacity(duration: TimeInterval) -> ListContentTransition {
        ListContentTransition(storage: .opacity(duration: max(0, duration)))
    }
}

/// 分区的条目选择模式。
public enum ListSelectionMode: Equatable, Sendable {
    /// 根据 Row 或外部 UIKit delegate 的选择意图自动启用 section 内单选。
    case automatic
    /// 不启用选择。
    case none
    /// 单选。
    case single
    /// 多选。
    case multiple
}

enum ResolvedListSelectionMode: Equatable {
    case none
    case single
    case multiple
}

extension ListSelectionMode {
    func resolved(automaticSelectionEnabled: Bool) -> ResolvedListSelectionMode {
        switch self {
        case .automatic:
            automaticSelectionEnabled ? .single : .none
        case .none:
            .none
        case .single:
            .single
        case .multiple:
            .multiple
        }
    }
}

/// 类型擦除后的 Row 描述。
///
/// - Note: 调用方通常不直接创建它；`Row`、`ProviderRow` 和 `ListStateRow` 会在
/// `ListSection` 构建阶段转成 `AnyListRow`，再交给 `CollectionListAdapter`
/// 做 diff、dequeue、可见刷新和事件回调。
public struct AnyListRow {
    /// 由分区标识符、条目标识符、展示类型及可选变体组成的稳定身份。
    public let identity: AnyListIdentity
    /// 调用方提供的内容版本；用于 apply 时判断 kept Row 是否需要刷新。
    public let refreshID: AnyListID?
    /// identity 保持不变时使用的完整刷新规则。
    public let refreshRule: ListRowRefreshRule
    /// controlled selection 的目标状态；`nil` 表示由 UIKit/用户交互维护。
    public let isSelected: Bool?
    /// 是否禁止用户选择或取消选择当前条目，不覆盖受控选择状态。
    public let isSelectionDisabled: Bool
    /// 是否允许条目获得焦点；`nil` 时查询外部代理，代理未提供结果时允许聚焦。
    public let isFocusable: Bool?
    /// 焦点移动是否同步改变选择；`nil` 时先查询外部代理，再使用列表视图的设置。
    public let selectionFollowsFocus: Bool?
    /// 是否允许弹簧加载交互；`nil` 时查询外部代理，代理未提供结果时允许。
    public let isSpringLoadingEnabled: Bool?
    /// outline Row 是否显示系统 disclosure indicator。
    public let showsOutlineDisclosure: Bool
    /// 相同 identity 的可见内容重配时使用的过渡效果。
    public let contentTransition: ListContentTransition
    /// outline section snapshot 发生结构变化时使用的动画策略。
    public let outlineAnimation: ListAnimationPolicy

    let register: @MainActor (UICollectionView) -> Void
    let cellProvider: @MainActor (UICollectionView, IndexPath, ListContext) -> UICollectionViewCell
    let configureVisibleCell: @MainActor (UICollectionViewCell, ListContext) -> Void
    let selectHandler: (@MainActor (ListContext) -> Void)?
    let deselectHandler: (@MainActor (ListContext) -> Void)?
    let selectionChangeHandler: (@MainActor (Bool, ListContext) -> Void)?
    let highlightChangeHandler: (@MainActor (Bool, ListContext) -> Void)?
    let primaryActionHandler: (@MainActor (ListContext) -> Void)?
    let displayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?
    let endDisplayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?
    let prefetchHandler: (@MainActor (ListContext) -> Void)?
    let cancelPrefetchHandler: (@MainActor (ListContext) -> Void)?
    let contextMenuProvider: (@MainActor (ListContext, CGPoint) -> UIContextMenuConfiguration?)?
    let contextMenuHighlightPreviewProvider: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    let contextMenuDismissalPreviewProvider: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    let contextMenuCommitHandler: (@MainActor (ListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void)?
    let contextMenuWillDisplayHandler: (@MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    let contextMenuWillEndHandler: (@MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    let leadingSwipeActionsProvider: (@MainActor (ListContext) -> UISwipeActionsConfiguration?)?
    let trailingSwipeActionsProvider: (@MainActor (ListContext) -> UISwipeActionsConfiguration?)?
    let moveHandler: (@MainActor (IndexPath, IndexPath) -> Void)?
    var dragProvider: (@MainActor () -> NSItemProvider)?
    var dropTarget: ListRowDropTarget?
    var measurement: ListCellMeasurement? = nil

    var hasAutomaticSelectionIntent: Bool {
        isSelected != nil
            || selectionFollowsFocus == true
            || showsOutlineDisclosure
            || selectHandler != nil
            || deselectHandler != nil
            || selectionChangeHandler != nil
    }

    var hasAutomaticHighlightIntent: Bool {
        highlightChangeHandler != nil
    }
}

/// 可以放入 `ListSection` row builder 的元素协议。
///
/// - Important: 调用方优先使用 `Row(...)`、`ForEach(...)`、`ListStateRow`；
/// 自定义 conform 通常只用于框架内部扩展或迁移桥接。
public protocol ListRowRepresentable {
    /// 在指定 Section 中生成类型擦除后的普通 Row。
    @MainActor func eraseToAnyListRows<SectionID>(sectionID: SectionID) -> [AnyListRow]
        where SectionID: Hashable & Sendable

    /// 使用外层 `ForEach` 传入的可选 identity 生成类型擦除后的普通 Row。
    @MainActor func eraseToAnyListRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListRow] where SectionID: Hashable & Sendable

    /// 在指定 Section 中生成 outline hierarchy 节点。
    @MainActor func eraseToAnyListOutlineNodes<SectionID>(sectionID: SectionID) -> [AnyListOutlineNode]
        where SectionID: Hashable & Sendable

    /// 使用外层 `ForEach` 传入的可选 identity 生成 outline hierarchy 节点。
    @MainActor func eraseToAnyListOutlineNodes<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListOutlineNode] where SectionID: Hashable & Sendable
}

public extension ListRowRepresentable {
    /// 默认忽略继承标识符，调用不带 `inheritedID` 的条目转换方法。
    ///
    /// 需要继承外层遍历身份的类型应提供自己的实现。
    @MainActor func eraseToAnyListRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListRow] where SectionID: Hashable & Sendable {
        eraseToAnyListRows(sectionID: sectionID)
    }

    /// 默认把普通 Row 包装为没有子节点的 outline 节点。
    @MainActor func eraseToAnyListOutlineNodes<SectionID>(sectionID: SectionID) -> [AnyListOutlineNode]
        where SectionID: Hashable & Sendable
    {
        eraseToAnyListRows(sectionID: sectionID).map { AnyListOutlineNode(row: $0) }
    }

    /// 将继承标识符传给条目转换方法，再将结果包装为无子节点的层级节点。
    @MainActor func eraseToAnyListOutlineNodes<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListOutlineNode] where SectionID: Hashable & Sendable {
        eraseToAnyListRows(sectionID: sectionID, inheritedID: inheritedID).map { AnyListOutlineNode(row: $0) }
    }
}

/// Section snapshot 使用的层级节点。叶子节点与普通 Row 完全一致。
public struct AnyListOutlineNode {
    /// 当前层级节点展示的 Row。
    public var row: AnyListRow
    /// 当前节点的直接子节点。
    public var children: [AnyListOutlineNode]
    /// 初次生成 section snapshot 时是否展开当前节点。
    public var isExpanded: Bool

    /// 创建一个类型擦除后的 outline 节点。
    ///
    /// - Parameters:
    ///   - row: 当前节点展示的 Row。
    ///   - children: 当前节点的直接子节点。
    ///   - isExpanded: 初始展开状态。
    public init(row: AnyListRow, children: [AnyListOutlineNode] = [], isExpanded: Bool = false) {
        self.row = row
        self.children = children
        self.isExpanded = isExpanded
    }

    var flattenedRows: [AnyListRow] {
        [row] + children.flatMap(\.flattenedRows)
    }
}

private enum RowIDSource<ID> {
    case explicit(ID)
    case inherited
}

/// Model 不强制遵守 `Sendable`；强类型 model 事件只允许在 MainActor 回调中读取。
/// 这个盒子必须保持私有，不能扩散到公开 Sendable 值或后台执行路径。
private struct MainActorValueBox<Value>: @unchecked Sendable {
    let value: Value
}

/// 声明一个列表中的 cell 节点。
///
/// - Usage:
/// ```swift
/// ForEach(items, id: \.id) { item in
///     if item.isHighlighted {
///         Row(model: item, cell: HighlightedCell.self) { cell, item, _ in
///             cell.configure(item)
///         }
///     } else {
///         Row(model: item, cell: DefaultCell.self) { cell, item, _ in
///             cell.configure(item)
///         }
///     }
/// }
/// ```
/// - Note: `Cell.self` 会参与 identity，同一个 row id 切换 cell 类型时会触发 delete/insert。
public struct Row<ID, Model, Cell>: ListRowRepresentable where ID: Hashable & Sendable, Cell: UICollectionViewCell {
    private typealias CellEventBinder = @MainActor (Cell, Model, ListContext) -> Void

    private let idSource: RowIDSource<ID>
    private let model: Model
    private let cellType: Cell.Type
    private let configure: @MainActor (Cell, Model, ListContext) -> Void
    private var rowVariant: AnyListID?
    private var rowRefreshID: AnyListID?
    private var rowRefreshRule = ListRowRefreshRule()
    private var rowIsSelected: Bool?
    private var rowIsSelectionDisabled = false
    private var rowIsFocusable: Bool?
    private var rowSelectionFollowsFocus: Bool?
    private var rowIsSpringLoadingEnabled: Bool?
    private var rowShowsOutlineDisclosure = false
    private var rowContentTransition: ListContentTransition = .identity
    private var rowOutlineAnimation: ListAnimationPolicy = .automatic
    private var rowSelectHandler: (@MainActor (ListContext) -> Void)?
    private var rowDeselectHandler: (@MainActor (ListContext) -> Void)?
    private var rowSelectionChangeHandler: (@MainActor (Bool, ListContext) -> Void)?
    private var rowHighlightChangeHandler: (@MainActor (Bool, ListContext) -> Void)?
    private var rowPrimaryActionHandler: (@MainActor (ListContext) -> Void)?
    private var rowDisplayHandler: (@MainActor (Cell, ListContext) -> Void)?
    private var rowEndDisplayHandler: (@MainActor (Cell, ListContext) -> Void)?
    private var rowPrefetchHandler: (@MainActor (ListContext) -> Void)?
    private var rowCancelPrefetchHandler: (@MainActor (ListContext) -> Void)?
    private var rowContextMenuProvider: (@MainActor (ListContext, CGPoint) -> UIContextMenuConfiguration?)?
    private var rowContextMenuHighlightPreviewProvider: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    private var rowContextMenuDismissalPreviewProvider: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    private var rowContextMenuCommitHandler: (@MainActor (ListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void)?
    private var rowContextMenuWillDisplayHandler: (@MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    private var rowContextMenuWillEndHandler: (@MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    private var rowLeadingSwipeActionsProvider: (@MainActor (ListContext) -> UISwipeActionsConfiguration?)?
    private var rowTrailingSwipeActionsProvider: (@MainActor (ListContext) -> UISwipeActionsConfiguration?)?
    private var rowMoveHandler: (@MainActor (IndexPath, IndexPath) -> Void)?
    private var dragProvider: (@MainActor () -> NSItemProvider)?
    private var dropTarget: ListRowDropTarget?
    private var rowCellEventBinders: [CellEventBinder] = []

    /// 创建带显式 id 的 Row。
    ///
    /// - Parameters:
    ///   - id: row 的稳定 id。
    ///   - model: 配置 cell 时使用的数据。
    ///   - cellType: 要注册和 dequeue 的 cell 类型。
    ///   - configure: 每次创建或重配 cell 时执行的配置闭包。
    public init(
        _ id: ID,
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, ListContext) -> Void
    ) {
        self.idSource = .explicit(id)
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 使用 key path 从 model 中读取 Row 身份。
    ///
    /// - Parameters:
    ///   - model: 配置 cell 时使用的数据。
    ///   - id: 指向 row 稳定 id 的 key path。
    ///   - cellType: 要注册和 dequeue 的 cell 类型。
    ///   - configure: 每次创建或重配 cell 时执行的配置闭包。
    public init(
        model: Model,
        id: KeyPath<Model, ID>,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, ListContext) -> Void
    ) {
        self.idSource = .explicit(model[keyPath: id])
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 使用闭包从 model 中生成 Row 身份。
    ///
    /// - Parameters:
    ///   - model: 配置 cell 时使用的数据。
    ///   - id: 生成 row 稳定 id 的闭包。
    ///   - cellType: 要注册和 dequeue 的 cell 类型。
    ///   - configure: 每次创建或重配 cell 时执行的配置闭包。
    public init(
        model: Model,
        id: (Model) -> ID,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, ListContext) -> Void
    ) {
        self.idSource = .explicit(id(model))
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 给同一个 row id 增加展示变体。
    ///
    /// 当同一个 model 可能用同一个 cell 类型展示为不同 UI 节点时使用。`variant`
    /// 会参与 identity，因此变化时 diffable 会执行 delete + insert。
    /// - Parameter variant: 展示变体 id。
    /// - Returns: 应用变体后的 Row。
    public func variant<Variant>(_ variant: Variant) -> Self where Variant: Hashable & Sendable {
        var copy = self
        copy.rowVariant = AnyListID(variant)
        return copy
    }

    /// 描述同一 identity 下的内容版本。
    ///
    /// `refreshID` 不参与 identity，只用于判断是否需要重配当前展示节点。常见写法是
    /// 传入布局版本、状态版本或 model 中真正影响 UI 的字段。
    /// - Parameter refreshID: 当前内容版本 id。
    /// - Returns: 应用内容版本后的 Row。
    public func refreshID<RefreshID>(_ refreshID: RefreshID) -> Self where RefreshID: Hashable & Sendable {
        var copy = self
        copy.rowRefreshID = AnyListID(refreshID)
        return copy
    }

    /// 设置当前 Row 的完整刷新规则。
    public func refresh(_ rule: ListRowRefreshRule) -> Self {
        var copy = self
        copy.rowRefreshRule = rule
        return copy
    }

    /// 分别设置刷新触发、目标范围和执行动作。默认通过差异快照重配全部匹配条目。
    /// 仅需直接更新可见单元格时，可显式传入 `scope: .visible`。
    public func refresh(
        when trigger: ListRefreshTrigger,
        scope: ListRefreshScope = .allMatching,
        action: ListRowRefreshAction = .reconfigure(layout: .none)
    ) -> Self {
        refresh(ListRowRefreshRule(trigger: trigger, scope: scope, action: action))
    }

    /// 设置相同 identity 的可见内容刷新过渡，配合 `scope: .visible` 使用。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        var copy = self
        copy.rowContentTransition = transition
        return copy
    }

    /// 绑定 UIKit 选中事件。
    ///
    /// - Parameter handler: cell 被选中时在主线程调用的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onSelect(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowSelectHandler = handler
        return copy
    }

    /// 选择事件的强类型 model 重载，调用方无需额外捕获 model。
    ///
    /// - Parameter handler: cell 被选中时收到 model 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onSelect(_ handler: @escaping @MainActor (Model, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onSelect { context in
            handler(boxedModel.value, context)
        }
    }

    /// 绑定 UIKit 取消选中事件。
    ///
    /// - Parameter handler: cell 取消选中时在主线程调用的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onDeselect(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowDeselectHandler = handler
        return copy
    }

    /// 取消选中事件的强类型 model 重载。
    ///
    /// - Parameter handler: cell 取消选中时收到 model 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onDeselect(_ handler: @escaping @MainActor (Model, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onDeselect { context in
            handler(boxedModel.value, context)
        }
    }

    /// 描述当前 Row 的受控选中状态。adapter 会在每次 apply 完成及 cell dequeue 时同步 UIKit。
    ///
    /// - Parameter isSelected: 当前 Row 是否处于选中状态。
    /// - Returns: 应用选中态后的 Row。
    public func selected(_ isSelected: Bool = true) -> Self {
        var copy = self
        copy.rowIsSelected = isSelected
        return copy
    }

    /// 禁用条目的用户选择与取消选择操作，保留显式高亮回调。
    /// 此设置不清除已有选择，也不覆盖 `selected(_:)` 声明的受控状态。
    public func selectionDisabled(_ disabled: Bool = true) -> Self {
        var copy = self
        copy.rowIsSelectionDisabled = disabled
        return copy
    }

    /// 控制键盘、遥控器等焦点系统是否可以聚焦当前 Row。
    public func focusable(_ isFocusable: Bool = true) -> Self {
        var copy = self
        copy.rowIsFocusable = isFocusable
        return copy
    }

    /// 控制焦点移动到当前 Row 时是否同步 UIKit 选择状态。
    public func selectionFollowsFocus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.rowSelectionFollowsFocus = enabled
        return copy
    }

    /// 控制当前 Row 是否响应 spring loading。
    public func springLoadingEnabled(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.rowIsSpringLoadingEnabled = enabled
        return copy
    }

    /// 在 `UICollectionViewListCell` 上展示系统 outline disclosure accessory。
    /// 当 Row 是 `DisclosureGroup` 父节点且 section 允许选择时，点击整行也会使用
    /// 当前 section snapshot 执行原生展开/收起动画。
    public func outlineDisclosure(_ visible: Bool = true) -> Self {
        var copy = self
        copy.rowShowsOutlineDisclosure = visible
        return copy
    }

    /// 设置点击当前 disclosure Row 时的 outline 动画策略。
    public func outlineAnimation(_ policy: ListAnimationPolicy) -> Self {
        var copy = self
        copy.rowOutlineAnimation = policy
        return copy
    }

    /// 绑定选中态变化事件。
    ///
    /// - Parameter handler: 选中态变化时收到新状态和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onSelectionChange(_ handler: @escaping @MainActor (Bool, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowSelectionChangeHandler = handler
        return copy
    }

    /// 选中态变化事件的强类型 model 重载。
    ///
    /// - Parameter handler: 选中态变化时收到 model、新状态和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onSelectionChange(_ handler: @escaping @MainActor (Model, Bool, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onSelectionChange { isSelected, context in
            handler(boxedModel.value, isSelected, context)
        }
    }

    /// 监听高亮状态变化。
    public func onHighlightChange(_ handler: @escaping @MainActor (Bool, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowHighlightChangeHandler = handler
        return copy
    }

    /// 监听高亮状态变化，并传入当前 model。
    public func onHighlightChange(_ handler: @escaping @MainActor (Model, Bool, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onHighlightChange { highlighted, context in
            handler(boxedModel.value, highlighted, context)
        }
    }

    /// 监听键盘回车、遥控器等触发的主操作。
    @available(iOS 16.0, tvOS 16.0, *)
    public func onPrimaryAction(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowPrimaryActionHandler = handler
        return copy
    }

    /// 监听主操作，并传入当前 model。
    @available(iOS 16.0, tvOS 16.0, *)
    public func onPrimaryAction(_ handler: @escaping @MainActor (Model, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onPrimaryAction { context in
            handler(boxedModel.value, context)
        }
    }

    /// 绑定 cell 即将展示事件，常用于曝光统计或启动轻量动画。
    ///
    /// - Parameter handler: cell 即将展示时收到 cell 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    /// - Note: 由 UIKit willDisplay 触发，可能随复用多次调用；测量视图不触发。
    public func onAppear(_ handler: @escaping @MainActor (Cell, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowDisplayHandler = handler
        return copy
    }

    /// 绑定 cell 结束展示事件，常用于停止动画或取消曝光计时。
    ///
    /// - Parameter handler: cell 结束展示时收到 cell 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    /// - Note: 由 UIKit didEndDisplaying 触发，可能随复用多次调用。
    public func onDisappear(_ handler: @escaping @MainActor (Cell, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowEndDisplayHandler = handler
        return copy
    }

    /// 绑定 collection view 预取事件。
    ///
    /// - Parameter handler: collection view 预取当前 Row 时调用的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onPrefetch(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowPrefetchHandler = handler
        return copy
    }

    /// 预取事件的强类型 model 重载。
    ///
    /// - Parameter handler: collection view 预取当前 Row 时收到 model 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onPrefetch(_ handler: @escaping @MainActor (Model, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onPrefetch { context in
            handler(boxedModel.value, context)
        }
    }

    /// 绑定 collection view 取消预取事件。
    ///
    /// - Parameter handler: collection view 取消预取当前 Row 时调用的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onCancelPrefetch(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowCancelPrefetchHandler = handler
        return copy
    }

    /// 取消预取事件的强类型 model 重载。
    ///
    /// - Parameter handler: collection view 取消预取当前 Row 时收到 model 和 context 的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onCancelPrefetch(_ handler: @escaping @MainActor (Model, ListContext) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        return onCancelPrefetch { context in
            handler(boxedModel.value, context)
        }
    }

    /// 给 cell 内部按钮、手势或菜单绑定自定义事件。
    ///
    /// - Parameters:
    ///   - bind: 把发送闭包安装到 cell 的闭包。
    ///   - makeEvent: 使用当前 model 创建事件的闭包。
    /// - Returns: 绑定事件后的 Row。
    public func onCellEvent<Event>(
        _ bind: @escaping @MainActor (Cell, @escaping @MainActor () -> Void) -> Void,
        send makeEvent: @escaping @MainActor (Model) -> Event
    ) -> Self where Event: ListEvent {
        var copy = self
        copy.rowCellEventBinders.append { cell, model, context in
            bind(cell, {
                context.send(makeEvent(model))
            })
        }
        return copy
    }

    /// 提供 iOS context menu 配置。
    ///
    /// - Parameter provider: 返回当前 Row 菜单配置的闭包。
    /// - Returns: 绑定菜单后的 Row。
    public func contextMenu(_ provider: @escaping @MainActor (ListContext) -> UIContextMenuConfiguration?) -> Self {
        var copy = self
        copy.rowContextMenuProvider = { context, _ in provider(context) }
        return copy
    }

    /// 自定义 context menu 的高亮和消失预览。
    public func contextMenuPreview(
        highlighting: (@MainActor (ListContext) -> UITargetedPreview?)? = nil,
        dismissal: (@MainActor (ListContext) -> UITargetedPreview?)? = nil
    ) -> Self {
        var copy = self
        if let highlighting {
            copy.rowContextMenuHighlightPreviewProvider = { context, _ in highlighting(context) }
        } else {
            copy.rowContextMenuHighlightPreviewProvider = nil
        }
        if let dismissal {
            copy.rowContextMenuDismissalPreviewProvider = { context, _ in dismissal(context) }
        } else {
            copy.rowContextMenuDismissalPreviewProvider = nil
        }
        return copy
    }

    /// 监听 context menu preview commit。
    public func onContextMenuCommit(
        _ handler: @escaping @MainActor (ListContext, any UIContextMenuInteractionCommitAnimating) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuCommitHandler = { context, _, animator in handler(context, animator) }
        return copy
    }

    /// 根据当前行和触发位置创建上下文菜单配置。
    ///
    /// - Parameter provider: 接收行上下文及 collection view 坐标系中的触发位置；返回 `nil` 时继续查询原生代理。
    /// - Returns: 绑定菜单配置提供者后的 Row；重复设置时以后一次为准。
    public func contextMenu(
        _ provider: @escaping @MainActor (ListContext, CGPoint) -> UIContextMenuConfiguration?
    ) -> Self {
        var copy = self
        copy.rowContextMenuProvider = provider
        return copy
    }

    /// 根据当前菜单配置自定义高亮和收起预览。
    ///
    /// - Parameters:
    ///   - highlighting: 高亮预览提供者；`nil` 表示交由原生代理或系统处理。
    ///   - dismissal: 收起预览提供者；`nil` 表示交由原生代理或系统处理。
    /// - Returns: 更新两个预览提供者后的 Row。
    /// - Note: configuration 为 UIKit 本次交互使用的原始对象。行被删除后不再请求 Row 预览。
    // 无类型的 nil 参数优先匹配既有重载，保持旧源码可编译。
    @_disfavoredOverload
    public func contextMenuPreview(
        highlighting: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?,
        dismissal: (@MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?)? = nil
    ) -> Self {
        var copy = self
        copy.rowContextMenuHighlightPreviewProvider = highlighting
        copy.rowContextMenuDismissalPreviewProvider = dismissal
        return copy
    }

    /// 仅设置接收菜单配置的收起预览，并清除高亮预览提供者。
    ///
    /// - Parameter dismissal: 接收当前行上下文和菜单配置的收起预览提供者。
    /// - Returns: 更新预览提供者后的 Row。
    public func contextMenuPreview(
        dismissal: @escaping @MainActor (ListContext, UIContextMenuConfiguration) -> UITargetedPreview?
    ) -> Self {
        contextMenuPreview(highlighting: nil, dismissal: dismissal)
    }

    /// 监听预览提交，并接收触发提交的菜单配置。
    ///
    /// - Parameter handler: 接收当前行、原始菜单配置及提交动画器；行已删除时不调用。
    /// - Returns: 绑定提交回调后的 Row。
    public func onContextMenuCommit(
        _ handler: @escaping @MainActor (ListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuCommitHandler = handler
        return copy
    }

    /// 监听上下文菜单即将显示。
    ///
    /// - Parameter handler: 在原生代理之前调用；可通过动画器注册同步动画或完成工作。
    /// - Returns: 绑定显示回调后的 Row。
    /// - Note: 使用创建菜单时捕获的 Row；若行已删除，context 保留原始位置，该位置可能已失效。
    public func onContextMenuWillDisplay(
        _ handler: @escaping @MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuWillDisplayHandler = handler
        return copy
    }

    /// 监听上下文菜单交互即将结束。
    ///
    /// - Parameter handler: 在原生代理之前调用；动画完成清理可注册到 `animator.addCompletion`。
    /// - Returns: 绑定结束回调后的 Row。
    /// - Note: 行已删除时仍回调原始 Row 以完成资源清理；此时 context 的原始位置可能已失效。
    public func onContextMenuWillEnd(
        _ handler: @escaping @MainActor (ListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuWillEndHandler = handler
        return copy
    }

    /// 提供左侧滑动操作配置。
    ///
    /// - Parameter provider: 返回当前 Row 左滑操作配置的闭包。
    /// - Returns: 绑定滑动操作后的 Row。
    public func leadingSwipeActions(_ provider: @escaping @MainActor (ListContext) -> UISwipeActionsConfiguration?) -> Self {
        var copy = self
        copy.rowLeadingSwipeActionsProvider = provider
        return copy
    }

    /// 提供右侧滑动操作配置。
    ///
    /// - Parameter provider: 返回当前 Row 右滑操作配置的闭包。
    /// - Returns: 绑定滑动操作后的 Row。
    public func trailingSwipeActions(_ provider: @escaping @MainActor (ListContext) -> UISwipeActionsConfiguration?) -> Self {
        var copy = self
        copy.rowTrailingSwipeActionsProvider = provider
        return copy
    }

    /// 开始拖动此行时，按需创建可在应用内外传输的数据。
    public func onDrag(_ provider: @escaping @MainActor () -> NSItemProvider) -> Self {
        var copy = self
        copy.dragProvider = provider
        return copy
    }

    /// 接收放在此行上的匹配内容。进入和离开目标时通知 isTargeted。
    /// canDrop 在会话进入、悬停和提交时判断业务条件，只使用匹配类型的 provider 元数据。
    /// 在 perform 中开始读取内容。
    public func onDrop(
        of supportedContentTypes: [UTType],
        isTargeted: (@MainActor (Bool) -> Void)? = nil,
        canDrop: @escaping @MainActor ([NSItemProvider]) -> Bool = { _ in true },
        perform: @escaping @MainActor ([NSItemProvider]) -> Void
    ) -> Self {
        var copy = self
        copy.dropTarget = ListRowDropTarget(types: supportedContentTypes, isTargeted: isTargeted, canDrop: canDrop, perform: perform)
        return copy
    }

    /// 允许当前 Row 参与交互式重排，并在位置改变后回调。
    public func onMove(_ handler: @escaping @MainActor (IndexPath, IndexPath) -> Void) -> Self {
        var copy = self
        copy.rowMoveHandler = handler
        return copy
    }

    /// 允许当前 Row 参与交互式重排，并在位置改变后回调当前 model。
    public func onMove(_ handler: @escaping @MainActor (Model, IndexPath, IndexPath) -> Void) -> Self {
        let boxedModel = MainActorValueBox(value: model)
        var copy = self
        copy.rowMoveHandler = { source, destination in
            handler(boxedModel.value, source, destination)
        }
        return copy
    }

    /// 将当前描述转换为指定分区中的类型擦除条目。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    /// - Returns: 保留配置与事件处理器的类型擦除条目。
    /// - Precondition: 使用继承身份的条目必须提供 `inheritedID`。
    @MainActor public func eraseToAnyListRow<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID? = nil
    ) -> AnyListRow
        where SectionID: Hashable & Sendable
    {
        let rowID: AnyListID
        switch idSource {
        case .explicit(let id):
            rowID = AnyListID(id)
        case .inherited:
            guard let inheritedID else {
                preconditionFailure("ListKit: Row(model:cell:) 需要放在 ForEach(_:id:) 内使用；单个 Row 请使用 Row(model:id:cell:)、Identifiable model 或 Row(_, model:cell:)。")
            }
            rowID = inheritedID
        }

        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: rowID,
            presentationID: ObjectIdentifier(cellType),
            variant: rowVariant
        )
        let displayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?
        if let handler = rowDisplayHandler {
            displayHandler = { cell, context in
                guard let typedCell = cell as? Cell else { return }
                handler(typedCell, context)
            }
        } else {
            displayHandler = nil
        }
        let endDisplayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?
        if let handler = rowEndDisplayHandler {
            endDisplayHandler = { cell, context in
                guard let typedCell = cell as? Cell else { return }
                handler(typedCell, context)
            }
        } else {
            endDisplayHandler = nil
        }

        return AnyListRow(
            identity: identity,
            refreshID: rowRefreshID,
            refreshRule: rowRefreshRule,
            isSelected: rowIsSelected,
            isSelectionDisabled: rowIsSelectionDisabled,
            isFocusable: rowIsFocusable,
            selectionFollowsFocus: rowSelectionFollowsFocus,
            isSpringLoadingEnabled: rowIsSpringLoadingEnabled,
            showsOutlineDisclosure: rowShowsOutlineDisclosure,
            contentTransition: rowContentTransition,
            outlineAnimation: rowOutlineAnimation,
            register: { collectionView in
                collectionView.lk.register(cellType)
            },
            cellProvider: { collectionView, indexPath, context in
                let cell = collectionView.lk.dequeue(cellType, for: indexPath)
                configure(cell, model, context)
                if rowShowsOutlineDisclosure, let listCell = cell as? UICollectionViewListCell {
                    listCell.accessories = [.outlineDisclosure()]
                }
                rowCellEventBinders.forEach { $0(cell, model, context) }
                if let rowIsSelected, rowIsSelected {
                    collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                } else if rowIsSelected == false {
                    collectionView.deselectItem(at: indexPath, animated: false)
                }
                return cell
            },
            configureVisibleCell: { cell, context in
                guard let typedCell = cell as? Cell else { return }
                configure(typedCell, model, context)
                if rowShowsOutlineDisclosure, let listCell = typedCell as? UICollectionViewListCell {
                    listCell.accessories = [.outlineDisclosure()]
                }
                rowCellEventBinders.forEach { $0(typedCell, model, context) }
            },
            selectHandler: rowSelectHandler,
            deselectHandler: rowDeselectHandler,
            selectionChangeHandler: rowSelectionChangeHandler,
            highlightChangeHandler: rowHighlightChangeHandler,
            primaryActionHandler: rowPrimaryActionHandler,
            displayHandler: displayHandler,
            endDisplayHandler: endDisplayHandler,
            prefetchHandler: rowPrefetchHandler,
            cancelPrefetchHandler: rowCancelPrefetchHandler,
            contextMenuProvider: rowContextMenuProvider,
            contextMenuHighlightPreviewProvider: rowContextMenuHighlightPreviewProvider,
            contextMenuDismissalPreviewProvider: rowContextMenuDismissalPreviewProvider,
            contextMenuCommitHandler: rowContextMenuCommitHandler,
            contextMenuWillDisplayHandler: rowContextMenuWillDisplayHandler,
            contextMenuWillEndHandler: rowContextMenuWillEndHandler,
            leadingSwipeActionsProvider: rowLeadingSwipeActionsProvider,
            trailingSwipeActionsProvider: rowTrailingSwipeActionsProvider,
            moveHandler: rowMoveHandler,
            dragProvider: dragProvider,
            dropTarget: dropTarget,
            measurement: ListCellMeasurement(
                makeCell: {
                    let metadata = listReusableMetadata(for: cellType)
                    if let nib = metadata.makeNib() {
                        guard let cell = nib.instantiate(withOwner: nil).first(where: { $0 is Cell }) as? Cell else {
                            throw ListWaterfallError("nib \(metadata.nibName) does not contain \(cellType)")
                        }
                        return cell
                    }
                    return cellType.init(frame: .zero)
                },
                configure: { cell, context in
                    guard let cell = cell as? Cell else { return }
                    configure(cell, model, context)
                    if rowShowsOutlineDisclosure, let listCell = cell as? UICollectionViewListCell {
                        listCell.accessories = [.outlineDisclosure()]
                    }
                })
        )
    }

    /// 将当前描述转换为指定分区中的类型擦除条目集合。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListRows<SectionID>(sectionID: SectionID) -> [AnyListRow]
        where SectionID: Hashable & Sendable
    {
        [eraseToAnyListRow(sectionID: sectionID)]
    }

    /// 将当前描述转换为指定分区中的类型擦除条目集合。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    @MainActor public func eraseToAnyListRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListRow] where SectionID: Hashable & Sendable {
        [eraseToAnyListRow(sectionID: sectionID, inheritedID: inheritedID)]
    }
}

public extension Row where ID == InheritedRowID {
    /// ForEach 内部 Row 的最简写法，身份继承自外层 `ForEach(id:)`。
    ///
    /// - Parameters:
    ///   - model: 配置 cell 时使用的数据。
    ///   - cellType: 要注册和 dequeue 的 cell 类型。
    ///   - configure: 每次创建或重配 cell 时执行的配置闭包。
    /// - Important: 此 initializer 需要放在 `ForEach(_:id:)` 内使用。
    @_disfavoredOverload
    init(
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, ListContext) -> Void
    ) {
        self.idSource = .inherited
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }
}

public extension Row where Model: Identifiable, ID == Model.ID, Model.ID: Sendable {
    /// 单个 `Identifiable` model 的最简写法，默认使用 `model.id` 作为 Row 身份。
    ///
    /// - Parameters:
    ///   - model: 提供 `id` 且用于配置 cell 的数据。
    ///   - cellType: 要注册和 dequeue 的 cell 类型。
    ///   - configure: 每次创建或重配 cell 时执行的配置闭包。
    init(
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, ListContext) -> Void
    ) {
        self.idSource = .explicit(model.id)
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }
}

/// ListKit 内置轻量状态 Row 身份。
///
/// 它只描述 UI，不管理数据加载或外部状态机。调用方决定何时展示 empty/loading/failure。
public enum ListStateRowKind: Hashable, Sendable {
    /// 表示没有内容的状态行身份。
    case empty
    /// 表示正在加载的状态行身份。
    case loading
    /// 表示加载失败的状态行身份。
    case failure
}

/// 状态 Row 工厂。
///
/// - Usage:
/// ```swift
/// ListSection(.content) {
///     if items.isEmpty {
///         ListStateRow.empty(EmptyCell.self) { cell, _ in
///             cell.titleLabel.text = "暂无内容"
///         }
///     }
/// }
/// ```
public enum ListStateRow {
    /// 创建空状态 Row。
    ///
    /// - Parameters:
    ///   - cellType: 空状态 cell 类型。
    ///   - configure: 配置空状态 cell 的闭包。
    /// - Returns: 使用固定 `.empty` 身份的 Row。
    @MainActor public static func empty<Cell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, ListContext) -> Void
    ) -> Row<ListStateRowKind, Void, Cell> where Cell: UICollectionViewCell {
        Row(.empty, model: (), cell: cellType) { cell, _, context in
            configure(cell, context)
        }
    }

    /// 创建加载中状态 Row。
    ///
    /// - Parameters:
    ///   - cellType: 加载中状态 cell 类型。
    ///   - configure: 配置加载中状态 cell 的闭包。
    /// - Returns: 使用固定 `.loading` 身份的 Row。
    @MainActor public static func loading<Cell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, ListContext) -> Void
    ) -> Row<ListStateRowKind, Void, Cell> where Cell: UICollectionViewCell {
        Row(.loading, model: (), cell: cellType) { cell, _, context in
            configure(cell, context)
        }
    }

    /// 创建失败状态 Row。
    ///
    /// - Parameters:
    ///   - cellType: 失败状态 cell 类型。
    ///   - configure: 配置失败状态 cell 的闭包。
    /// - Returns: 使用固定 `.failure` 身份的 Row。
    @MainActor public static func failure<Cell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, ListContext) -> Void
    ) -> Row<ListStateRowKind, Void, Cell> where Cell: UICollectionViewCell {
        Row(.failure, model: (), cell: cellType) { cell, _, context in
            configure(cell, context)
        }
    }
}

/// 多个 Row 的组合容器。
///
/// - Note: 调用方通常通过 `ForEach` 或 result builder 自然组合，不需要直接创建 `RowGroup`。
public struct RowGroup: ListRowRepresentable {
    private let rows: [any ListRowRepresentable]

    init(_ rows: [any ListRowRepresentable]) {
        self.rows = rows
    }

    /// 用 Row builder 创建可复用的组合 Row。
    @MainActor public init(
        @ListRowBuilder content: () -> [any ListRowRepresentable]
    ) {
        self.rows = content()
    }

    /// 按声明顺序合并子描述生成的类型擦除条目。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListRows<SectionID>(sectionID: SectionID) -> [AnyListRow]
        where SectionID: Hashable & Sendable
    {
        rows.flatMap { $0.eraseToAnyListRows(sectionID: sectionID) }
    }

    /// 按声明顺序合并子描述生成的类型擦除条目。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    @MainActor public func eraseToAnyListRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListRow] where SectionID: Hashable & Sendable {
        rows.flatMap { $0.eraseToAnyListRows(sectionID: sectionID, inheritedID: inheritedID) }
    }

    /// 按声明顺序合并子描述生成的层级节点。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListOutlineNodes<SectionID>(sectionID: SectionID) -> [AnyListOutlineNode]
        where SectionID: Hashable & Sendable
    {
        rows.flatMap { $0.eraseToAnyListOutlineNodes(sectionID: sectionID) }
    }

    /// 按声明顺序合并子描述生成的层级节点。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    @MainActor public func eraseToAnyListOutlineNodes<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListOutlineNode] where SectionID: Hashable & Sendable {
        rows.flatMap { $0.eraseToAnyListOutlineNodes(sectionID: sectionID, inheritedID: inheritedID) }
    }
}

/// 使用 diffable section snapshot 表达父子层级，语义接近 SwiftUI `DisclosureGroup`。
public struct ListDisclosureGroup: ListRowRepresentable {
    private let parent: any ListRowRepresentable
    private let children: [any ListRowRepresentable]
    private let isExpanded: Bool

    init(
        parent: any ListRowRepresentable,
        children: [any ListRowRepresentable],
        isExpanded: Bool
    ) {
        self.parent = parent
        self.children = children
        self.isExpanded = isExpanded
    }

    /// 生成包含父节点及全部后代的扁平条目集合。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListRows<SectionID>(sectionID: SectionID) -> [AnyListRow]
        where SectionID: Hashable & Sendable
    {
        eraseToAnyListOutlineNodes(sectionID: sectionID).flatMap(\.flattenedRows)
    }

    /// 生成包含父节点及全部后代的扁平条目集合。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 仅传给父节点的继承标识符；子节点使用各自声明或遍历作用域中的身份。
    @MainActor public func eraseToAnyListRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListRow] where SectionID: Hashable & Sendable {
        eraseToAnyListOutlineNodes(sectionID: sectionID, inheritedID: inheritedID).flatMap(\.flattenedRows)
    }

    /// 生成保留父子关系与展开状态的层级节点。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListOutlineNodes<SectionID>(sectionID: SectionID) -> [AnyListOutlineNode]
        where SectionID: Hashable & Sendable
    {
        makeNodes(
            parents: parent.eraseToAnyListOutlineNodes(sectionID: sectionID),
            children: children.flatMap { $0.eraseToAnyListOutlineNodes(sectionID: sectionID) }
        )
    }

    /// 生成保留父子关系与展开状态的层级节点。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 仅传给父节点的继承标识符；子节点使用各自声明或遍历作用域中的身份。
    @MainActor public func eraseToAnyListOutlineNodes<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyListOutlineNode] where SectionID: Hashable & Sendable {
        makeNodes(
            parents: parent.eraseToAnyListOutlineNodes(sectionID: sectionID, inheritedID: inheritedID),
            children: children.flatMap { $0.eraseToAnyListOutlineNodes(sectionID: sectionID) }
        )
    }

    private func makeNodes(
        parents: [AnyListOutlineNode],
        children: [AnyListOutlineNode]
    ) -> [AnyListOutlineNode] {
        precondition(parents.count == 1, "ListKit: DisclosureGroup parent must produce exactly one Row.")
        guard var parent = parents.first else { return [] }
        parent.children = children
        parent.isExpanded = isExpanded
        return [parent]
    }
}

/// 创建一个可展开的层级节点。
@MainActor public func DisclosureGroup(
    _ parent: any ListRowRepresentable,
    isExpanded: Bool = false,
    @ListRowBuilder children: () -> [any ListRowRepresentable]
) -> ListDisclosureGroup {
    ListDisclosureGroup(parent: parent, children: children(), isExpanded: isExpanded)
}

/// `DisclosureGroup` 的 outline 语义别名。
@MainActor public func OutlineGroup(
    _ parent: any ListRowRepresentable,
    isExpanded: Bool = false,
    @ListRowBuilder children: () -> [any ListRowRepresentable]
) -> ListDisclosureGroup {
    DisclosureGroup(parent, isExpanded: isExpanded, children: children)
}

/// 使用自定义单元格提供者的条目描述。
///
/// 适用于已有单元格出队与配置逻辑的页面，可接入 ListKit 的身份、差异更新、刷新与事件处理。
/// 常规页面可使用强类型的 `Row(model:cell:)` 声明条目。
/// 提供者负责返回与声明展示身份一致的单元格。
/// 默认通过差异快照重配匹配条目，提供者应为同一展示身份返回相同类型的单元格。
/// 显式选择 `.visible` 重配时只调用 `configureVisibleCell`，该闭包的默认实现为空。
public struct ProviderRow<ID>: ListRowRepresentable where ID: Hashable & Sendable {
    private let id: ID
    private let presentationID: ObjectIdentifier
    private let registerProvider: @MainActor (UICollectionView) -> Void
    private let cellProvider: @MainActor (UICollectionView, IndexPath, ListContext) -> UICollectionViewCell
    private let visibleCellConfigurator: @MainActor (UICollectionViewCell, ListContext) -> Void
    private var rowVariant: AnyListID?
    private var rowRefreshID: AnyListID?
    private var rowRefreshRule = ListRowRefreshRule()
    private var rowContentTransition: ListContentTransition = .identity
    private var rowSelectHandler: (@MainActor (ListContext) -> Void)?
    private var rowDisplayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?
    private var rowEndDisplayHandler: (@MainActor (UICollectionViewCell, ListContext) -> Void)?

    /// 用 cell 类型作为展示 identity 的 ProviderRow。
    ///
    /// - Parameters:
    ///   - id: row 的稳定 id。
    ///   - cellType: 用于 presentation identity 和默认注册的 cell 类型。
    ///   - register: 可选的自定义注册闭包。
    ///   - cellProvider: 创建或 dequeue cell 的闭包。
    ///   - configureVisibleCell: 原地重配可见单元格的闭包，默认不执行操作。
    /// - Important: 这是迁移兼容入口；新接入代码应优先使用强类型 `Row`。
    public init<Cell>(
        _ id: ID,
        cell cellType: Cell.Type,
        register: (@MainActor (UICollectionView) -> Void)? = nil,
        cellProvider: @escaping @MainActor (UICollectionView, IndexPath, ListContext) -> UICollectionViewCell,
        configureVisibleCell: @escaping @MainActor (UICollectionViewCell, ListContext) -> Void = { _, _ in }
    ) where Cell: UICollectionViewCell {
        self.id = id
        self.presentationID = ObjectIdentifier(cellType)
        self.registerProvider = register ?? { collectionView in
            collectionView.lk.register(cellType)
        }
        self.cellProvider = cellProvider
        self.visibleCellConfigurator = configureVisibleCell
    }

    /// 完全自定义展示 identity 的 ProviderRow。
    ///
    /// - Parameters:
    ///   - id: row 的稳定 id。
    ///   - presentationID: 自定义展示身份。
    ///   - register: 注册 cell 或相关 reusable view 的闭包。
    ///   - cellProvider: 创建或 dequeue cell 的闭包。
    ///   - configureVisibleCell: 原地重配可见单元格的闭包，默认不执行操作。
    /// - Important: 仅用于无法用具体 cell 类型表达 presentation identity 的迁移场景。
    public init(
        _ id: ID,
        presentationID: ObjectIdentifier,
        register: @escaping @MainActor (UICollectionView) -> Void,
        cellProvider: @escaping @MainActor (UICollectionView, IndexPath, ListContext) -> UICollectionViewCell,
        configureVisibleCell: @escaping @MainActor (UICollectionViewCell, ListContext) -> Void = { _, _ in }
    ) {
        self.id = id
        self.presentationID = presentationID
        self.registerProvider = register
        self.cellProvider = cellProvider
        self.visibleCellConfigurator = configureVisibleCell
    }

    /// 增加展示变体，语义与 `Row.variant(_:)` 一致。
    ///
    /// - Parameter variant: 展示变体 id。
    /// - Returns: 应用变体后的 ProviderRow。
    public func variant<Variant>(_ variant: Variant) -> Self where Variant: Hashable & Sendable {
        var copy = self
        copy.rowVariant = AnyListID(variant)
        return copy
    }

    /// 设置内容刷新版本，语义与 `Row.refreshID(_:)` 一致。
    ///
    /// - Parameter refreshID: 当前内容版本 id。
    /// - Returns: 应用内容版本后的 ProviderRow。
    public func refreshID<RefreshID>(_ refreshID: RefreshID) -> Self where RefreshID: Hashable & Sendable {
        var copy = self
        copy.rowRefreshID = AnyListID(refreshID)
        return copy
    }

    /// 覆盖 ProviderRow 的刷新规则。
    ///
    /// - Parameter rule: 当前 ProviderRow 的刷新规则。
    /// - Returns: 应用刷新规则后的 ProviderRow。
    public func refresh(_ rule: ListRowRefreshRule) -> Self {
        var copy = self
        copy.rowRefreshRule = rule
        return copy
    }

    /// 设置 ProviderRow 内容刷新时使用的 Cell 生命周期和布局行为。
    ///
    /// Provider 返回的 Cell 类型发生变化时，必须同时改变 `presentationID`，使
    /// diffable snapshot 执行 delete + insert；reload 不能代替展示 identity 变化。
    ///
    /// - Parameters:
    ///   - trigger: 触发内容刷新的条件。
    ///   - scope: 默认通过快照刷新全部匹配 identity，可显式选择仅刷新可见目标。
    ///   - action: 当前 ProviderRow 的刷新动作。
    /// - Returns: 应用刷新动作后的 ProviderRow。
    public func refresh(
        when trigger: ListRefreshTrigger,
        scope: ListRefreshScope = .allMatching,
        action: ListRowRefreshAction = .reconfigure(layout: .none)
    ) -> Self {
        refresh(ListRowRefreshRule(trigger: trigger, scope: scope, action: action))
    }

    /// 设置 ProviderRow 的可见内容刷新过渡，配合 `scope: .visible` 使用。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        var copy = self
        copy.rowContentTransition = transition
        return copy
    }

    /// 绑定选中事件。
    ///
    /// - Parameter handler: cell 被选中时在主线程调用的闭包。
    /// - Returns: 绑定事件后的 ProviderRow。
    public func onSelect(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.rowSelectHandler = handler
        return copy
    }

    /// 绑定展示事件。
    ///
    /// - Parameter handler: cell 即将展示时收到 cell 和 context 的闭包。
    /// - Returns: 绑定事件后的 ProviderRow。
    /// - Note: 由 UIKit willDisplay 触发，可能随复用多次调用；测量视图不触发。
    public func onAppear(_ handler: @escaping @MainActor (UICollectionViewCell, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowDisplayHandler = handler
        return copy
    }

    /// 绑定结束展示事件。
    ///
    /// - Parameter handler: cell 结束展示时收到 cell 和 context 的闭包。
    /// - Returns: 绑定事件后的 ProviderRow。
    /// - Note: 由 UIKit didEndDisplaying 触发，可能随复用多次调用。
    public func onDisappear(_ handler: @escaping @MainActor (UICollectionViewCell, ListContext) -> Void) -> Self {
        var copy = self
        copy.rowEndDisplayHandler = handler
        return copy
    }

    /// 将当前描述转换为指定分区中的类型擦除条目集合。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyListRows<SectionID>(sectionID: SectionID) -> [AnyListRow]
        where SectionID: Hashable & Sendable
    {
        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: AnyListID(id),
            presentationID: presentationID,
            variant: rowVariant
        )

        return [
            AnyListRow(
                identity: identity,
                refreshID: rowRefreshID,
                refreshRule: rowRefreshRule,
                isSelected: nil,
                isSelectionDisabled: false,
                isFocusable: nil,
                selectionFollowsFocus: nil,
                isSpringLoadingEnabled: nil,
                showsOutlineDisclosure: false,
                contentTransition: rowContentTransition,
                outlineAnimation: .automatic,
                register: registerProvider,
                cellProvider: cellProvider,
                configureVisibleCell: visibleCellConfigurator,
                selectHandler: rowSelectHandler,
                deselectHandler: nil,
                selectionChangeHandler: nil,
                highlightChangeHandler: nil,
                primaryActionHandler: nil,
                displayHandler: rowDisplayHandler,
                endDisplayHandler: rowEndDisplayHandler,
                prefetchHandler: nil,
                cancelPrefetchHandler: nil,
                contextMenuProvider: nil,
                contextMenuHighlightPreviewProvider: nil,
                contextMenuDismissalPreviewProvider: nil,
                contextMenuCommitHandler: nil,
                contextMenuWillDisplayHandler: nil,
                contextMenuWillEndHandler: nil,
                leadingSwipeActionsProvider: nil,
                trailingSwipeActionsProvider: nil,
                moveHandler: nil
            )
        ]
    }
}
