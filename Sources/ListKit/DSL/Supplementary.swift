import UIKit

// MARK: - Supplementary Model

/// 附属视图内容的类型擦除描述，几何信息由分区布局保存。
public struct AnySupplementary {
    /// 包含 Section、supplementary ID、view 类型和展示变体的稳定 identity。
    public internal(set) var identity: AnyListIdentity
    /// 关联内容与几何的业务 kind；自适应多 line Grid 可映射为多个实际 UIKit elementKind。
    public let kind: String
    /// identity 保持不变时使用的 supplementary 刷新规则。
    public internal(set) var refreshRule: ListRefreshRule
    /// 可见内容原地重配时使用的过渡。
    public internal(set) var contentTransition: ListContentTransition = .identity

    let register: @MainActor (UICollectionView, String) -> Void
    let viewProvider: @MainActor (UICollectionView, String, IndexPath, ListContext) -> UICollectionReusableView
    let supportsElementKindMapping: Bool
    let configureVisibleView: (@MainActor (UICollectionReusableView, ListContext) -> Void)?
    var tapHandler: (@MainActor (ListContext) -> Void)?
    var displayHandler: (@MainActor (UICollectionReusableView, ListContext) -> Void)?
    var endDisplayHandler: (@MainActor (UICollectionReusableView, ListContext) -> Void)?
}

/// 通过业务元素种类与布局关联的分区附属视图内容。
public struct ListSectionSupplementary<SectionID, View>: ListRefreshConfigurable, ListDisplayLifecycle
where SectionID: Hashable & Sendable, View: UICollectionReusableView {
    /// 关联内容与几何的业务 kind；自适应多 line Grid 可映射为多个实际 UIKit elementKind。
    public let kind: String
    public private(set) var refreshRule = ListRefreshRule()
    private let makeSupplementaryProvider: @MainActor (SectionID) -> AnySupplementary

    init(
        kind: String,
        makeSupplementary: @escaping @MainActor (SectionID) -> AnySupplementary
    ) {
        self.kind = kind
        self.makeSupplementaryProvider = makeSupplementary
    }
    @MainActor func makeSupplementary(sectionID: SectionID) -> AnySupplementary {
        var element = makeSupplementaryProvider(sectionID)
        element.refreshRule = refreshRule
        return element
    }

    /// 将不同视图类型的声明放进同一个数组时，保留已绑定的具体视图回调。
    public func eraseViewType() -> ListSectionSupplementary<SectionID, UICollectionReusableView> {
        ListSectionSupplementary<SectionID, UICollectionReusableView>(
            kind: kind, makeSupplementary: makeSupplementaryProvider
        ).refresh(refreshRule)
    }

    /// 设置 supplementary 的完整刷新规则。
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
    public func onTapGesture(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        mapSupplementary { $0.tapHandler = handler }
    }

    /// 在 UIKit 即将展示视图时调用。
    public func onAppear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        mapSupplementary { $0.displayHandler = eraseViewHandler(handler) }
    }

    /// 在 UIKit 结束展示视图时调用。
    public func onDisappear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        mapSupplementary { $0.endDisplayHandler = eraseViewHandler(handler) }
    }

    private func mapSupplementary(
        _ update: @escaping @MainActor (inout AnySupplementary) -> Void
    ) -> Self {
        let provider = makeSupplementaryProvider
        return Self(kind: kind) { sectionID in
            var element = provider(sectionID)
            update(&element)
            return element
        }.refresh(refreshRule)
    }
}

/// 使用指定视图类型和业务身份创建分区附属视图。
///
/// `kind` 须非空且在分区内唯一，用于关联内容与几何；多行自适应网格可映射为不同的 UIKit 地址。
/// 默认由分区、业务 kind 和视图类型确定身份；显式改变 id 可替换同一种类的内容。
///
/// - Parameters:
///   - id: 可省略的稳定业务标识。更新同一份内容时使用 .refresh(id:)。
///   - kind: 与布局几何声明对应的业务元素种类。
///   - viewType: 自动注册和出队的附属视图类型。
///   - configure: 在主执行器上配置视图的闭包。
/// - Returns: 可放入分区附属视图构建器的内容声明。
@MainActor public func SectionSupplementary<SectionID, ID, View>(
    _ id: ID = DefaultSupplementaryID.inferred, kind: String, view viewType: View.Type,
    configure: @escaping @MainActor (View, ListContext) -> Void
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    SectionSupplementary(Supplementary(id, kind: kind, view: viewType, configure: configure))
}

