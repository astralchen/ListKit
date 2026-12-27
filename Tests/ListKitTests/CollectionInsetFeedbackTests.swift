import UIKit
import XCTest

@testable import ListKit

@MainActor final class CollectionInsetFeedbackTests: XCTestCase {
    func testShortContentCompensationSettlesDuringSelfSizingUpdates() async throws {
        let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 405))
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let list = UICollectionView(frame: window.bounds, collectionViewLayout: UICollectionViewFlowLayout())
        list.contentInsetAdjustmentBehavior = .never
        list.contentInset.top = 36
        controller.view.addSubview(list)
        let adapter = CollectionListAdapter<Int>(collectionView: list)
        list.collectionViewLayout = adapter.makeCompositionalLayout()

        // 模拟吸顶容器在 contentSize 回调中补足滚动距离。限制写入次数，避免旧实现触发 UIKit 递归断言。
        var writes = 0
        let observation = list.observe(\.contentSize, options: [.new]) { list, _ in
            MainActor.assumeIsolated {
                let bottom = max(0, 707 - list.contentSize.height)
                guard list.contentInset.bottom != bottom, writes < 16 else { return }
                writes += 1
                list.contentInset.bottom = bottom
            }
        }
        defer { observation.invalidate() }

        for count in [6, 4, 6] {
            await adapter.apply(options: .init(transaction: .disabled)) {
                ListSection(0) {
                    for index in 0..<count {
                        Row(index, model: index, cell: InsetSizingCell.self) { _, _, _ in }
                    }
                } layout: {
                    GridLayout(tracks: 1).itemMainAxisSize(.estimated(66)).lineSpacing(0)
                }
            }
            list.layoutIfNeeded()
            XCTAssertEqual(list.contentSize.height, CGFloat(count * 54), accuracy: 1)
            XCTAssertEqual(list.contentSize.height + list.contentInset.bottom, 707, accuracy: 1)
            XCTAssertLessThan(writes, 16)
        }
        XCTAssertGreaterThanOrEqual(writes, 3)
    }

    func testScrollAxisCompensationPreservesSectionsButCrossAxisInsetsRefreshThem() async {
        for axis in [ListAxis.vertical, .horizontal] {
            let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 405),
                                        collectionViewLayout: UICollectionViewFlowLayout())
            list.contentInsetAdjustmentBehavior = .never
            let adapter = CollectionListAdapter<Int>(collectionView: list)
            list.collectionViewLayout = adapter.makeCompositionalLayout(configuration: .init(scrollDirection: axis))
            var resolutions = 0
            await adapter.apply(options: .init(transaction: .disabled)) {
                ListSection(0) {
                    Row(0, model: 0, cell: UICollectionViewCell.self) { _, _, _ in }
                } layout: {
                    EnvironmentLayout(layoutKey: 1) { _ in
                        let _ = resolutions += 1
                        GridLayout(tracks: 1).itemMainAxisSize(.fixed(50))
                    }
                }
            }
            list.layoutIfNeeded()
            let initial = resolutions
            XCTAssertGreaterThan(initial, 0)
            if axis == .vertical { list.contentInset.bottom = 209 } else { list.contentInset.right = 209 }
            list.setNeedsLayout()
            list.layoutIfNeeded()
            XCTAssertEqual(resolutions, initial, "\(axis)")
            if axis == .vertical { list.contentInset.left = 20 } else { list.contentInset.top = 20 }
            list.setNeedsLayout()
            list.layoutIfNeeded()
            XCTAssertGreaterThan(resolutions, initial, "\(axis)")
        }
    }
}

private final class InsetSizingCell: UICollectionViewCell {
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let result = attributes.copy() as! UICollectionViewLayoutAttributes
        result.size.height = 54
        return result
    }
}
