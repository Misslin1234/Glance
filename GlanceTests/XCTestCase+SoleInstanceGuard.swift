import AppKit
import XCTest

/// 工单 #38：测试宿主就是真实 Glance 进程，面板类测试依赖窗口服务器的
/// key 授予；同屏还跑着另一个 Glance 实例（浮动面板、前台切换）时会间歇性
/// 干扰 key 状态与事件监视，造成 1/4 概率的整体失败。
/// 开测前显式检测同 bundle id 的其他实例：发现即红并给出可执行指引。
/// 不静默跳过（XCTSkip 会掩盖覆盖缺口），也不代杀（杀用户正在用的进程）。
/// 自由函数（不挂在 XCTestCase 上）：避免把非 Sendable 的测试实例跨 actor 发送。
func requireSoleGlanceInstance(
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    let myPID = ProcessInfo.processInfo.processIdentifier
    let bundleID = Bundle.main.bundleIdentifier
    let intruderPID = await MainActor.run { () -> pid_t? in
        NSWorkspace.shared.runningApplications
            .first {
                $0.bundleIdentifier == bundleID && $0.processIdentifier != myPID
            }?
            .processIdentifier
    }
    guard let intruderPID else { return }
    XCTFail(
        "检测到另一个正在运行的 Glance（pid \(intruderPID)）："
            + "面板测试的窗口 key 状态会被它干扰（工单 #38）。"
            + "请先退出菜单栏里的 Glance 再跑测试。",
        file: file,
        line: line
    )
}