/// 指定稳定业务 ID，并将模型传给附属视图配置闭包。
@MainActor public func SectionSupplementary<SectionID, ID, Model, View>(
    _ id: ID, model: Model, kind: String, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, ListContext) -> Void
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    SectionSupplementary(id, kind: kind, view: viewType) { view, context in
        configure(view, model, context)
    }
}

/// 通过键路径从模型读取附属视图的稳定 ID。
@MainActor public func SectionSupplementary<SectionID, ID, Model, View>(
    model: Model, id: KeyPath<Model, ID>, kind: String, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, ListContext) -> Void
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    SectionSupplementary(model[keyPath: id], model: model, kind: kind, view: viewType, configure: configure)
}

/// 通过闭包从模型提取附属视图的稳定 ID。
@MainActor public func SectionSupplementary<SectionID, ID, Model, View>(
    model: Model, id: (Model) -> ID, kind: String, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, ListContext) -> Void
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    SectionSupplementary(id(model), model: model, kind: kind, view: viewType, configure: configure)
}

/// 使用 Identifiable 模型的 id 作为附属视图的稳定 ID。
@MainActor public func SectionSupplementary<SectionID, Model: Identifiable, View>(
    model: Model, kind: String, view viewType: View.Type,
    configure: @escaping @MainActor (View, Model, ListContext) -> Void
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, Model.ID: Sendable, View: UICollectionReusableView {
    SectionSupplementary(model.id, model: model, kind: kind, view: viewType, configure: configure)
}

/// 将已有的附属视图描述关联到所在分区。
///
/// - Parameter supplementary: 包含内容提供者、刷新规则与事件的附属视图描述。
/// - Returns: 保留原元素种类与配置的分区附属视图声明。
@MainActor public func SectionSupplementary<SectionID, ID, View>(
    _ supplementary: Supplementary<ID, View>
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    ListSectionSupplementary(kind: supplementary.kind) {
        supplementary.eraseToAnySupplementary(sectionID: $0)
    }.refresh(supplementary.refreshRule)
}

/// 将已有的附属视图描述关联到所在分区。
///
/// - Parameter supplementary: 包含内容提供者、刷新规则与事件的附属视图描述。
/// - Returns: 保留原元素种类与配置的分区附属视图声明。
@MainActor public func SectionSupplementary<SectionID, ID, View>(
    _ supplementary: ProviderSupplementary<ID, View>
) -> ListSectionSupplementary<SectionID, View>
where SectionID: Hashable & Sendable, ID: Hashable & Sendable, View: UICollectionReusableView {
    ListSectionSupplementary(kind: supplementary.kind) {
        supplementary.eraseToAnySupplementary(sectionID: $0)
    }.refresh(supplementary.refreshRule)
}

/// 自定义 supplementary 的描述模型。
///
/// - Note: 常规声明使用 SectionSupplementary；此值可独立组合刷新与事件后放入 supplementary builder。
public struct Supplementary<ID, View>: ListRefreshConfigurable, ListDisplayLifecycle
where ID: Hashable & Sendable, View: UICollectionReusableView {
    private let id: ID
    private var viewVariant: AnyListID?
    private var viewContentTransition: ListContentTransition = .identity
    let kind: String
    private let viewType: View.Type
    private let configure: @MainActor (View, ListContext) -> Void
    public private(set) var refreshRule = ListRefreshRule()
    private var tapHandler: (@MainActor (ListContext) -> Void)?
    private var displayHandler: (@MainActor (View, ListContext) -> Void)?
    private var endDisplayHandler: (@MainActor (View, ListContext) -> Void)?

    /// 创建 supplementary 描述。
    ///
    /// - Parameters:
    ///   - id: 可省略的稳定业务标识，改变显式标识会替换内容。
    ///   - kind: 与布局绑定的业务元素种类。
    ///   - viewType: reusable view 类型。
    ///   - configure: 配置 reusable view 的闭包。
    public init(
        _ id: ID = DefaultSupplementaryID.inferred,
        kind: String,
        view viewType: View.Type,
        configure: @escaping @MainActor (View, ListContext) -> Void
    ) {
        self.id = id
        self.kind = kind
        self.viewType = viewType
        self.configure = configure
    }

    /// 指定稳定业务 ID，并将模型传给附属视图配置闭包。
    @MainActor public init<Model>(
        _ id: ID, model: Model, kind: String, view viewType: View.Type,
        configure: @escaping @MainActor (View, Model, ListContext) -> Void
    ) {
        self.init(id, kind: kind, view: viewType) { view, context in
            configure(view, model, context)
        }
    }

    /// 通过键路径从模型读取附属视图的稳定 ID。
    @MainActor public init<Model>(
        model: Model, id: KeyPath<Model, ID>, kind: String, view viewType: View.Type,
        configure: @escaping @MainActor (View, Model, ListContext) -> Void
    ) {
        self.init(model[keyPath: id], model: model, kind: kind, view: viewType, configure: configure)
    }

    /// 通过闭包从模型提取附属视图的稳定 ID。
    @MainActor public init<Model>(
        model: Model, id: (Model) -> ID, kind: String, view viewType: View.Type,
        configure: @escaping @MainActor (View, Model, ListContext) -> Void
    ) {
        self.init(id(model), model: model, kind: kind, view: viewType, configure: configure)
    }

    /// 使用 Identifiable 模型的 id 作为附属视图的稳定 ID。
    @MainActor public init<Model: Identifiable>(
        model: Model, kind: String, view viewType: View.Type,
        configure: @escaping @MainActor (View, Model, ListContext) -> Void
    ) where ID == Model.ID {
        self.init(model.id, model: model, kind: kind, view: viewType, configure: configure)
    }

    /// 区分同一业务 ID 下的展示变体。
    public func variant<Variant: Hashable & Sendable>(_ variant: Variant) -> Self {
        var copy = self
        copy.viewVariant = AnyListID(variant)
        return copy
    }

    /// 设置可见内容重配时的过渡。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        var copy = self
        copy.viewContentTransition = transition
        return copy
    }

    /// 设置 supplementary 的完整刷新规则。
    public func refresh(_ rule: ListRefreshRule) -> Self {
        var copy = self
        copy.refreshRule = rule
        return copy
    }

    /// 响应附属视图的单击，不改变 Row 的选中状态。
    public func onTapGesture(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.tapHandler = handler
        return copy
    }

    /// 绑定展示事件。
    ///
    /// - Parameter handler: supplementary 即将展示时调用的闭包。
    /// - Returns: 绑定展示事件后的 supplementary。
    /// - Note: 由 UIKit willDisplay 触发，可能随复用多次调用；测量视图不触发。
    public func onAppear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        var copy = self
        copy.displayHandler = handler
        return copy
    }

    /// 绑定结束展示事件。
    ///
    /// - Parameter handler: supplementary 结束展示时调用的闭包。
    /// - Returns: 绑定结束展示事件后的 supplementary。
    /// - Note: 由 UIKit didEndDisplaying 触发，可能随复用多次调用。
    public func onDisappear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        var copy = self
        copy.endDisplayHandler = handler
        return copy
    }

    @MainActor func eraseToAnySupplementary<SectionID>(sectionID: SectionID) -> AnySupplementary
    where SectionID: Hashable & Sendable {
        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: AnyListID(id),
            presentationID: ObjectIdentifier(viewType),
            variant: viewVariant,
            supplementaryKind: kind
        )
        return AnySupplementary(
            identity: identity,
            kind: kind,
            refreshRule: refreshRule,
            contentTransition: viewContentTransition,
            register: { collectionView, elementKind in
                collectionView.lk.register(viewType, ofKind: elementKind)
            },
            viewProvider: { collectionView, elementKind, indexPath, context in
                let view = collectionView.lk.dequeue(viewType, ofKind: elementKind, for: indexPath)
                configure(view, context)
                return view
            },
            supportsElementKindMapping: true,
            configureVisibleView: { view, context in
                guard let typedView = view as? View else { return }
                configure(typedView, context)
            },
            tapHandler: tapHandler,
            displayHandler: eraseViewHandler(displayHandler),
            endDisplayHandler: eraseViewHandler(endDisplayHandler)
        )
    }
}

