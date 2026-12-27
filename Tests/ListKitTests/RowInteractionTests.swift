import UIKit
import XCTest
@testable import ListKit

@MainActor
final class RowInteractionTests: XCTestCase {
    private let first = IndexPath(item: 0, section: 0)
    private let second = IndexPath(item: 1, section: 0)

    func testStateRowsUseTheSameIdentityAndLookupRules() async {
        let table = UITableView()
        let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let tableAdapter = TableListAdapter<Int>(tableView: table)
        let gridAdapter = CollectionListAdapter<Int>(collectionView: grid)
        await tableAdapter.apply(transaction: .disabled) {
            TableSection(42) {
                ListStateRow.empty(UITableViewCell.self) { _, _ in }
                ListStateRow.loading(UITableViewCell.self) { _, _ in }
                ListStateRow.failure(UITableViewCell.self) { _, _ in }
            }
        }
        await gridAdapter.apply(transaction: .disabled) {
            ListSection(42) {
                ListStateRow.empty(UICollectionViewCell.self) { _, _ in }
                ListStateRow.loading(UICollectionViewCell.self) { _, _ in }
                ListStateRow.failure(UICollectionViewCell.self) { _, _ in }
            }
        }
        XCTAssertEqual([tableAdapter.rowCount(at: 0), gridAdapter.rowCount(at: 0)], [3, 3])
        XCTAssertEqual([tableAdapter.rowCount(in: 42), gridAdapter.rowCount(in: 42)], [3, 3])
        XCTAssertEqual([tableAdapter.rowCount(at: 42), gridAdapter.rowCount(at: 42)], [0, 0])
        XCTAssertEqual([tableAdapter.rowCount(in: 0), gridAdapter.rowCount(in: 0)], [0, 0])
        for (index, kind) in [ListStateRowKind.empty, .loading, .failure].enumerated() {
            let path = IndexPath(row: index, section: 0)
            XCTAssertEqual(tableAdapter.rowIdentifier(at: path), kind)
            XCTAssertEqual(gridAdapter.rowIdentifier(at: path), kind)
            XCTAssertEqual(tableAdapter.rowIdentity(at: path)?.rowID, AnyListID(kind))
            XCTAssertEqual(gridAdapter.rowIdentity(at: path)?.rowID, AnyListID(kind))
        }
    }

    func testForEachAndBatchPrefetchPreserveRowIDsAndRequestOrder() async {
        let table = UITableView()
        let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        var requests: [[Int]] = []
        var cancellations: [[Int]] = []
        func ids(_ contexts: [any ListEventContext]) -> [Int] {
            XCTAssertFalse(contexts.contains { $0.isMeasuring })
            return contexts.compactMap { $0.row(as: Int.self) }
        }
        let tableAdapter = TableListAdapter<Int>(tableView: table)
            .onPrefetch { requests.append(ids($0)) }
            .onCancelPrefetch { cancellations.append(ids($0)) }
        let gridAdapter = CollectionListAdapter<Int>(collectionView: grid)
            .onPrefetch { requests.append(ids($0)) }
            .onCancelPrefetch { cancellations.append(ids($0)) }
        await tableAdapter.apply(transaction: .disabled) {
            TableSection(42) {
                ForEach([1, 2], id: { $0 * 10 }) { value in
                    TableRow(model: value, cell: UITableViewCell.self) { _, _, _ in }
                }
            }
        }
        await gridAdapter.apply(transaction: .disabled) {
            ListSection(42) {
                ForEach([1, 2], id: { $0 * 10 }) { value in
                    Row(model: value, cell: UICollectionViewCell.self) { _, _, _ in }
                }
            }
        }
        tableAdapter.tableView(table, prefetchRowsAt: [second, first])
        gridAdapter.collectionView(grid, prefetchItemsAt: [second, first])
        tableAdapter.tableView(table, cancelPrefetchingForRowsAt: [first])
        gridAdapter.collectionView(grid, cancelPrefetchingForItemsAt: [first])
        XCTAssertEqual(requests, [[20, 10], [20, 10]])
        XCTAssertEqual(cancellations, [[10], [10]])
    }

    func testMoveOnlyTableRowParticipatesInNativeEditingAndReordering() async {
        let table = UITableView()
        let adapter = TableListAdapter<Int>(tableView: table)
        var moved: [IndexPath] = []
        await adapter.apply(transaction: .disabled) {
            TableSection(0) {
                TableRow(1, model: (), cell: UITableViewCell.self) { _, _, _ in }
                    .onMove { moved = [$0, $1] }
                TableRow(2, model: (), cell: UITableViewCell.self) { _, _, _ in }
                    .moveTarget { source, _ in source }
            }
        }
        XCTAssertEqual(table.dataSource?.tableView?(table, canEditRowAt: first), true)
        XCTAssertEqual(table.dataSource?.tableView?(table, canMoveRowAt: first), true)
        XCTAssertEqual(table.dataSource?.tableView?(table, canMoveRowAt: second), false)
        XCTAssertEqual(table.delegate?.tableView?(table, editingStyleForRowAt: first), UITableViewCell.EditingStyle.none)
        XCTAssertEqual(table.delegate?.tableView?(table, targetIndexPathForMoveFromRowAt: second, toProposedIndexPath: first), second)
        table.dataSource?.tableView?(table, moveRowAt: first, to: second)
        XCTAssertEqual(moved, [first, second])
    }

