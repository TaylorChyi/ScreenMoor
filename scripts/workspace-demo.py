#!/usr/bin/env python3
"""Build-only localization and fake backend for private-data-free product captures."""
from pathlib import Path
import sys

language = sys.argv[1]
assert language in ("zh", "en")
root = Path('target/workspace-demo') / language
root.mkdir(parents=True, exist_ok=True)
source = Path('src/main/swift')

mapping = {
 '连接手机后，自动导入新照片和视频': 'Connect a phone to import new photos and videos automatically',
 '用数据线连接手机，在开发者选项中打开 USB 调试。': 'Connect your phone with a USB cable and enable USB debugging in Developer options.',
 '请断开其他手机，只保留要使用的这一台。': 'Disconnect the other phones and keep the one you want to use connected.',
 '请检查数据线，然后重新连接。': 'Check the USB cable and reconnect.',
 '解锁手机，允许这台 Mac 进行 USB 调试。': 'Unlock your phone and allow USB debugging on this Mac.',
 '基本信息': 'Device details',
 '品牌': 'Brand',
 '设备型号': 'Model',
 '芯片型号': 'Chip',
 '最高主频': 'Peak CPU clock',
 '麒麟 ': 'Kirin ',
 '开机时长': 'Uptime',
 ' 天 ': ' d ',
 ' 小时 ': ' h ',
 ' 分钟': ' min',
 '系统信息': 'System information',
 '操作系统': 'System',
 '系统版本': 'OS version',
 '退出开发者模式': 'Exit developer mode',
 '连续点按七次开启 ScreenMoor 开发者模式': 'Click seven times to enable ScreenMoor developer mode',
 '再点 \\(DesktopModel.tapsRequired - model.versionTaps) 次开启开发者模式': '\\(DesktopModel.tapsRequired - model.versionTaps) more clicks to enable developer mode',
 '构建版本': 'Build',
 '安全补丁': 'Security patch',
 'HDC 版本': 'HDC version',
 '硬件与处理器': 'Hardware and processor',
 '硬件版本': 'Hardware',
 '进程可用核': 'Available CPUs',
 '底层系统': 'System base',
 '主板代号': 'Board',
 '处理器频率范围': 'Processor frequency ranges',
 '调频策略': 'Policy',
 '逻辑 CPU 编号': 'Logical CPU IDs',
 '最低频率': 'Minimum',
 '最高频率': 'Maximum',
 '应用 ABI': 'App ABI',
 '电池诊断': 'Battery diagnostics',
 '当前状态': 'Status',
 '电池类型': 'Battery type',
 '电池电压': 'Voltage',
 '显示参数': 'Display details',
 '逻辑分辨率': 'Logical size',
 '面板尺寸': 'Panel size',
 '交换空间': 'Swap',
 '可用空间': 'Available',
 '总容量': 'Total',
 '刷新设备信息': 'Refresh device details',
 '电池电量': 'Battery',
 '未充电': 'Not charging',
 '充电中': 'Charging',
 '已充满': 'Fully charged',
 '可用存储': 'Storage available',
 '可用内存': 'Memory available',
 '已用 \\(DeviceMetrics.capacity($0)) · ': '\\(DeviceMetrics.capacity($0)) used · ',
 '共 \\(DeviceMetrics.capacity(total))': '\\(DeviceMetrics.capacity(total)) total',
 '按手机数据分区统计，不含系统分区。': 'Data partition only. Excludes system storage.',
 '系统报告的可用内存和内存总量。': 'Available and total memory reported by the system.',
 '处理器架构': 'Architecture',
 '屏幕信息': 'Display',
 '当前分辨率': 'Resolution',
 '外屏分辨率': 'Cover display',
 '当前刷新率': 'Refresh rate',
 '折叠状态': 'Fold state',
 '已展开': 'Unfolded',
 '已折叠': 'Folded',
 '半折叠': 'Half-folded',
 '系统内核': 'Kernel',
 'API 版本': 'API level',
 '投屏窗口快捷键': 'Mirror window shortcuts',
 '在投屏窗口中，用 Mac 的键盘和鼠标操作手机。': 'Use your Mac keyboard and mouse to control your phone in the mirror window.',
 '正在等待手机传回第一帧画面。': 'Waiting for the first frame from your phone.',
 '断开后可以重新开始投屏。': 'You can start again once mirroring stops.',
 '检查 USB 连接，解锁手机后结束投屏再试。': 'Check the USB cable, unlock your phone, then stop mirroring and try again.',
 '解锁手机并回到桌面，即可在 Mac 上操作手机。': 'Unlock your phone and go to the home screen to control it from your Mac.',
 '投屏时，手机仍按原来的设置自动息屏。': 'Your phone keeps its usual auto-lock settings while mirroring.',
 '返回上一页': 'Go back',
 '回到桌面': 'Home screen',
 '最近任务': 'Recent apps',
 '截取画面': 'Screenshot',
 '旋转画面': 'Rotate screen',
 '窗口置顶': 'Keep on top',
 '刷新图库并同步到 Apple 照片': 'Refresh the gallery and sync with Apple Photos',
 '刷新手机图库': 'Refresh phone gallery',
 '等待解锁或切换应用': 'Unlock the phone or switch apps',
 '缩小缩略图': 'Smaller thumbnails',
 '放大缩略图': 'Larger thumbnails',
 '缩略图大小': 'Thumbnail size',
 '请保存原件后查看': 'Save the original to view it',
 '上一项': 'Previous',
 '下一项': 'Next',
 '返回图库': 'Back to gallery',
 '正在读取手机图库': 'Loading phone gallery',
 '正在读取公共文件': 'Loading shared files',
 '正在读取预览': 'Loading preview',
 '无法预览，请保存原件': 'Preview unavailable. Save the original.',
 '没有可读取的本地媒体': 'No local media available',
 '这个文件夹是空的': 'This folder is empty',
 '将 Mac 上的文件拖到这里。': 'Drag files here from your Mac.',
 '上级文件夹': 'Parent folders',
 '后退': 'Back',
 '前进': 'Forward',
 '取消预览': 'Cancel preview',
 '快速查看': 'Quick Look',
 '种类': 'Kind',
 '图像': 'image',
 '音频': 'audio',
 '压缩包': 'archive',
 '文稿': 'document',
 '没有匹配的项目': 'No matching items',
 '搜索此文件夹': 'Search this folder',
 '清除搜索': 'Clear search',
 '已选 \\(selected.count) 项': '\\(selected.count) selected',
 '请选择': 'Please choose',
 '请先连接手机': 'Connect a phone first',
 '手机连接已改变': 'Phone connection changed',
 '连接服务已退出，可重新连接': 'Connection service stopped. Reconnect to retry.',
 '未能启动手机连接服务': 'Could not start the connection service',
 '此格式暂时无法预览，请保存原件': 'Preview unavailable. Save the original.',
 '请解锁手机': 'Unlock the phone',
 '请只连接一台手机': 'Connect only one phone',
 '连接服务不可用': 'Connection service unavailable',
 '等待 USB 调试授权': 'Waiting for USB debugging permission',
 '导入图片': 'Import images',
 '从照片图库选取…': 'Choose from Photos…',
 '从 Finder 选取…': 'Choose from Finder…',
 '保存原件': 'Save originals',
 '全部相册': 'All albums',
 '全部类型': 'All types',
 '全部': 'All',
 '公共文件': 'Shared files',
 '设备概览': 'Overview',
 '手机图库': 'Phone gallery',
 '手机文件': 'Phone files',
 '连接状态': 'Connection',
 '手机投屏': 'Screen mirror',
 '自动息屏': 'Auto-lock',
 '沿用手机设置': 'Use phone setting',
 '连接华为手机': 'Connect a Huawei phone',
 '连接失败': 'Connection failed',
 'USB 已连接': 'USB connected',
 'USB 未连接': 'USB disconnected',
 '已连接': 'Connected',
 '未连接': 'Disconnected',
 '投屏中': 'Mirroring',
 '暂未收到画面': 'No video yet',
 '未投屏': 'Not mirroring',
 '正在断开…': 'Disconnecting…',
 '正在连接…': 'Connecting…',
 '开始投屏': 'Start mirroring',
 '查看投屏': 'View mirror',
 '结束投屏': 'Stop mirroring',
 '重新连接': 'Reconnect',
 '上次检查': 'Last checked',
 '工作区': 'Workspace',
 '切换侧栏': 'Toggle sidebar',
 '发到手机': 'Send to phone',
 '存到 Mac': 'Save to Mac',
 '上一级': 'Back',
 '文件夹': 'Folder',
 '文件': 'File',
 '照片': 'Photos',
 '视频': 'Videos',
 '相册': 'Album',
 '类型': 'Type',
 '名称': 'Name',
 '大小': 'Size',
 '刷新手机文件': 'Refresh phone files',
 '刷新': 'Refresh',
 '发送': 'Send',
 '选择': 'Select',
 '取消选择': 'Deselect',
 '关闭': 'Close',
 '打开': 'Open',
 ' 项': ' items',
}

