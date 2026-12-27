import UIKit
import UniformTypeIdentifiers

// MARK: - Table DSL

/// 表格条目、页眉及页脚配置与事件处理器的上下文。
@MainActor
public struct TableListContext: ListEventContext {
    /// 当前 row/header/footer 的稳定展示身份。
    public let identity: AnyListIdentity
    /// 创建上下文时保存的位置，不会随列表更新自动改变。
    /// 页眉和页脚使用所在分区的第 0 行位置；延迟处理时应通过 `identity` 重新定位。
    public let indexPath: IndexPath
    private let tableViewReference: TableListViewReference

    /// 创建上下文时关联的表格视图。
    ///
    /// 表格视图已释放时访问该属性会触发前置条件失败；需要弱生命周期
    /// 查询时使用 `tableViewIfAvailable`。
    public var tableView: UITableView {
        guard let tableView = tableViewReference.tableView else {
            preconditionFailure("ListKit: TableListContext tableView was released")
        }
        return tableView
    }

    /// table view 尚未释放时返回其实例，否则返回 `nil`。
    public var tableViewIfAvailable: UITableView? {
        tableViewReference.tableView
    }

    private let eventDispatcher: @MainActor (any ListEvent, TableListContext) -> Void

    init(
        identity: AnyListIdentity,
        indexPath: IndexPath,
        tableView: UITableView,
        eventDispatcher: @escaping @MainActor (any ListEvent, TableListContext) -> Void
    ) {
        self.identity = identity
        self.indexPath = indexPath
        self.tableViewReference = TableListViewReference(tableView)
        self.eventDispatcher = eventDispatcher
    }

    /// 向 table adapter 发送列表事件。
    ///
    /// - Parameter event: 遵守 `ListEvent` 的事件值。
    @MainActor public func send<Event>(_ event: Event) where Event: ListEvent {
        eventDispatcher(event, self)
    }
}

@MainActor
private final class TableListViewReference {
    weak var tableView: UITableView?

    init(_ tableView: UITableView) {
        self.tableView = tableView
    }
}

/// 类型擦除后的 table row 描述。
public struct AnyTableRow {
    /// 由分区标识符、条目标识符、展示类型及可选变体组成的稳定身份。
    public let identity: AnyListIdentity
    /// identity 保持不变时使用的完整刷新规则。
    public let refreshRule: ListRefreshRule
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
    /// Row 的缩进层级；`nil` 使用 Cell/UITableView 默认值。
    public let indentationLevel: Int?
    /// 编辑状态下是否保持系统缩进；`nil` 使用 UIKit 默认值。
    public let shouldIndentWhileEditing: Bool?
    /// 相同 identity 的可见内容重配时使用的过渡效果。
    public let contentTransition: ListContentTransition

    let register: @MainActor (UITableView) -> Void
    let cellProvider: @MainActor (UITableView, IndexPath, TableListContext) -> UITableViewCell
    let configureVisibleCell: @MainActor (UITableViewCell, TableListContext) -> Void
    let selectHandler: (@MainActor (TableListContext) -> Void)?
    let deselectHandler: (@MainActor (TableListContext) -> Void)?
    let selectionChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    let highlightChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    let primaryActionHandler: (@MainActor (TableListContext) -> Void)?
    let accessoryButtonHandler: (@MainActor (TableListContext) -> Void)?
    let displayHandler: (@MainActor (UITableViewCell, TableListContext) -> Void)?
    let endDisplayHandler: (@MainActor (UITableViewCell, TableListContext) -> Void)?
    let prefetchHandler: (@MainActor (TableListContext) -> Void)?
    let cancelPrefetchHandler: (@MainActor (TableListContext) -> Void)?
    let contextMenuProvider: (@MainActor (TableListContext, CGPoint) -> UIContextMenuConfiguration?)?
    let contextMenuHighlightPreviewProvider: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    let contextMenuDismissalPreviewProvider: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    let contextMenuCommitHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void)?
    let contextMenuWillDisplayHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    let contextMenuWillEndHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    let editingStyle: UITableViewCell.EditingStyle?
    let commitEditingHandler: (@MainActor (UITableViewCell.EditingStyle, TableListContext) -> Void)?
    let editingChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    let moveHandler: (@MainActor (IndexPath, IndexPath) -> Void)?
    var dragProvider: (@MainActor () -> NSItemProvider)?
    var dropTarget: ListRowDropTarget?
    let moveTargetProvider: (@MainActor (IndexPath, IndexPath) -> IndexPath)?
    let leadingSwipeActionsProvider: (@MainActor (TableListContext) -> UISwipeActionsConfiguration?)?
    let trailingSwipeActionsProvider: (@MainActor (TableListContext) -> UISwipeActionsConfiguration?)?

    var hasAutomaticSelectionIntent: Bool {
        isSelected != nil
            || selectionFollowsFocus == true
            || selectHandler != nil
            || deselectHandler != nil
            || selectionChangeHandler != nil
    }

    var hasAutomaticHighlightIntent: Bool {
        highlightChangeHandler != nil
    }
}

/// 可以放入 `TableSection` row builder 的元素协议。
public protocol TableRowRepresentable {
    /// 在指定 Section 中生成类型擦除后的 Table Row。
    @MainActor func eraseToAnyTableRows<SectionID>(sectionID: SectionID) -> [AnyTableRow]
        where SectionID: Hashable & Sendable

    /// 使用外层 `ForEach` 传入的可选 identity 生成类型擦除后的 Table Row。
    @MainActor func eraseToAnyTableRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyTableRow] where SectionID: Hashable & Sendable
}

public extension TableRowRepresentable {
    /// 默认调用不带继承标识符的条目转换方法。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符，默认实现忽略此值。
    @MainActor func eraseToAnyTableRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyTableRow] where SectionID: Hashable & Sendable {
        eraseToAnyTableRows(sectionID: sectionID)
    }
}

/// Model 不强制遵守 `Sendable`；强类型 model 事件只允许在 MainActor 回调中读取。
/// 这个盒子必须保持私有，不能扩散到公开 Sendable 值或后台执行路径。
private struct TableMainActorValueBox<Value>: @unchecked Sendable {
    let value: Value
}

