import ListKit
import UIKit

/// 布局、内容注册和代码展示共用的关联标识。
enum LayoutLabElementKind {
    static let title = "lab.title"
    static let summary = "lab.summary"
    static let badge = "lab.badge"
    static let card = "section-decoration"
}

/// 预览和代码展示共享的输入；不持有 UIKit 视图或可变 layout 对象。
struct LayoutLabConfiguration: Hashable {
    enum Scene: String, CaseIterable {
        case normal = "Normal", cards = "Cards", tags = "Tags", banner = "Banner", badges = "Measured badges"
        case lifecycle = "Lifecycle"
        case centered = "Centered", page = "2×3", mixedSections = "Mixed sections", nativeList = "Native list"
        var title: String {
            switch self {
            case .normal: "轨道与主轴尺寸"
            case .cards: "逐组停靠卡片"
            case .tags: "内容自适应标签"
            case .badges: "自适应多行／列徽标"
            case .lifecycle: "滚动观察首行与附属视图的显示和离屏"
            case .banner: "整页 Banner"
            case .centered: "居中分页"
            case .page: "两轨道 × 三行／列"
            case .mixedSections: "不同方向的多 Section"
            case .nativeList: "UIKit 原生列表"
            }
        }
    }
    enum TrackMode: String, CaseIterable {
        case list = "List", equal = "3 columns", fixed = "Fixed", adaptive = "Adaptive", mixed = "Mixed"
    }
    enum Sizing: String, CaseIterable {
        case estimated = "自适应", fixed = "固定 56", ratio = "宽高比 1", uniform = "同组统一"
        static var available: [Self] {
            if #available(iOS 17.0, *) { return allCases }
            return allCases.filter { $0 != .uniform }
        }
    }
    var scene = Scene.normal
    var trackMode = TrackMode.adaptive
    var sizing = Sizing.fixed
    var horizontal = false
    var narrow = false
    var count = 17
    var alignment = ListGridAlignment.start
    var trackSpacing: CGFloat = 10
    var lineSpacing: CGFloat = 10
    var groupSpacing: CGFloat? = nil
    var lines = 1
    var pinHeaders = true
    var limitMaximum = false
    var expanded = false

    var showsBadges: Bool { scene == .badges || scene == .lifecycle }
    var pinsHeader: Bool { scene != .lifecycle && pinHeaders }
    var outerAxis: ListAxis { horizontal ? .horizontal : .vertical }
    @MainActor var headerKind: String {
        showsBadges ? UICollectionView.elementKindSectionHeader : LayoutLabElementKind.title
    }
    @MainActor var footerKind: String {
        showsBadges ? UICollectionView.elementKindSectionFooter : LayoutLabElementKind.summary
    }
    var titleExtent: Int { horizontal ? 100 : 44 }
    var summaryExtent: Int { horizontal ? 100 : 36 }
    var sectionCount: Int { scene == .mixedSections ? 3 : 1 }
    var editsGrid: Bool { scene == .normal || scene == .mixedSections }
    var axisDescription: String {
        "外层\(horizontal ? "横向" : "纵向") · 主 Section 内容\(recipe(section: 0).orthogonal == nil ? (horizontal ? "横向" : "纵向") : (horizontal ? "纵向" : "横向"))"
    }
    mutating func cycleCount() { count = count == 17 ? 1 : count == 1 ? 0 : 17 }

