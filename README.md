# Glance

Glance 是一款 macOS 原生划词翻译、离线查词与大模型解释工具。在任意应用选中文字后，选区旁会弹出非激活提示条，点击即可发起流式翻译、通俗解释、自定义动作或多轮追问。

## 核心功能

### 多入口取词
- **划选提示条**：在任意应用中拖选或双击文字，选区旁弹出非激活提示条，内置"译"与"释"，并支持最多 3 个自定义动作。划选验证阶段会预热连接并预判语言，缩短等待时间。
- **兜底热键与强制取词**：遇到未完整实现无障碍接口的应用时，按下全局兜底热键可直接取词。无障碍读取为空时通过模拟 `⌘C` 强制取词，并由剪贴板借用事务在操作后还原原有剪贴板内容。
- **截图取词**：支持多显示器冻结底图、悬停窗口高亮、局部放大镜与空格平移选区，按 `D` 可锁定固定屏幕区域以便反复重抓。默认通过 Apple Vision 本地识字再交由文本模型翻译，也可切换为多模态看图。
- **输入翻译**：独立输入窗口支持直接输入或粘贴最高 30,000 字符的长文翻译，完成后可从面板返回继续编辑。

### 非激活译文面板
- **不抢占源应用焦点**：译文面板采用非激活浮动窗口，点击外部、拖动位置或切换应用均保留当前译文与流式请求，需要常驻时可钉住置顶。
- **自动语言方向与原文替换**：本机识别源语言并自动解析目标语言，支持单次会话内纠正源语言或切换目标语言重译。取词来源为可编辑控件时，审阅翻译结果后可一键回写替换原文。
- **阅读偏好与收藏**：支持在设置中以 1pt 步进调节 `-2pt` 到 `+8pt` 的全局阅读字号偏移、macOS 系统朗读（自动跳过代码块）以及翻译收藏（`⌘S`）与检索。

### 通俗解释与多轮追问
- **通俗解释（"释"）**：面向概念、术语、代码片段与报错生成结构化解释。
- **独立追问窗口**：点击解释结果下方的"继续问"可打开独立追问窗口，围绕固定原文与初始解释进行多轮问答，单条问题支持最高 30,000 字符，且不受译文面板关闭或新取词影响。

### 离线词典、多服务方案与术语表
- **本地离线词典**：内置高频英文核心词库（基于 ECDICT 压缩的约 8.5 万词条，支持词形还原、音标、词频标签与中英释义），未配置大模型也可即时查词。可在 **设置 → 翻译** 按需下载完整 ECDICT 词库（约 77 万词条）。
- **多服务方案**：支持配置多套 OpenAI 兼容或 Anthropic 兼容接口，API Key 存于 macOS Keychain。支持草稿测试连接、Anthropic 最大输出容量读取以及面板顶部快速切换服务。
- **全局术语表**：维护"原文到指定译文"的整词匹配规则，按目标语言或全语言生效，并自动跳过代码块。

## 界面预览

| 译文面板 | 解释追问窗口 |
| :---: | :---: |
| ![译文面板](docs/assets/translation-panel.png) | ![解释追问窗口](docs/assets/follow-up-light.png) |

| 通用设置（浅色） | 翻译服务设置（深色） |
| :---: | :---: |
| ![通用设置](docs/assets/settings-general-light.png) | ![翻译服务设置](docs/assets/settings-services-dark.png) |

| 划选提示条（内置动作与自定义动作） |
| :---: |
| ![划选提示条](docs/assets/hint-bar-dark.png) |

## 快速开始

### 系统要求
- macOS 26.0 或更高版本（Apple Silicon `arm64`）

### 下载安装包（推荐，无需 Xcode）
1. 前往 [GitHub Releases](https://github.com/Misslin1234/Glance/releases/latest) 下载最新的 `Glance-*-arm64.dmg`。
2. 打开 `.dmg`，将 `Glance.app` 拖入 `Applications` 文件夹。
3. 当前开源安装包使用 ad-hoc 签名，未经 Apple 公证。首次启动前请在终端执行一次放行命令：

```sh
xattr -dr com.apple.quarantine /Applications/Glance.app
```

4. 启动 Glance 并按引导授予所需权限。如果后续覆盖更新 ad-hoc 版本后划词无反应，请在 **系统设置 → 隐私与安全性 → 辅助功能** 中移除并重新勾选 Glance。

### 权限说明

| 权限 | 是否必需 | 用途与边界 |
| --- | --- | --- |
| **辅助功能 (Accessibility)** | 必需 | 读取活跃应用选中文字、定位提示条与替换原文。遇到系统安全输入或密码框时永不读取。 |
| **屏幕录制 (Screen Recording)** | 可选 | 仅在主动触发截图取词时捕获单帧冻结底图，取消或完成后立即释放，不后台录屏。 |

### 配置大模型服务
查词可离线直接使用。整句翻译、解释、追问与截图翻译需要配置模型服务。

1. 打开菜单栏 Glance 图标，进入 **设置… → 翻译服务**。
2. 选择 **OpenAI 兼容** 或 **Anthropic 兼容**，填写服务地址、模型名称与 API Key。
3. 点击 **测试连接** 验证配置，确认无误后点击 **保存** 并设为默认方案。

## 从源码构建与测试

如果你需要修改代码、运行测试或用自己的 Apple Development 证书签名（避免本地反复重编后重新勾选权限），需要安装 Xcode 26 或更高版本。

### 签名配置
项目默认在 [Config/Signing.xcconfig](Config/Signing.xcconfig) 使用 ad-hoc 签名，克隆仓库后无需 Apple Developer 账号即可直接编译和测试。

如需保留跨次编译的辅助功能与屏幕录制权限，可复制本地签名模板并填入你的 Team ID（该文件已被 `.gitignore` 忽略）：

```sh
cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
```

### 运行测试
[scripts/test.sh](scripts/test.sh) 会先运行静态规范检查 [scripts/check-glossary.sh](scripts/check-glossary.sh)，再调用 `xcodebuild test`：

```sh
# 运行单个测试套件
./scripts/test.sh HintBarCoordinatorTests

# 运行全量回归测试（窗口测试要求先退出正在运行的日常 Glance）
./scripts/test.sh
```

### 构建 Release 应用

```sh
xcodebuild build \
  -project Glance.xcodeproj \
  -scheme Glance \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Glance-Local" \
  SWIFT_STRICT_CONCURRENCY=complete
```

### 打包 DMG 与公证
发布安装包可使用 [scripts/release.sh](scripts/release.sh)：

```sh
# 无需 Apple Developer 证书，打包 ad-hoc 签名 DMG
./scripts/release.sh --ad-hoc

# 使用 Developer ID 签名、Apple 公证并打包 DMG
DEVELOPER_ID_APPLICATION="Developer ID Application: Your Name (TEAMID)" \
DEVELOPMENT_TEAM="TEAMID" \
NOTARY_KEYCHAIN_PROFILE="glance-notary" \
./scripts/release.sh
```

本地使用个人证书仅生成未公证 DMG 时可传入 `--skip-notarize`。推送 `v*` 标签（例如 `v0.1.0`）时，[.github/workflows/release.yml](.github/workflows/release.yml) 会自动构建 ad-hoc 签名 DMG 并发布到 GitHub Releases。

## 许可证与第三方致谢

本项目源码采用 [MIT License](LICENSE) 开源。

内置离线词典数据与可选完整词典源自 [skywind3000/ECDICT](https://github.com/skywind3000/ECDICT)（MIT License），完整第三方版权声明见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。