/// 声明一个 table view cell 节点。
///
/// `TableRow` 的 identity 由 section id、row id、cell 类型和可选 variant 共同组成；
/// `refreshRule.id` 只表示内容版本，不参与插入删除判断。
///
/// ```swift
/// TableRow(model: message, cell: MessageCell.self) { cell, message, context in
///     cell.configure(message)
///     context.send(MessageEvent.open(message.id))
/// }
/// .refresh(id: message.version)
/// .onSelect { message, _ in
///     open(message)
/// }
/// ```
public struct TableRow<ID, Model, Cell>: TableRowRepresentable, ListRefreshConfigurable, ListDisplayLifecycle
where ID: Hashable & Sendable, Cell: UITableViewCell {
    private typealias CellEventBinder = @MainActor (Cell, Model, TableListContext) -> Void

    private let idSource: RowIDSource<ID>
    private let model: Model
    private let cellType: Cell.Type
    private var provider: ListCellProvider<UITableView, Cell, TableListContext>?
    private let configure: @MainActor (Cell, Model, TableListContext) -> Void
    private var rowVariant: AnyListID?
    public private(set) var refreshRule = ListRefreshRule()
    private var rowContentTransition: ListContentTransition = .identity
    private var rowIsSelected: Bool?
    private var rowIsSelectionDisabled = false
    private var rowIsFocusable: Bool?
    private var rowSelectionFollowsFocus: Bool?
    private var rowIsSpringLoadingEnabled: Bool?
    private var rowIndentationLevel: Int?
    private var rowShouldIndentWhileEditing: Bool?
    private var rowSelectHandler: (@MainActor (TableListContext) -> Void)?
    private var rowDeselectHandler: (@MainActor (TableListContext) -> Void)?
    private var rowSelectionChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    private var rowHighlightChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    private var rowPrimaryActionHandler: (@MainActor (TableListContext) -> Void)?
    private var rowAccessoryButtonHandler: (@MainActor (TableListContext) -> Void)?
    private var rowDisplayHandler: (@MainActor (Cell, TableListContext) -> Void)?
    private var rowEndDisplayHandler: (@MainActor (Cell, TableListContext) -> Void)?
    private var rowPrefetchHandler: (@MainActor (TableListContext) -> Void)?
    private var rowCancelPrefetchHandler: (@MainActor (TableListContext) -> Void)?
    private var rowContextMenuProvider: (@MainActor (TableListContext, CGPoint) -> UIContextMenuConfiguration?)?
    private var rowContextMenuHighlightPreviewProvider: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    private var rowContextMenuDismissalPreviewProvider: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?
    private var rowContextMenuCommitHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void)?
    private var rowContextMenuWillDisplayHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    private var rowContextMenuWillEndHandler: (@MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void)?
    private var rowEditingStyle: UITableViewCell.EditingStyle?
    private var rowCommitEditingHandler: (@MainActor (UITableViewCell.EditingStyle, TableListContext) -> Void)?
    private var rowEditingChangeHandler: (@MainActor (Bool, TableListContext) -> Void)?
    private var rowMoveHandler: (@MainActor (IndexPath, IndexPath) -> Void)?
    private var dragProvider: (@MainActor () -> NSItemProvider)?
    private var dropTarget: ListRowDropTarget?
    private var rowMoveTargetProvider: (@MainActor (IndexPath, IndexPath) -> IndexPath)?
    private var rowLeadingSwipeActionsProvider: (@MainActor (TableListContext) -> UISwipeActionsConfiguration?)?
    private var rowTrailingSwipeActionsProvider: (@MainActor (TableListContext) -> UISwipeActionsConfiguration?)?
    private var rowCellEventBinders: [CellEventBinder] = []

    /// 创建带显式 id 的 row。
    ///
    /// - Parameters:
    ///   - id: row 的稳定身份。
    ///   - model: 配置 cell 使用的数据。
    ///   - cellType: cell 类型。
    ///   - configure: cell 配置闭包。
    public init(
        _ id: ID,
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, TableListContext) -> Void
    ) {
        self.idSource = .explicit(id)
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 使用 key path 从 model 中读取 row 身份。
    ///
    /// - Parameters:
    ///   - model: 配置 cell 使用的数据。
    ///   - id: 从 model 读取稳定身份的 key path。
    ///   - cellType: cell 类型。
    ///   - configure: cell 配置闭包。
    public init(
        model: Model,
        id: KeyPath<Model, ID>,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, TableListContext) -> Void
    ) {
        self.idSource = .explicit(model[keyPath: id])
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 使用闭包从 model 中生成 row 身份。
    ///
    /// - Parameters:
    ///   - model: 配置 cell 使用的数据。
    ///   - id: 从 model 生成稳定身份的闭包。
    ///   - cellType: cell 类型。
    ///   - configure: cell 配置闭包。
    public init(
        model: Model,
        id: (Model) -> ID,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, TableListContext) -> Void
    ) {
        self.idSource = .explicit(id(model))
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }

    /// 设置同一 row id 的展示变体。
    ///
    /// - Parameter variant: 参与 identity 的展示变体。
    public func variant<Variant>(_ variant: Variant) -> Self where Variant: Hashable & Sendable {
        var copy = self
        copy.rowVariant = AnyListID(variant)
        return copy
    }

    /// 设置 Row 的完整刷新规则。
    public func refresh(_ rule: ListRefreshRule) -> Self {
        var copy = self
        copy.refreshRule = rule
        return copy
    }

    /// 设置相同 identity 的可见内容刷新过渡，配合 `scope: .visible` 使用。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        var copy = self
        copy.rowContentTransition = transition
        return copy
    }

    /// 设置 UIKit table row 的缩进级别。
    public func indentationLevel(_ level: Int) -> Self {
        var copy = self
        copy.rowIndentationLevel = level
        return copy
    }

    /// 控制编辑状态下当前 row 是否缩进。
    public func indentWhileEditing(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.rowShouldIndentWhileEditing = enabled
        return copy
    }

    /// 设置 row 的受控选中状态；adapter 会在每次 apply 完成及 cell dequeue 时同步 UIKit。
    ///
    /// - Parameter isSelected: 是否选中。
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

    /// 控制焦点系统是否可以聚焦当前 Row。
    public func focusable(_ isFocusable: Bool = true) -> Self {
        var copy = self
        copy.rowIsFocusable = isFocusable
        return copy
    }

    /// 控制焦点移动时是否同步选择状态。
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

    /// 监听 row 被选中。
    ///
    /// - Parameter handler: 选中回调。
    public func onSelect(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowSelectHandler = handler
        return copy
    }

    /// 监听 row 被选中，并传入当前 model。
    ///
    /// - Parameter handler: 选中回调。
    public func onSelect(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onSelect { context in
            handler(boxedModel.value, context)
        }
    }

    /// 监听 row 取消选中。
    ///
    /// - Parameter handler: 取消选中回调。
    public func onDeselect(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowDeselectHandler = handler
        return copy
    }

    /// 监听 row 取消选中，并传入当前 model。
    ///
    /// - Parameter handler: 取消选中回调。
    public func onDeselect(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onDeselect { context in
            handler(boxedModel.value, context)
        }
    }

    /// 监听 row 选中状态变化。
    ///
    /// - Parameter handler: 选中状态变化回调。
    public func onSelectionChange(_ handler: @escaping @MainActor (Bool, TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowSelectionChangeHandler = handler
        return copy
    }

    /// 监听 row 选中状态变化，并传入当前 model。
    ///
    /// - Parameter handler: 选中状态变化回调。
    public func onSelectionChange(_ handler: @escaping @MainActor (Model, Bool, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onSelectionChange { isSelected, context in
            handler(boxedModel.value, isSelected, context)
        }
    }

    /// 监听高亮状态变化。
    public func onHighlightChange(_ handler: @escaping @MainActor (Bool, TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowHighlightChangeHandler = handler
        return copy
    }

    /// 监听高亮状态变化，并传入当前 model。
    public func onHighlightChange(_ handler: @escaping @MainActor (Model, Bool, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onHighlightChange { highlighted, context in
            handler(boxedModel.value, highlighted, context)
        }
    }

    /// 监听键盘回车、遥控器等触发的主操作。
    @available(iOS 16.0, tvOS 16.0, *)
    public func onPrimaryAction(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowPrimaryActionHandler = handler
        return copy
    }

    /// 监听主操作，并传入当前 model。
    @available(iOS 16.0, tvOS 16.0, *)
    public func onPrimaryAction(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onPrimaryAction { context in
            handler(boxedModel.value, context)
        }
    }

    /// 监听 cell accessory button 点击。
    public func onAccessoryButtonTap(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowAccessoryButtonHandler = handler
        return copy
    }

    /// 监听 accessory button 点击，并传入当前 model。
    public func onAccessoryButtonTap(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onAccessoryButtonTap { context in
            handler(boxedModel.value, context)
        }
    }

    /// 监听 cell 即将展示。
    ///
    /// - Parameter handler: 展示回调。
    /// - Note: 由 UIKit willDisplay 触发，可能随复用多次调用；测量视图不触发。
    public func onAppear(_ handler: @escaping @MainActor (Cell, TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowDisplayHandler = handler
        return copy
    }

    /// 监听 cell 结束展示。
    ///
    /// - Parameter handler: 结束展示回调。
    /// - Note: 由 UIKit didEndDisplaying 触发，可能随复用多次调用。
    public func onDisappear(_ handler: @escaping @MainActor (Cell, TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowEndDisplayHandler = handler
        return copy
    }

    /// 监听 row 预取。
    ///
    /// - Parameter handler: 预取回调。
    public func onPrefetch(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowPrefetchHandler = handler
        return copy
    }

    /// 监听 row 预取，并传入当前 model。
    ///
    /// - Parameter handler: 预取回调。
    public func onPrefetch(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onPrefetch { context in
            handler(boxedModel.value, context)
        }
    }

    /// 监听 row 取消预取。
    ///
    /// - Parameter handler: 取消预取回调。
    public func onCancelPrefetch(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowCancelPrefetchHandler = handler
        return copy
    }

    /// 监听 row 取消预取，并传入当前 model。
    ///
    /// - Parameter handler: 取消预取回调。
    public func onCancelPrefetch(_ handler: @escaping @MainActor (Model, TableListContext) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onCancelPrefetch { context in
            handler(boxedModel.value, context)
        }
    }

    /// 把 cell 内部动作绑定为 adapter 事件。
    ///
    /// - Parameters:
    ///   - bind: 在 cell 上安装事件触发闭包。
    ///   - makeEvent: 根据当前 model 生成事件。
    public func onCellEvent<Event>(
        _ bind: @escaping @MainActor (Cell, @escaping @MainActor () -> Void) -> Void,
        send makeEvent: @escaping @MainActor (Model) -> Event
    ) -> Self where Event: ListEvent {
        var copy = self
        copy.rowCellEventBinders.append { cell, model, context in
            bind(cell) {
                context.send(makeEvent(model))
            }
        }
        return copy
    }

    /// 提供 iOS context menu 配置。
    ///
    /// - Parameter provider: 返回当前 Row 菜单配置的闭包。
    /// - Returns: 绑定菜单后的 Row。
    public func contextMenu(_ provider: @escaping @MainActor (TableListContext) -> UIContextMenuConfiguration?) -> Self {
        var copy = self
        copy.rowContextMenuProvider = { context, _ in provider(context) }
        return copy
    }

    /// 自定义 context menu 的高亮和消失预览。
    public func contextMenuPreview(
        highlighting: (@MainActor (TableListContext) -> UITargetedPreview?)? = nil,
        dismissal: (@MainActor (TableListContext) -> UITargetedPreview?)? = nil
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
        _ handler: @escaping @MainActor (TableListContext, any UIContextMenuInteractionCommitAnimating) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuCommitHandler = { context, _, animator in handler(context, animator) }
        return copy
    }

    /// 根据当前行和触发位置创建上下文菜单配置。
    ///
    /// - Parameter provider: 接收行上下文及 table view 坐标系中的触发位置；返回 `nil` 时继续查询原生代理。
    /// - Returns: 绑定菜单配置提供者后的 Row；重复设置时以后一次为准。
    public func contextMenu(
        _ provider: @escaping @MainActor (TableListContext, CGPoint) -> UIContextMenuConfiguration?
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
        highlighting: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)?,
        dismissal: (@MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?)? = nil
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
        dismissal: @escaping @MainActor (TableListContext, UIContextMenuConfiguration) -> UITargetedPreview?
    ) -> Self {
        contextMenuPreview(highlighting: nil, dismissal: dismissal)
    }

    /// 监听预览提交，并接收触发提交的菜单配置。
    ///
    /// - Parameter handler: 接收当前行、原始菜单配置及提交动画器；行已删除时不调用。
    /// - Returns: 绑定提交回调后的 Row。
    public func onContextMenuCommit(
        _ handler: @escaping @MainActor (TableListContext, UIContextMenuConfiguration, any UIContextMenuInteractionCommitAnimating) -> Void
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
        _ handler: @escaping @MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void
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
        _ handler: @escaping @MainActor (TableListContext, UIContextMenuConfiguration, (any UIContextMenuInteractionAnimating)?) -> Void
    ) -> Self {
        var copy = self
        copy.rowContextMenuWillEndHandler = handler
        return copy
    }

    /// 设置 row 的 UIKit 编辑动作。
    ///
    /// - Parameters:
    ///   - style: 编辑样式。
    ///   - handler: 提交编辑时执行的回调。
    public func editing(
        _ style: UITableViewCell.EditingStyle,
        handler: @escaping @MainActor (Model, UITableViewCell.EditingStyle, TableListContext) -> Void
    ) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        var copy = self
        copy.rowEditingStyle = style
        copy.rowCommitEditingHandler = { style, context in
            handler(boxedModel.value, style, context)
        }
        return copy
    }

    /// 监听当前 row 进入或退出编辑状态。
    public func onEditingChange(_ handler: @escaping @MainActor (Bool, TableListContext) -> Void) -> Self {
        var copy = self
        copy.rowEditingChangeHandler = handler
        return copy
    }

    /// 监听编辑状态变化，并传入当前 model。
    public func onEditingChange(
        _ handler: @escaping @MainActor (Model, Bool, TableListContext) -> Void
    ) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        return onEditingChange { isEditing, context in
            handler(boxedModel.value, isEditing, context)
        }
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

    /// 允许当前行参与原生排序，移动后回调源位置和目标位置。
    public func onMove(_ handler: @escaping @MainActor (IndexPath, IndexPath) -> Void) -> Self {
        var copy = self
        copy.rowMoveHandler = handler
        return copy
    }

    /// 监听 row 移动，并传入当前 model。
    public func onMove(_ handler: @escaping @MainActor (Model, IndexPath, IndexPath) -> Void) -> Self {
        let boxedModel = TableMainActorValueBox(value: model)
        var copy = self
        copy.rowMoveHandler = { source, destination in
            handler(boxedModel.value, source, destination)
        }
        return copy
    }

    /// 调整交互式移动的建议目标位置。
    public func moveTarget(_ provider: @escaping @MainActor (IndexPath, IndexPath) -> IndexPath) -> Self {
        var copy = self
        copy.rowMoveTargetProvider = provider
        return copy
    }

    /// 设置 row 左侧滑动动作。
    ///
    /// - Parameter provider: UIKit swipe actions 配置提供者。
    public func leadingSwipeActions(_ provider: @escaping @MainActor (TableListContext) -> UISwipeActionsConfiguration?) -> Self {
        var copy = self
        copy.rowLeadingSwipeActionsProvider = provider
        return copy
    }

    /// 设置 row 右侧滑动动作。
    ///
    /// - Parameter provider: UIKit swipe actions 配置提供者。
    public func trailingSwipeActions(_ provider: @escaping @MainActor (TableListContext) -> UISwipeActionsConfiguration?) -> Self {
        var copy = self
        copy.rowTrailingSwipeActionsProvider = provider
        return copy
    }

    /// 将当前描述转换为指定分区中的类型擦除条目。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    /// - Returns: 保留配置与事件处理器的类型擦除条目。
    /// - Precondition: 使用继承身份的条目必须提供 `inheritedID`。
    @MainActor public func eraseToAnyTableRow<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID? = nil
    ) -> AnyTableRow where SectionID: Hashable & Sendable {
        let rowID: AnyListID
        switch idSource {
        case .explicit(let id):
            rowID = AnyListID(id)
        case .inherited:
            guard let inheritedID else {
                preconditionFailure("ListKit: TableRow(model:cell:) 需要放在 ForEach(_:id:) 内使用；单个 TableRow 请使用 TableRow(model:id:cell:)、Identifiable model 或 TableRow(_, model:cell:)。")
            }
            rowID = inheritedID
        }

        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: rowID,
            presentationID: provider?.presentationID ?? ObjectIdentifier(cellType),
            variant: rowVariant
        )

        return AnyTableRow(
            identity: identity,
            refreshRule: refreshRule,
            isSelected: rowIsSelected,
            isSelectionDisabled: rowIsSelectionDisabled,
            isFocusable: rowIsFocusable,
            selectionFollowsFocus: rowSelectionFollowsFocus,
            isSpringLoadingEnabled: rowIsSpringLoadingEnabled,
            indentationLevel: rowIndentationLevel,
            shouldIndentWhileEditing: rowShouldIndentWhileEditing,
            contentTransition: rowContentTransition,
            register: provider?.register ?? { @MainActor view in view.lk.register(cellType) },
            cellProvider: { tableView, indexPath, context in
                let cell: Cell
                if let provider {
                    cell = provider.make(tableView, indexPath, context)
                } else {
                    cell = tableView.lk.dequeue(cellType, for: indexPath)
                    configure(cell, model, context)
                }
                if let rowIndentationLevel { cell.indentationLevel = rowIndentationLevel }
                if let rowShouldIndentWhileEditing { cell.shouldIndentWhileEditing = rowShouldIndentWhileEditing }
                rowCellEventBinders.forEach { $0(cell, model, context) }
                if let rowIsSelected, rowIsSelected {
                    tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                } else if rowIsSelected == false {
                    tableView.deselectRow(at: indexPath, animated: false)
                }
                return cell
            },
            configureVisibleCell: { cell, context in
                guard let typedCell = cell as? Cell else { return }
                configure(typedCell, model, context)
                if let rowIndentationLevel { typedCell.indentationLevel = rowIndentationLevel }
                if let rowShouldIndentWhileEditing { typedCell.shouldIndentWhileEditing = rowShouldIndentWhileEditing }
                rowCellEventBinders.forEach { $0(typedCell, model, context) }
            },
            selectHandler: rowSelectHandler,
            deselectHandler: rowDeselectHandler,
            selectionChangeHandler: rowSelectionChangeHandler,
            highlightChangeHandler: rowHighlightChangeHandler,
            primaryActionHandler: rowPrimaryActionHandler,
            accessoryButtonHandler: rowAccessoryButtonHandler,
            displayHandler: eraseViewHandler(rowDisplayHandler),
            endDisplayHandler: eraseViewHandler(rowEndDisplayHandler),
            prefetchHandler: rowPrefetchHandler,
            cancelPrefetchHandler: rowCancelPrefetchHandler,
            contextMenuProvider: rowContextMenuProvider,
            contextMenuHighlightPreviewProvider: rowContextMenuHighlightPreviewProvider,
            contextMenuDismissalPreviewProvider: rowContextMenuDismissalPreviewProvider,
            contextMenuCommitHandler: rowContextMenuCommitHandler,
            contextMenuWillDisplayHandler: rowContextMenuWillDisplayHandler,
            contextMenuWillEndHandler: rowContextMenuWillEndHandler,
            editingStyle: rowEditingStyle,
            commitEditingHandler: rowCommitEditingHandler,
            editingChangeHandler: rowEditingChangeHandler,
            moveHandler: rowMoveHandler,
            dragProvider: dragProvider,
            dropTarget: dropTarget,
            moveTargetProvider: rowMoveTargetProvider,
            leadingSwipeActionsProvider: rowLeadingSwipeActionsProvider,
            trailingSwipeActionsProvider: rowTrailingSwipeActionsProvider
        )
    }

    /// 将当前描述转换为指定分区中的类型擦除条目集合。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyTableRows<SectionID>(sectionID: SectionID) -> [AnyTableRow]
        where SectionID: Hashable & Sendable
    {
        [eraseToAnyTableRow(sectionID: sectionID)]
    }

    /// 将当前描述转换为指定分区中的类型擦除条目集合。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    @MainActor public func eraseToAnyTableRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyTableRow] where SectionID: Hashable & Sendable {
        [eraseToAnyTableRow(sectionID: sectionID, inheritedID: inheritedID)]
    }
}

