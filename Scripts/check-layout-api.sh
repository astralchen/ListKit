#!/bin/bash
# iOS 15 compile contract, including intentional compile failures.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d /tmp/listkit-api.XXXXXX)
sdk_path=$(xcrun --sdk iphonesimulator --show-sdk-path)
sources=()
while IFS= read -r file; do sources+=("$file"); done < <(rg --files Sources/ListKit -g '*.swift')
xcrun swiftc -emit-module -enable-testing -swift-version 6 -module-name ListKit \
    -sdk "$sdk_path" -target arm64-apple-ios15.0-simulator \
    -module-cache-path "$check_dir/cache" -emit-module-path "$check_dir/ListKit.swiftmodule" "${sources[@]}"
check() {
    local name="$1" expected="$2" snippet="$3"
    printf 'import UIKit\nimport ListKit\n@MainActor func example() {\n%s\n}\n' "$snippet" > "$check_dir/$name.swift"
    check_source "$name" "$expected"
}
check_source() {
    local name="$1" expected="$2"
    if xcrun swiftc -typecheck -swift-version 6 -sdk "$sdk_path" -target arm64-apple-ios15.0-simulator \
        -module-cache-path "$check_dir/cache" -I "$check_dir" "$check_dir/$name.swift" > "$check_dir/$name.log" 2>&1; then
        [ "$expected" = pass ] || { echo "UNEXPECTED SUCCESS: $name"; exit 1; }
    else
        [ "$expected" = fail ] || { cat "$check_dir/$name.log"; exit 1; }
    fi
    echo "$expected: $name"
}
check refresh-version pass 'let rule = ListRefreshRule(id: 3, when: .automatic, scope: .visible)
let row = Row(1, model: (), cell: UICollectionViewCell.self) { _, _, _ in }
let _ = row.refresh(id: 3, when: .automatic, scope: .visible, action: .reload)
let _: AnyListID? = row.refresh(rule).refreshRule.id
let _: ListRefreshTrigger = row.refresh(scope: .visible).refresh(action: .reload).refresh(id: nil).refreshRule.when'
check refresh-targets pass 'let _: [ListRefreshTarget] = [.section(1), .row(2), .header(3), .footer(4), .supplementary(5, kind: "title")]'
check removed-refresh-trigger-label fail 'let _ = ListRefreshRule(trigger: .everyApply)'
check removed-refresh-element-label fail 'let _ = ListRefreshTarget.header(elementID: 3)'
check removed-refresh-id fail 'let _ = Row(1, model: (), cell: UICollectionViewCell.self) { _, _, _ in }.refreshID(3)'
check layout-direction pass 'let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
let collectionAdapter = CollectionListAdapter<Int>(collectionView: collection)
let table = UITableView()
let tableAdapter = TableListAdapter<Int>(tableView: table)
let direction: UITraitEnvironmentLayoutDirection = .rightToLeft
collectionAdapter.layoutDirection = direction
tableAdapter.layoutDirection = direction
collectionAdapter.layoutDirection = .unspecified
tableAdapter.layoutDirection = .leftToRight'
check table-layout pass 'let _ = TableSection(0) {
    TableRow(0, model: (), cell: UITableViewCell.self) { _, _, _ in }
}.layout {
    TableLayout().rowHeight(.estimated(64)).headerHeight(.automatic).footerHeight(.fixed(44))
}.supplementaries {
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }.refresh(id: 3)
    TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
}'
check section-composition-parity pass 'let layout: TableLayout? = nil
let table = TableSection(0) {} layout: { if true { layout } } supplementaries: {
    TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
}
let list = ListSection(0) {} layout: { if true { GridLayout(tracks: 2) } } supplementaries: {
    SectionSupplementary(kind: "footer", view: UICollectionReusableView.self) { _, _ in }
    SectionSupplementary(kind: "header", view: UICollectionReusableView.self) { _, _ in }
}
let _ = [table.header?.kind, table.footer?.kind, list.header?.kind, list.footer?.kind]
let _ = table.layout {}.supplementaries {}.layout
let _ = list.layout {}.supplementaries {}.layout
let _ = ListDiagnostics.validate([table])
let _ = ListDiagnostics.validate([list])'
check table-row-height-by-id pass 'enum ChatID: Hashable, Sendable { case divider, message(Int) }
let _ = TableLayout().rowHeight { id in
    id.typed(ChatID.self) == .divider ? .fixed(28) : .estimated(68)
}'
check removed-table-header fail 'let _ = TableSection(0) {}.header {
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
}'
check removed-table-footer fail 'let _ = TableSection(0) {} footer: {
    TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
}'
check removed-collection-layout-source fail 'let _ = ListSection(0) {}.layoutSource'
check table-multiple-layouts fail 'let _ = TableSection(0) {} layout: {
    TableLayout()
    TableLayout()
}'
check table-wrong-supplementary fail 'let _ = TableSection(0) {} supplementaries: {
    SectionSupplementary(kind: "badge", view: UICollectionReusableView.self) { _, _ in }
}'
check collection-wrong-supplementary fail 'let _ = ListSection(0) {} supplementaries: {
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
}'
cat > "$check_dir/public-collection-supplementaries.swift" <<'SWIFT'
import UIKit
import ListKit
@MainActor public struct ReusableElements {
    public let badge = Supplementary(kind: "badge", view: UICollectionReusableView.self) { _, _ in }
    public let provider = ProviderSupplementary(kind: "footer", view: UICollectionReusableView.self) { _, _, _ in
        UICollectionReusableView()
    }
    public func makeBadge() -> Supplementary<DefaultSupplementaryID, UICollectionReusableView> { badge }
    public func makeProvider() -> ProviderSupplementary<DefaultSupplementaryID, UICollectionReusableView> { provider }
}
SWIFT
check_source public-collection-supplementaries pass
check table-legacy-row-height fail 'let _ = TableRow(0, model: (), cell: UITableViewCell.self) { _, _, _ in }.height(.estimated(68))'
check table-legacy-height-type fail 'let _: TableRowHeight = .fixed(28)'
check table-legacy-automatic-estimate fail 'let _: TableHeight = .automatic(estimated: 64)'
check table-legacy-independent-estimate fail 'let _ = TableRow(0, model: (), cell: UITableViewCell.self) { _, _, _ in }.estimatedHeight(64)'
check table-legacy-supplementary-height fail 'let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableHeader(0, view: UITableViewHeaderFooterView.self) { _, _ in }.height(.fixed(44))'
check empty-section-builders pass 'let _ = ListSection(0) {} layout: {} supplementaries: {} decorations: {}
let _ = ListSection(0, rows: {}, layout: {}, supplementaries: {}, decorations: {})
let _ = ListSection(0) {}
    .layout {}
    .supplementaries {}
    .decorations {}
    .addingDecorations {}'
