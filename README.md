<h1 align="center">ScreenMoor</h1>

<p align="center">用 Mac 操作华为鸿蒙手机，把原片导入 Apple「照片」。</p>

<p align="center">
  <a href="#mirror"><img src="docs/media/nav-mirror-zh.svg" alt="投屏"></a>
  <a href="#photos"><img src="docs/media/nav-photos-zh.svg" alt="照片"></a>
  <a href="#files"><img src="docs/media/nav-files-zh.svg" alt="文件"></a>
  <a href="README.en.md"><img src="docs/media/nav-lang-zh.svg" alt="English"></a>
</p>

![ScreenMoor 演示。华为手机接上 Mac，自动投屏，原片导入「华为手机」相簿。](docs/media/screenmoor.gif)

<p align="center"><sub>基于 taxiao213 的 uniscrcpy 开发<br>12 秒概览 · 以下演示使用示例手机画面和数据</sub></p>

## 第一次用

`华为鸿蒙手机`　`USB 数据线`　`Apple Silicon`　`macOS 27`

**目前仅提供源码。** 安装时需要自行准备华为组件。我们用 Pura X 做了实机开发，其他机型还需要验证。

<a href="AGENTS.md#setup"><img src="docs/media/nav-setup-zh.svg" alt="安装与设置"></a>

安装后打开 ScreenMoor，在手机上开启 USB 调试，用数据线连接 Mac。解锁手机并允许这台 Mac 调试。回到手机桌面，看看 Mac 上是否出现了相同的画面。

在侧栏选「设备概览」，查看电量、可用存储和内存、当前屏幕、型号及系统版本。概览打开时约每 30 秒更新一次，也可以把指针移到侧栏的「设备概览」上点刷新。手机未提供的项目会自动隐藏。选「手机投屏」控制投屏窗口。

在概览里连续点 7 次「系统版本」，可开启 ScreenMoor 开发者模式，查看更多系统、硬件、显示和电池参数。点右上角「退出开发者模式」即可恢复普通模式。Mac 会记住选择，手机设置不变。

![接上 USB，解锁手机并允许调试，Mac 上就会出现手机画面。](docs/media/demo-start-zh.gif)

<details>
<summary>查看浅色与深色工作台</summary>

<p align="center">
  <img width="49%" src="docs/media/workspace.png" alt="浅色工作台，查看连接状态">
  <img width="49%" src="docs/media/workspace-dark.png" alt="深色工作台，刷新手机图库">
</p>

</details>

<a name="mirror"></a>

## 投屏 · 用 Mac 的键盘打字

以后只要 ScreenMoor 在运行，接上已授权、已解锁的手机就会自动投屏。用鼠标点开手机里的应用，滚动页面，直接用 Mac 键盘输入。截图、旋转和返回都在窗口底部，手机仍按原来的时间息屏。

<kbd>⌘ 4</kbd> 手机投屏　　<kbd>⌘ P</kbd> 打开投屏　　<kbd>⌘ .</kbd> 结束投屏

![在投屏窗口点选输入框，用 Mac 键盘输入「周六见！」，转到横屏后打开底栏菜单。](docs/media/demo-mirror-zh.gif)

<a name="photos"></a>

## 照片 · 挑几张，或整批导入

**只想取几张原图？** 在「手机图库」中单击选中，按住 ⌘ 多选或 ⇧ 连选，再点「保存原件」。双击照片或按空格查看大图，用左右方向键切换，按 Esc 返回。无需设置 Apple「照片」。

**想让新照片自己进相簿？** 配好图库并允许完整访问后，每次连接都会检查新照片和视频。新导入的原件在「华为手机」相簿里。保持连接时，大约每五分钟再检查一次。

将指针移到侧栏「手机图库」上，点击右侧出现的刷新按钮，就能更新图库并检查有无新照片和视频可导入。将指针停在按钮上，可查看同步结果和上次检查时间。

<kbd>⌘ 2</kbd> 手机图库　　<kbd>⌘ R</kbd> 立即检查或暂停导入

![选中一张原图保存到 Mac，或开启自动导入，在「照片」中查看新增项目。](docs/media/demo-photos-zh.gif)

<a name="files"></a>

## 文件 · 把文稿带出门

把 PDF 从「访达」拖到「手机文件」的空白处，或直接拖到某个文件夹上。要带回 Mac，选中文件拖回「访达」即可。两边都会保留原件，同名文件不会被覆盖。

双击打开文件夹，点底部路径回到上层。将指针移到侧栏「手机文件」上，点右侧的刷新按钮重新读取当前文件夹。选中文件后按空格键快速查看，超过 64 MB 的文件请先存到 Mac。

<kbd>⌘ 3</kbd> 手机文件　　<kbd>⌘ [</kbd> 后退　　<kbd>⌘ ]</kbd> 前进　　<kbd>⌘ ↑</kbd> 上一级　　<kbd>⌘ F</kbd> 搜索当前文件夹

![把 Trip.pdf 发到手机，再从手机文件列表中选中它，保存到 Mac。](docs/media/demo-files-zh.gif)

## 常见问题

![第一次导入三张照片和一个视频。重新连接同一台手机，已有四项，新增零项。](docs/media/demo-faq-zh.gif)

<details>
<summary><strong>每次插线都要先打开应用吗？</strong></summary>

应用运行时，接上手机就能自动投屏。想在退出后也能插线唤起，可以按安装指南开启登录监听。手机锁屏、微信在前台或无法识别前台应用时，自动投屏会等待。解锁后回到桌面再试。

</details>

<details>
<summary><strong>会重复导入吗？手机删除后，Mac 上还在吗？</strong></summary>

ScreenMoor 按内容查重，已有照片留在原来的相簿。照片只从手机导入 Mac，任何一端删除都不会让 ScreenMoor 删除另一端的副本。导入记录会保留，手动从 Mac 删除后，同一张照片可能不会再次自动导入。

</details>

<details>
<summary><strong>哪些照片能导入？会上传到 iCloud 吗？</strong></summary>

ScreenMoor 读取手机上可访问的本地原件。仅存云端、隐藏或应用私有的内容可能读不到。原件进入 Mac 的系统照片图库后，会沿用你已有的 iCloud 照片设置。

</details>

## 感谢他晓

感谢 **taxiao213（他晓）** 开源 **uniscrcpy**，让我们能在 Mac 上看到并操作鸿蒙手机。ScreenMoor 在此基础上加入了插线自动投屏、图库浏览、Apple「照片」导入和文件互传。

ScreenMoor 独立维护，与华为、Apple 及上游作者无官方关联。

![在投屏窗口打开「更多」，选择「关于 ScreenMoor」，查看上游项目 uniscrcpy。](docs/media/demo-credits-zh.gif)

<a href="https://github.com/taxiao213/uniscrcpy/tree/850da232bde10332403071f3490d6f0f25acb160"><img src="docs/media/nav-source.svg" alt="上游项目 taxiao213/uniscrcpy"></a>
<a href="LICENSE"><img src="docs/media/nav-license.svg" alt="Apache 2.0 许可"></a>
<a href="THIRD-PARTY-NOTICES.md"><img src="docs/media/nav-notices-zh.svg" alt="第三方声明"></a>