/// 使用自定义出队逻辑的 TableRow，保留普通行的刷新、交互和事件修饰符。
public typealias TableProviderRow<ID: Hashable & Sendable, Cell: UITableViewCell> = TableRow<ID, Void, Cell>

public extension TableRow where Model == Void {
    /// 以 Cell 类型作为展示身份。可见重配只调用 configureVisibleCell，默认不修改内容。
    init(
        _ id: ID,
        cell cellType: Cell.Type,
        register: (@MainActor (UITableView) -> Void)? = nil,
        cellProvider: @escaping @MainActor (UITableView, IndexPath, TableListContext) -> Cell,
        configureVisibleCell: @escaping @MainActor (Cell, TableListContext) -> Void = { _, _ in }
    ) {
        self.init(
            id, presentationID: ObjectIdentifier(cellType),
            register: register ?? { @MainActor view in view.lk.register(cellType) },
            cellProvider: cellProvider, configureVisibleCell: configureVisibleCell
        )
    }

    /// 提供自定义展示身份。切换单元格类型时应同时更换 presentationID。
    init(
        _ id: ID,
        presentationID: ObjectIdentifier,
        register: @escaping @MainActor (UITableView) -> Void,
        cellProvider: @escaping @MainActor (UITableView, IndexPath, TableListContext) -> Cell,
        configureVisibleCell: @escaping @MainActor (Cell, TableListContext) -> Void = { _, _ in }
    ) {
        self.init(id, model: (), cell: Cell.self) { cell, _, context in
            configureVisibleCell(cell, context)
        }
        provider = ListCellProvider(presentationID: presentationID, register: register, make: cellProvider)
    }
}