check grid-naming pass 'let columns: [ListGridTrack] = [.init(.fixed(80)), .init(.flexible()), .init(.adaptive(minimum: 60))]
let size: ListBoundaryMainAxisSize = .fixed(44)
let _ = GridLayout(tracks: columns).itemMainAxisSize(.fixed(44))
let _ = GridLayout(tracks: columns).itemMainAxisSize(.estimated(44))
let _ = BoundarySupplementaryLayout(kind: "title", mainAxisSize: size, sizingAxis: .vertical, alignment: .top)'
check grid-legacy-track fail 'let _ = GridTrack(.flexible())'
check grid-item-size pass 'let _: ListGridItemMainAxisSize = .estimated(44)'
check grid-legacy-absolute fail 'let _ = ListGridSize.absolute(44)'
check typed-layouts pass 'let _ = ListSection(0) {} layout: {
    EnvironmentLayout(layoutKey: 1) { env in
        if env.container.effectiveContentSize.width > 400 {
            GridLayout(tracks: [ListGridTrack(.adaptive(minimum: 80))]).trackSpacing(8).lineSpacing(8)
        } else { UIKitListLayout() }
    }
}
let _ = ListSection(1) {} layout: {
    if #available(iOS 17.0, *) { GridLayout(tracks: 2).itemMainAxisSize(.uniform(estimated: 60)) }
    else { GridLayout(tracks: 2).itemMainAxisSize(.estimated(60)) }
}'
check optional-layouts pass 'let grid: ListSectionGridLayout? = GridLayout(tracks: 1)
let native: ListUIKitListLayout? = UIKitListLayout()
let value: ListSectionLayout? = nil
let _ = ListSection(0) {} layout: { grid }
let _ = ListSection(0) {} layout: { native }
let _ = ListSection(0) {} layout: { value }'
check complete-layout pass 'let title = "title"
let card = "card"
let _ = ListSection(0) {} layout: {
    GridLayout(tracks: 3)
        .boundarySupplementaries {
            BoundarySupplementaryLayout(kind: title, size: .init(width: .fractionalWidth(1), height: .estimated(44)), alignment: .top).pinToVisibleBounds()
        }
        .decorationItems {
            DecorationItemLayout(kind: card)
            DecorationItemLayout(kind: "overlay").whenContentExists()
        }
        .sectionInsets(.init(12)).itemMainAxisSize(.aspectRatio(1)).trackSpacing(8).lineSpacing(8)
} supplementaries: {
    SectionSupplementary(1, kind: title, view: UICollectionReusableView.self) { _, _ in }
} decorations: {
    SectionDecoration(UICollectionReusableView.self, kind: card)
}'
check custom-layout pass 'let _ = ListSection(0) {} layout: {
    CustomLayout(layoutKey: 1, sectionInsets: .init(12)) { context in
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44))
        let item = NSCollectionLayoutItem(layoutSize: size, supplementaryItems: context.itemSupplementaries)
        let result = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [item]))
        result.contentInsets = context.sectionInsets?.directionalEdgeInsets ?? .zero
        return result
    }.decorationItems(.none)
}'
check array-builders pass 'let kinds = ["a", "b"]
let _ = GridLayout(tracks: 1).itemMainAxisSize(.estimated(44)).boundarySupplementaries {
    for kind in kinds {
        BoundarySupplementaryLayout(kind: kind, mainAxisSize: .aspectRatio(4), sizingAxis: .vertical, alignment: .top).whenContentExists()
    }
}.trackSpacing(8).lineSpacing(8)'
check optional-supplementary-content pass 'let present: ListSectionSupplementary<Int, UICollectionReusableView>? = SectionSupplementary(0, kind: "title", view: UICollectionReusableView.self) { _, _ in }
let absent: ListSectionSupplementary<Int, UICollectionReusableView>? = nil
let _ = ListSection(0) {} supplementaries: {
    present
    absent
    SectionSupplementary(1, kind: "other", view: UICollectionReusableView.self) { _, _ in }
}'
check decoration-kinds pass 'let logical = "card"
let typed = SectionDecoration(UICollectionReusableView.self, kind: logical)
let actual: String = typed.elementKind
let _ = SectionDecoration(kind: "manual", elementKind: actual)'
check removed-decoration-slot fail 'let _ = DecorationSlot("card")'
check removed-supplementary-slot fail 'let _ = SupplementarySlot("title")'
check manual-decoration-requires-element-kind fail 'let _ = SectionDecoration( kind: "manual")'
check multiple-layouts fail 'let _ = ListSection(0) {} layout: { GridLayout(tracks: 1).itemMainAxisSize(.estimated(44)); GridLayout(tracks: 2) }'
check legacy-background fail 'let _ = ListSection(0) {} background: { BackgroundDecoration(kind: "a"); BackgroundDecoration(kind: "b") }'
check legacy-id fail 'let _ = ListSection(0) {}.layout("grid")'
check direct-config fail 'let _ = ListSection(0) {}.layout(GridLayout(tracks: 2))'
check native-grid-size fail 'let _ = UIKitListLayout().itemMainAxisSize(.aspectRatio(1))'
check uniform-availability fail 'let _ = GridLayout(tracks: 2).itemMainAxisSize(.uniform(estimated: 60))'
check legacy-header fail 'let _ = ListSection(0) {} header: { Header(UICollectionReusableView.self, id: 0) { _, _ in } }'
check item-pinning fail 'let _ = ItemSupplementaryLayout(kind: "badge", size: .init(width: .absolute(10), height: .absolute(10)), itemAnchor: .top).pinToVisibleBounds()'
check content-geometry fail 'let value: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(0, kind: "title", view: UICollectionReusableView.self) { _, _ in }; let _ = value.layout(height: .absolute(44))'
echo "Logs: $check_dir"

