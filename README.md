<h1><a href="README.en.md"><img align="right" src="docs/media/nav-lang-zh.svg" alt="English"></a><img align="absmiddle" width="36" src="docs/media/screenmoor-icon.png" alt=""> ScreenMoor</h1>

**一根 USB 线，连接华为鸿蒙手机和 Mac**

<p>
  <a href="#mirror"><img align="absmiddle" src="docs/media/nav-mirror-zh.svg" alt="投屏反控"></a> 用 Mac 键鼠操作手机<br>
  <a href="#photos"><img align="absmiddle" src="docs/media/nav-photos-zh.svg" alt="原片导入"></a> 将照片和视频原件自动存入 Apple「照片」<br>
  <a href="#files"><img align="absmiddle" src="docs/media/nav-files-zh.svg" alt="文件互传"></a> 在访达和手机间双向拖放
</p>

![12 秒看 ScreenMoor。连接华为手机，在 Mac 上横竖屏操作，再把原片导入「照片」。](docs/media/screenmoor.gif)

<p>
  <a href="#start"><img align="right" src="docs/media/nav-setup-zh.svg" alt="安装指南"></a>
  <sub>12 秒演示 · 示例画面与数据</sub>
</p>

目前仅提供[源码安装](#start)，需要 Apple Silicon Mac、macOS 27 和支持 HDC 的鸿蒙手机。工作台支持简体中文和英文，可在侧栏左下角切换。[查看动画帮助](#help)

<a name="mirror"></a>

## 投屏反控

**插线后，手机画面自动出现在 Mac 上。** 用鼠标打开手机应用、滚动页面，点进输入框就能用 Mac 键盘打字。

![在投屏窗口输入「周六见！」，再切到横屏，展开工具栏菜单。](docs/media/demo-mirror-zh.gif)

<details>
<summary>自动投屏条件和快捷键</summary>

保持 ScreenMoor 运行，接上已授权的手机，解锁回到桌面即可自动投屏。鼠标移到画面顶部，标题栏、三个窗口按钮和投屏工具栏会一起出现。鼠标停在两栏上或在两栏之间移动时，它们会保持显示，移开约半秒后一起收起。拖动胶囊工具栏可沿窗口四边移动，停在左右两侧时按钮会竖排。移到停靠边也能再次显示工具栏。点「更多」可截图或旋转画面。手机仍按原来的时间息屏。

拖动标题栏的空白处，或按住 ⌥ 拖动画面，可移动投屏窗口。macOS 原生标题栏上的红色按钮结束投屏，黄色最小化，绿色使用系统的窗口控制。也可以拖动窗口边缘调节大小，按 ⌘M 最小化或 ⌘W 结束投屏。

触控板双指横滑可翻页，竖滑可滚动，一次滑动跟随主要方向。长按时画面会显示圆环。双指捏合可在 Mac 上放大投屏画面，按住 ⇧ 拖动查看局部，按 ⌘0 还原。手机应用里的缩放比例保持不变。

关闭工作台窗口后，投屏和传输会继续。按 ⌘Q 退出应用。投屏期间，在 Dock 或 ⌘Tab 中选深色图标 **ScreenMoor Mirror** 可回到投屏窗口，包括从最小化恢复。选浅色图标 **ScreenMoor** 可回到工作台。

<kbd>⌘ 4</kbd> 手机投屏　 <kbd>⌘ P</kbd> 打开投屏　 <kbd>⌘ .</kbd> 结束投屏

</details>

<a name="photos"></a>

## 原片导入

[设置自动导入](AGENTS.md#photos)后，接上手机，新照片和视频的原件就会存入 Apple「照片」的 **「华为手机」相簿**。ScreenMoor 按内容查重。在手机上删除照片，Mac 上的副本仍然保留。

**只想取几张？** 在「手机图库」选中照片，点「存到 Mac」直接存到 Mac 的「下载/ScreenMoor」。点旁边的下拉箭头可另选文件夹。两种方式都无需授权访问 Apple「照片」。

![从手机图库保存一张原图，或在 Apple「照片」中查看自动导入的照片和视频。](docs/media/demo-photos-zh.gif)

<details>
<summary>预览、多选和查看导入进度</summary>

按住 ⌘ 多选，按住 ⇧ 连选。从已选照片开始拖动，就能把整组选中的原件拖到「访达」。双击或按空格预览，用左右方向键翻看，按 Esc 返回后仍保留多选。

点「发到手机」把 Mac 上的图片放进手机相册。点「同步到照片」会检查手机的所有相册，将新增原件导入 Apple「照片」，与当前选择无关。概览和手机图库都能查看同步结果、暂停或继续。自动导入需要完整访问 Apple「照片」，连接期间约每五分钟检查一次。

<kbd>⌘ 2</kbd> 手机图库　 <kbd>⌘ R</kbd> 刷新工作台当前页　 <kbd>⇧ ⌘ R</kbd> 同步或暂停

</details>

<a name="files"></a>

## 文件互传

点「发到手机」从 Mac 选文件，或在「手机文件」选好项目后点「存到 Mac」。批量传输时可以切换页面、搜索和预览。点「取消剩余」会先完成当前项。结束后可以查看失败原因、仅重试失败项，或点文件夹图标在「访达」查看已保存的内容。

同一次连接中，切换页面会保留手机图库的相册、筛选和选择，以及手机文件的文件夹、搜索和浏览位置。

把文件或文件夹从「访达」拖到「手机文件」的空白处，或直接拖到某个文件夹上；复制文件夹时会跳过以点开头的子项。要带回 Mac，选中文件或文件夹拖回「访达」即可。两边都会保留原件，同名文件不会被覆盖。图片也可以拖到「手机图库」：选定相册时写入该相册，选择「全部相册」时写入 ScreenMoor 相册。

![把行程单 Trip.pdf 发到手机，再选中它，保存一份到 Mac。](docs/media/demo-files-zh.gif)

<details>
<summary>查找、预览和切换文件夹</summary>

右键点文件或文件夹可查看操作菜单。双击进入文件夹，点底部路径回到上层。双击文件可快速查看，不会在下载目录留下副本。要用 Mac 默认应用编辑 PDF 等文档，右键选择「存到下载并打开」，副本会保留在「下载/ScreenMoor」。将指针移到侧栏「手机文件」上，点刷新按钮重新读取当前文件夹。选中文件后也可以按空格快速查看。

在「手机文件」中，Mac 支持播放的 MP4、MOV、M4V 等视频可以直接通过 USB 播放。拖动进度条即可跳到目标位置，无需先下载整部视频。播放时请保持手机连接。其他需要完整副本才能预览的文件超过 64 MB 时，请先存到 Mac。

要复制到 Mac，按 ⌘C 后等窗口底部提示复制完成，再到访达打开目标文件夹，按 ⌘V 粘贴。

在「手机文件」里，按 Return 重命名，按 ⇧⌘N 新建文件夹。选中一项或多项后，拖到文件夹上即可移动。按 ⌘C 后打开手机上的另一个文件夹，按 ⌘V 复制，或按 ⌥⌘V 移动。也可以用 ⌘X 和 ⌘V 移动。遇到同名项目会停止。

按 ⌘⌫ 可删除选中的普通文件。**确认后会从手机永久删除，不经过废纸篓。** 文件夹不能删除。

<kbd>⌘ 3</kbd> 手机文件　 <kbd>⌘ F</kbd> 搜索当前文件夹<br>
<kbd>⌘ [</kbd> 后退　 <kbd>⌘ ]</kbd> 前进　 <kbd>⌘ ↑</kbd> 上一级

</details>

<a name="start"></a>

## 从源码安装

开发和测试使用华为 Pura X。其他机型仍待验证。请准备一根支持数据传输的 USB 线。

1. **安装 ScreenMoor**　按[构建指南](AGENTS.md#setup)准备环境，自行补齐[华为组件](AGENTS.md#components)，完成安装。
2. **连接手机**　打开 ScreenMoor，在手机上开启 USB 调试。插线解锁，允许这台 Mac 调试，并在手机的 USB 连接方式中选择**「传输文件」**。选错了就拔下数据线重新连接，再选「传输文件」。之后可以同时投屏和浏览文件，无需来回插拔。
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

<a name="help"></a>

## 动画帮助

点侧栏的「帮助」或按 <kbd>⇧ ⌘ /</kbd>，就能看到当前功能的操作演示。点问题或圆点停在想看的那一步，点 ▶ 继续轮播。

![示例画面。在「手机图库」的帮助里，停在小猫照片的预览画面，再继续轮播到保存原件。](docs/media/demo-help-zh.gif)

<details>
<summary><strong>插线后没出画面，怎么办？</strong></summary>

确认 ScreenMoor 正在运行，手机已授权并解锁。手机锁屏、检测到受保护页面或无法确认前台窗口状态时，自动投屏会等待。若投屏中提示“当前页面受保护”，请在手机上切换到其他页面，投屏会自动恢复。手动结束过投屏，可以按 <kbd>⌘ P</kbd> 重新打开。

希望退出应用后插线也能唤起 ScreenMoor，可以[开启登录监听](AGENTS.md#watcher)。

</details>

<details>
<summary><strong>反复连接会导入多份吗？删掉的照片会回来吗？</strong></summary>

ScreenMoor 会跳过内容相同的原件，已有照片留在原来的相簿。下图中，第一次导入三张照片和一个视频，重新连接后新增为零。

![示例导入结果。重新连接后已有四项，新增零项。](docs/media/demo-faq-zh.gif)

两端的删除操作互不影响。ScreenMoor 保留导入记录，从 Mac 删除的照片可能不会再次自动导入。如果手机上还留着原件，可在「手机图库」里手动保存。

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