    var explanation: String {
        switch scene {
        case .normal, .mixedSections:
            let unit = horizontal ? "行高" : "列宽"
            let track: String
            switch trackMode {
            case .list: track = "单轨道占满可用\(unit)"
            case .equal: track = "3 条弹性轨道平分可用空间"
            case .fixed: track = "3 条固定轨道，每条 60 pt"
            case .adaptive: track = "以 90 pt 计算自适应轨道数量"
            case .mixed: track = "固定 60 + 弹性 50…100 + 自适应 50"
            }
            return "\(track)。\(sizing == .estimated ? "默认 estimated(44)，最终尺寸由文字测量。" : sizing.rawValue + " 主轴尺寸。")"
        case .cards: return "固定 92 pt，按 viewport 计算每组容量；停靠在 group 起始边缘。"
        case .tags: return "默认 estimated(44)，根据文字测量内容主轴；增加内容可观察尺寸变化。"
        case .lifecycle: return "滚动到底再返回，观察首行、页眉、页脚和首个徽标的显示／离屏次数。"
        case .badges: return "每组 3 行／列。点按 Header、Footer 或红色徽标，查看点击次数和位置。"
        case .banner: return "单 item 填满一个 viewport group，按整页滚动。"
        case .centered: return "group 占 viewport 的 84%，滚动后居中停靠。"
        case .page: return "每组最多 6 项，fillGroup 扣除组内间距后等分；尾组保留空位。"
        case .nativeList: return "由 UIKit List 生成布局。支持默认 cell 自适应；此场景不添加网格边界或背景。"
        }
    }

    func recipe(section: Int) -> LayoutLabGridRecipe {
        if section == 1 {
            return .init(trackCount: 2, size: .fixed(72), trackSpacing: 10, lineSpacing: 10)
        }
        if section == 2 || scene == .page {
            return .init(trackCount: 2, size: .fillGroup, crossExtent: 220,
                         trackSpacing: 10, lineSpacing: 10, groupSpacing: 16,
                         grouping: .count(lines: 3, mainAxisSize: .fractionalViewport(1)), orthogonal: .groupPaging)
        }
        if scene == .normal || scene == .mixedSections || scene == .nativeList {
            let maximum: CGFloat = limitMaximum ? 112 : .infinity
            let tracks: [ListGridTrack]
            switch trackMode {
            case .list: tracks = [.init(.flexible(minimum: 1))]
            case .equal: tracks = Array(repeating: .init(.flexible(minimum: 1, maximum: maximum)), count: 3)
            case .fixed: tracks = Array(repeating: .init(.fixed(60)), count: 3)
            case .adaptive: tracks = [.init(.adaptive(minimum: 90, maximum: maximum))]
            case .mixed: tracks = [.init(.fixed(60), spacing: 6), .init(.flexible(minimum: 50, maximum: 100)),
                                  .init(.adaptive(minimum: 50, maximum: maximum))]
            }
            let size: LayoutLabGridRecipe.Size
            switch sizing {
            case .estimated: size = .estimated
            case .fixed: size = .fixed(56)
            case .ratio: size = .ratio(1)
            case .uniform: size = .uniform
            }
            return .init(tracks: tracks, size: size, trackSpacing: trackSpacing,
                         lineSpacing: lineSpacing, groupSpacing: groupSpacing,
                         grouping: .count(lines: lines), alignment: alignment)
        }
        switch scene {
        case .lifecycle: return .init(trackCount: 2, size: .fixed(112))
        case .badges: return .init(trackCount: 2, size: .estimated, crossExtent: 210,
                                  trackSpacing: 10, lineSpacing: 12, groupSpacing: 20,
                                  grouping: .count(lines: 3), orthogonal: .continuous)
        case .tags: return .init(size: .estimated, crossExtent: 112, orthogonal: .continuous)
        case .banner: return .init(size: .fillGroup, crossExtent: 112,
                                  grouping: .count(lines: 1, mainAxisSize: .fractionalViewport(1)), orthogonal: .paging)
        case .centered: return .init(size: .viewport(0.84), crossExtent: 112, groupSpacing: 12, orthogonal: .groupPagingCentered)
        default: return .init(size: .fixed(92), crossExtent: 112,
                              grouping: .fitting(mainAxisSize: .fractionalViewport(1)), orthogonal: .continuousGroupLeadingBoundary)
        }
    }

