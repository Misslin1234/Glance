#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

python3 - "$ROOT_DIR" <<'PY'
import re
import sys
from pathlib import Path

MAX_LINES = 1000
BANNED_GLOSSARY_RE = re.compile(r"\b(OCR|TTFB|popover)\b")
LOAN_CALL_RE = re.compile(r"ClipboardLoan\s*\(\s*pasteboard\s*:")
LOAN_DEFER_RE = re.compile(r"defer\s*\{.*restoreUnlessKept\(\)")
WINDOW_GUARD_RE = re.compile(r"\b(requireSoleGlanceInstance|makeKeyAndOrderFront)\b")
SUITE_CLASS_RE = re.compile(r"final\s+class\s+(\w+Tests)\s*:")
PASTEBOARD_WRITE_RE = re.compile(r"NSPasteboard\.general\.(clearContents|setString|setData|writeObjects)\b")
AX_IPC_CALL_RE = re.compile(
    r"\bAXUIElement(?:CopyAttributeValue|CopyParameterizedAttributeValue|SetAttributeValue|"
    r"IsAttributeSettable|PerformAction|CopyActionNames|GetPid|CreateApplication|"
    r"CreateSystemWide|SetMessagingTimeout|CopyElementAtPosition)\s*\("
)
AX_IPC_ALLOWED = {
    "Glance/Capture/AXCaptureExecutor.swift",
    "Glance/Capture/CaptureModels.swift",
    "Glance/Panel/TextReplacer.swift",
}
SETTABLE_SINGLE_SOURCE = "Glance/Capture/CaptureModels.swift"
SECURE_SUBROLE_SINGLE_SOURCE = "Glance/Capture/ReadEligibility.swift"
KEYBOARD_TAP_RE = re.compile(r"\bCGEvent\s*\.\s*tapCreate")
GLOBAL_MONITOR_MASK_RE = re.compile(r"addGlobalMonitorForEvents\s*\(\s*matching:\s*\[([^\]]*)\]", re.S)
KEYBOARD_MASK_RE = re.compile(r"\.(?:keyDown|keyUp|flagsChanged|any)\b")
AUTO_PATH_PURITY_RE = re.compile(r"\b(?:NSPasteboard|CommandKeyTap|CGEvent|ClipboardLoan)\b")
AUTO_PATH_FILES = {
    "Glance/Capture/AccessibilityCapturer.swift",
    "Glance/Capture/AccessibilityCaptureRequest.swift",
    "Glance/Capture/CaptureCoordinator.swift",
}
LOAN_CREATE_ALLOWED = {
    "Glance/Capture/ForcedCapturer.swift",
    "Glance/Panel/TextReplacer.swift",
}
AX_TIMEOUT_DEFAULT_RE = re.compile(r"(?:timeout|axTimeout)\s*:\s*Float\s*=\s*([^,)]+)")
AX_TIMEOUT_DECL_RE = re.compile(r"\b(?:static\s+)?let\s+(\w+)\s*(?::\s*\w+\s*)?=\s*0\.6\b")
AX_TIMEOUT_FILES = (
    "Glance/Capture/AXCaptureExecutor.swift",
    "Glance/Panel/TextReplacer.swift",
)


