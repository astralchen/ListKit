import ListKit
import UIKit
import XCTest

/// 只使用公开模块接口编译，防止公共 DSL 或只读描述树能力意外退回 internal。
@MainActor
final class ListKitPublicAPITests: XCTestCase {
    func testExtendingBoundariesKeepOnlyExplicitSectionInsets() {
        for height in [ListLayoutDimension.estimated(64), .absolute(64)] {
            let section = makeBoundarySpacingSection(height: height, extendsBoundary: true)
                .resolvedForTesting()

            XCTAssertEqual(section.contentInsets.top, 8)
            XCTAssertEqual(section.contentInsets.bottom, 12)
            XCTAssertEqual(section.contentInsets.leading, 16)
            XCTAssertEqual(section.contentInsets.trailing, 20)
            XCTAssertEqual(section.boundarySupplementaryItems.count, 2)
            XCTAssertTrue(section.boundarySupplementaryItems.allSatisfy(\.extendsBoundary))
        }
    }

    func testNonExtendingBoundariesDoNotAddHiddenInsets() {
        let section = makeBoundarySpacingSection(height: .estimated(64), extendsBoundary: false)
            .resolvedForTesting()

        XCTAssertEqual(section.contentInsets.top, 8)
        XCTAssertEqual(section.contentInsets.bottom, 12)
        XCTAssertEqual(section.contentInsets.leading, 16)
        XCTAssertEqual(section.contentInsets.trailing, 20)
        XCTAssertFalse(section.boundarySupplementaryItems.contains(where: \.extendsBoundary))
    }

    private func makeBoundarySpacingSection(
        height: ListLayoutDimension,
        extendsBoundary: Bool
    ) -> ListSection<Int> {
        ListSection(0) {
            Row(1, model: "Content", cell: UICollectionViewCell.self) { _, _, _ in }
        } layout: {
            GridLayout(tracks: 1).itemMainAxisSize(.estimated(44)).trackSpacing(0).lineSpacing(0).sectionInsets(
                .init(top: 8, leading: 16, bottom: 12, trailing: 20)
            )
                .boundarySupplementaries {
                    BoundarySupplementaryLayout(
                        kind: UICollectionView.elementKindSectionHeader,
                        size: .init(width: .fractionalWidth(1), height: height), alignment: .top
                    ).extendsBoundary(extendsBoundary).whenContentExists()
                    BoundarySupplementaryLayout(
                        kind: UICollectionView.elementKindSectionFooter,
                        size: .init(width: .fractionalWidth(1), height: height), alignment: .bottom
                    ).extendsBoundary(extendsBoundary).whenContentExists()
                }
        } supplementaries: {
            SectionSupplementary(
                "header", kind: UICollectionView.elementKindSectionHeader,
                view: UICollectionReusableView.self
            ) { _, _ in }

            SectionSupplementary(
                "footer", kind: UICollectionView.elementKindSectionFooter,
                view: UICollectionReusableView.self
            ) { _, _ in }
        }
    }

    func testDefaultRowRulesUseSnapshotReconfiguration() {
        let expected = ListRefreshRule(
            when: .idChanges, scope: .allMatching, action: .reconfigure(layout: .none)
        )
        XCTAssertEqual(ListRefreshRule(), expected)
        XCTAssertEqual(ListRefreshRule.automatic, ListRefreshRule(when: .automatic))

        let row = Row(0, model: 0, cell: UICollectionViewCell.self) { _, _, _ in }
        let provider = ProviderRow(1, cell: UICollectionViewCell.self) { _, _, _ in UICollectionViewCell() }
        let tableRow = TableRow(0, model: 0, cell: UITableViewCell.self) { _, _, _ in }
        let collection = ListSection(0) {
            row
            provider
        }
        let table = TableSection(0) { tableRow }
        XCTAssertEqual(collection.rows.map(\.refreshRule), [expected, expected])
        XCTAssertEqual(table.rows.map(\.refreshRule), [expected])

        let forced = ListSection(0) {
            row.refresh(when: .everyApply)
            provider.refresh(when: .everyApply)
        }
        let forcedTable = TableSection(0) { tableRow.refresh(when: .everyApply) }
        let rule = ListRefreshRule(when: .everyApply, scope: .allMatching)
        XCTAssertEqual(forced.rows.map(\.refreshRule), [rule, rule])
        XCTAssertEqual(forcedTable.rows.map(\.refreshRule), [rule])
    }