    func item(index: Int, section: Int) -> LayoutLabItem {
        let recipe = recipe(section: section)
        let axis = recipe.orthogonal == nil ? outerAxis : (horizontal ? .vertical : .horizontal)
        let measured = recipe.size.measuresContent || scene == .nativeList
        let samples = ["短文本", "按内容测量尺寸", "文字更长时，纵向换行增加高度，横向增加宽度。", "同一行／列之后继续排列内容。"]
        let text = scene == .badges ? ["短", "标签", "较长内容", "徽标", "宽度变化", "项目"][index % 6] : scene == .tags ? String(repeating: "Tag ", count: index % 4 + 1)
            : measured ? samples[index % samples.count] : "\(index + 1)"
        return .init(index: index, text: (section > 0 ? "S\(section) · " : "") + text
                     + (expanded ? " 增加内容后会重新测量单元格。较长的文字在纵向布局中换行，在横向布局中扩展宽度。" : ""), sizingAxis: measured ? axis : nil)
    }

    @MainActor var code: String {
        let axis = horizontal ? ".horizontal" : ".vertical"
        let headerKindCode = showsBadges ? "UICollectionView.elementKindSectionHeader" : "\"\(headerKind)\""
        let footerKindCode = showsBadges ? "UICollectionView.elementKindSectionFooter" : "\"\(footerKind)\""
        let eventCode = showsBadges ? """
        enum DemoDisplayEvent: ListEvent {
            case appear, disappear

            @MainActor static func appeared(_ context: any ListEventContext) {
                context.send(Self.appear)
            }

            @MainActor static func disappeared(_ context: any ListEventContext) {
                context.send(Self.disappear)
            }
        }
        adapter.onEvent(DemoDisplayEvent.self) { event, context in
            print(event, context.supplementaryRole, context.indexPath)
        }

        struct DemoSupplementaryTap: ListEvent {
            let role: ListSupplementaryRole

            @MainActor static func send(_ context: any ListEventContext) {
                guard let role = context.supplementaryRole else { return }
                context.send(Self(role: role))
            }
        }
        adapter.onEvent(DemoSupplementaryTap.self) { tap, context in
            print(tap.role, context.indexPath)
        }

        """ : ""
        var text = """
        \(eventCode)let layout = adapter.makeCompositionalLayout(
            configuration: .init(scrollDirection: \(axis))
        )
        collectionView.collectionViewLayout = layout

        // 预览容器：\(narrow ? (horizontal ? "高度 240 pt" : "宽度 240 pt") : "填充可用安全区域")，由宿主 Auto Layout 约束。
        // item 默认 estimated(44)，trackSpacing / lineSpacing 默认 0，groupSpacing 默认 nil 跟随 lineSpacing。
        // cell 需实现 self-sizing；预览中的数字是实际 bounds 尺寸。
        // Row 使用 .refresh(id: item, action: .reconfigure(layout: .invalidate)) 更新内容并重测布局。
        adapter.apply(transaction: .disabled) {
        """
        for section in 0..<sectionCount {
            let layoutCode = scene == .nativeList ? "UIKitListLayout(appearance: .insetGrouped)" : recipe(section: section).code
            text += "\n    ListSection(\(section)) {\n        // \(count) 个 Row，内容\(expanded ? "已增加" : "未增加")。"
            if showsBadges {
                text += """

                        for index in 0..<\(count) {
                            let item = configuration.item(index: index, section: \(section))
                            let row = Row(index, model: item, cell: LayoutLabCell.self) { cell, item, _ in
                                cell.configure(item)
                            }
                            .refresh(id: item, action: .reconfigure(layout: .invalidate))
                            if index == 0 {
                                row.variant("lifecycle")
                                    .onAppear(DemoDisplayEvent.appeared)
                                    .onDisappear(DemoDisplayEvent.disappeared)
                            } else {
                                row
                            }
                        }
                """
            }
            text += "\n    }\n    .layout {\n"
            text += layoutCode.split(separator: "\n", omittingEmptySubsequences: false).map { "        " + $0 }.joined(separator: "\n")
            if showsBadges {
                text += """

                        .itemSupplementaries {
                            ItemSupplementaryLayout(kind: "lab.badge",
                                size: .init(width: .absolute(24), height: .absolute(24)), itemAnchor: .topTrailing)
                                .zIndex(2)
                        }
                """
            }
            if scene != .nativeList {
                if section == 0 {
                    text += """

                            .boundarySupplementaries {
                                BoundarySupplementaryLayout(kind: \(headerKindCode),
                                    mainAxisSize: .fixed(\(titleExtent)), sizingAxis: \(axis),
                                    alignment: \(horizontal ? ".leading" : ".top"))
                                    .pinToVisibleBounds(\(pinsHeader))
                                BoundarySupplementaryLayout(kind: \(footerKindCode),
                                    mainAxisSize: .fixed(\(summaryExtent)), sizingAxis: \(axis),
                                    alignment: \(horizontal ? ".trailing" : ".bottom"))
                            }
                    """
                }
                text += "\n            .decorationItems { DecorationItemLayout(kind: \"\(LayoutLabElementKind.card)\") }"
            }
            text += "\n    }"
            if showsBadges {
                text += """

                    .supplementaries {
                        SectionSupplementary(kind: \(headerKindCode), view: LayoutLabHeader.self) { view, _ in
                            view.configure(text: "点按 Header · \(count) 项", identifier: "lab-header", isButton: true)
                        }
                        .refresh(id: \(count))
                        .onTapGesture(DemoSupplementaryTap.send)
                        .onAppear(DemoDisplayEvent.appeared)
                        .onDisappear(DemoDisplayEvent.disappeared)
                        SectionSupplementary(kind: \(footerKindCode), view: LayoutLabHeader.self) { view, _ in
                            view.configure(text: "点按 Footer", identifier: "lab-footer", isButton: true)
                        }
                        .onTapGesture(DemoSupplementaryTap.send)
                        .onAppear(DemoDisplayEvent.appeared)
                        .onDisappear(DemoDisplayEvent.disappeared)
                        SectionSupplementary(kind: "lab.badge", view: LayoutLabBadge.self) { view, context in
                            view.configure(item: context.indexPath.item)
                        }
                        .onTapGesture(DemoSupplementaryTap.send)
                        .onAppear(DemoDisplayEvent.appeared)
                        .onDisappear(DemoDisplayEvent.disappeared)
                    }
                """
            } else if section == 0 && scene != .nativeList {
                text += """

                    .supplementaries {
                        SectionSupplementary(kind: \(headerKindCode), view: LayoutLabHeader.self) { view, _ in
                            view.configure(text: "lab.title · \(count)", identifier: "lab-title")
                        }
                        .refresh(id: \(count))
                        SectionSupplementary(kind: \(footerKindCode), view: LayoutLabHeader.self) { view, _ in
                            view.configure(text: "lab.summary", identifier: "lab-summary")
                        }
                    }
                """
            }
            if scene != .nativeList {
                text += "\n    .decorations {\n        SectionDecoration(LayoutLabBackground.self, kind: \"\(LayoutLabElementKind.card)\")\n    }"
            }
            text += "\n"
        }
        return text + "}"
    }
}