check removed-list fail 'let _ = ListLayout()'
check removed-horizontal fail 'let _ = HorizontalLayout()'
check removed-columns fail 'let _ = GridLayout(columns: 2)'
check removed-rows fail 'let _ = GridLayout(rows: 2)'
check orthogonal-grid pass 'let _ = GridLayout(tracks: 2).itemMainAxisSize(.fillGroup)
    .crossAxisSize(.fixed(220)).orthogonalScrolling(.groupPaging)
    .lineGrouping(.count(lines: 3, mainAxisSize: .fractionalViewport(1))).groupSpacing(16).alignment(.center)'
check boundary-no-fill fail 'let _ = BoundarySupplementaryLayout(kind: "header", mainAxisSize: .fillGroup, sizingAxis: .vertical, alignment: .top)'

check removed-frame fail 'let _ = GridLayout(tracks: 2).frame(height: 200)'
check removed-estimated-frame fail 'let _ = GridLayout(tracks: 1).estimatedFrame(height: 80)'
check removed-track-type fail 'let _ = ListGridItem(.fixed(80))'
check removed-item-size fail 'let _ = GridLayout(tracks: 1).itemSize(.fixed(44))'
check group-count-requires-unit fail 'let _ = GridLayout(tracks: 2).lineGrouping(.count(3))'
check boundary-no-uniform fail 'if #available(iOS 17.0, *) { let _ = BoundarySupplementaryLayout(kind: "header", mainAxisSize: .uniform(estimated: 44), sizingAxis: .vertical, alignment: .top) }'
check native-no-item-supplementaries fail 'let _ = UIKitListLayout().itemSupplementaries {}'
check provider-boundary-no-pinning fail 'let _ = CustomLayoutBoundary(kind: "header").pinToVisibleBounds()'
check provider-boundary-no-offset fail 'let _ = CustomLayoutBoundary(kind: "header").absoluteOffset(.zero)'
check boundary-no-center fail 'let _ = BoundarySupplementaryLayout(kind: "header", mainAxisSize: .fixed(44), sizingAxis: .vertical, alignment: .center)'
check layout-key-required fail 'let _ = ListSection(0) {} layout: { EnvironmentLayout(id: 0) { _ in GridLayout(tracks: 1) } }'
check independent-spacing pass 'let _ = GridLayout(tracks: 2).trackSpacing(10).lineSpacing(12).groupSpacing(20).crossAxisSize(.fixed(220)).orthogonalScrolling(nil)'
check provider-boundary-reference pass 'let _ = ListSection(0) {} layout: { CustomLayout(layoutKey: 0) { _ in
    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44))
    return NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
}.boundarySupplementaries { CustomLayoutBoundary(kind: "title").whenContentExists() }.decorationItems(.registeredBackgrounds) }'
check removed-custom-inset-modifier fail 'let _ = ListSection(0) {} layout: { CustomLayout(layoutKey: 0) { _ in
    let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44))
    return NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
}.sectionInsets(.init(12)) }'