    func testCollectionMoveTargetUsesOriginalRowThenDelegateThenProposal() async {
        let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let adapter = CollectionListAdapter<Int>(collectionView: grid)
        let delegate = MoveDelegate()
        adapter.collectionDelegate = delegate
        await adapter.apply(transaction: .disabled) {
            ListSection(0) {
                Row(1, model: (), cell: UICollectionViewCell.self) { _, _, _ in }
                    .moveTarget { source, _ in source }
                    .onMove { _, _ in }
                Row(2, model: (), cell: UICollectionViewCell.self) { _, _, _ in }
                    .onMove { _, _ in }
            }
        }
        let proposal = IndexPath(item: 0, section: 1)
        func target(_ source: IndexPath, current: IndexPath) -> IndexPath? {
            grid.delegate?.collectionView?(
                grid, targetIndexPathForMoveOfItemFromOriginalIndexPath: source,
                atCurrentIndexPath: current, toProposedIndexPath: proposal)
        }
        XCTAssertEqual(target(first, current: second), first)
        XCTAssertEqual(delegate.calls, 0)
        XCTAssertEqual(target(second, current: first), first)
        XCTAssertEqual(delegate.calls, 1)
        adapter.collectionDelegate = nil
        XCTAssertEqual(target(second, current: first), proposal)
    }

    func testProviderRowsPreserveModifiersAndSeparateVisibleReconfiguration() async throws {
        let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let table = UITableView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let grid = UICollectionView(frame: CGRect(x: 0, y: 160, width: 320, height: 160),
                                    collectionViewLayout: UICollectionViewFlowLayout())
        controller.view.addSubview(table)
        controller.view.addSubview(grid)
        let tableAdapter = TableListAdapter<Int>(tableView: table)
        let gridAdapter = CollectionListAdapter<Int>(collectionView: grid)
        var selected: [Int] = []
        func select(_ context: any ListEventContext) { selected.append(context.row(as: Int.self) ?? -1) }
        let tableRow = TableProviderRow(1, cell: UITableViewCell.self) { table, path, _ in
            let cell = table.lk.dequeue(UITableViewCell.self, for: path)
            cell.tag = 1
            return cell
        } configureVisibleCell: { cell, _ in cell.tag = 11 }
        let gridRow = ProviderRow(2, cell: UICollectionViewCell.self) { grid, path, _ in
            let cell = grid.lk.dequeue(UICollectionViewCell.self, for: path)
            cell.tag = 2
            return cell
        } configureVisibleCell: { cell, _ in cell.tag = 22 }
        await tableAdapter.apply(transaction: .disabled) {
            TableSection(0) { tableRow.onSelect(select).focusable(false).indentationLevel(2) }
        }
        await gridAdapter.apply(transaction: .disabled) {
            ListSection(0) { gridRow.onSelect(select).focusable(false) }
        }
        table.layoutIfNeeded()
        grid.layoutIfNeeded()
        let a = try XCTUnwrap(table.cellForRow(at: first))
        let b = try XCTUnwrap(grid.cellForItem(at: first))
        XCTAssertEqual([a.tag, b.tag], [1, 2])
        XCTAssertEqual(a.indentationLevel, 2)
        XCTAssertEqual(table.delegate?.tableView?(table, canFocusRowAt: first), false)
        XCTAssertEqual(grid.delegate?.collectionView?(grid, canFocusItemAt: first), false)
        table.delegate?.tableView?(table, didSelectRowAt: first)
        grid.delegate?.collectionView?(grid, didSelectItemAt: first)
        XCTAssertEqual(selected, [1, 2])
        _ = await tableAdapter.refresh(.row(1), scope: .visible, transaction: .disabled)
        _ = await gridAdapter.refresh(.row(2), scope: .visible, transaction: .disabled)
        XCTAssertEqual([a.tag, b.tag], [11, 22])
        XCTAssertNil(gridRow.eraseToAnyListRow(sectionID: 0).measurement)
    }
}

@MainActor
private final class MoveDelegate: NSObject, UICollectionViewDelegate {
    var calls = 0
    func collectionView(
        _ collectionView: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
        atCurrentIndexPath currentIndexPath: IndexPath,
        toProposedIndexPath proposedIndexPath: IndexPath
    ) -> IndexPath {
        calls += 1
        return currentIndexPath
    }
}
