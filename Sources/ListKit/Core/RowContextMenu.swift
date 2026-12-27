import UIKit

/// 菜单创建时捕获的行描述及原始位置，跨 snapshot 保留同一组业务闭包。
struct ListMenuTarget<Row> {
    let row: Row
    let indexPath: IndexPath
}

/// 主线程拥有的菜单会话；弱持有配置以允许回收未展示的交互。
@MainActor
final class ListMenuSession<Row> {
    weak var configuration: UIContextMenuConfiguration?
    let token = UUID()
    let targets: [ListMenuTarget<Row>]

    init(configuration: UIContextMenuConfiguration, targets: [ListMenuTarget<Row>]) {
        self.configuration = configuration
        self.targets = targets
    }
}

/// 以配置对象区分并存的菜单，保留菜单创建时的回调直到动画结束。
@MainActor
final class ListMenuSessions<Row> {
    private var sessions: [ObjectIdentifier: ListMenuSession<Row>] = [:]

    /// 清扫创建后未展示、且已由 UIKit 释放配置的会话。
    func prune() {
        sessions = sessions.filter { $0.value.configuration != nil }
    }

    /// 以配置对象身份关联捕获的 Row，不读取或修改业务 identifier。
    func register(
        _ configuration: UIContextMenuConfiguration?, targets: [ListMenuTarget<Row>]
    ) {
        guard let configuration else { return }
        sessions[ObjectIdentifier(configuration)] = ListMenuSession(
            configuration: configuration, targets: targets
        )
    }

    /// 校验弱引用以拒绝已释放对象地址复用产生的错误匹配。
    func session(for configuration: UIContextMenuConfiguration) -> ListMenuSession<Row>?
    {
        guard let session = sessions[ObjectIdentifier(configuration)],
            session.configuration === configuration
        else { return nil }
        return session
    }

    func end(
        _ session: ListMenuSession<Row>?, for configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        guard let session else { return }
        let key = ObjectIdentifier(configuration)
        let token = session.token
        // 不捕获 configuration 或 Row；旧动画 completion 不得清理重入创建的新会话。
        let cleanup: @MainActor () -> Void = { [weak self] in
            guard self?.sessions[key]?.token == token else { return }
            self?.sessions.removeValue(forKey: key)
        }
        if let animator {
            animator.addCompletion(cleanup)
        } else {
            cleanup()
        }
    }
}