/// 由调用方控制注册和出队的附属视图描述。
///
/// 可用 configureVisibleView 原地更新已有视图。重配不会重新执行提供者。
/// 如需重新出队视图，使用 .reload 重载所属分区。
public struct ProviderSupplementary<ID, View>: ListRefreshConfigurable, ListDisplayLifecycle
where ID: Hashable & Sendable, View: UICollectionReusableView {
    private let id: ID
    private var viewVariant: AnyListID?
    private var viewContentTransition: ListContentTransition = .identity
    let kind: String
    private let presentationID: ObjectIdentifier
    private let registerProvider: @MainActor (UICollectionView, String) -> Void
    private let supportsElementKindMapping: Bool
    private let viewProvider: @MainActor (UICollectionView, String, IndexPath, ListContext) -> View
    public private(set) var refreshRule = ListRefreshRule()
    private var tapHandler: (@MainActor (ListContext) -> Void)?

    private let configureVisibleView: (@MainActor (View, ListContext) -> Void)?
    private var displayHandler: (@MainActor (View, ListContext) -> Void)?
    private var endDisplayHandler: (@MainActor (View, ListContext) -> Void)?

    /// 用 view 类型作为展示 identity 的 ProviderSupplementary。
    ///
    /// - Parameters:
    ///   - id: 可省略的稳定业务标识，改变显式标识会替换内容。
    ///   - kind: 与布局绑定的业务元素种类。
    ///   - viewType: 用于 presentation identity 和默认注册的 reusable view 类型。
    ///   - register: 可选的自定义注册闭包。
    ///   - viewProvider: 创建或 dequeue reusable view 的闭包。
    ///   - configureVisibleView: 原地更新可见视图的闭包，省略时跳过原地更新。
    /// - Important: 此重载不支持内部元素种类映射；需要映射时使用接收实际元素种类的重载。
    ///   提供者须使用传入的索引路径出队视图。
    public init(
        _ id: ID = DefaultSupplementaryID.inferred,
        kind: String,
        view viewType: View.Type,
        register: (@MainActor (UICollectionView) -> Void)? = nil,
        viewProvider:
            @escaping @MainActor (UICollectionView, IndexPath, ListContext) -> View,
        configureVisibleView: (@MainActor (View, ListContext) -> Void)? = nil
    ) {
        self.id = id
        self.configureVisibleView = configureVisibleView
        self.kind = kind
        self.presentationID = ObjectIdentifier(viewType)
        self.registerProvider = { collectionView, _ in
            if let register { register(collectionView) }
            else { collectionView.lk.register(viewType, ofKind: kind) }
        }
        self.viewProvider = { collectionView, _, indexPath, context in
            viewProvider(collectionView, indexPath, context)
        }
        self.supportsElementKindMapping = false
    }

    /// 完全自定义 presentation identity 的 ProviderSupplementary。
    ///
    /// - Parameters:
    ///   - id: 可省略的稳定业务标识，改变显式标识会替换内容。
    ///   - kind: 与布局绑定的业务元素种类。
    ///   - presentationID: 自定义展示身份。
    ///   - register: 注册 reusable view 的闭包。
    ///   - viewProvider: 创建或 dequeue reusable view 的闭包。
    ///   - configureVisibleView: 原地更新可见视图的闭包，省略时跳过原地更新。
    /// - Important: 此重载不支持内部元素种类映射；需要映射时使用接收实际元素种类的重载。
    public init(
        _ id: ID = DefaultSupplementaryID.inferred,
        kind: String,
        presentationID: ObjectIdentifier,
        register: @escaping @MainActor (UICollectionView) -> Void,
        viewProvider:
            @escaping @MainActor (UICollectionView, IndexPath, ListContext) -> View,
        configureVisibleView: (@MainActor (View, ListContext) -> Void)? = nil
    ) {
        self.id = id
        self.configureVisibleView = configureVisibleView
        self.kind = kind
        self.presentationID = presentationID
        self.registerProvider = { collectionView, _ in register(collectionView) }
        self.viewProvider = { collectionView, _, indexPath, context in
            viewProvider(collectionView, indexPath, context)
        }
        self.supportsElementKindMapping = false
    }

    /// 支持布局内部 kind 映射的 provider。elementKind 与 indexPath 是本次 UIKit 请求，必须原样用于 dequeue。
    /// context.indexPath 则是所属业务 item 的位置；不能用它替代 supplementary 的 dequeue indexPath。
    public init(
        _ id: ID = DefaultSupplementaryID.inferred, kind: String, view viewType: View.Type,
        register: (@MainActor (UICollectionView, String) -> Void)? = nil,
        viewProvider: @escaping @MainActor (UICollectionView, String, IndexPath, ListContext) -> View,
        configureVisibleView: (@MainActor (View, ListContext) -> Void)? = nil
    ) {
        self.id = id
        self.configureVisibleView = configureVisibleView
        self.kind = kind
        self.presentationID = ObjectIdentifier(viewType)
        self.registerProvider = register ?? { collectionView, elementKind in
            collectionView.lk.register(viewType, ofKind: elementKind)
        }
        self.viewProvider = viewProvider
        self.supportsElementKindMapping = true
    }

    /// 自定义展示身份的映射 provider；注册和 dequeue 都必须使用传入的实际 elementKind。
    public init(
        _ id: ID = DefaultSupplementaryID.inferred, kind: String, presentationID: ObjectIdentifier,
        register: @escaping @MainActor (UICollectionView, String) -> Void,
        viewProvider: @escaping @MainActor (UICollectionView, String, IndexPath, ListContext) -> View,
        configureVisibleView: (@MainActor (View, ListContext) -> Void)? = nil
    ) {
        self.id = id
        self.configureVisibleView = configureVisibleView
        self.kind = kind
        self.presentationID = presentationID
        self.registerProvider = register
        self.viewProvider = viewProvider
        self.supportsElementKindMapping = true
    }

    /// 区分同一业务 ID 下的展示变体。
    public func variant<Variant: Hashable & Sendable>(_ variant: Variant) -> Self {
        var copy = self
        copy.viewVariant = AnyListID(variant)
        return copy
    }

    /// 设置可见内容重配时的过渡。
    public func contentTransition(_ transition: ListContentTransition) -> Self {
        var copy = self
        copy.viewContentTransition = transition
        return copy
    }

    /// 设置附属视图的刷新规则；可见重配动作不会再次调用此类型的提供者。
    public func refresh(_ rule: ListRefreshRule) -> Self {
        var copy = self
        copy.refreshRule = rule
        return copy
    }

    /// 响应附属视图的单击，不改变 Row 的选中状态。
    public func onTapGesture(_ handler: @escaping @MainActor (ListContext) -> Void) -> Self {
        var copy = self
        copy.tapHandler = handler
        return copy
    }

    /// 在 UIKit 即将展示视图时调用。
    public func onAppear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        var copy = self
        copy.displayHandler = handler
        return copy
    }

    /// 在 UIKit 结束展示视图时调用。
    public func onDisappear(_ handler: @escaping @MainActor (View, ListContext) -> Void) -> Self {
        var copy = self
        copy.endDisplayHandler = handler
        return copy
    }

    @MainActor func eraseToAnySupplementary<SectionID>(sectionID: SectionID) -> AnySupplementary
    where SectionID: Hashable & Sendable {
        let identity = AnyListIdentity(
            sectionID: AnyListID(sectionID),
            rowID: AnyListID(id),
            presentationID: presentationID,
            variant: viewVariant,
            supplementaryKind: kind
        )

        return AnySupplementary(
            identity: identity,
            kind: kind,
            refreshRule: refreshRule,
            contentTransition: viewContentTransition,
            register: registerProvider,
            viewProvider: viewProvider,
            supportsElementKindMapping: supportsElementKindMapping,
            configureVisibleView: eraseViewHandler(configureVisibleView),
            tapHandler: tapHandler,
            displayHandler: eraseViewHandler(displayHandler),
            endDisplayHandler: eraseViewHandler(endDisplayHandler)
        )
    }
}

