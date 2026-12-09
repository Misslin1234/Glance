import AppKit
import XCTest
@testable import Glance

extension XCTestCase {
    /// 主线程上轮询等待条件成立，超时失败（异步协调器测试共用）。
    /// 预算 5s：并行构建/整机高负载时主 actor 的 Task 跳转可能远超 2s 墙钟，
    /// 过紧的预算会让无关用例间歇性超时（轮询仍是 10ms，正常用例不受影响）。
    /// 落定等待（工单 #33）：能用 `awaitSettled` + 状态断言的地方不要用本函数——
    /// 轮询预算永远受调度延迟支配。
    @MainActor
    func waitUntil(
        _ condition: () -> Bool,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("等待条件超时（\(Int(timeout))s 预算耗尽，条件始终为假）", file: file, line: line)
    }
}

/// 截图取词测试共用：构造一张 2×1 像素的有效 PNG 载荷（工单 #28）。
func makeTestImage() -> CapturedImage {
    let representation = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 2,
        pixelsHigh: 1,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let pngData = representation.representation(using: .png, properties: [:])!
    return CapturedImage(pngData: pngData, pixelSize: CGSize(width: 2, height: 1))
}