check adaptive-swiftui-label pass 'let _ = ListGridTrack(.adaptive(minimum: 80))
let _ = ListGridTrack(.adaptive(minimum: 80, maximum: 160))'
check grid-alignment pass 'let _ = GridLayout(tracks: 2).alignment(.center)'
check removed-fill fail 'let _ = GridLayout(tracks: 2).itemMainAxisSize(.fill)'
check removed-fit fail 'let _ = GridLayout(tracks: 2).lineGrouping(.fit(size: .fixed(300)))'
check removed-append-name fail 'let _ = ListSection(0) {}.sectionSupplementaries {}'

check removed-grid-content-insets fail 'let _ = GridLayout(tracks: 1).contentInsets(.init(12))'
check removed-native-content-insets fail 'let _ = UIKitListLayout().contentInsets(.init(12))'
check section-insets pass 'let _ = GridLayout(tracks: 2).sectionInsets(.init(top: 8, leading: 12, bottom: 8, trailing: 12)); let _ = UIKitListLayout().sectionInsets(.zero)'
check grid-no-provider-boundary fail 'let _ = GridLayout(tracks: 1).boundarySupplementaries { CustomLayoutBoundary(kind: "header") }'
check native-no-provider-boundary fail 'let _ = UIKitListLayout().boundarySupplementaries { CustomLayoutBoundary(kind: "header") }'
check no-provider-boundary-erasure fail 'let erased = ListLayoutArrayBuilder<BoundarySupplementaryLayout>.buildExpression(CustomLayoutBoundary(kind: "header")); let _ = erased[0].pinToVisibleBounds()'
check wrapped-boundary-no-pinning fail 'let values = ListLayoutArrayBuilder<ListBoundaryLayout>.buildExpression(CustomLayoutBoundary(kind: "header")); let _ = values[0].pinToVisibleBounds()'
check mixed-custom-boundaries pass 'let _ = ListSection(0) {} layout: {
    CustomLayout(layoutKey: 0, sectionInsets: .init(12)) { context in
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(44))
        let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [.init(layoutSize: size)]))
        section.contentInsets = context.sectionInsets?.directionalEdgeInsets ?? .zero
        return section
    }.boundarySupplementaries {
        [CustomLayoutBoundary(kind: "provided").whenContentExists()]
        BoundarySupplementaryLayout(kind: "generated", mainAxisSize: .fixed(44), sizingAxis: .vertical, alignment: .top).whenContentExists()
    }
}'