struct LayoutLabItem: Hashable, Sendable {
    let index: Int
    let text: String
    let sizingAxis: ListAxis?
}

/// 一份解析后的配置同时生成真实 Grid 和可读代码，避免另写一套展示用 preset。
struct LayoutLabGridRecipe {
    enum Size {
        case estimated, fixed(CGFloat), ratio(CGFloat), uniform, fillGroup, viewport(CGFloat)
        var measuresContent: Bool { if case .estimated = self { return true }; if case .uniform = self { return true }; return false }
        var value: ListGridItemMainAxisSize {
            switch self {
            case .estimated: .estimated(44)
            case .fixed(let n): .fixed(n)
            case .ratio(let n): .aspectRatio(n)
            case .uniform:
                if #available(iOS 17.0, *) { .uniform(estimated: 44) } else { .estimated(44) }
            case .fillGroup: .fillGroup
            case .viewport(let n): .fractionalViewport(n)
            }
        }
        var code: String {
            switch self {
            case .estimated: ".estimated(44)"
            case .fixed(let n): ".fixed(\(number(n)))"
            case .ratio(let n): ".aspectRatio(\(number(n)))"
            case .uniform:
                if #available(iOS 17.0, *) { ".uniform(estimated: 44)" } else { ".estimated(44)" }
            case .fillGroup: ".fillGroup"
            case .viewport(let n): ".fractionalViewport(\(number(n)))"
            }
        }
    }
    var trackCount = 1
    var tracks: [ListGridTrack]? = nil
    var size: Size = .estimated
    var crossExtent: CGFloat? = nil
    var trackSpacing: CGFloat = 10
    var lineSpacing: CGFloat = 10
    var groupSpacing: CGFloat? = nil
    var grouping = ListGridLineGrouping.count(lines: 1)
    var orthogonal: ListOrthogonalScrollingBehavior? = nil
    var alignment = ListGridAlignment.start