public extension TableRow where ID == InheritedRowID {
    /// 创建继承外层 `ForEach` 身份的 row。
    ///
    /// - Important: 该初始化器只能在 `ForEach(_:id:)` 内使用。
    /// - Parameters:
    ///   - model: 配置 cell 使用的数据。
    ///   - cellType: cell 类型。
    ///   - configure: cell 配置闭包。
    @_disfavoredOverload
    init(
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, TableListContext) -> Void
    ) {
        self.idSource = .inherited
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }
}

public extension TableRow where Model: Identifiable, ID == Model.ID, Model.ID: Sendable {
    /// 使用 `Identifiable.id` 作为 row 身份创建 row。
    ///
    /// - Parameters:
    ///   - model: 遵守 `Identifiable` 的数据。
    ///   - cellType: cell 类型。
    ///   - configure: cell 配置闭包。
    init(
        model: Model,
        cell cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, Model, TableListContext) -> Void
    ) {
        self.idSource = .explicit(model.id)
        self.model = model
        self.cellType = cellType
        self.configure = configure
    }
}

public extension ListStateRow {
    /// 在 Table 中创建空状态行。
    @MainActor static func empty<Cell: UITableViewCell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, TableListContext) -> Void
    ) -> TableRow<ListStateRowKind, Void, Cell> {
        TableRow(.empty, model: (), cell: cellType) { cell, _, context in configure(cell, context) }
    }

    /// 在 Table 中创建加载状态行。
    @MainActor static func loading<Cell: UITableViewCell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, TableListContext) -> Void
    ) -> TableRow<ListStateRowKind, Void, Cell> {
        TableRow(.loading, model: (), cell: cellType) { cell, _, context in configure(cell, context) }
    }

    /// 在 Table 中创建失败状态行。
    @MainActor static func failure<Cell: UITableViewCell>(
        _ cellType: Cell.Type,
        configure: @escaping @MainActor (Cell, TableListContext) -> Void
    ) -> TableRow<ListStateRowKind, Void, Cell> {
        TableRow(.failure, model: (), cell: cellType) { cell, _, context in configure(cell, context) }
    }
}