check grid-cross-axis-size pass 'let _ = GridLayout(tracks: 1).crossAxisSize(.fixed(100))'
check removed-generic-spacing fail 'let _ = GridLayout(tracks: 1).spacing(8)'
check removed-generic-group fail 'let _ = GridLayout(tracks: 1).group(.count(lines: 2))'
check removed-grouping-type fail 'let _: ListGridGrouping = .count(lines: 2)'
check removed-track-alignment fail 'let _ = GridLayout(tracks: 1).trackAlignment(.center)'
check track-spacing-label pass 'let _ = ListGridTrack(.fixed(40), spacing: 8)'
check track-spacing-property pass 'var value = ListGridTrack(.fixed(40)); value.spacing = 8'
check removed-boundary-axis-label fail 'let _ = BoundarySupplementaryLayout(kind: "h", mainAxisSize: .fixed(44), axis: .vertical, alignment: .top)'
check removed-boundary-pinned fail 'let _ = BoundarySupplementaryLayout(kind: "h", size: .init(width: .absolute(10), height: .absolute(10)), alignment: .top).pinned()'
check removed-boundary-offset fail 'let _ = BoundarySupplementaryLayout(kind: "h", size: .init(width: .absolute(10), height: .absolute(10)), alignment: .top).offset(.zero)'
check removed-item-anchor-label fail 'let _ = ItemSupplementaryLayout(kind: "b", size: .init(width: .absolute(10), height: .absolute(10)), anchor: .top)'
check removed-item-anchor-property fail 'var value = ItemSupplementaryLayout(kind: "b", size: .init(width: .absolute(10), height: .absolute(10)), itemAnchor: .top); value.anchor = .bottom'
check removed-item-fractional-offset fail 'let _ = ItemSupplementaryLayout(kind: "b", size: .init(width: .absolute(10), height: .absolute(10)), itemAnchor: .top).fractionalOffset(.zero)'
check removed-decoration-insets-label fail 'let _ = DecorationItemLayout(kind: "card", insets: .init(8))'
check removed-decoration-insets-property fail 'var value = DecorationItemLayout(kind: "card"); value.insets = .init(8)'
check explicit-layout-objects pass 'var track = ListGridTrack(.fixed(40), spacing: 6); track.spacing = 8
let grouping: ListGridLineGrouping = .count(lines: 2)
let _ = GridLayout(tracks: [track]).crossAxisSize(.fixed(200)).trackSpacing(10).lineSpacing(10).lineGrouping(grouping).alignment(.center)
let _ = BoundarySupplementaryLayout(kind: "header", mainAxisSize: .fixed(44), sizingAxis: .vertical, alignment: .top).pinToVisibleBounds().absoluteOffset(.zero)
var badge = ItemSupplementaryLayout(kind: "badge", size: .init(width: .absolute(10), height: .absolute(10)), itemAnchor: .top).anchorFractionalOffset(.zero); badge.itemAnchor = .bottom
var background = DecorationItemLayout(kind: "card", backgroundInsets: .init(8)); background.backgroundInsets = .zero'
check removed-track-alignment-type fail 'let _: ListGridTrackAlignment = .center'
check grid-alignment-type pass 'let alignment: ListGridAlignment = .center; let _ = GridLayout(tracks: 2).alignment(alignment)'
check shared-layout-axis pass 'let axis: ListAxis = .horizontal
let _ = ListCompositionalLayoutConfiguration(scrollDirection: axis)
let _ = BoundarySupplementaryLayout(kind: "header", mainAxisSize: .fixed(44), sizingAxis: axis, alignment: .leading)
let _ = WaterfallLayout(tracks: 2).crossAxisSize(200).alignment(.center)'
for list in Table Collection; do
    if [ "$list" = Table ]; then
        row=TableRow
        provider=TableProviderRow
        cell=UITableViewCell
        section=TableSection
        view='tableView: UITableView()'
    else
        row=Row
        provider=ProviderRow
        cell=UICollectionViewCell
        section=ListSection
        view='collectionView: UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())'
    fi
    check "$list-row-builder" pass "let rows = ForEach([1, 2], id: \.self) { value in
    $row(model: value, cell: $cell.self) { _, _, _ in }
}
let _ = $section(0) {
    rows
    ForEach([3], id: { \$0 }) { value in
        $row(model: value, cell: $cell.self) { _, _, _ in }
    }
    ListStateRow.empty($cell.self) { _, _ in }.selectionDisabled()
    ListStateRow.loading($cell.self) { _, _ in }.onAppear { _ in }
    ListStateRow.failure($cell.self) { _, _ in }.onSelect { _ in }
}"
    check "$list-row-adapter" pass "let adapter = ${list}ListAdapter<Int>($view)
    .onPrefetch { contexts in _ = contexts.map(\.indexPath) }
    .onCancelPrefetch { contexts in _ = contexts.map(\.identity) }
let _ = adapter.rowCount(at: 0)
let _ = adapter.rowCount(in: 1)
let _ = adapter.rowIdentity(at: IndexPath(row: 0, section: 0))
let _ = adapter.scrollToLastRow(in: 1, animated: false)"
    check "$list-row-interactions" pass "final class Cell: $cell { var active = false }
let _ = $row(0, model: 1, cell: Cell.self) { _, _, _ in }
    .contextMenu { context, point in nil }
    .contextMenuPreview(highlighting: { _, _ in nil }, dismissal: { _, _ in nil })
    .contextMenuPreview(dismissal: { _, _ in nil })
    .onContextMenuWillDisplay { _, _, _ in }
    .onContextMenuCommit { _, _, _ in }
    .onContextMenuWillEnd { _, _, _ in }
    .onDrag { NSItemProvider() }
    .onDrop(of: [], isTargeted: { _ in }, canDrop: { _ in true }) { _ in }
    .moveTarget { source, proposed in proposed }
    .onMove { model, source, destination in }
