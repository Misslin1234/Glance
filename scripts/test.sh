#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -n "${GLANCE_DERIVED_DATA:-}" ]]; then
  DERIVED_DATA="$GLANCE_DERIVED_DATA"
else
  GIT_DIR="$(git -C "$ROOT_DIR" rev-parse --git-dir 2>/dev/null || echo ".git")"
  GIT_COMMON_DIR="$(git -C "$ROOT_DIR" rev-parse --git-common-dir 2>/dev/null || echo ".git")"
  if [[ "$GIT_DIR" != "$GIT_COMMON_DIR" ]]; then
    DERIVED_DATA="$HOME/Library/Developer/Xcode/DerivedData/Glance-Worktree-$(basename "$ROOT_DIR")"
  else
    DERIVED_DATA="$HOME/Library/Developer/Xcode/DerivedData/Glance-Local"
  fi
fi

SOLE_INSTANCE_SUITES=(
  "TranslationPanelLifecycleTests"
  "TranslationPanelTransitionTests"
  "TranslationPanelScreenshotTests"
  "TranslationPanelResizeTests"
  "FollowUpWindowTests"
  "OnboardingWindowTests"
  "NativePermissionReviewTests"
  "AppAppearanceTests"
  "CaptureResultPanelTests"
  "SettingsWindowViewTests"
  "SettingsNavigationRailTests"
  "RegionClampTests"
  "RegionSelectWindowControllerTests"
  "ScreenshotCoordinatorTests"
  "ScreenshotCoordinatorIntegrationTests"
  "InputTranslationTests"
  "HintBarControllerTests"
  "PanelKeyRoutingTests"
  "PanelPresentationTests"
  "PanelDictionaryPresentationTests"
  "FavoritesTests"
)

XCODE_ARGS=()
NEEDS_SOLE_INSTANCE=false

if [[ $# -eq 0 ]]; then
  NEEDS_SOLE_INSTANCE=true
else
  for arg in "$@"; do
    case "$arg" in
      -only-testing:*)
        XCODE_ARGS+=("$arg")
        target="${arg#-only-testing:}"
        ;;
      GlanceTests)
        XCODE_ARGS+=("-only-testing:GlanceTests")
        target="GlanceTests"
        ;;
      GlanceTests/*)
        XCODE_ARGS+=("-only-testing:$arg")
        target="$arg"
        ;;
      *Tests*|-*)
        if [[ "$arg" == -* ]]; then
          XCODE_ARGS+=("$arg")
          target=""
        else
          XCODE_ARGS+=("-only-testing:GlanceTests/$arg")
          target="GlanceTests/$arg"
        fi
        ;;
      *)
        XCODE_ARGS+=("-only-testing:GlanceTests/$arg")
        target="GlanceTests/$arg"
        ;;
    esac

    for suite in "${SOLE_INSTANCE_SUITES[@]}"; do
      if [[ "$target" == "GlanceTests" || "$target" == *"/$suite"* || "$target" == "$suite"* ]]; then
        NEEDS_SOLE_INSTANCE=true
      fi
    done
  done
fi

running_glance_pids() {
  pgrep -alf "/Glance[.]app/Contents/MacOS/Glance" \
    | grep -v "$DERIVED_DATA" \
    | awk '{print $1}' \
    | paste -sd ',' - || true
}

if [[ "$NEEDS_SOLE_INSTANCE" == true ]]; then
  while true; do
    pids="$(running_glance_pids)"
    if [[ -z "$pids" ]]; then
      break
    fi

    if [[ "${CI:-}" == "true" || "${NONINTERACTIVE:-}" == "1" || ! -t 0 ]]; then
      echo "检测到正在运行的日常 Glance (PID: $pids)，请先退出后再运行窗口测试。" >&2
      exit 1
    fi

    if ! osascript -e "display dialog \"检测到日常 Glance (PID: $pids) 正在运行，会干扰译文面板等窗口测试的焦点状态。\n\n请先退出菜单栏里的 Glance，再点击「已退出，继续测试」。\" with title \"Glance 测试预检\" buttons {\"取消\", \"已退出，继续测试\"} default button \"已退出，继续测试\" cancel button \"取消\" with icon caution" >/dev/null 2>&1; then
      echo "用户取消测试：日常 Glance (PID: $pids) 仍在运行。" >&2
      exit 1
    fi
  done
fi

cd "$ROOT_DIR"
"$ROOT_DIR/scripts/check-glossary.sh"

exec xcodebuild test \
  -quiet \
  -project Glance.xcodeproj \
  -scheme Glance \
  -destination 'platform=macOS,arch=arm64' \
  -parallel-testing-enabled NO \
  -derivedDataPath "$DERIVED_DATA" \
  ${XCODE_ARGS[@]+"${XCODE_ARGS[@]}"}
