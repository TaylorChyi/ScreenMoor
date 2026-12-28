# Contributing to ScreenMoor · 参与开发

A phone and the separately distributed Huawei tools are optional for development checks. Start with a clean source tree. Keep device identifiers, personal media, private paths and credentials out of examples, issues and commits.

开发检查可以在未接手机、没有华为组件的环境运行。请用干净的源码目录和示例数据，报告、截图和提交中不要包含设备标识、私人文件、个人路径或凭证。

## First check · 第一次检查

Use the [macOS setup guide](AGENTS.md#setup) for the toolchain requirements. From the project root run the following commands. The source audit examines committed Git files and requires a repository. The remaining checks also run in an extracted source archive.

按[环境说明](AGENTS.md#setup)准备工具，在仓库根目录执行。源码审计检查 Git 提交，其余检查也可在解压后的源码目录执行。

```sh
python3 scripts/test-source-export.py
python3 scripts/export-screenmoor-source.py --check
scripts/install-puralink.sh check
```

The checks use an offscreen Swift workspace and synthetic device services. They leave the installed app alone. Run `scripts/build-capture.sh check` for the isolated phone extension. Keep UI tests off the desktop and use a private test pasteboard.

检查使用离屏 Swift 工作台和模拟设备。单独验证手机端扩展可执行 `scripts/build-capture.sh check`。请在隔离环境测试界面，使用独立测试剪贴板。

## Where to change code · 代码入口

| Area / 范围 | Ownership / 入口 | Check / 验证 |
| --- | --- | --- |
| Connection and commands / 连接和命令 | `DesktopModel.swift`, `BackendWorkspace.swift`, `BackendDevice.swift` | `DesktopTest`, `BackendWorkspaceTest`, `BackendDeviceTest` |
| Transfers / 队列和回执 | `TransferQueue.swift`, `TransferBatch.swift`, `BackendFiles.swift`, `BackendTransfers.swift`, `BackendMTP.swift` | `TransferQueueTest.swift`, `BackendFilesTest`, `BackendMTPTest` |
| Gallery and files / 图库和文件 | `PhoneBrowser.swift`, `FileTable.swift`, `FavoriteFolders.swift` | `GalleryInteractionTest.swift`, `FileInteractionTest.swift` |
| Mirror / 投屏 | `NativeMirror*.swift`, `BackendMirror.swift`, `ScreenMoorCapture.c` | `NativeMirror*Test.swift`, `ScreenMoorCaptureTest.c` |
| USB and Photos / 接入与导入 | `USBWatch.swift`, `PuraPhotos.swift`, `BackendGallery.swift`, `BackendPhotos.swift` | `BackendPhotosTest`, [Device procedure / 真机验证](AGENTS.md#photos) |
| MCP / 本地工具 | `BackendMCP.swift`, `BackendSocket.swift` | `BackendMCPTest` |

Keep new Swift files in [the shared source list](scripts/workspace-sources.sh) and register new tests in the desktop test entry point. When adding a source, test or script, check [the export policy](scripts/export-screenmoor-source.py). Keep the allowlist narrow. Change both languages and the demo input when visible behavior changes.

新增 Swift 源或测试时维护[共用清单](scripts/workspace-sources.sh)，并在桌面测试入口调用测试。新增文件要核对[导出规则](scripts/export-screenmoor-source.py)，按需逐项放行。涉及界面时同步维护中英文和演示数据。

## Review checklist · 提交前

- Explain the scenario, expected outcome, actual outcome and smallest reproduction. Include macOS, chip, app revision, phone model and system version when relevant. 描述场景、预期、实际结果、最短复现步骤及必要版本信息。
- Add a regression test. For device work cover interruption, stale replies and reconnecting a different phone. Test cancellation and repeated actions with bounded resources. 补回归测试，检查取消、断线、过期回执、换机和重复操作的资源占用。
- Show both languages, light and dark, and a small window for UI changes. Label examples and separate offscreen checks from physical USB, first-frame and new-import evidence. 检查双语、深浅色和小窗。标清示例数据、离屏、真机首帧和新增导入各自的验证范围。
- Run `git diff --check`. Review only the paths you changed. Keep originals, transfer receipts and private build inputs outside the source tree. 检查差异和文件归属，保护原件、导入记录和本地组件。

The [checks workflow](.github/workflows/screenmoor-checks.yml) runs against a fresh source export. It has read-only repository permissions and no upload or release step. A green run covers the exported sources only. See [the project guide](AGENTS.md) for local installation and device checks.

[自动检查](.github/workflows/screenmoor-checks.yml)仅在新解压的源码中运行，仓库权限只读，无上传和发布步骤。本机安装和设备验证另见[项目指南](AGENTS.md)。