def check_glossary_terms(root: Path, swift_files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in swift_files:
        rel = path.relative_to(root)
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if BANNED_GLOSSARY_RE.search(line):
                errors.append(
                    f"[glossary] {rel}:{lineno}: 禁止使用领域禁用词（OCR/TTFB/popover）: {line.strip()}"
                )
    return errors


def check_clipboard_loan_defer(root: Path, glance_files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in glance_files:
        rel = path.relative_to(root)
        lines = path.read_text(encoding="utf-8").splitlines()
        i = 0
        while i < len(lines):
            if LOAN_CALL_RE.search(lines[i]):
                start_line = i + 1
                depth = lines[i].count("(") - lines[i].count(")")
                j = i
                while depth > 0 and j + 1 < len(lines):
                    j += 1
                    depth += lines[j].count("(") - lines[j].count(")")
                k = j + 1
                while k < len(lines) and not lines[k].strip():
                    k += 1
                if k >= len(lines) or not LOAN_DEFER_RE.search(lines[k]):
                    errors.append(
                        f"[clipboard-loan] {rel}:{start_line}: 创建 ClipboardLoan 后下一行必须紧跟 defer {{ loan.restoreUnlessKept() }}"
                    )
                i = j + 1
            else:
                i += 1
    return errors


def check_sole_instance_suites(root: Path, test_files: list[Path]) -> list[str]:
    errors: list[str] = []
    test_sh = (root / "scripts" / "test.sh").read_text(encoding="utf-8")
    match = re.search(r"SOLE_INSTANCE_SUITES=\((.*?)\)", test_sh, re.S)
    registered_suites = set(re.findall(r'"([^"]+)"', match.group(1))) if match else set()
    existing_suites: set[str] = set()

    for path in test_files:
        text = path.read_text(encoding="utf-8")
        suites = SUITE_CLASS_RE.findall(text)
        existing_suites.update(suites)
        if path.name == "XCTestCase+SoleInstanceGuard.swift":
            continue
        if WINDOW_GUARD_RE.search(text):
            for suite_name in suites:
                if suite_name not in registered_suites:
                    errors.append(
                        f"[sole-instance] {path.relative_to(root)}: 窗口/焦点测试套件 {suite_name} 未登记到 scripts/test.sh SOLE_INSTANCE_SUITES"
                    )

    for stale_suite in sorted(registered_suites - existing_suites):
        errors.append(
            f"[sole-instance] scripts/test.sh: SOLE_INSTANCE_SUITES 包含不存在的测试套件 {stale_suite}"
        )
    return errors


FUNC_DECL_RE = re.compile(r"\bfunc\s+(\w+)\s*\(")
PASTEBOARD_VAULT_RE = re.compile(r"ClipboardVault\s*\(\s*pasteboard\s*:\s*\.general\s*\)")
PASTEBOARD_RESTORE_RE = re.compile(r"\.restore\s*\(")
PASTEBOARD_LOAN_RE = re.compile(r"ClipboardLoan\s*\(\s*pasteboard\s*:\s*\.general\s*\)")


def strip_swift_comments_and_strings(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    in_string = False
    in_multiline = False
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.append("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.append("  ")
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
            continue
        if in_multiline:
            if text[i : i + 3] == '"""':
                in_multiline = False
                out.append("   ")
                i += 3
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                out.append(" ")
                i += 1
            continue
        if in_string:
            if ch == "\\" and i + 1 < n:
                out.append("  ")
                i += 2
                continue
            if ch == '"':
                in_string = False
                out.append(" ")
                i += 1
                continue
            out.append("\n" if ch == "\n" else " ")
            i += 1
            continue
        if text[i : i + 3] == '"""':
            in_multiline = True
            out.append("   ")
            i += 3
        elif ch == '"':
            in_string = True
            out.append(" ")
            i += 1
        elif ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif ch == "/" and nxt == "*":
            block_depth = 1
            out.append("  ")
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def extract_function_bodies(stripped_text: str) -> list[tuple[str, int, str]]:
    lines = stripped_text.splitlines()
    bodies: list[tuple[str, int, str]] = []
    i = 0
    while i < len(lines):
        match = FUNC_DECL_RE.search(lines[i])
        if not match:
            i += 1
            continue
        name = match.group(1)
        start_line = i + 1
        j = i
        while j < len(lines) and "{" not in lines[j]:
            j += 1
        if j >= len(lines):
            break
        depth = 0
        chunk: list[str] = []
        k = j
        while k < len(lines):
            line = lines[k]
            chunk.append(line)
            depth += line.count("{") - line.count("}")
            if depth <= 0:
                break
            k += 1
        bodies.append((name, start_line, "\n".join(chunk)))
        i = k + 1
    return bodies


def has_pasteboard_guard(body: str) -> bool:
    return bool(
        (PASTEBOARD_VAULT_RE.search(body) and PASTEBOARD_RESTORE_RE.search(body))
        or PASTEBOARD_LOAN_RE.search(body)
    )


def check_pasteboard_hygiene(root: Path, test_files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in test_files:
        stripped = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        if not PASTEBOARD_WRITE_RE.search(stripped):
            continue
        rel = path.relative_to(root)
        bodies = extract_function_bodies(stripped)
        matched_in_func = False
        for func_name, start_line, body in bodies:
            if PASTEBOARD_WRITE_RE.search(body):
                matched_in_func = True
                if not has_pasteboard_guard(body):
                    errors.append(
                        f"[pasteboard-hygiene] {rel}:{start_line} ({func_name}): 方法内写入 NSPasteboard.general 须改用 NSPasteboard.withUniqueName() 或在该方法内用 ClipboardVault(pasteboard: .general) 恢复"
                    )
        if not matched_in_func:
            errors.append(
                f"[pasteboard-hygiene] {rel}: 写入 NSPasteboard.general 须改用 NSPasteboard.withUniqueName() 或在方法内用 ClipboardVault(pasteboard: .general) 恢复"
            )
    return errors


def check_file_line_limit(root: Path, swift_files: list[Path]) -> list[str]:
    errors: list[str] = []
    for path in swift_files:
        line_count = len(path.read_text(encoding="utf-8").splitlines())
        if line_count > MAX_LINES:
            errors.append(
                f"[file-size] {path.relative_to(root)}: {line_count} 行超过单文件 {MAX_LINES} 行上限，请按职责拆分"
            )
    return errors


def check_ax_ipc_surface(root: Path, glance_files: list[Path]) -> list[str]:
    """跨进程 AX 调用只许住在后台执行器文件；安全原语单源（原 CODING_STANDARDS AX 纪律）。"""
    errors: list[str] = []
    for path in glance_files:
        rel = path.relative_to(root).as_posix()
        raw = path.read_text(encoding="utf-8")
        stripped = strip_swift_comments_and_strings(raw)
        if AX_IPC_CALL_RE.search(stripped) and rel not in AX_IPC_ALLOWED:
            errors.append(
                f"[ax-ipc] {rel}: 跨进程 AXUIElement 调用只允许在 {'、'.join(sorted(AX_IPC_ALLOWED))}（后台串行队列 + 超时纪律），请经端口注入复用"
            )
        if rel != SETTABLE_SINGLE_SOURCE and re.search(r"\bAXUIElementIsAttributeSettable\s*\(", stripped):
            errors.append(
                f"[ax-single-source] {rel}: 可写性判定单源于 CapturedAXElement.isWritable（CaptureModels.swift），不要另写 AXUIElementIsAttributeSettable"
            )
        if rel != SECURE_SUBROLE_SINGLE_SOURCE and '"AXSecureTextField"' in raw:
            errors.append(
                f"[ax-single-source] {rel}: 密码框子角色判定单源于 ReadEligibility.subroleEligibility，不要另写 \"AXSecureTextField\" 比对"
            )
    return errors


def check_no_keyboard_monitoring(root: Path, glance_files: list[Path]) -> list[str]:
    """ADR-0003：只监听全局鼠标事件，不挂全局键盘监听、不建事件 tap。"""
    errors: list[str] = []
    for path in glance_files:
        rel = path.relative_to(root).as_posix()
        stripped = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        if KEYBOARD_TAP_RE.search(stripped):
            errors.append(
                f"[no-keyboard-monitoring] {rel}: 禁止 CGEvent.tapCreate（ADR-0003：不申请输入监控）；热键走 Carbon RegisterEventHotKey"
            )
        for mask in GLOBAL_MONITOR_MASK_RE.findall(stripped):
            if KEYBOARD_MASK_RE.search(mask):
                errors.append(
                    f"[no-keyboard-monitoring] {rel}: addGlobalMonitorForEvents 不得含键盘事件掩码（ADR-0003）: [{mask.strip()}]"
                )
    return errors


def check_auto_path_purity(root: Path, glance_files: list[Path]) -> list[str]:
    """ADR-0002：自动验证路径绝不读剪贴板、绝不合成按键。"""
    errors: list[str] = []
    for path in glance_files:
        rel = path.relative_to(root).as_posix()
        if not (rel.startswith("Glance/HintBar/") or rel in AUTO_PATH_FILES):
            continue
        stripped = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        hit = AUTO_PATH_PURITY_RE.search(stripped)
        if hit:
            errors.append(
                f"[auto-path-purity] {rel}: 自动验证/提示条路径禁止 {hit.group(0)}（ADR-0002：只走无障碍接口，强制取词只由主动意图经端口触发）"
            )
    return errors


def check_loan_occupancy(root: Path, glance_files: list[Path]) -> list[str]:
    """ADR-0002 补记：剪贴板借用必须先同步取得占用；借用创建点收敛在两个事务执行器。"""
    errors: list[str] = []
    forced = root / "Glance/Capture/ForcedCapturer.swift"
    replacer = root / "Glance/Panel/PanelReplacementModule.swift"
    for path in glance_files:
        rel = path.relative_to(root).as_posix()
        stripped = strip_swift_comments_and_strings(path.read_text(encoding="utf-8"))
        if LOAN_CALL_RE.search(stripped) and rel not in LOAN_CREATE_ALLOWED:
            errors.append(
                f"[loan-occupancy] {rel}: ClipboardLoan 只允许在 ForcedCapturer / TextReplacer 内创建（先经 ClipboardLoanAccess 占用，ADR-0002）"
            )
    if forced.exists() and "acquire(.forcedCapture)" not in strip_swift_comments_and_strings(forced.read_text(encoding="utf-8")):
        errors.append("[loan-occupancy] Glance/Capture/ForcedCapturer.swift: 强制取词必须在快照前 acquire(.forcedCapture)（ADR-0002）")
    if replacer.exists() and "acquire(.replacement)" not in strip_swift_comments_and_strings(replacer.read_text(encoding="utf-8")):
        errors.append("[loan-occupancy] Glance/Panel/PanelReplacementModule.swift: 替换必须在任务启动前 acquire(.replacement)（ADR-0002）")
    return errors


def check_ax_timeout_single_source(root: Path, glance_files: list[Path]) -> list[str]:
    """AX 消息超时单源：0.6s 只声明一次，执行器/替换器默认值必须直接引用该声明（禁字面量与表达式漂移）。"""
    errors: list[str] = []
    decls = []
    for path in glance_files:
        for m in AX_TIMEOUT_DECL_RE.finditer(path.read_text(encoding="utf-8")):
            decls.append((path.relative_to(root).as_posix(), m.group(1)))
    if len(decls) != 1:
        errors.append(
            f"[ax-timeout-single-source] Glance/ 内 0.6s 超时声明必须恰好一处，当前 {len(decls)} 处: {decls}"
        )
        return errors
    name = decls[0][1]
    for rel in AX_TIMEOUT_FILES:
        path = root / rel
        if not path.exists():
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            if re.match(r"\s*(?:(?:public|private|internal|fileprivate|open)\s+)?(?:static\s+)?(?:let|var)\b", line):
                continue
            for expr in AX_TIMEOUT_DEFAULT_RE.findall(line):
                expr = expr.strip()
                if not re.fullmatch(r"[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*", expr) or expr.split(".")[-1] != name:
                    errors.append(
                        f"[ax-timeout-single-source] {rel}: 默认值 `{expr}` 必须直接引用单源 {name}（禁止字面量或 +/* 等表达式漂移）"
                    )
    return errors


root = Path(sys.argv[1])
glance_files = sorted((root / "Glance").rglob("*.swift"))
test_files = sorted((root / "GlanceTests").rglob("*.swift"))
all_swift_files = glance_files + test_files

errors = (
    check_glossary_terms(root, all_swift_files)
    + check_clipboard_loan_defer(root, glance_files)
    + check_sole_instance_suites(root, test_files)
    + check_pasteboard_hygiene(root, test_files)
    + check_file_line_limit(root, all_swift_files)
    + check_ax_ipc_surface(root, glance_files)
    + check_no_keyboard_monitoring(root, glance_files)
    + check_auto_path_purity(root, glance_files)
    + check_loan_occupancy(root, glance_files)
    + check_ax_timeout_single_source(root, glance_files)
)

if errors:
    print("静态结构守卫未通过：", file=sys.stderr)
    for err in errors:
        print(f"  {err}", file=sys.stderr)
    sys.exit(1)
PY