    func testSupplementariesShareDefaultRuleAndScopeWithRows() {
        let expected = ListRefreshRule(
            when: .idChanges, scope: .allMatching, action: .reconfigure(layout: .none)
        )

        let collection = makeBoundarySpacingSection(height: .absolute(40), extendsBoundary: true)
        XCTAssertEqual(collection.supplementaries.map(\.refreshRule), [expected, expected])
        let table = TableSection(0) {
        } supplementaries: {
            TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
            TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
        }
        XCTAssertEqual(table.header?.refreshRule, expected)
        XCTAssertEqual(table.footer?.refreshRule, expected)

        let rule = ListRefreshRule(when: .everyApply, scope: .visible, action: .reload)
        let custom = TableSection(0) {
            TableRow(1, model: 1, cell: UITableViewCell.self) { _, _, _ in }.refresh(rule)
        } supplementaries: {
            TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }.refresh(rule)
            TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
                .refresh(when: .everyApply, scope: .visible, action: .reload)
        }
        XCTAssertEqual(custom.header?.refreshRule, rule)
        XCTAssertEqual(custom.footer?.refreshRule, custom.rows.first?.refreshRule)
    }

    func testRuleIDAndPolicyComposeAcrossRowsAndSupplementaries() {
        let rule = ListRefreshRule(id: 7, when: .automatic, scope: .visible, action: .reload)
        let row = Row(1, model: 0, cell: UICollectionViewCell.self) { _, _, _ in }
        let badge = Supplementary(kind: "badge", view: UICollectionReusableView.self) { _, _ in }
            .refresh(id: 7, when: .automatic, scope: .visible, action: .reload)
        let provider = ProviderSupplementary(kind: "summary", view: UICollectionReusableView.self) { _, _, _ in
            UICollectionReusableView()
        }.refresh(rule)
        let collection = ListSection(0) {
            row.refresh(id: 7, when: .automatic, scope: .visible, action: .reload)
            ProviderRow(2, cell: UICollectionViewCell.self) { _, _, _ in UICollectionViewCell() }
                .refresh(when: .automatic, scope: .visible, action: .reload).refresh(id: 7)
        } supplementaries: {
            SectionSupplementary(badge).onTapGesture { _ in }
            SectionSupplementary(provider)
            SectionSupplementary(kind: "title", view: UICollectionReusableView.self) { _, _ in }
                .refresh(id: 7).refresh(when: .automatic, scope: .visible, action: .reload)
        }
        XCTAssertEqual(collection.rows.map(\.refreshRule), [rule, rule])
        XCTAssertEqual(collection.supplementaries.map(\.refreshRule), [rule, rule, rule])

        let table = TableSection(0) {
            TableRow(1, model: 0, cell: UITableViewCell.self) { _, _, _ in }.refresh(rule)
        } supplementaries: {
            TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
                .refresh(id: 7, when: .automatic, scope: .visible, action: .reload).onAppear { _, _ in }
            TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
                .refresh(id: 6, when: .automatic, scope: .visible, action: .reload).refresh(id: 7)
        }
        XCTAssertEqual(table.rows.first?.refreshRule, rule)
        XCTAssertEqual(table.header?.refreshRule, rule)
        XCTAssertEqual(table.footer?.refreshRule, rule)
        XCTAssertEqual(rule.id, AnyListID(7))
        XCTAssertNil(row.refreshRule.id)
        XCTAssertEqual(row.refresh(id: 7).refreshRule, ListRefreshRule(id: 7))
        XCTAssertNil(row.refresh(rule).refresh(.automatic).refreshRule.id)
    }

    func testRefreshModifiersOnlyChangeSpecifiedFields() {
        let rule = ListRefreshRule(id: 7, when: .never, scope: .visible, action: .reload)
        let row = Row(1, model: 0, cell: UICollectionViewCell.self) { _, _, _ in }
            .refresh(id: 7)
            .refresh(action: .reload)
            .refresh(scope: .visible)
            .refresh(when: .never)
        XCTAssertEqual(row.refreshRule, rule)
        XCTAssertEqual(row.refreshRule.when, .never)
        XCTAssertEqual(row.refresh(ListRefreshRule()).refreshRule, ListRefreshRule())

        let table = TableSection(0) {
        } supplementaries: {
            TableHeader(view: UITableViewHeaderFooterView.self) { _, _ in }
                .refresh(scope: .visible, action: .reload)
                .refresh(id: 7, when: .never)
            TableFooter(view: UITableViewHeaderFooterView.self) { _, _ in }
                .refresh(when: .never, action: .reload)
                .refresh(id: 7)
                .refresh(scope: .visible)
        }
        XCTAssertEqual(table.header?.refreshRule, rule)
        XCTAssertEqual(table.footer?.refreshRule, rule)
    }

    func testRuleIDCanBeClearedOrReusedWithoutChangingItsType() {
        let version: Int? = 7
        let missing: Int? = nil
        let row = TableRow(1, model: 0, cell: UITableViewCell.self) { _, _, _ in }
            .refresh(id: version, when: .automatic, scope: .visible, action: .reload)
        let rule = ListRefreshRule(id: 7, when: .automatic, scope: .visible, action: .reload)
        let cleared = ListRefreshRule(when: .automatic, scope: .visible, action: .reload)
        XCTAssertEqual(row.refreshRule, rule)
        XCTAssertEqual(row.refresh(id: rule.id).refreshRule, rule)
        XCTAssertEqual(ListRefreshRule(id: rule.id), ListRefreshRule(id: version))
        XCTAssertEqual(row.refresh(id: nil).refreshRule, cleared)
        XCTAssertEqual(row.refresh(id: missing).refreshRule, cleared)
        XCTAssertEqual(ListRefreshRule(id: nil), ListRefreshRule())
        XCTAssertNotEqual(row.refresh(id: "7").refreshRule, rule)
    }

    func testRefreshRulesGroupsAndDescriptionStorageArePublic() {
        let rowRule = ListRefreshRule(
            when: .idChanges,
            scope: .allMatching,
            action: .reconfigure(layout: .invalidate)
        )
        let rowGroup = RowGroup {
            Row(1, model: "Collection", cell: UICollectionViewCell.self) { _, _, _ in }
                .refresh(rowRule)
        }
        let section = ListSection(0) { rowGroup }

        let tableGroup = TableRowGroup {
            TableRow(1, model: "Table", cell: UITableViewCell.self) { _, _, _ in }
                .refresh(rowRule)
        }
        let tableSection = TableSection(0) { tableGroup }

        XCTAssertEqual(section.rows.count, 1)
        XCTAssertEqual(section.outlineRoots.count, 1)
        XCTAssertTrue(section.supplementaries.isEmpty)
        XCTAssertEqual(tableSection.rows.count, 1)
        XCTAssertNil(tableSection.header)
        XCTAssertNil(tableSection.footer)
    }

    func testProviderSupplementaryCanDeclareItemGeometry() {
        let provider = ProviderSupplementary(1, kind: "custom", view: UICollectionReusableView.self) {
            _, _, _ in
            UICollectionReusableView()
        }
        let section = ListSection(0) {
        } layout: {
            GridLayout(tracks: 1).itemMainAxisSize(.estimated(44)).trackSpacing(0).lineSpacing(0).itemSupplementaries {
                ItemSupplementaryLayout(
                    kind: "custom",
                    size: .init(width: .absolute(12), height: .absolute(12)), itemAnchor: .topTrailing)
            }
        } supplementaries: {
            SectionSupplementary(provider)
        }
        XCTAssertEqual(section.supplementaries.first?.kind, "custom")
        XCTAssertEqual(section.supplementaries.first?.refreshRule, ListRefreshRule())
    }

    func testApplySummaryExposesSeparateRuleIDChangeCounts() {
        let summary = ListApplySummary(rowIDChangedCount: 2, supplementaryIDChangedCount: 1)
        XCTAssertEqual(summary.rowIDChangedCount, 2)
        XCTAssertEqual(summary.supplementaryIDChangedCount, 1)
        XCTAssertEqual(summary.refreshMetrics, .zero)
    }

    func testPublicSummaryMetricsExposeOrthogonalActions() {
        let metrics = ListRefreshMetrics(
            snapshotReconfiguredRowCount: 1,
            visibleReconfiguredRowCount: 2,
            reloadedRowCount: 3,
            visibleReconfiguredSupplementaryCount: 4,
            reloadedSectionCount: 5
        )
        let summary = ListRefreshSummary(
            requestedTargetCount: 8,
            matchedTargetCount: 7,
            refreshMetrics: metrics,
            animation: ListAnimationSummary(completionState: .completed)
        )

        XCTAssertEqual(summary.refreshMetrics, metrics)
        XCTAssertEqual(summary.animation.completionState, .completed)
    }

    func testLayoutInsetsCanPreserveOrExplicitlyOverrideUIKitDefaults() {
        let inherited = ListCompositionalLayoutConfiguration()
        let explicit = ListCompositionalLayoutConfiguration(
            scrollDirection: .horizontal,
            interSectionSpacing: 8,
            contentInsetsReference: .safeArea
        )
        let inheritedList = ListUIKitListLayout()
        let explicitList = ListUIKitListLayout(showsSeparators: false)

        XCTAssertNil(inherited.scrollDirection)
        XCTAssertNil(inherited.interSectionSpacing)
        XCTAssertEqual(inherited.contentInsetsReference, .systemDefault)
        XCTAssertEqual(explicit.scrollDirection, .horizontal)
        XCTAssertEqual(explicit.interSectionSpacing, 8)
        XCTAssertEqual(explicit.contentInsetsReference, .safeArea)
        XCTAssertNil(inheritedList.showsSeparators)
        XCTAssertEqual(explicitList.showsSeparators, false)
    }
}