let _: $provider<Int, Cell> = $provider(1, cell: Cell.self) { _, _, _ in Cell() }
    configureVisibleCell: { cell, _ in cell.active = true }
    .selected().selectionDisabled(false).focusable().selectionFollowsFocus().springLoadingEnabled()
    .onSelect { _ in }.onDeselect { _ in }.onSelectionChange { _, _ in }.onHighlightChange { _, _ in }
    .onPrefetch { _ in }.onCancelPrefetch { _ in }
    .contextMenu { _ in nil }.contextMenuPreview(highlighting: { _ in nil })
    .onContextMenuCommit { _, _ in }
    .leadingSwipeActions { _ in nil }.trailingSwipeActions { _ in nil }
    .moveTarget { _, proposed in proposed }.onMove { _, _ in }
let _ = $provider(2, presentationID: ObjectIdentifier(Cell.self), register: { _ in }) { _, _, _ in Cell() }
    .onAppear { cell, _ in cell.active = true }.onDisappear { _ in }
let _: $row<InheritedRowID, Int, Cell> = $row(model: 1, cell: Cell.self) { _, _, _ in }"
done
check shared-display-lifecycle pass 'final class TableTitle: UITableViewHeaderFooterView { var active = false }
final class Title: UICollectionReusableView { var active = false }
@MainActor func log(_ context: any ListEventContext) { _ = context.supplementaryRole }
final class TableCell: UITableViewCell { var active = false }
final class Cell: UICollectionViewCell { var active = false }
func observe<T: ListDisplayLifecycle>(_ element: T) -> T {
    element.onAppear(log).onDisappear(log)
}
let _ = observe(TableRow(1, model: (), cell: TableCell.self) { _, _, _ in })
    .onAppear { cell, _ in cell.active = true }.onDisappear(log)
let _ = Row(1, model: (), cell: Cell.self) { _, _, _ in }
    .onAppear(log).onDisappear { cell, _ in cell.active = false }
let _: ProviderRow<Int, Cell> = ProviderRow(1, cell: Cell.self) { _, _, _ in Cell() }
    .onAppear { cell, _ in cell.active = true }.onDisappear(log)
let _ = ProviderRow(1, presentationID: ObjectIdentifier(Cell.self), register: { _ in }) { _, _, _ in Cell() }
    .onAppear(log).onDisappear { cell, _ in cell.active = false }
let _ = TableSection(0) {} supplementaries: {
    TableHeader(view: TableTitle.self) { _, _ in }
        .onAppear { view, _ in view.active = true }.onDisappear(log)
    TableFooter(view: TableTitle.self) { _, _ in }
        .onAppear(log).onDisappear { view, _ in view.active = false }
}
let badge = Supplementary(kind: "badge", view: Title.self) { _, _ in }
    .onAppear(log).onDisappear { view, _ in view.active = false }
let provider = ProviderSupplementary(kind: "footer", view: Title.self) { _, _, _ in Title() }
    .onAppear { view, _ in view.active = true }.onDisappear(log)
let _ = ListSection(0) {} supplementaries: {
    SectionSupplementary(kind: "header", view: Title.self) { _, _ in }
        .onAppear { view, _ in view.active = true }.onDisappear(log)
    SectionSupplementary(badge).onAppear { view, _ in view.active = true }
    SectionSupplementary(provider).onDisappear { view, _ in view.active = false }
}'
check removed-table-row-model-appear fail 'let _ = TableRow(0, model: 1, cell: UITableViewCell.self) { _, _, _ in }.onAppear { _, _, _ in }'
check removed-table-row-model-disappear fail 'let _ = TableRow(0, model: 1, cell: UITableViewCell.self) { _, _, _ in }.onDisappear { _, _, _ in }'
check wrong-provider-row-lifecycle-cell fail 'final class Other: UICollectionViewCell {}
let _ = ProviderRow(1, cell: UICollectionViewCell.self) { _, _, _ in UICollectionViewCell() }
    .onDisappear { (cell: Other, _: ListContext) in }'
check wrong-supplementary-lifecycle-view fail 'final class Other: UICollectionReusableView {}
let _ = TableSection(0) {} supplementaries: {
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }.onAppear { (view: Other, _: TableListContext) in }
}'
check shared-supplementary-tap pass 'struct Tap: ListEvent { let role: ListSupplementaryRole }
@MainActor func tapped(_ context: any ListEventContext) {
    guard let role = context.supplementaryRole else { return }
    let _: Int? = context.section()
    let _: String? = context.item()
    context.send(Tap(role: role))
}
let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }.onTapGesture(tapped)
let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }.onTapGesture(tapped)
let _: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(kind: "header", view: UICollectionReusableView.self) { _, _ in }.onTapGesture(tapped)
let _ = Supplementary(kind: "badge", view: UICollectionReusableView.self) { _, _ in }.onTapGesture(tapped)
let _ = ProviderSupplementary(kind: "footer", view: UICollectionReusableView.self) { _, _, _ in UICollectionReusableView() }.onTapGesture(tapped)'
check collection-lifecycle-naming pass 'let _ = Row(0, model: (), cell: UICollectionViewCell.self) { _, _, _ in }
    .onAppear { _, _ in }.onDisappear { _, _ in }
