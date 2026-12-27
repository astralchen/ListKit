import UIKit

/// 无宿主 XCTest 没有 UIWindowScene。只归档一次空视图，交给 UIKit 解码窗口的基础视图状态。
@MainActor
private let testWindowState: Data = {
    let view = UIView(frame: .zero)
    view.isHidden = true
    let archiver = NSKeyedArchiver(requiringSecureCoding: true)
    view.encode(with: archiver)
    archiver.finishEncoding()
    return archiver.encodedData
}()

/// 每次解码出独立的隐藏窗口，测试按需安装根控制器并显示窗口。
@MainActor
func makeTestWindow(frame: CGRect) -> UIWindow {
    do {
        let decoder = try NSKeyedUnarchiver(forReadingFrom: testWindowState)
        defer { decoder.finishDecoding() }
        guard let window = UIWindow(coder: decoder) else {
            preconditionFailure("UIKit could not decode the test window")
        }
        window.frame = frame
        return window
    } catch {
        preconditionFailure("Could not open the test window archive: \(error)")
    }
}