/// 多个 TableRow 的组合容器。
public struct TableRowGroup: TableRowRepresentable {
    private let rows: [any TableRowRepresentable]

    init(_ rows: [any TableRowRepresentable]) {
        self.rows = rows
    }

    /// 用 Table Row builder 创建可复用的组合 Row。
    @MainActor public init(
        @TableRowBuilder content: () -> [any TableRowRepresentable]
    ) {
        self.rows = content()
    }

    /// 按声明顺序合并子描述生成的类型擦除条目。
    ///
    /// - Parameter sectionID: 条目所属分区的稳定标识符。
    @MainActor public func eraseToAnyTableRows<SectionID>(sectionID: SectionID) -> [AnyTableRow]
        where SectionID: Hashable & Sendable
    {
        rows.flatMap { $0.eraseToAnyTableRows(sectionID: sectionID) }
    }

    /// 按声明顺序合并子描述生成的类型擦除条目。
    ///
    /// - Parameters:
    ///   - sectionID: 条目所属分区的稳定标识符。
    ///   - inheritedID: 外层遍历提供的标识符；显式声明自身身份的条目忽略此值。
    @MainActor public func eraseToAnyTableRows<SectionID>(
        sectionID: SectionID,
        inheritedID: AnyListID?
    ) -> [AnyTableRow] where SectionID: Hashable & Sendable {
        rows.flatMap { $0.eraseToAnyTableRows(sectionID: sectionID, inheritedID: inheritedID) }
    }
}

private struct InheritedIDTableRowScope: TableRowRepresentable {
    let row: any TableRowRepresentable
    let inheritedID: AnyListID

    @MainActor func eraseToAnyTableRows<SectionID>(sectionID: SectionID) -> [AnyTableRow]
        where SectionID: Hashable & Sendable
    {
        row.eraseToAnyTableRows(sectionID: sectionID, inheritedID: inheritedID)
    }
}

/// 在 `TableSection` 中遍历数据并把外层 id 传给内部 row。
///
/// - Parameters:
///   - data: 要遍历的数据序列。
///   - id: 从元素读取稳定身份的 key path。
///   - content: 为每个元素构建 row 的闭包。
/// - Returns: 可放入 `TableSection` 的 row 组合。
@MainActor public func ForEach<Data, ID>(
    _ data: Data,
    id: KeyPath<Data.Element, ID>,
    @TableRowBuilder content: (Data.Element) -> [any TableRowRepresentable]
) -> TableRowGroup where Data: Sequence, ID: Hashable & Sendable {
    TableRowGroup(data.flatMap { element in
        let inheritedID = AnyListID(element[keyPath: id])
        return content(element).map { InheritedIDTableRowScope(row: $0, inheritedID: inheritedID) }
    })
}