let _ = Supplementary(kind: "header", view: UICollectionReusableView.self) { _, _ in }
    .onAppear { _, _ in }.onDisappear { _, _ in }.onTapGesture { _ in }
let header: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(kind: "header", view: UICollectionReusableView.self) { _, _ in }
let _ = header.onAppear { _, _ in }.onDisappear { _, _ in }.onTapGesture { _ in }
let _ = ProviderSupplementary(kind: "header", view: UICollectionReusableView.self) { _, _, _ in UICollectionReusableView() }
    .onTapGesture { _ in }.onAppear { _, _ in }.onDisappear { _, _ in }
    .variant(1).contentTransition(.opacity)'
check table-lifecycle-naming pass 'let row = TableRow(0, model: 1, cell: UITableViewCell.self) { _, _, _ in }
let _ = row.onAppear { _, _ in }.onDisappear { _, _ in }
let _ = row.onAppear { _ in }.onDisappear { _ in }
let _ = TableSection(0) { row }.supplementaries {
    TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
        .onAppear { _, _ in }.onDisappear { _, _ in }
        .onTapGesture { context in _ = context.itemID }
        .variant(1).contentTransition(.opacity)
    TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
        .onTapGesture { _ in }.variant(2).contentTransition(.identity)
}'
check supplementary-provider-reconfiguration pass 'let _ = ProviderSupplementary(kind: "badge", view: UICollectionReusableView.self) { _, _, _ in
    UICollectionReusableView()
} configureVisibleView: { view, context in
    view.tag = context.indexPath.item
}
let _ = ProviderSupplementary(kind: "badge", view: UICollectionReusableView.self) { _, _, _, _ in
    UICollectionReusableView()
} configureVisibleView: { _, _ in }'
check removed-grid-prefix fail 'let _ = GridLayout(tracks: 1).gridCrossAxisSize(.fixed(100))'
check removed-track-group-alignment fail 'let _ = GridLayout(tracks: 1).trackGroupAlignment(.center)'
check removed-track-group-alignment-type fail 'let _: ListGridTrackGroupAlignment = .center'
check removed-scroll-direction-type fail 'let _: ListLayoutScrollDirection = .vertical'
check removed-display-callback fail 'let _ = Row(0, model: (), cell: UICollectionViewCell.self) { _, _, _ in }.onDisplay { _, _ in }'
check removed-end-display-callback fail 'let _ = TableRow(0, model: (), cell: UITableViewCell.self) { _, _, _ in }.onEndDisplay { _, _ in }'
check removed-tap-callback fail 'let _ = Supplementary(kind: "header", view: UICollectionReusableView.self) { _, _ in }.onTap { _ in }'
check removed-group-line-spacing-method fail 'let _ = GridLayout(tracks: 2).groupLineSpacing(8)'
check removed-group-line-spacing-property fail 'var value = GridLayout(tracks: 2); value.groupLineSpacing = 8'
check unified-line-spacing pass 'var value = GridLayout(tracks: 2).lineGrouping(.count(lines: 3)).lineSpacing(8).groupSpacing(20); value.lineSpacing = 12; let _: CGFloat = value.lineSpacing'

check section-composition pass 'let title: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(0, kind: "title", view: UICollectionReusableView.self) { _, _ in }
let card = SectionDecoration(UICollectionReusableView.self, kind: "card")
let _ = ListSection(0) {}
    .layout { GridLayout(tracks: 1) }
    .supplementaries { title }
    .decorations { card }
    .addingDecorations { }
    .supplementaries { }
    .decorations { }'
check removed-collection-adding-supplementaries fail 'let _ = ListSection(0) {}.addingSupplementaries {}'
check removed-table-adding-supplementaries fail 'let _ = TableSection(0) {}.addingSupplementaries {}'
check removed-adding-section-supplementaries fail 'let _ = ListSection(0) {}.addingSectionSupplementaries { }'

