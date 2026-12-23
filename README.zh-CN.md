# Window Strip

[English](README.md) | 中文

仿台前调度的窗口缩略图条：每块屏幕左边常驻一列实时窗口缩略图。窗口照常叠放在原处，点一张卡片，就把那一个窗口提到最前面。

![Window Strip](docs/screenshot.png)

需要 macOS 14 或更高版本，Apple 芯片和 Intel 芯片都支持。使用时请关掉系统自带的台前调度，因为台前调度会把当前组以外的窗口都收起来。

## 安装

1. 从[最新版本](https://github.com/KILLY000/window-strip/releases/latest)下载 `Window-Strip.zip` 并解压。
2. 把 `Window Strip.app` 拖进「应用程序」。
3. 第一次打开会被 macOS 拦下：先双击一次，再到「系统设置 → 隐私与安全性」里点「仍要打开」（macOS 14 上右键点它选「打开」）。发布包是自签名、未公证的。
4. 按下表开两个权限。

想开机自动启动，在「系统设置 → 通用 → 登录项」里添加它。

### 权限

| 权限 | 位置 | 用途 |
|------|------|------|
| 辅助功能 | 系统设置 → 隐私与安全性 → 辅助功能 | 把点中的窗口提到最前面 |
| 录屏与系统录音 | 系统设置 → 隐私与安全性 → 录屏与系统录音 | 截取缩略图；开好后退出并重新打开应用 |

没有录屏权限时，卡片显示应用图标，不显示窗口画面。发布包用固定证书签名，两个权限授权一次后更新版本会保留；第一个证书签名版需要重新授权一次。

## 使用

- 每块屏幕各有一列，只显示这块屏幕上的窗口。每个窗口一张卡，同一应用的两个窗口（比如 Chrome 的两个 profile）就是两张卡。
- 最前面的窗口「在台上」，没有卡片。点一张卡片，它的窗口就到最前面；你离开的那个窗口占住刚点的那张卡的位置。
- 鼠标停在卡片上，卡片放大、变得不透明，下方显示窗口标题。
- 缩略图条贴在桌面上方，普通窗口会盖住它。有窗口压到它时它会滑走；鼠标在屏幕最左边停一下，它会浮到所有窗口上面。卡片以外的区域不拦截点击，会穿透到下面的内容。
- 菜单栏图标（三张卡片加两个叠放的窗口）只有一项：退出。

### 录屏提示

每截取一次窗口画面，菜单栏的录屏提示都会亮，用哪种截图接口都一样，最后一次截图后 10–20 秒熄灭。Window Strip 只在这几种时候截图：窗口第一次出现在缩略图条里、一个窗口退到后面、鼠标碰到某张卡（只截这一张）、缩略图条重新出现。所以录屏提示只在切换窗口前后亮一会儿。

## 从源码编译

需要 Xcode 命令行工具和一个 Apple Development 证书（在 Xcode 里用 Apple ID 免费获取）。

```sh
./build.sh   # 用 scripts/bundle.sh 打包，复制到 /Applications 并重启应用
```

`build.sh` 按这个顺序选签名证书：环境变量 `WINDOW_STRIP_IDENTITY`；已安装那份程序用的证书；钥匙串里第一个 Apple Development 证书。证书不变，辅助功能和录屏权限在重新编译后仍然有效；/Applications 里的程序原地替换，登录项也继续有效。

可调参数（卡片大小、倾斜、弹簧动画、边缘停留时间）都在 `Sources/main.swift` 开头的 `Config` 里。

`scripts/screenshot.sh` 用一列真实的缩略图条加上虚构的窗口，生成 `docs/screenshot.png`（`scripts/demo.swift`，用 `-D DEMO` 编译）；运行它的终端需要录屏权限。

### 图标

`design/icon/icon.py` 画图标：三张斜着的卡片，旁边两个叠放的窗口。它把 SVG 源文件写进 `design/icon/`，加 `--icns` 时再生成 `Resources/AppIcon.icns`（需要 `pip install cairosvg`）。16 和 32 像素用简化版，去掉后面的窗口和标题栏。菜单栏图标是同一个简化版加上后面的窗口，在代码里画成模板图（`Sources/main.swift` 里的 `MenuBarIcon`）。

### 自动编译和发布

- `.github/workflows/build.yml`：每次推送和每个 PR，都在 macOS 上编译 `Sources/main.swift`。
- `.github/workflows/release.yml`：推送 `vX.Y.Z` 形式的 tag 时，用 `scripts/bundle.sh` 打出通用版应用，用 Secrets 里固定自签名证书（`MACOS_CERT_P12_BASE64`、`MACOS_CERT_P12_PASSWORD`）签名，以 `Window-Strip.zip` 发布为 `vX.Y.Z` 版本。手动运行时只打包成运行产物，不发布。

## 实现方式

| 部分 | 机制 |
|------|------|
| 窗口列表 | `CGWindowListCopyWindowInfo`，取普通应用在屏幕上的第 0 层窗口，从前到后，每 0.4 秒查一次。排除 Docky 这类 Dock 替代品，也排除辅助功能里不算标准窗口或对话框的窗口（比如 Electron 应用藏在后面的无标题底板窗口） |
| 缩略图 | SkyLight 的 `SLSHWCaptureWindowList`（AltTab 的做法），失败时退回 `CGWindowListCreateImage`；两者都用 `dlsym` 取得，一次截一个窗口，缩到 640 像素宽 |
| 提前窗口 | SkyLight 的 `_SLPSSetFrontProcessWithOptions`，加一条合成的「设为主窗口」事件（AltTab 的做法），再调 `AXRaise`；都不行时退回普通的激活应用 |
| 缩略图条窗口 | 无边框、不抢焦点的 `NSPanel`，层级在桌面图标之上一层；从屏幕边缘叫出时升到 `.floating` |

私有接口（`_AXUIElementGetWindow`、SkyLight、`CGWindowListCreateImage`）在 macOS 更新后可能失效，每次系统更新后检查一下缩略图和点击切换。

## 台前调度的外观参数

卡片的几何、透明度和动画用的是 [eugene-tea/stage-manager](https://github.com/eugene-tea/stage-manager) v1.10.2（MIT）在 2560 × 1440 pt 屏幕上实测苹果台前调度得到的数值，对应 `Sources/main.swift` 开头的 `Config` 常量。

- 每块屏幕一个 3D 场景：卡片绕左边缘往后转 47.9°（左边缘离屏幕边 15 pt），视点在卡片左边线、屏幕垂直中线上，距离 2260 pt。
- 所有窗口按同一比例缩小（和屏幕一样高的窗口对应 161 pt 高的卡片），卡片最矮 97 pt；卡片间距 29.5 pt；1410 pt 高的屏幕最多放 6 张。
- 平时画面 78% 不透明，底下是压暗到 78% 的壁纸；悬停时变成完全不透明，并以中心放大 11%，弹簧动画约 400 ms 停稳；按下时缩到 98.7%，用时 100 ms。
- 圆角 8 pt，0.5 pt 宽、18% 不透明的白边，阴影模糊 1 pt / 不透明度 30% / 向下 1 pt；应用图标 38 pt，中心在卡片左下角往右、往下各 10.5 pt。
- 卡片换位置、缩略图条滑出 286 pt，都用临界阻尼弹簧（刚度 289 和 282）。
- 点卡片时，截图从卡片展开成窗口大小、同时转正（弹簧刚度 272），落定时提前窗口。
- 被盖住时，鼠标在屏幕左边停 0.13 秒，缩略图条会浮到所有窗口上面；鼠标离开卡片区域 0.5 秒后它再滑走。

## 许可证

MIT，见 [LICENSE](LICENSE)。台前调度的实测参数来自 eugene-tea/stage-manager（MIT）；提前窗口和截图的接口用法参考了 [alt-tab-macos](https://github.com/lwouis/alt-tab-macos)。