    func makeGrid() -> ListSectionGridLayout {
        let grid = tracks.map { GridLayout(tracks: $0) } ?? GridLayout(tracks: trackCount)
        return grid
            .itemMainAxisSize(size.value)
            .crossAxisSize(crossExtent.map { .fixed($0) })
            .trackSpacing(trackSpacing)
            .lineSpacing(lineSpacing)
            .groupSpacing(groupSpacing)
            .lineGrouping(grouping)
            .alignment(alignment)
            .sectionInsets(.init(12))
            .orthogonalScrolling(orthogonal)
    }
    var code: String {
        let trackCode = tracks.map { "[\n" + $0.map { "    " + Self.trackCode($0) }.joined(separator: ",\n") + "\n]" } ?? "\(trackCount)"
        var result = "GridLayout(tracks: \(trackCode))\n    .itemMainAxisSize(\(size.code))"
        if let crossExtent { result += "\n    .crossAxisSize(.fixed(\(number(crossExtent))))" }
        result += "\n    .trackSpacing(\(number(trackSpacing)))\n    .lineSpacing(\(number(lineSpacing)))"
        if let groupSpacing { result += "\n    .groupSpacing(\(number(groupSpacing)))" }
        let groupingCode: String
        switch grouping {
        case .count(let lines, let size): groupingCode = ".count(lines: \(lines)" + (size.map { ", mainAxisSize: \(Self.groupSizeCode($0))" } ?? "") + ")"
        case .fitting(let size): groupingCode = ".fitting(mainAxisSize: \(Self.groupSizeCode(size)))"
        }
        result += "\n    .lineGrouping(\(groupingCode))\n    .alignment(.\(alignment))\n    .sectionInsets(.init(12))"
        if let orthogonal { result += "\n    .orthogonalScrolling(.\(orthogonal))" }
        return result
    }
    private static func groupSizeCode(_ value: ListGridGroupMainAxisSize) -> String {
        switch value { case .fixed(let n): ".fixed(\(number(n)))"; case .fractionalViewport(let n): ".fractionalViewport(\(number(n)))" }
    }
    private static func trackCode(_ track: ListGridTrack) -> String {
        let size: String
        switch track.size {
        case .fixed(let n): size = ".fixed(\(number(n)))"
        case .flexible(let minimum, let maximum): size = ".flexible(minimum: \(number(minimum)), maximum: \(number(maximum)))"
        case .adaptive(let minimum, let maximum): size = ".adaptive(minimum: \(number(minimum)), maximum: \(number(maximum)))"
        }
        return "ListGridTrack(\(size)" + (track.spacing.map { ", spacing: \(number($0))" } ?? "") + ")"
    }
}

private func number(_ value: CGFloat) -> String {
    value.isInfinite ? ".infinity" : value == value.rounded() ? String(Int(value)) : String(Double(value))
}