// MARK: - Tap Handler Installer

/// 仅管理 ListKit 自己的手势，视图重用或回调变化时直接更新处理器。
@MainActor
final class ListTapGestureRecognizer: UITapGestureRecognizer {
    var handler: (@MainActor () -> Void)?

    @objc func invoke() {
        handler?()
    }
}

@MainActor
enum ListTapHandlerInstaller {
    static func install(
        on view: UIView,
        handler: (@MainActor () -> Void)?
    ) {
        if handler != nil { view.isUserInteractionEnabled = true }
        if let tap = view.gestureRecognizers?.first(where: { $0 is ListTapGestureRecognizer }) as? ListTapGestureRecognizer {
            tap.handler = handler
            if handler == nil {
                view.removeGestureRecognizer(tap)
            }
            return
        }
        guard let handler else { return }
        let tap = ListTapGestureRecognizer()
        tap.handler = handler
        tap.cancelsTouchesInView = false
        tap.addTarget(tap, action: #selector(ListTapGestureRecognizer.invoke))
        view.addGestureRecognizer(tap)
    }

    static func install<Context>(
        on view: UIView,
        context: Context,
        handler: (@MainActor (Context) -> Void)?
    ) {
        guard let handler else {
            install(on: view, handler: nil)
            return
        }
        install(on: view) {
            handler(context)
        }
    }
}