def localize(text):
    if language == 'zh': return text
    for chinese, english in sorted(mapping.items(), key=lambda x: -len(x[0])):
        text = text.replace(chinese, english)
    return text

for name in ('DesktopModel', 'WorkspaceView', 'PhoneBrowser', 'FileTable'):
    text = (source / f'{name}.swift').read_text()
    if name == 'DesktopModel':
        old = 'try? await query(Request(op: developer ? "developer-metrics" : "metrics"))'
        assert text.count(old) == 1
        text = text.replace(old, 'DemoData.metrics')
        old = 'func gallery() async throws -> [MediaAsset] { try await query(Request(op: "gallery")) }'
        assert text.count(old) == 1
        text = text.replace(old, 'func gallery() async throws -> [MediaAsset] { DemoData.assets }')
        old = 'func files(_ folder: String) async throws -> [PhoneFile] { try await query(Request(op: "files", folder: folder)) }'
        assert text.count(old) == 1
        text = text.replace(old, 'func files(_ folder: String) async throws -> [PhoneFile] { folder.isEmpty ? DemoData.files : [] }')
        start = text.index('    func preview(_ asset: MediaAsset, edge: Int) async throws -> NSImage {')
        end = text.index('\n    private func transfer(', start)
        text = text[:start] + '''    func preview(_ asset: MediaAsset, edge: Int) async throws -> NSImage {
        let index = asset.name == "usb-cat.png" ? 1 : asset.name == "cat-portrait.png" ? 2 : 3
        let candidate = "target/cat-frames/\\(index).png"
        let fallback = "docs/media/usb-cat.png"
        guard let image = NSImage(contentsOfFile: FileManager.default.fileExists(atPath: candidate) ? candidate : fallback) else { throw DesktopError("Demo image missing") }
        return image
    }
''' + text[end:]
    if name == 'PhoneBrowser':
        gallery_reset = '    private func resetGallery() {\n        selection = GallerySelection()'
        assert text.count(gallery_reset) == 1
        text = text.replace(gallery_reset, gallery_reset + '\n        if DemoData.selected { selection.select(0) }')
        file_selection = r'            history.current.selection.formIntersection(contents.map(\.id))'
        assert text.count(file_selection) == 1
        text = text.replace(file_selection, '            history.current.selection = DemoData.fileSelected ? ["Trip.pdf"] : []')
    localized = localize(text)
    (root / f'{name}.swift').write_text(localized)

(root / 'DemoData.swift').write_text('''import AppKit
@MainActor enum DemoData {
    static let metrics = DeviceMetrics(batteryPercent: 82, chargingStatus: 1, temperatureTenths: 294,
        storageTotalKiB: 240000000, storageUsedKiB: 90000000, storageFreeKiB: 149000000,
        memoryTotalKiB: 11718750, memoryAvailableKiB: 5300000, width: 1260, height: 2720, refreshRate: 120,
        systemVersion: "6.0.0", uptimeMinutes: 523)
    static var selected = false
    static var fileUploaded = false
    static var fileSelected = false
    static var files: [PhoneFile] {
        var items = ["Documents", "Download"].map { PhoneFile(name: $0, directory: true, size: 0) }
        if fileUploaded { items.append(PhoneFile(name: "Trip.pdf", directory: false, size: 43521)) }
        return items
    }
    static let assets: [MediaAsset] = [
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "usb-cat.png", video: false, size: 846152, modified: 1766505600),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-portrait.png", video: false, size: 502210, modified: 1766419200),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-closeup.png", video: false, size: 733422, modified: 1766332800),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-clip.mp4", video: true, size: 3241554, modified: 1766246400),
    ]
}
''')
