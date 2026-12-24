<h1 align="center">ScreenMoor</h1>

<p align="center">
  <strong>在 Mac 上，接着用你的华为手机。</strong><br>
  <a href="#mirror">投屏回消息</a> · <a href="#photos">自动导入原片</a> · <a href="#files">文件互传</a>
</p>

<p align="center">
  <a href="#start"><img src="docs/media/nav-setup-zh.svg" alt="安装与设置"></a>
  <a href="README.en.md"><img src="docs/media/nav-lang-zh.svg" alt="English"></a>
</p>

![12 秒看 ScreenMoor。连接华为手机，在 Mac 上横竖屏操作，再把原片导入「照片」。](docs/media/screenmoor.gif)

<p align="center"><sub>鸿蒙手机 · USB · Apple Silicon · macOS 27<br>12 秒概览及下方演示均使用示例画面和数据。</sub></p>

<a name="mirror"></a>

## 回消息，不用拿起手机

写文档时，朋友发来消息约周末见面。点开投屏窗口，**用 Mac 键盘回消息**，发完就能切回文档。

![在投屏窗口输入「周六见！」，再切到横屏，展开底栏菜单。](docs/media/demo-mirror-zh.gif)

<details>
<summary>自动投屏、截图和快捷键</summary>

ScreenMoor 运行时，接上已授权的手机，解锁回到桌面即可自动投屏。用鼠标点按、滚动，用窗口底栏截图、旋转或返回。手机仍按原来的时间息屏。

<kbd>⌘ 4</kbd> 手机投屏　 <kbd>⌘ P</kbd> 打开投屏　 <kbd>⌘ .</kbd> 结束投屏

</details>

<a name="photos"></a>

## 手机原片，自动导入相簿

周末出游回来，把手机接上 Mac。打开 Apple「照片」，就能在 **「华为手机」相簿** 里找到新导入的照片和视频。

