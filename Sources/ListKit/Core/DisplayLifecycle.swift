import UIKit

/// Table 和 Collection 行与附属视图的共同展示回调。每个阶段以最后一次绑定为准。
public protocol ListDisplayLifecycle {
    associatedtype DisplayView: UIView
    associatedtype Context: ListEventContext

    /// 即将显示时传入声明的具体视图及其上下文。
    func onAppear(_ handler: @escaping @MainActor (DisplayView, Context) -> Void) -> Self
    /// 结束显示时传入同一视图和开始显示时的上下文。
    func onDisappear(_ handler: @escaping @MainActor (DisplayView, Context) -> Void) -> Self
}

public extension ListDisplayLifecycle {
    /// 只需要上下文时，可直接复用接收 any ListEventContext 的处理函数。
    func onAppear(_ handler: @escaping @MainActor (Context) -> Void) -> Self {
        onAppear { _, context in handler(context) }
    }

    /// 使用开始显示时的业务位置和展示身份。
    func onDisappear(_ handler: @escaping @MainActor (Context) -> Void) -> Self {
        onDisappear { _, context in handler(context) }
    }
}

/// 仅在 UIKit 交接处擦除视图类型，保留声明时的强类型回调。
func eraseViewHandler<View: UIView, Base: UIView, Context>(
    _ handler: (@MainActor (View, Context) -> Void)?
) -> (@MainActor (Base, Context) -> Void)? {
    guard let handler else { return nil }
    return { view, context in
        guard let view = view as? View else { return }
        handler(view, context)
    }
}

/// 按实际视图配对展示事件。不要从新快照反查旧视图的描述或业务位置。
@MainActor
final class ListDisplayTracker<View: UIView, Context: ListEventContext> {
    private struct Display {
        weak var view: View?
        let kind: String?
        let context: Context
        let onDisappear: (@MainActor (View, Context) -> Void)?
    }

    private var displays: [ObjectIdentifier: Display] = [:]

    var visibleIdentities: Set<AnyListIdentity> {
        Set(displays.values.compactMap { $0.view == nil ? nil : $0.context.identity })
    }

    func identity(for view: View) -> AnyListIdentity? {
        guard let display = displays[ObjectIdentifier(view)], display.view === view else { return nil }
        return display.context.identity
    }

    func contains(sectionID: AnyListID, kind: String) -> Bool {
        displays.values.contains {
            $0.view != nil && $0.context.sectionID == sectionID && $0.context.identity.supplementaryKind == kind
        }
    }

    func begin(
        _ view: View, kind: String? = nil, context: Context,
        tap: (@MainActor (Context) -> Void)? = nil,
        onAppear: (@MainActor (View, Context) -> Void)?,
        onDisappear: (@MainActor (View, Context) -> Void)?
    ) {
        let key = ObjectIdentifier(view)
        if let old = displays[key], old.view === view {
            if old.kind == kind && old.context.identity == context.identity && old.context.indexPath == context.indexPath {
                if kind != nil { ListTapHandlerInstaller.install(on: view, context: context, handler: tap) }
                return
            }
            end(view, kind: old.kind)
        }
        displays[key] = Display(view: view, kind: kind, context: context, onDisappear: onDisappear)
        if kind != nil { ListTapHandlerInstaller.install(on: view, context: context, handler: tap) }
        onAppear?(view, context)
    }

    func end(_ view: View, kind: String? = nil) {
        let key = ObjectIdentifier(view)
        // 迟到的旧角色回调不能清除复用后绑定的新手势。
        if let current = displays[key], current.kind != kind { return }
        if kind != nil { ListTapHandlerInstaller.install(on: view, handler: nil) }
        guard let display = displays.removeValue(forKey: key), display.view === view else { return }
        display.onDisappear?(view, display.context)
    }
}