/// 使用闭包遍历数据并生成元素身份。
///
/// - Parameters:
///   - data: 要遍历的数据序列。
///   - id: 从元素生成稳定身份的闭包。
///   - content: 为每个元素构建 row 的闭包。
/// - Returns: 可放入 `TableSection` 的 row 组合。
@MainActor public func ForEach<Data, ID>(
    _ data: Data,
    id: (Data.Element) -> ID,
    @TableRowBuilder content: (Data.Element) -> [any TableRowRepresentable]
) -> TableRowGroup where Data: Sequence, ID: Hashable & Sendable {
    TableRowGroup(data.flatMap { element in
        let inheritedID = AnyListID(id(element))
        return content(element).map { InheritedIDTableRowScope(row: $0, inheritedID: inheritedID) }
    })
}

/// 按声明顺序组合表格分区条目的结果构建器。
@resultBuilder
public enum TableRowBuilder {
    /// 将表达式转换为构建器的元素集合。
    public static func buildExpression(_ expression: any TableRowRepresentable) -> [any TableRowRepresentable] {
        [expression]
    }

    /// 按原顺序接收表达式数组。
    public static func buildExpression(_ expression: [any TableRowRepresentable]) -> [any TableRowRepresentable] {
        expression
    }

    /// 将不产生值的表达式转换为空集合。
    public static func buildExpression(_ expression: ()) -> [any TableRowRepresentable] {
        []
    }

    /// 按声明顺序合并构建块中的元素集合。
    public static func buildBlock(_ components: [any TableRowRepresentable]...) -> [any TableRowRepresentable] {
        components.flatMap { $0 }
    }

    /// 按迭代顺序合并循环各次生成的元素集合。
    public static func buildArray(_ components: [[any TableRowRepresentable]]) -> [any TableRowRepresentable] {
        components.flatMap { $0 }
    }

    /// 返回条件表达式第一个分支的构建结果。
    public static func buildEither(first component: [any TableRowRepresentable]) -> [any TableRowRepresentable] {
        component
    }

    /// 返回条件表达式第二个分支的构建结果。
    public static func buildEither(second component: [any TableRowRepresentable]) -> [any TableRowRepresentable] {
        component
    }

    /// 返回可选分支的元素；分支不存在时返回空集合。
    public static func buildOptional(_ component: [any TableRowRepresentable]?) -> [any TableRowRepresentable] {
        component ?? []
    }

    /// 传递通过系统可用性检查的分支结果。
    public static func buildLimitedAvailability(_ component: [any TableRowRepresentable]) -> [any TableRowRepresentable] {
        component
    }
}

enum TableSectionSupplementaryKind: String, Hashable, Sendable {
    case header
    case footer
}

/// 类型擦除后的 table header/footer 描述。
public struct AnyTableSupplementary {
    /// Table 使用固定的 header 和 footer 两种业务 kind。
    public let kind: String
    /// header/footer 的稳定展示 identity。
    public internal(set) var identity: AnyListIdentity
    /// identity 保持不变时使用的 supplementary 刷新规则。
    public internal(set) var refreshRule: ListRefreshRule
    /// 可见内容原地重配时使用的过渡。
    public internal(set) var contentTransition: ListContentTransition = .identity
    let register: @MainActor (UITableView) -> Void
    let viewProvider: @MainActor (UITableView, TableListContext) -> UITableViewHeaderFooterView
    let configureVisibleView: @MainActor (UITableViewHeaderFooterView, TableListContext) -> Void
    var tapHandler: (@MainActor (TableListContext) -> Void)? = nil
    var displayHandler: (@MainActor (UITableViewHeaderFooterView, TableListContext) -> Void)?
    var endDisplayHandler: (@MainActor (UITableViewHeaderFooterView, TableListContext) -> Void)?
}

/// 表格分区附属视图。使用 TableHeader 或 TableFooter 指定其角色。
public struct TableSectionSupplementary<SectionID, View>: ListRefreshConfigurable, ListDisplayLifecycle
where SectionID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    /// 与 TableHeader 或 TableFooter 对应的业务 kind。
    public let kind: String
    public private(set) var refreshRule = ListRefreshRule()
    private let makeSupplementaryProvider: @MainActor (SectionID) -> AnyTableSupplementary

    init(
        kind: String,
        makeSupplementary: @escaping @MainActor (SectionID) -> AnyTableSupplementary
    ) {
        self.kind = kind
        self.makeSupplementaryProvider = makeSupplementary
    }

    @MainActor func makeSupplementary(sectionID: SectionID) -> AnyTableSupplementary {
        var element = makeSupplementaryProvider(sectionID)
        element.refreshRule = refreshRule
        return element
    }

    /// 擦除视图类型以便组合不同视图的声明，保留页眉或页脚角色。
    public func eraseViewType() -> TableSectionSupplementary<SectionID, UITableViewHeaderFooterView> {
        TableSectionSupplementary<SectionID, UITableViewHeaderFooterView>(
            kind: kind, makeSupplementary: makeSupplementaryProvider
        ).refresh(refreshRule)
    }

    /// 设置 header/footer 的完整刷新规则。
    public func refresh(_ rule: ListRefreshRule) -> Self {
        var copy = self
        copy.refreshRule = rule
        return copy
    }

    /// 设置同一业务 ID 下的展示变体，保留附属视图的种类或角色。
    public func variant<Variant: Hashable & Sendable>(_ variant: Variant) -> Self {
        mapSupplementary { $0.identity.variant = AnyListID(variant) }
    }

    /// 设置可见内容重配时的过渡，配合范围 .visible 使用。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        mapSupplementary { $0.contentTransition = transition }
    }

    /// 响应附属视图的单击，不改变 Row 的选中状态。
    public func onTapGesture(_ handler: @escaping @MainActor (TableListContext) -> Void) -> Self {
        mapSupplementary { $0.tapHandler = handler }
    }

    /// 在 UIKit 即将展示视图时调用。
    public func onAppear(_ handler: @escaping @MainActor (View, TableListContext) -> Void) -> Self {
        mapSupplementary { $0.displayHandler = eraseViewHandler(handler) }
    }

    /// 在 UIKit 结束展示视图时调用。
    public func onDisappear(_ handler: @escaping @MainActor (View, TableListContext) -> Void) -> Self {
        mapSupplementary { $0.endDisplayHandler = eraseViewHandler(handler) }
    }

    private func mapSupplementary(
        _ update: @escaping @MainActor (inout AnyTableSupplementary) -> Void
    ) -> Self {
        let provider = makeSupplementaryProvider
        return Self(kind: kind) { sectionID in
            var element = provider(sectionID)
            update(&element)
            return element
        }.refresh(refreshRule)
    }
}