[设置自动导入](AGENTS.md#photos)并允许完整访问后，ScreenMoor 会在连接时检查新内容，之后约每五分钟检查一次。原片按内容查重，删除不会同步到另一端。

**只想取几张？** 在「手机图库」里选好，点「保存原件」就能存到 Mac，无需设置 Apple「照片」。

![从手机图库保存一张原图，或在 Apple「照片」中查看自动导入的照片和视频。](docs/media/demo-photos-zh.gif)

<details>
<summary>预览、多选和查看导入进度</summary>

按住 ⌘ 逐张选择，按住 ⇧ 连选。双击或按空格查看大图，用左右方向键翻看，按 Esc 返回。

将指针移到侧栏「手机图库」上，点击刷新按钮可更新图库并检查新项目。把指针停在按钮上可查看上次检查时间和结果。

<kbd>⌘ 2</kbd> 手机图库　 <kbd>⌘ R</kbd> 立即检查或暂停导入

</details>

<a name="files"></a>

## 出门前，把行程单拖进手机

把 PDF 从「访达」拖到「手机文件」的空白处，或直接拖到某个文件夹上。想把文件带回 Mac，拖回「访达」就行。**两边都保留原件，同名文件不会被覆盖。**

![把行程单 Trip.pdf 发到手机，再选中它，保存一份到 Mac。](docs/media/demo-files-zh.gif)

<details>
<summary>查找、预览和切换文件夹</summary>

双击打开文件夹，点底部路径回到上层。将指针移到侧栏「手机文件」上，点刷新按钮重新读取当前文件夹。选中文件后按空格快速查看，超过 64 MB 的文件请先存到 Mac。

<kbd>⌘ 3</kbd> 手机文件　 <kbd>⌘ F</kbd> 搜索当前文件夹<br>
<kbd>⌘ [</kbd> 后退　 <kbd>⌘ ]</kbd> 前进　 <kbd>⌘ ↑</kbd> 上一级

</details>

<a name="start"></a>

## 第一次连接

**目前仅提供源码。** 你需要一台运行 macOS 27 的 Apple Silicon Mac、一部华为鸿蒙手机和一根 USB 数据线。我们用 Pura X 做了实机开发，其他机型仍待验证。

1. **安装 ScreenMoor**　按[构建指南](AGENTS.md#setup)准备环境，自行补齐[华为组件](AGENTS.md#components)，完成安装。
2. **连接手机**　打开 ScreenMoor，在手机上开启 USB 调试，插线后解锁并允许这台 Mac 调试。
3. **试试投屏**　回到手机桌面。等 Mac 上出现相同画面，点开一个应用，试试用鼠标滚动。

要让照片也自动导入，请再[设置系统照片图库](AGENTS.md#photos)。只用投屏和文件互传可以跳过这一步。

<details>
<summary>看一次连接演示</summary>

![开启 USB 调试，连接、解锁并授权，在 Mac 上看到手机桌面。](docs/media/demo-start-zh.gif)

</details>

<details>
<summary>查看设备概览和深浅色工作台</summary>

在侧栏点「设备概览」，可查看电量、可用存储和内存、当前屏幕、机型及系统版本。概览打开时约每 30 秒更新一次。将指针移到侧栏「设备概览」上，点刷新按钮即可立即更新。手机未提供的项目会自动隐藏。

<p align="center">
  <img width="49%" src="docs/media/workspace.png" alt="浅色工作台的连接状态">
  <img width="49%" src="docs/media/workspace-dark.png" alt="深色工作台的手机图库">
</p>

连续点 7 次「系统版本」可开启 ScreenMoor 开发者模式，查看更多系统、硬件、显示和电池参数。点右上角「退出开发者模式」即可恢复。Mac 会记住选择，手机设置不变。

</details>

## 常见问题

<details>
<summary><strong>插线后没出画面，怎么办？</strong></summary>

确认 ScreenMoor 正在运行，手机已授权并解锁。手机锁屏、微信在前台或无法识别前台应用时，自动投屏会等待。回到手机桌面再试。手动结束过投屏，可以按 <kbd>⌘ P</kbd> 重新打开。

希望退出应用后插线也能唤起 ScreenMoor，可以[开启登录监听](AGENTS.md#watcher)。

</details>

<details>
<summary><strong>反复连接会导入多份吗？删掉的照片会回来吗？</strong></summary>

已有照片留在原来的相簿。下图的示例中，第一次导入三张照片和一个视频，再接上同一台手机，新增为零。

![示例导入结果。重新连接后已有四项，新增零项。](docs/media/demo-faq-zh.gif)

ScreenMoor 保留导入记录。从 Mac 删除的照片可能不会再次自动导入。如果手机上还留着原件，可在「手机图库」里手动保存。

</details>

<details>
<summary><strong>哪些照片能导入？会上传到 iCloud 吗？</strong></summary>

ScreenMoor 读取手机上可访问的本地原件。仅存云端、隐藏或应用私有的内容可能读不到。原件进入 Mac 的系统照片图库后，会沿用你已有的 iCloud 照片设置。

</details>

## 致谢与许可

感谢 **taxiao213（他晓）** 开源 [uniscrcpy](https://github.com/taxiao213/uniscrcpy/tree/850da232bde10332403071f3490d6f0f25acb160)，为鸿蒙投屏和操控打下基础。ScreenMoor 在此基础上加入了插线自动投屏、图库浏览、Apple「照片」导入和文件互传。

ScreenMoor 独立维护，与华为、Apple 及上游作者无官方关联。

<details>
<summary>在应用里查看上游项目</summary>

![打开投屏窗口的「更多」，选择「关于 ScreenMoor」，查看上游项目 uniscrcpy。](docs/media/demo-credits-zh.gif)

</details>

[Apache 2.0 许可](LICENSE) · [第三方声明](THIRD-PARTY-NOTICES.md) · [本地 MCP 工具](AGENTS.md#mcp)
