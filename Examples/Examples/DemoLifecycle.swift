import ListKit
import UIKit

/// 只根据 ListKit 的展示回调计数，不从滚动位置或视图配置推断。
enum DemoDisplayEvent: ListEvent {
    case appear, disappear

    @MainActor static func appeared(_ context: any ListEventContext) {
        context.send(Self.appear)
    }

    @MainActor static func disappeared(_ context: any ListEventContext) {
        context.send(Self.disappear)
    }
}

struct DemoLifecycleCounts {
    struct Counts {
        private(set) var appearances = 0
        private(set) var disappearances = 0
        var text: String { "\(appearances)/\(disappearances)" }

        mutating func record(_ event: DemoDisplayEvent) {
            switch event {
            case .appear: appearances += 1
            case .disappear: disappearances += 1
            }
        }
    }

    private(set) var header = Counts()
    private(set) var footer = Counts()
    private(set) var firstRow = Counts()
    private(set) var firstBadge = Counts()

    mutating func record(_ event: DemoDisplayEvent, role: ListSupplementaryRole?, item: Int) {
        switch role {
        case .header: header.record(event)
        case .footer: footer.record(event)
        case nil where item == 0: firstRow.record(event)
        case .custom(kind: LayoutLabElementKind.badge) where item == 0:
            firstBadge.record(event)
        default: break
        }
    }

    func text(includeBadge: Bool = false) -> String {
        var totals = ["Header \(header.text)", "Footer \(footer.text)", "Row #1 \(firstRow.text)"]
        if includeBadge { totals.append("Badge #1 \(firstBadge.text)") }
        return totals.joined(separator: "   ")
    }
}

final class DemoLifecycleLabel: UILabel {
    init(identifier: String) {
        super.init(frame: .zero)
        accessibilityIdentifier = identifier
        font = .preferredFont(forTextStyle: .footnote)
        adjustsFontForContentSizeCategory = true
        numberOfLines = 0
        textColor = .secondaryLabel
    }

    func show(_ counts: DemoLifecycleCounts, includeBadge: Bool = false) {
        let summary = "Appear / Disappear\n" + counts.text(includeBadge: includeBadge)
        if text != summary { text = summary }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