@MainActor private func tableSupplementary<SectionID, ID, View>(
    _ role: TableSectionSupplementaryKind, id: ID, view viewType: View.Type,
    configure: @escaping @MainActor (View, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableSectionSupplementary(kind: role.rawValue) { sectionID in
        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: AnyListID(id),
            presentationID: ObjectIdentifier(viewType),
            supplementaryKind: role.rawValue
        )
        return AnyTableSupplementary(
            kind: role.rawValue,
            identity: identity,
            refreshRule: ListRefreshRule(),
            register: { tableView in
                tableView.lk.registerHeaderFooter(viewType)
            },
            viewProvider: { tableView, context in
                let view = tableView.lk.dequeueHeaderFooter(viewType)
                configure(view, context)
                return view
            },
            configureVisibleView: { view, context in
                guard let typedView = view as? View else { return }
                configure(typedView, context)
            },
            displayHandler: nil,
            endDisplayHandler: nil
        )
    }
}

/// 创建页眉。首个参数指定稳定业务 ID，省略时由分区、角色和视图类型确定身份。
/// 改变 ID 会替换页眉。同一页眉的内容变化使用 `.refresh(id:)`。
@MainActor public func TableHeader<SectionID, ID, View>(
    _ id: ID = DefaultSupplementaryID.inferred,
    view viewType: View.Type,
    configure: @escaping @MainActor (View, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
    where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView
{
    tableSupplementary(.header, id: id, view: viewType, configure: configure)
}

/// 指定稳定业务 ID，并将模型传给页眉配置闭包。
@MainActor public func TableHeader<SectionID, ID, Model, View>(
    _ id: ID, model: Model, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableHeader(id, view: viewType) { view, context in
        configure(view, model, context)
    }
}

/// 通过键路径从模型读取页眉的稳定 ID。
@MainActor public func TableHeader<SectionID, ID, Model, View>(
    model: Model, id: KeyPath<Model, ID>, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableHeader(model[keyPath: id], model: model, view: viewType, configure: configure)
}

/// 通过闭包从模型提取页眉的稳定 ID。
@MainActor public func TableHeader<SectionID, ID, Model, View>(
    model: Model, id: (Model) -> ID, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableHeader(id(model), model: model, view: viewType, configure: configure)
}

/// 使用 Identifiable 模型的 id 作为页眉的稳定 ID。
@MainActor public func TableHeader<SectionID, Model: Identifiable, View>(
    model: Model, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, Model.ID: Sendable, View: UITableViewHeaderFooterView {
    TableHeader(model.id, model: model, view: viewType, configure: configure)
}

/// 创建页脚。首个参数指定稳定业务 ID，省略时由分区、角色和视图类型确定身份。
/// 改变 ID 会替换页脚。同一页脚的内容变化使用 `.refresh(id:)`。
@MainActor public func TableFooter<SectionID, ID, View>(
    _ id: ID = DefaultSupplementaryID.inferred,
    view viewType: View.Type,
    configure: @escaping @MainActor (View, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
    where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView
{
    tableSupplementary(.footer, id: id, view: viewType, configure: configure)
}

/// 指定稳定业务 ID，并将模型传给页脚配置闭包。
@MainActor public func TableFooter<SectionID, ID, Model, View>(
    _ id: ID, model: Model, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableFooter(id, view: viewType) { view, context in
        configure(view, model, context)
    }
}

/// 通过键路径从模型读取页脚的稳定 ID。
@MainActor public func TableFooter<SectionID, ID, Model, View>(
    model: Model, id: KeyPath<Model, ID>, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableFooter(model[keyPath: id], model: model, view: viewType, configure: configure)
}

/// 通过闭包从模型提取页脚的稳定 ID。
@MainActor public func TableFooter<SectionID, ID, Model, View>(
    model: Model, id: (Model) -> ID, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UITableViewHeaderFooterView {
    TableFooter(id(model), model: model, view: viewType, configure: configure)
}

/// 使用 Identifiable 模型的 id 作为页脚的稳定 ID。
@MainActor public func TableFooter<SectionID, Model: Identifiable, View>(
    model: Model, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, TableListContext) -> Void
) -> TableSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, Model.ID: Sendable, View: UITableViewHeaderFooterView {
    TableFooter(model.id, model: model, view: viewType, configure: configure)
}

/// 将条件、数组和可用性分支组合成 Table Section header/footer 描述。
@resultBuilder
public enum TableSectionSupplementaryBuilder<SectionID> where SectionID: Hashable & Sendable {
    /// 在所有修饰器绑定完成后，统一构建器的结果类型。
    public typealias Element = TableSectionSupplementary<SectionID, UITableViewHeaderFooterView>

    public static func buildExpression<View>(_ expression: TableSectionSupplementary<SectionID, View>) -> [Element] {
        [expression.eraseViewType()]
    }

    public static func buildExpression<View>(_ expression: TableSectionSupplementary<SectionID, View>?) -> [Element] {
        expression.map { [$0.eraseViewType()] } ?? []
    }

    public static func buildExpression<View>(_ expression: [TableSectionSupplementary<SectionID, View>]) -> [Element] {
        expression.map { $0.eraseViewType() }
    }

    /// 将不产生值的表达式转换为空集合。
    public static func buildExpression(_ expression: ()) -> [Element] {
        []
    }

    /// 按声明顺序合并构建块中的元素集合。
    public static func buildBlock(_ components: [Element]...) -> [Element] {
        components.flatMap { $0 }
    }

    /// 按迭代顺序合并循环各次生成的元素集合。
    public static func buildArray(_ components: [[Element]]) -> [Element] {
        components.flatMap { $0 }
    }

    /// 返回条件表达式第一个分支的构建结果。
    public static func buildEither(first component: [Element]) -> [Element] {
        component
    }

    /// 返回条件表达式第二个分支的构建结果。
    public static func buildEither(second component: [Element]) -> [Element] {
        component
    }

    /// 返回可选分支的元素；分支不存在时返回空集合。
    public static func buildOptional(_ component: [Element]?) -> [Element] {
        component ?? []
    }

    /// 传递通过系统可用性检查的分支结果。
    public static func buildLimitedAvailability(_ component: [Element]) -> [Element] {
        component
    }
}

/// 一个 UITableView section 的完整描述。
public struct TableSection<SectionID> where SectionID: Hashable & Sendable {
    /// Section 的稳定数据 ID。
    public let id: SectionID
    /// 当前分区的高度规则。
    public private(set) var layout = TableLayout()

    /// 仅当分区声明了对应内容时使用页眉、页脚高度。
    var effectiveHeaderHeight: TableHeight? {
        header != nil || headerTitle != nil ? layout.headerHeight : nil
    }

    var effectiveFooterHeight: TableHeight? {
        footer != nil || footerTitle != nil ? layout.footerHeight : nil
    }

    /// Section 当前包含的类型擦除 Row。
    public internal(set) var rows: [AnyTableRow]
    /// 按声明顺序保存分区附属视图。每个角色最多声明一次。
    public private(set) var supplementaries: [AnyTableSupplementary]
    /// 自定义页眉。系统文字标题由 headerTitle 提供。
    public var header: AnyTableSupplementary? {
        supplementaries.first { $0.kind == TableSectionSupplementaryKind.header.rawValue }
    }
    /// 自定义页脚。系统文字标题由 footerTitle 提供。
    public var footer: AnyTableSupplementary? {
        supplementaries.first { $0.kind == TableSectionSupplementaryKind.footer.rawValue }
    }
    /// section 选择模式，默认为根据 Row 选择意图自动解析。
    public var selectionMode: ListSelectionMode
    /// Section index bar 中显示的标题；`nil` 表示不贡献索引项。
    public var indexTitle: String?
    /// 使用系统文本 header 时显示的标题。
    public var headerTitle: String?
    /// 使用系统文本 footer 时显示的标题。
    public var footerTitle: String?
    /// 是否允许用户进入 UITableView 多选交互模式。
    public var allowsMultipleSelectionInteraction: Bool

    /// 创建 table section。
    ///
    /// ```swift
    /// TableSection(.messages) {
    ///     ForEach(messages, id: \.id) { message in
    ///         TableRow(model: message, cell: MessageCell.self) { cell, message, _ in
    ///             cell.configure(message)
    ///         }
    ///     }
    /// }
    /// .layout { TableLayout().rowHeight(.estimated(64)) }
    /// .supplementaries {
    ///     TableHeader(view: MessageHeaderView.self) { view, _ in
    ///         view.title = "Messages"
    ///     }
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - id: section 的稳定身份。
    ///   - rows: 按声明顺序生成条目的构建闭包。
    ///   - layout: 当前分区的完整布局。空结果使用默认高度规则。
    ///   - supplementaries: 可选的 TableHeader 和 TableFooter，顺序不限。
    @MainActor public init(
        _ id: SectionID,
        @TableRowBuilder rows: () -> [any TableRowRepresentable],
        @TableSectionLayoutBuilder layout: () -> TableLayout? = { nil },
        @TableSectionSupplementaryBuilder<SectionID> supplementaries: () -> [TableSectionSupplementaryBuilder<SectionID>.Element] = { [] }
    ) {
        self.id = id
        self.rows = rows().flatMap { $0.eraseToAnyTableRows(sectionID: id) }
        self.layout = layout() ?? TableLayout()
        self.supplementaries = supplementaries().map { $0.makeSupplementary(sectionID: id) }
        self.selectionMode = .automatic
        self.indexTitle = nil
        self.headerTitle = nil
        self.footerTitle = nil
        self.allowsMultipleSelectionInteraction = false
    }

    /// 替换分区布局。空结果恢复默认高度规则。
    public func layout(@TableSectionLayoutBuilder _ content: () -> TableLayout?) -> Self {
        var copy = self
        copy.layout = content() ?? TableLayout()
        return copy
    }

    /// 替换全部自定义页眉和页脚。空结果清除自定义视图，保留系统标题。
    @MainActor public func supplementaries(
        @TableSectionSupplementaryBuilder<SectionID> _ content: () -> [TableSectionSupplementaryBuilder<SectionID>.Element]
    ) -> Self {
        var copy = self
        copy.supplementaries = content().map { $0.makeSupplementary(sectionID: id) }
        return copy
    }

    /// 设置 section 的选择模式。
    ///
    /// - Parameter mode: 自动、单选、多选或不启用选择。
    public func selectionMode(_ mode: ListSelectionMode) -> Self {
        var copy = self
        copy.selectionMode = mode
        return copy
    }

    /// 设置 table 侧边索引标题。
    public func indexTitle(_ title: String?) -> Self {
        var copy = self
        copy.indexTitle = title
        return copy
    }

    /// 设置系统页眉标题。声明 TableHeader 时优先使用自定义视图。
    public func headerTitle(_ title: String?) -> Self {
        var copy = self
        copy.headerTitle = title
        return copy
    }

    /// 设置系统页脚标题。声明 TableFooter 时优先使用自定义视图。
    public func footerTitle(_ title: String?) -> Self {
        var copy = self
        copy.footerTitle = title
        return copy
    }

    /// 允许系统的多选手势从当前 section 开始。仅在 `.selectionMode(.multiple)` 时生效。
    public func multipleSelectionInteraction(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.allowsMultipleSelectionInteraction = enabled
        return copy
    }
}

/// 按声明顺序组合表格分区的结果构建器。
@resultBuilder
public enum TableSectionBuilder<SectionID> where SectionID: Hashable & Sendable {
    /// 将表达式转换为构建器的元素集合。
    public static func buildExpression(_ expression: TableSection<SectionID>) -> [TableSection<SectionID>] {
        [expression]
    }

    /// 按原顺序接收表达式数组。
    public static func buildExpression(_ expression: [TableSection<SectionID>]) -> [TableSection<SectionID>] {
        expression
    }

    /// 将不产生值的表达式转换为空集合。
    public static func buildExpression(_ expression: ()) -> [TableSection<SectionID>] {
        []
    }

    /// 按声明顺序合并构建块中的元素集合。
    public static func buildBlock(_ components: [TableSection<SectionID>]...) -> [TableSection<SectionID>] {
        components.flatMap { $0 }
    }

    /// 按迭代顺序合并循环各次生成的元素集合。
    public static func buildArray(_ components: [[TableSection<SectionID>]]) -> [TableSection<SectionID>] {
        components.flatMap { $0 }
    }

    /// 返回条件表达式第一个分支的构建结果。
    public static func buildEither(first component: [TableSection<SectionID>]) -> [TableSection<SectionID>] {
        component
    }

    /// 返回条件表达式第二个分支的构建结果。
    public static func buildEither(second component: [TableSection<SectionID>]) -> [TableSection<SectionID>] {
        component
    }

    /// 返回可选分支的元素；分支不存在时返回空集合。
    public static func buildOptional(_ component: [TableSection<SectionID>]?) -> [TableSection<SectionID>] {
        component ?? []
    }

    /// 传递通过系统可用性检查的分支结果。
    public static func buildLimitedAvailability(_ component: [TableSection<SectionID>]) -> [TableSection<SectionID>] {
        component
    }
}

/// 独立构建 table section 数组的 helper。
public enum TableSectionsBuilder<SectionID> where SectionID: Hashable & Sendable {
    /// 构建 section 数组。
    ///
    /// - Parameter content: 按声明顺序生成分区的构建闭包。
    /// - Returns: 构建完成的 section 数组。
    @MainActor public static func build(
        @TableSectionBuilder<SectionID> _ content: () -> [TableSection<SectionID>]
    ) -> [TableSection<SectionID>] {
        content()
    }
}
