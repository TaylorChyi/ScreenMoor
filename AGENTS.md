# ScreenMoor · Project guide / 项目指南

[中文介绍](README.md) · [English overview](README.en.md) · [第三方组件与许可](THIRD-PARTY-NOTICES.md)

## Project boundaries / 项目边界

- **投屏中断授权**　定位问题、修改、测试或更新 ScreenMoor 时，已获长期授权直接结束本应用的投屏。无需预查投屏状态、等待投屏结束或再次征求确认。优先调用 `pura_window` 的 `stop`，必要时可提权强制结束投屏。检查和构建通过后直接原位更新、静默重启并验证。仍须保护文件传输、照片导入、未保存工作和其他应用。
- Use `origin/main` at [TaylorChyi/ScreenMoor](https://github.com/TaylorChyi/ScreenMoor) for development. Treat `taxiao213/uniscrcpy` as read-only. The original checkout includes local files and vendor binaries. Keep its Git history separate from this source repository. 日常提交和推送使用自有仓库，上游仅供参考。原开发历史、真机资料和厂商组件仅留在本机。
- This is an independent open source Mac app derived from taxiao213/uniscrcpy [revision 850da23](https://github.com/taxiao213/uniscrcpy/tree/850da232bde10332403071f3490d6f0f25acb160). Keep `LICENSE` and `THIRD-PARTY-NOTICES.md` with distributions. 本项目独立维护，保留上游许可和第三方声明。
- Swift handles workspace and mirror sessions, HDC, MTP, gallery indexing, PhotoKit and stdio MCP. The phone extension is compiled from C. 主要入口见 `src/main/swift/Backend*.swift`、`src/main/swift/NativeMirror*.swift`、`src/capture/ScreenMoorCapture.c`、`scripts/`。
- Keep changes within the requested scope. Preserve user media, import receipts, unrelated working files and staged changes. Do not publish bundled Huawei components. 修改前核对仓库状态、相关源码和脚本，只提交自己验证的文件。
- Distinguish source review, isolated tests, a successful build, local installation, the first USB frame, a new Photos import and user acceptance. A finished scan is not proof of a new import. 源码、测试、构建、真机和用户验收分别报告。
- A connected phone can expose private filenames, media metadata and selected originals. Use one authorized USB target and keep private identifiers and contents out of logs. 真机和照片检查应遵守用户授权范围。
- Keep both READMEs focused on everyday use. Document build steps, tools and technical limits here. 中英文 README 同步调整，保留示例标注和上游署名。技术说明集中在此文件。

<a name="setup"></a>

## 1　准备环境 / Prerequisites

开发和离屏检查使用 Apple Silicon Mac、macOS 27、Xcode 27（Swift 和 Clang）和 Python 3。安装包还需要 OpenHarmony 原生工具链，用于从源码交叉编译手机端 arm64 扩展。仅在构建或测试可选的投屏桥时需要完整 JDK 26，无需 Maven。在源码根目录运行下列命令。

Use Apple Silicon, macOS 27, Xcode 27 with Swift and Clang, and Python 3 for development. Packaging also requires the OpenHarmony native toolchain to cross-compile the arm64 phone extension. Only the optional mirror bridge requires a full JDK 26. Maven is unnecessary. Run these commands at the repository root.

```sh
xcrun --sdk macosx --show-sdk-version
scripts/install-puralink.sh check
```

`check` 离屏验证 Swift 工作台、投屏、USB 监听、设备通信、文件与图库、照片同步、MCP 和 C 采集扩展。使用合成设备和临时目录，无需厂商组件。不会安装应用，也不能证明真机连接或照片导入成功。

The offscreen checks exercise the workspace, USB watcher, mirror, Swift services and C capture extension using simulated devices and temporary directories. They require no vendor binaries or installation. Verify physical connections and Photos imports separately.

### 2.0 原生服务 / Native services

`ScreenMoorCore --desktop` 通过私有管道与工作台通信。USB 事件来自 IOKit，HDC 负责设备命令，MTP 只读取匹配手机的公共文件。`--mcp` 直接启动 Swift 标准输入输出服务。图库扫描与导入分开，沿用原有导入回执和系统图库配置。

`ScreenMoorCore` runs the workspace service and MCP in Swift. It handles device selection, file and gallery requests, session state and the existing import receipts. The AppKit mirror decodes independent JPEG frames with ImageIO and retains VideoToolbox for H.264. Core Image rotates the Mac view when device rotation is unavailable.

自研投屏通过 HDC 传入临时扩展，使用 [OpenHarmony UiTest C 接口](https://github.com/openharmony/testfwk_arkxtest/blob/master/uitest/addon/extension_c_api.h)获取连续画面和逐点触摸。用户无需安装手机应用。扩展只连接本机回环端口，握手成功后删除扩展文件。连续采集路径均不可用时，兼容模式用 `snapshot_display` 逐帧读取。每次在手机调试临时目录中短暂写入一张 JPEG，传输前移除文件名，不进入相册。Mac 只在内存里解码，用户主动截图时才会保存。画面静止时减少请求。拖动在松手后执行，旋转可能仅影响 Mac 画面。轮询隐私状态有延迟，请在打开敏感内容前结束投屏。

The temporary UiTest extension streams frames and accepts individual touch events over a session-specific USB reverse connection. ScreenMoor removes the extension after connecting. If all streaming options fail, snapshot mode reads one JPEG at a time from a private temporary directory on the phone. It unlinks the image before transfer and keeps frames in Mac memory unless you explicitly save a screenshot. Static screens reduce polling. Drags take effect on release and rotation may affect only the Mac view. Stop mirroring before opening sensitive content. Privacy checks can lag.

`scripts/check-backend-package.py` 检查原生可执行文件、许可、USB 依赖和扩展入口，仅允许可选的 `MirrorSDK` 子目录包含指定 JVM 组件。通过 `activity.videoBackend` 区分投屏路径，SDK 模式带有 `-SDK` 后缀，自研扩展为 `ImageIO-JPEG`，兼容模式为 `ImageIO-JPEG-Snapshot`。保留适用的许可和第三方声明，核实来源与真机功能后再调整署名。

The bundle audit verifies native executables, notices, USB components and extension entry points. It confines JVM components to the optional MirrorSDK directory. Check `activity.videoBackend` for the `-SDK` or `-Snapshot` suffix and use `decodedFrames` and `droppedFrames` to measure playback. Retain attribution pending provenance and device checks.

逐项复验 USB 自动接入和重连、锁屏和隐私保护、横竖屏和小窗、键鼠与剪贴板、截图和拖放、文件与图库、照片导入和去重、双语与主题、MCP。分别记录离屏测试和真机结果。

`check` also runs Swift 6 AppKit tests offscreen and starts a test helper in `--probe` mode with synthetic HDC and video. This mode skips window presentation, input and clipboard changes. It exercises the private pipe, protection, recovery, frame counters and shutdown on EOF. Never record private phone frames, text or identifiers in test fixtures.

### 源码自检 / Source checks

新增文件请维护 [Swift 编译清单](scripts/workspace-sources.sh)和[源码导出规则](scripts/export-screenmoor-source.py)。在仓库运行以下命令，审计当前提交或在 `target/` 生成仅含已审核路径的本地源码包。未提交的改动不会进入包。没有外部上传。媒体需另行目检。详见[参与开发](CONTRIBUTING.md)。

Keep the [Swift inputs](scripts/workspace-sources.sh) and [source export rules](scripts/export-screenmoor-source.py) in sync. Run these commands in the repository to audit HEAD or write a new local archive under `target/`. They exclude uncommitted edits and perform no upload. Review media separately. See [Contributing](CONTRIBUTING.md).

```sh
python3 scripts/test-source-export.py
python3 scripts/export-screenmoor-source.py --check
python3 scripts/export-screenmoor-source.py
```

<a name="components"></a>

## 2　补齐设备依赖 / Device components

请从你有权使用的工具链取得匹配版本，把下列必需文件和选用的组件放到指定位置。组件来源和许可见[第三方说明](THIRD-PARTY-NOTICES.md)。本项目不提供这些文件或含这些组件的应用下载。

Supply these files from a compatible toolchain you are authorized to use. They are excluded from the source package. Consult the [component notices](THIRD-PARTY-NOTICES.md) before building or distributing anything.

| Component | Exact path |
| --- | --- |
| HarmonyOS Device Connector for macOS arm64 | `src/main/resources/hdc/mac-arm64/hdc` |
| Matching libusb | `src/main/resources/hdc/mac-arm64/libusb_shared.dylib` |
| Optional hosScrcpy 1.0.20-beta | `src/main/resources/lib/hosScrcpy-1.0.20-beta.jar` |

`SCREENMOOR_MIRROR_SDK=auto` 是默认值。有本地 JAR 时，构建会核对指定版本的 SHA-256，并用 JDK 26 的 jlink 生成独立运行时。可用 `PURALINK_JAVA_HOME` 指向 JDK。缺少 JAR 时只构建自研版。设为 `off` 可强制禁用 SDK，设为 `required` 可在缺少 JAR 时中止构建。单独运行 `bash scripts/build-mirror-sdk.sh check` 测试桥接协议，无需厂商组件。

The default `auto` mode includes the SDK only when its local JAR is present. It checks the expected SHA-256 and uses JDK 26 to build a private runtime. Set `PURALINK_JAVA_HOME` to the JDK if needed. Set `SCREENMOOR_MIRROR_SDK` to `off` for a Java-free build or `required` to fail without the JAR. The bridge tests run without the JAR using `bash scripts/build-mirror-sdk.sh check`.

含 SDK 的版本通过独立子进程获取 H.264 视频、请求关键帧、发送实时触摸和旋转指令。未配置签名工具时优先使用 SDK，避免每次打开都等待被拒的扩展。配置签名工具时优先尝试自研扩展。流启动失败或中断后尝试另一条可用路径。锁屏或隐私遮挡只暂停投屏，恢复后保留原路径。

The isolated SDK process handles H.264 capture, keyframe requests, live touch and rotation. SDK builds prefer it unless a capture signer is configured, in which case the extension runs first. An interrupted stream can switch to the other available provider. Privacy pauses retain the current preference.

构建脚本查找 DevEco Studio 的 `Contents/sdk/default/openharmony/native`。可用 `SCREENMOOR_OHOS_NATIVE` 指定包含 `llvm` 与 `sysroot` 的目录。如需设备认可的二进制签名，可设置 `SCREENMOOR_CAPTURE_SIGNER` 为本地签名工具的绝对路径，接收输入和输出文件路径两个参数。签名资料仅留本机。签名成功不保证手机允许加载。

The build looks for the native SDK in DevEco Studio. Set `SCREENMOOR_OHOS_NATIVE` to its directory containing `llvm` and `sysroot` if necessary. If you have an authorised signing tool, set `SCREENMOOR_CAPTURE_SIGNER` to its absolute path. It receives the input and output paths as separate arguments. Keep signing material local. The phone decides which extensions it accepts.

## 3　安装与接入 / Install and connect

结束传输并退出旧版后执行安装。默认使用钥匙串中唯一有效的 Apple Development 证书。若有多张，用 `~/.puralink/signing-identity` 指定 40 位十六进制证书指纹。证书不可用或不满足旧版开发者签名要求时会保留原应用。脚本验证签名和安装副本，更新到 `~/Applications/ScreenMoor.app` 并静默启动。安装完成后打开 ScreenMoor 或重新插入手机。脚本名和本地配置沿用早期项目标识 PuraLink。

Finish transfers and quit any previous instance. The build uses the sole valid Apple Development certificate in the keychain. If several are available, specify the 40-digit hexadecimal fingerprint in `~/.puralink/signing-identity`. An unavailable certificate or a build incompatible with the previous developer signature stops the update before replacement. The installer verifies the app, installs to `~/Applications/ScreenMoor.app` and starts it quietly. Open ScreenMoor or reconnect the phone to begin. Scripts and data paths retain the original PuraLink identifier.

```sh
scripts/install-puralink.sh
```

在一台华为鸿蒙手机上开启开发者选项和 USB 调试，用数据线连接并允许这台 Mac 调试。解锁手机，停留在普通桌面等待首帧。如果只支持 Android ADB，或只有无线调试连接，自动接入不会触发。

Enable developer options and USB debugging on one Huawei HarmonyOS phone. Use a USB data cable, approve this Mac, unlock and wait on the home screen. Automatic detection requires a physical HDC connection. ADB-only and wireless connections are excluded.

在手机的 USB 连接方式中选「传输文件」，选错后拔线重连再选。投屏和浏览文件可同时使用。公共文件子目录、预览和下载优先用只读 MTP。HDC 负责投屏、公共根目录、路径与版本校验、写入及读取回退。若手机仅提供 32 位偏移，触及 4 GiB 及以上位置的预览块自动通过 HDC 读取。不要重置整台 USB 设备来恢复 MTP。

Choose **File transfer** in the phone’s USB options. If another mode was selected, reconnect the cable and choose File transfer. Mirroring and browsing can run together. Public subfolders, previews and downloads prefer read-only MTP. HDC handles mirroring, the public root, path and version checks, writes and read fallback. On phones with 32-bit MTP offsets, preview blocks reaching or exceeding 4 GiB use HDC. Never reset the composite USB device to recover MTP.

测试插线自动投屏时，先在手机桌面等待。手机锁定、检测到保护或无法核实窗口状态时会等待。启动前和投屏中按焦点窗口 ID 核对 isPrivacyMode。部分页面不报告保护，因此保留微信保护。轮询提示有延迟，不能替代系统保护。模拟器不会触发自动接入。手动结束投屏后，按 ⌘P 重开。

To test automatic mirroring, start on the phone’s home screen. ScreenMoor waits on lock, protection or unknown window status. It checks isPrivacyMode for the focused window before and during mirroring. Some pages do not report protection, so the WeChat guard remains. Polling can lag and cannot replace system protection. Emulators do not trigger automatic connection. After manually closing the mirror, press ⌘P to reopen it.

<a name="watcher"></a>

### USB 登录监听 / Optional login watcher

应用运行时可自动接入。若要在退出后插线唤起，请安装一次登录监听器。此后运行 `scripts/install-puralink.sh` 时，安装器会校验并同步监听器、HDC 和 libusb，重新加载已启用的服务。手机在更新前已接入时也会自动检测。未安装的监听器不会自动安装，系统停用的服务保持停用。

A running app handles new connections. Install the login watcher once to launch ScreenMoor on USB attachment after quitting. Subsequent updates via `scripts/install-puralink.sh` verify and refresh the watcher, HDC and libusb. The installer restarts an enabled watcher and checks for an already connected phone. It preserves the choice to leave the watcher uninstalled or disabled.

| Optional user LaunchAgent | Command |
| --- | --- |
| 登录后监听 USB / Enable detection at login | `scripts/install-puralink-watch.sh install` |
| 查看状态 / Inspect | `scripts/install-puralink-watch.sh status` |
| 移除监听 / Disable | `scripts/install-puralink-watch.sh uninstall` |

<a name="photos"></a>

## 4　自动导入 / Apple Photos

在「照片」设置中确认当前系统照片图库及实际位置。把该图库的完整绝对路径单独写入 `~/.puralink/photos-library.path`，不加引号，不用缩写路径。以下示例只适用于默认目录、文件名完全相同的情况。已有配置不会被覆盖。

Check the System Photo Library in Photos settings. Put its absolute path, one line without quotes or abbreviations, in `~/.puralink/photos-library.path`. The example assumes the exact default location and preserves an existing configuration. Change the library variable first if yours differs.

```sh
library="$HOME/Pictures/Photos Library.photoslibrary"
config="$HOME/.puralink/photos-library.path"
if [ -d "$library" ] && [ ! -L "$library" ] && [ ! -e "$config" ] && [ ! -L "$config" ]; then
  (umask 077 && mkdir -p "$HOME/.puralink" && printf '%s\n' "$library" > "$config")
fi
```

首次导入允许 ScreenMoor 完整访问「照片」。未配置、路径无效或硬盘离线时不会开始导入。**PhotoKit 始终使用系统照片图库**。配置只检查路径是否存在，不能指定 PhotoKit 的写入目标，也无法自动确认两者相同。更换系统图库前先暂停同步并核对导入记录。

Grant full Photos access for original comparison and album creation. A missing or unavailable path prevents import. **PhotoKit uses the System Photo Library.** The file checks availability only. It cannot redirect PhotoKit or confirm that the path matches. Pause imports and review receipts before switching libraries.

用一张新照片验证。首次扫描结束后，在手机拍照，按 ⇧⌘R。对照工作台新增数量与「华为手机」相簿，重连后核对是否重复。连接期间约每五分钟检查一次。导入记录会保留，删除不跨设备传播。

After the initial scan, take a new photo and press ⇧⌘R. Compare the new import count with the “华为手机” album and reconnect to check for duplicates. ScreenMoor checks about every five minutes while connected. It keeps import records and never propagates deletions.

<a name="mcp"></a>

## 5　本地 MCP / Optional local tools

以 stdio 启动 `$HOME/Applications/ScreenMoor.app/Contents/MacOS/ScreenMoor`，参数为 `--mcp`。Codex 中的注册名为 `screenmoor`。如已用旧名 `puralink` 注册该应用，将 `~/.codex/config.toml` 中对应的表头改为 `[mcp_servers.screenmoor]`，保留原参数，跳过添加命令。以下检查仅核对工具和连接状态。

Use the executable below with the single argument `--mcp` over stdio. Register it as `screenmoor` in Codex only once. If this app is already registered as `puralink`, change its table header in `~/.codex/config.toml` to `[mcp_servers.screenmoor]`, keep the existing settings and skip the add command. The check queries tools and connection status.

```sh
codex mcp add screenmoor -- "$HOME/Applications/ScreenMoor.app/Contents/MacOS/ScreenMoor" --mcp
python3 scripts/check-puralink-mcp.py
```

| Tools | Scope |
| --- | --- |
| `pura_status`, `pura_window` | Connection and import status. Show the window, start or stop mirroring. |
| `pura_gallery`, `pura_export` | List media metadata and export one original. |
| `pura_files`, `pura_receive`, `pura_send` | List public files and transfer one file in either direction. |
| `pura_create_folder`, `pura_move`, `pura_delete` | Create an empty folder, move one public file or folder without overwriting, or delete one regular file. |

`pura_status` 返回的 `activity` 包含本次接入的状态。MCP 不传送投屏画面，也没有任意命令执行或解锁工具。文件整理操作只限手机公共 `Docs` 目录：移动拒绝覆盖目标，永久删除只接受单个普通文件，不删除文件夹。MCP 文件交换目录为 `~/Downloads/PuraLink`。只授权可信客户端。列表可能包含私人文件名。检查 `mirrorTrigger=connection`、`firstFrameAt` 和正数 `decodedFrames` 可判断自动投屏是否出画。`connectionScanFinishedAt` 只表示扫描结束，新增数量请看工作台。

The `activity` object in `pura_status` describes this connection. No tool streams mirror frames, executes arbitrary commands, or unlocks the device. File management is limited to public Docs. Moves cannot overwrite existing items. Deletion permanently removes one regular file and excludes folders. MCP transfers use `~/Downloads/PuraLink`. Authorize trusted clients only. Listings can include private filenames. To verify automatic mirroring, check for a connection trigger, first-frame time and positive decoded frame count. A scan completion timestamp alone does not prove new Photos imports.

### 调用示例 / Example calls

下表给出 MCP 工具名和参数。只查状态时用第一行即可。其余示例会列出文件名、复制或整理文件，请按需使用。

Each row pairs an MCP tool with its arguments. Only the first call is needed to check status. The others list, copy or organise files.

| 工具 / Tool | 参数 / Arguments | 结果 / Result |
| --- | --- | --- |
| `pura_status` | `{}` | 查询 USB 和投屏状态 / Check USB and mirroring status |
| `pura_files` | `{"folder":"Download","page":1}` | 浏览手机的下载目录 / List the first page of the phone’s downloads |
| `pura_receive` | `{"folder":"Download","name":"example.pdf"}` | 从手机下载到 Mac / Copy from the phone to the Mac |
| `pura_send` | `{"folder":"Download","name":"draft.pdf"}` | 从 Mac 发送到手机 / Copy from the Mac to the phone |
| `pura_create_folder` | `{"folder":"Download","name":"资料"}` | 新建空文件夹 / Create an empty folder |
| `pura_move` | `{"sourceFolder":"Download","sourceName":"draft.pdf","destinationFolder":"Documents","destinationName":"draft.pdf"}` | 在手机内移动 / Move within the phone |
| `pura_delete` | `{"folder":"Download","name":"old.apk"}` | 删除一个普通文件 / Delete one regular file |

`folder` 相对于手机公共 `Docs` 目录，根目录用空字符串。`name` 只填文件名，遇到同名文件会停止。列表每页最多 40 项。

Use a folder relative to the phone’s public `Docs` directory, or an empty string for its root. Pass just the filename in `name`. Transfers stop on a name conflict. A page contains up to 40 entries.

### 连接排查 / Connection checks

- **`usbCount`**　应为 1。若为 0，检查数据线和手机上的 USB 调试授权。若大于 1，只保留一台待用手机。
  Expect one device. For zero, check the cable and USB debugging authorization. For more than one, disconnect the extra phones.
- **`activity.firstFrameAt`**　若为空，确认 ScreenMoor 正在运行，把手机解锁到桌面后重新插线。手动按 ⌘P 可以检查投屏功能，但无法验证自动启动。
  If missing, ensure ScreenMoor is running, unlock to the home screen and reconnect. Pressing ⌘P tests manual mirroring only.
- **`activity.connectionScanFinishedAt`**　若已有时间但新增为零，先在手机拍一张新照片，等当前任务结束后按 ⇧⌘R，再看工作台的新增和已有数量。
  If the scan finished with no imports, take a new photo. Once the current job finishes, press ⇧⌘R and compare the new and existing item counts in the workspace.

## 6　复现演示 / Reproduce the demo

准备好前文的构建环境和支持 libx264、prores_ks 的 FFmpeg，运行 `scripts/render-media.sh`。脚本离屏渲染 SwiftUI 工作台和 AppKit 投屏控件，使用示例手机画面和数据。工作台侧栏左下角可切换中英文和主题。脚本不读取用户桌面、手机或照片图库。

With the build tools above and FFmpeg including libx264 and prores_ks, run `scripts/render-media.sh`. It renders the SwiftUI workspace and AppKit mirror offscreen with sample data. Use the lower-left sidebar controls to change the language and theme. The script does not capture your desktop, phone or photo library.

- **中英文演示 / Chinese and English demos**　`docs/media/` 包含截图、12 秒概览和每种语言各七段分章 GIF。两版无声视频分别为 `marketing/ScreenMoor-X.mp4` 和 `marketing/ScreenMoor-X-en.mp4`。只修改合成时可加 `--compose-only` 复用上次的离屏画面。
  Stills, overview GIFs and seven chapter GIFs per language go to `docs/media/`. The 12-second silent videos go to `marketing/`. Use `--compose-only` to reuse the last captures after changing the composition.
- **黑猫动画 / USB Cat**　用 `--cat-only` 单独导出三秒循环动画。编辑 `scripts/USBCat.swift` 后检查首尾姿态，实际编码时省略重复的末帧。
  Run with `--cat-only` for the three-second loop in `docs/media/usb-cat-loop.gif`, `target/ScreenMoor-Cat.mp4` and `target/ScreenMoor-Cat-Alpha.mov`. The renderer compares the boundary poses and omits the duplicate end frame.