check removed-grid-spacing fail 'let _ = GridLayout(tracks: 2).gridSpacing(8)'
check optional-group-spacing pass 'var value = GridLayout(tracks: 2).lineSpacing(8).groupSpacing(20).groupSpacing(nil); value.groupSpacing = nil; let _: CGFloat? = value.groupSpacing'
check default-collection-supplementary-ids pass 'let view = UICollectionReusableView.self
let _ = ListSection(0) {}.supplementaries {
    SectionSupplementary(kind: "title", view: view) { _, _ in }.refresh(id: 1)
    SectionSupplementary(Supplementary(kind: "footer", view: view) { _, _ in })
    SectionSupplementary(ProviderSupplementary(kind: "badge", view: view) { _, _, _ in UICollectionReusableView() })
    SectionSupplementary(ProviderSupplementary(kind: "custom", presentationID: ObjectIdentifier(view), register: { _, _ in }) { _, _, _, _ in UICollectionReusableView() })
}'
check explicit-supplementary-ids pass 'let view = UICollectionReusableView.self
let _ = ListSection(0) {}.supplementaries {
    SectionSupplementary(1, kind: "title", view: view) { _, _ in }.refresh(id: "v2")
    SectionSupplementary(Supplementary(2, kind: "footer", view: view) { _, _ in })
    SectionSupplementary(ProviderSupplementary(3, kind: "badge", view: view) { _, _, _ in UICollectionReusableView() })
    SectionSupplementary(ProviderSupplementary(4, kind: "mapped", view: view) { _, _, _, _ in UICollectionReusableView() })
    SectionSupplementary(ProviderSupplementary(5, kind: "custom", presentationID: ObjectIdentifier(view), register: { _ in }) { _, _, _ in UICollectionReusableView() })
    SectionSupplementary(ProviderSupplementary(6, kind: "customMapped", presentationID: ObjectIdentifier(view), register: { _, _ in }) { _, _, _, _ in UICollectionReusableView() })
}
let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableHeader(7, view: UITableViewHeaderFooterView.self) { _, _ in }.refresh(id: "v2")
let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableFooter(8, view: UITableViewHeaderFooterView.self) { _, _ in }.refresh(id: "v2")'
check model-supplementary-ids pass 'struct Account: Identifiable { let id: Int; let name: String }
let account = Account(id: 1, name: "A")
let key: KeyPath<Account, String> = \.name
let view = UICollectionReusableView.self
let tableView = UITableViewHeaderFooterView.self
let _ = TableSection(0) {} supplementaries: {
    TableHeader(model: account, view: tableView) { _, model, _ in _ = model.id }
    TableFooter(model: account, id: key, view: tableView) { _, _, _ in }
}
let _ = ListSection(0) {}.supplementaries {
    SectionSupplementary(model: account, id: { $0.name }, kind: "header", view: view) { _, _, _ in }
    SectionSupplementary(Supplementary(model: account, kind: "footer", view: view) { _, _, _ in })
}'
check removed-collection-default-id fail 'let _: DefaultCollectionSupplementaryID? = nil'
check removed-header-trailing-id fail 'let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableHeader(UITableViewHeaderFooterView.self, id: 1) { _, _ in }'
check removed-footer-trailing-id fail 'let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableFooter(UITableViewHeaderFooterView.self, id: 1) { _, _ in }'
check removed-section-supplementary-trailing-id fail 'let _: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(UICollectionReusableView.self, kind: "badge", id: 1) { _, _ in }'
check removed-supplementary-trailing-id fail 'let _ = Supplementary("badge", id: 1, view: UICollectionReusableView.self) { _, _ in }'
check removed-provider-supplementary-trailing-id fail 'let _ = ProviderSupplementary("badge", id: 1, view: UICollectionReusableView.self) { _, _, _ in UICollectionReusableView() }'
check removed-header-element-id fail 'let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableHeader(UITableViewHeaderFooterView.self, elementID: 1) { _, _ in }'
check removed-footer-element-id fail 'let _: TableSectionSupplementary<Int, UITableViewHeaderFooterView> = TableFooter(UITableViewHeaderFooterView.self, elementID: 1) { _, _ in }'
check removed-section-supplementary-element-id fail 'let _: ListSectionSupplementary<Int, UICollectionReusableView> = SectionSupplementary(UICollectionReusableView.self, kind: "badge", elementID: 1) { _, _ in }'
check removed-supplementary-element-id fail 'let _ = Supplementary("badge", elementID: 1, view: UICollectionReusableView.self) { _, _ in }'
check removed-provider-supplementary-element-id fail 'let _ = ProviderSupplementary("badge", elementID: 1, view: UICollectionReusableView.self) { _, _, _ in UICollectionReusableView() }'
check mapped-supplementary-provider pass 'let _ = ProviderSupplementary(kind: "badge", view: UICollectionReusableView.self) { collection, kind, path, context in
    let view = collection.lk.dequeue(UICollectionReusableView.self, ofKind: kind, for: path)
    view.tag = context.indexPath.item
    return view
}'
check mapped-supplementary-address pass 'let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
let adapter = CollectionListAdapter<Int>(collectionView: collection)
if let address = adapter.supplementaryElement(ofKind: "badge", at: IndexPath(item: 3, section: 0)) {
    _ = collection.supplementaryView(forElementKind: address.elementKind, at: address.indexPath)
}'
