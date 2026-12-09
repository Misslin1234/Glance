#!/usr/bin/env python3
"""运行真实跨进程 AX 响应性与竞态验证（CaptureResponsivenessMeasurements）。
只记录测试名称与耗时数字，不记录任何用户选中文本。"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

EXPECTED_TESTS = {
    "testExistingPanelCanPinAndCloseWhileAXResponseIsPending",
    "testSourceChangeDuringAXReadCannotPresentOrCopy",
    "testSecurityChangesDuringAXReadRejectResultAndNeverCopy",
    "testFocusChangeInsideSameAppDuringAXReadDoesNotCopy",
    "testFocusChangeDuringSlowPasswordCheckNeverReadsOrCopies",
    "testAXTimeoutFailsClosedWithoutClipboardFallback",
    "testQueuedRequestRechecksSourceAndIntentBeforeStartingAX",
    "testExecutorCoalescesPendingWorkAndCancelsWithoutOverlappingIPC",
}

CASE_RE = re.compile(
    r"Test Case '-\[GlanceTests\.CaptureResponsivenessMeasurements ([^\]]+)\]' "
    r"(passed|failed|skipped) \(([0-9.]+) seconds\)"
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--full-regression", action="store_true", help="同时运行完整串行测试")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    derived_data = os.environ.get("GLANCE_DERIVED_DATA")
    if not derived_data:
        git_dir = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--git-dir"],
            text=True, capture_output=True
        ).stdout.strip() or ".git"
        git_common = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--git-common-dir"],
            text=True, capture_output=True
        ).stdout.strip() or ".git"
        if git_dir != git_common:
            derived_data = str(Path.home() / f"Library/Developer/Xcode/DerivedData/Glance-Worktree-{root.name}")
        else:
            derived_data = str(Path.home() / "Library/Developer/Xcode/DerivedData/Glance-Local")

    # 避免两个相同 bundle id 的 Glance 同时装鼠标监听、热键及窗口。
    processes = subprocess.run(
        ["pgrep", "-alf", "/Glance[.]app/Contents/MacOS/Glance"],
        text=True, capture_output=True
    )
    if processes.returncode not in (0, 1):
        raise SystemExit("无法核对 Glance 进程状态，测量未启动。")
    running = [line for line in processes.stdout.splitlines() if line.strip() and derived_data not in line]
    if running:
        raise SystemExit("请先正常退出日常 Glance，再运行测量；脚本不会终止用户进程。")

    args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="glance-ax-measurement-") as directory:
        app = Path(directory) / "GlanceAXFixture.app"
        executable = app / "Contents/MacOS/GlanceAXFixture"
        executable.parent.mkdir(parents=True)
        info = {
            "CFBundleIdentifier": "dev.lin.GlanceAXFixture",
            "CFBundleExecutable": executable.name,
            "CFBundleName": "GlanceAXFixture",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
        }
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(
            ["xcrun", "swiftc", str(root / "tools/capture-responsiveness/AXFixture.swift"), "-o", str(executable)],
            check=True,
        )
        environment = os.environ.copy()
        environment["TEST_RUNNER_GLANCE_AX_FIXTURE_EXECUTABLE"] = str(executable)
        command = [
            "xcodebuild", "test",
            "-project", "Glance.xcodeproj",
            "-scheme", "Glance",
            "-destination", "platform=macOS,arch=arm64",
            "-parallel-testing-enabled", "NO",
            "-derivedDataPath", derived_data,
        ]
        if not args.full_regression:
            command.append("-only-testing:GlanceTests/CaptureResponsivenessMeasurements")
        log_path = args.output / "xcodebuild.log"
        with log_path.open("w") as log:
            result = subprocess.run(command, cwd=root, env=environment, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            raise SystemExit(f"真实 AX 验证未通过，查看 {log_path}（exit {result.returncode}）")

    log_text = log_path.read_text()
    cases = [
        {"name": name, "status": status, "duration_seconds": float(seconds)}
        for name, status, seconds in CASE_RE.findall(log_text)
    ]
    by_name = {c["name"]: c for c in cases}
    missing = sorted(EXPECTED_TESTS - set(by_name))
    not_passed = [c for c in cases if c["status"] != "passed"]
    if missing or not_passed:
        raise SystemExit(
            f"真实 AX 验证不完整：missing={missing}, non_passed={not_passed}；查看 {log_path}"
        )

    summary = {
        "passed_count": len(cases),
        "expected_count": len(EXPECTED_TESTS),
        "total_duration_seconds": round(sum(c["duration_seconds"] for c in cases), 3),
        "cases": cases,
    }
    report_path = args.output / "measurements.json"
    report_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    for case in cases:
        print(f'{case["status"]:8} {case["duration_seconds"]:6.3f}s  {case["name"]}')
    print(f"验证报告：{report_path}")


if __name__ == "__main__":
    main()
