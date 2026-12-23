import UIKit

/// 容器变化时，重新计算绝对尺寸轨道，以及根据环境选择的完整布局。
final class ListCollectionLayout: UICollectionViewCompositionalLayout {
    private let listSectionProvider: UICollectionViewCompositionalLayoutSectionProvider
    var directionSource: ListLayoutDirectionSource?
    let verticalIndicatorInsets: CollectionVerticalIndicatorInsets
    private var decorationClasses: [String: AnyClass] = [:]
    private var decorationNibs: [String: UINib] = [:]

    init(listSectionProvider: @escaping UICollectionViewCompositionalLayoutSectionProvider,
         configuration: UICollectionViewCompositionalLayoutConfiguration,
         verticalIndicatorInsets: CollectionVerticalIndicatorInsets) {
        self.listSectionProvider = listSectionProvider
        self.verticalIndicatorInsets = verticalIndicatorInsets
        super.init(sectionProvider: listSectionProvider, configuration: configuration)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func register(_ viewClass: AnyClass?, forDecorationViewOfKind elementKind: String) {
        decorationClasses[elementKind] = viewClass
        decorationNibs.removeValue(forKey: elementKind)
        super.register(viewClass, forDecorationViewOfKind: elementKind)
    }

    override func register(_ nib: UINib?, forDecorationViewOfKind elementKind: String) {
        decorationNibs[elementKind] = nib
        decorationClasses.removeValue(forKey: elementKind)
        super.register(nib, forDecorationViewOfKind: elementKind)
    }

    /// UIKit 会缓存镜像坐标面，单纯 invalidate 不能保证 RTL → LTR 恢复。
    /// 保留 provider、当前 configuration 和 decoration 注册，仅重建布局对象。
    func rebuildingForLayoutDirection() -> ListCollectionLayout {
        let result = ListCollectionLayout(
            listSectionProvider: listSectionProvider, configuration: configuration,
            verticalIndicatorInsets: verticalIndicatorInsets)
        result.directionSource = directionSource
        directionSource?.layout = result
        for entry in decorationClasses { result.register(entry.value, forDecorationViewOfKind: entry.key) }
        for (kind, nib) in decorationNibs { result.register(nib, forDecorationViewOfKind: kind) }
        return result
    }

    // 滚动轴边距可由吸顶容器根据 contentSize 同步写入。用它重建分区会重置自适应行的
    // 测量结果，导致 contentSize 与边距反复变化。仅交叉轴边距参与轨道尺寸比较。
    private func crossAxisInsets(_ insets: UIEdgeInsets) -> UIEdgeInsets {
        if configuration.scrollDirection == .horizontal {
            return UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        }
        return UIEdgeInsets(top: 0, left: insets.left, bottom: 0, right: insets.right)
    }

    private weak var observedCollection: UICollectionView?
    private var insetObservation: NSKeyValueObservation?
    private var adjustedInsetObservation: NSKeyValueObservation?

    private func observeInsets(of collection: UICollectionView) {
        guard observedCollection !== collection else { return }
        observedCollection = collection
        // UIKit 不一定会因边距变化调用 prepare()。两种通知与 prepare() 共用同一份快照。
        let onChange: @Sendable (UICollectionView, NSKeyValueObservedChange<UIEdgeInsets>) -> Void = {
            [weak self] collection, _ in
            MainActor.assumeIsolated {
                guard let self, self.collectionView === collection else { return }
                let insets = self.crossAxisInsets(collection.adjustedContentInset)
                guard self.previousCrossAxisInsets != insets else { return }
                self.previousCrossAxisInsets = insets
                self.invalidateLayout()
            }
        }
        insetObservation = collection.observe(\.contentInset, changeHandler: onChange)
        adjustedInsetObservation = collection.observe(\.adjustedContentInset, changeHandler: onChange)
    }

    /// 上次准备布局时的容器尺寸；为空表示尚未建立环境快照。
    private var previousSize: CGSize?
    /// 上次用于布局的交叉轴边距。
    private var previousCrossAxisInsets: UIEdgeInsets?
    /// 上次准备布局时的安全区边距，独立于内容边距参与变化检测。
    private var previousSafeArea: UIEdgeInsets?
    /// 上次准备布局时实际生效的界面布局方向。
    private var previousDirection: UIUserInterfaceLayoutDirection?
    /// 上次准备布局时的特征集合，用于检测尺寸类别、文字大小等环境变化。
    private var previousTraits: UITraitCollection?
    /// 上次准备布局时配置的主滚动方向。
    private var previousScrollDirection: UICollectionView.ScrollDirection?

    /// 更新环境快照；已有快照且环境变化时，使布局失效后交由 UIKit 准备布局。
    override func prepare() {
        if let collectionView {
            observeInsets(of: collectionView)
            let insets = crossAxisInsets(collectionView.adjustedContentInset)
            // 首次准备仅建立快照，后续才比较环境，避免首次布局时额外触发失效。
            let changed = previousSize != nil && (
                previousSize != collectionView.bounds.size
                || previousCrossAxisInsets != insets
                || previousSafeArea != collectionView.safeAreaInsets
                || previousDirection != collectionView.effectiveUserInterfaceLayoutDirection
                || previousTraits != collectionView.traitCollection
                || previousScrollDirection != configuration.scrollDirection)
            // 在触发布局失效前保存当前环境，避免重复检测到同一次变化。
            previousSize = collectionView.bounds.size
            previousCrossAxisInsets = insets
            previousSafeArea = collectionView.safeAreaInsets
            previousDirection = collectionView.effectiveUserInterfaceLayoutDirection
            previousTraits = collectionView.traitCollection
            previousScrollDirection = configuration.scrollDirection
            if changed { invalidateLayout() }
        }
        super.prepare()
        updateVerticalIndicatorInsets()
    }

    func updateVerticalIndicatorInsets() {
        guard let collectionView, collectionView.collectionViewLayout === self else { return }
        verticalIndicatorInsets.update(in: collectionView, direction: configuration.scrollDirection)
    }

    override func prepareForTransition(to newLayout: UICollectionViewLayout) {
        if let collectionView, (newLayout as? ListCollectionLayout)?.verticalIndicatorInsets !== verticalIndicatorInsets {
            verticalIndicatorInsets.restore(in: collectionView)
        }
        super.prepareForTransition(to: newLayout)
    }

    /// 容器尺寸变化时要求重新布局；其他边界变化沿用父类的失效判断。
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
        || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }
}

/// 布局提供者持有此对象，通过弱引用访问布局以避免循环引用；解析时读取当前 UIKit 布局配置。
@MainActor
final class ListLayoutDirectionSource {
    /// 弱引用实际布局，供解析时读取最新滚动方向，避免与布局提供者形成循环引用。
    weak var layout: UICollectionViewCompositionalLayout?
    /// 尚未关联布局或布局已释放时使用的初始滚动方向。
    let initial: ListAxis
    /// 保存回退方向，实际布局可在创建后再关联。
    init(initial: ListAxis) { self.initial = initial }
    /// 优先读取当前 UIKit 布局配置中的滚动方向，布局不可用时返回初始值。
    var current: ListAxis {
        guard let layout else { return initial }
        return layout.configuration.scrollDirection == .horizontal ? .horizontal : .vertical
    }
}
