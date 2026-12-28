package com.uniscrcpy.adapter.harmony;

import com.uniscrcpy.device.DeviceInfo;

import com.uniscrcpy.util.ProcessRunner;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * hdc 命令封装。所有设备交互（shell / fport / 文件传输）经过这里。
 * 解析逻辑拆为包可见静态方法，便于单测。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public class HdcClient {

    private static final Logger log = LoggerFactory.getLogger(HdcClient.class);
    private static final Pattern SCREEN_SIZE = Pattern.compile("(?m)^\\h*activeMode:\\h*(\\d{1,5})x(\\d{1,5})\\b");
    private static final Pattern REFRESH_RATE = Pattern.compile("refresh[Rr]ate[=:]\\s*(\\d+)");
    /** uitest dumpLayout 根节点 bounds（JSON 头部 `"bounds":"[0,0][W,H]"`）。 */
    private static final Pattern UI_DUMP_BOUNDS =
            Pattern.compile("\"bounds\":\"\\[0,0\\]\\[(\\d+),(\\d+)\\]\"");

    /** 命令执行 seam：测试注入脚本化实现。 */
    @FunctionalInterface
    interface CommandRunner {
        ProcessRunner.Result run(List<String> command, long timeoutSec);
    }

    private final Path hdc;
    private final CommandRunner runner;

    public HdcClient(Path hdc) {
        this(hdc, (cmd, timeoutSec) -> ProcessRunner.run(cmd, timeoutSec, TimeUnit.SECONDS));
    }

    HdcClient(Path hdc, CommandRunner runner) {
        this.hdc = hdc;
        this.runner = runner;
    }

    public HdcClient() {
        this(HdcLocator.locate());
    }

    /** hdc list targets 原始输出 → 序列号列表。 */
    static List<String> parseTargets(String output) {
        List<String> serials = new ArrayList<>();
        for (String line : output.split("\n")) {
            String s = line.trim();
            if (s.isEmpty() || s.contains("[Empty]") || s.equalsIgnoreCase("empty")) {
                continue;
            }
            serials.add(s);
        }
        return serials;
    }

    /** Only a single current mode can identify a legacy screen. */
    static Optional<int[]> parseScreenSize(String output) {
        if (output == null) return Optional.empty();
        Matcher m = SCREEN_SIZE.matcher(output);
        if (m.find()) {
            int w = Integer.parseInt(m.group(1)), h = Integer.parseInt(m.group(2));
            if (validDisplaySize(w, h) && !m.find()) return Optional.of(new int[]{w, h});
        }
        return Optional.empty();
    }

    /**
     * uitest dumpLayout 根节点 bounds → 归一化竖屏基准 {短边, 长边}。
     * dumpLayout 与触摸注入使用同一「当前显示方向」坐标空间（横屏实测根节点
     * [0,0][2860,1272]）——折叠屏展开/收起后它是唯一跟随切换的权威基准源
     * （SP_daemon -screen 报外屏面板固定模式，不跟随，Pura X 实测 2026-12-07）。
     */
    static Optional<int[]> parseUiDumpBounds(String jsonHead) {
        Matcher m = UI_DUMP_BOUNDS.matcher(jsonHead);
        if (m.find()) {
            int w = Integer.parseInt(m.group(1));
            int h = Integer.parseInt(m.group(2));
            return Optional.of(new int[]{Math.min(w, h), Math.max(w, h)});
        }
        return Optional.empty();
    }

    // PuraLink modification: query the active panel without dumping application UI to disk.
    private static final Pattern SCREEN_HEADING = Pattern.compile(
            "(?m)^-+\\h*Screen ID:\\h*(\\d+)\\h*-+\\h*$");
    private static final Pattern DISPLAY_SECTION_END = Pattern.compile(
            "(?m)^-+\\h*(?:Screen ID:|Display ID:|Client Screen Infos|Client Display Infos)");
    private static final Pattern DISPLAY_BOUNDS = Pattern.compile(
            "(?m)^\\h*Bounds<L,T,W,H>:\\h*0,\\h*0,\\h*(\\d{1,5}),\\h*(\\d{1,5}),?\\h*$");

    private static boolean validDisplaySize(int w, int h) {
        return w >= 240 && w <= 10000 && h >= 240 && h <= 10000;
    }

    private static Optional<int[]> bounds(String block) {
        Matcher m = DISPLAY_BOUNDS.matcher(block);
        if (!m.find()) return Optional.empty();
        int w = Integer.parseInt(m.group(1)), h = Integer.parseInt(m.group(2));
        return validDisplaySize(w, h) ? Optional.of(new int[]{w, h}) : Optional.empty();
    }

    private static String field(String block, String name) {
        Matcher match = Pattern.compile("(?m)^\\h*" + name + "(?::|\\h+)\\h*([^\\r\\n]*?)\\h*$")
                .matcher(block);
        return match.find() ? match.group(1) : null;
    }

    public record DisplayPanel(String section, int width, int height) {}

    /** The selected physical screen's section. Metadata must come from this same section. */
    public static Optional<DisplayPanel> currentDisplay(String dump) {
        if (dump == null) return Optional.empty();
        Matcher headings = SCREEN_HEADING.matcher(dump);
        DisplayPanel selected = null;
        int best = -1;
        boolean ambiguous = false;
        boolean hasSections = false;
        while (headings.find()) {
            hasSections = true;
            String id = headings.group(1);
            Matcher end = DISPLAY_SECTION_END.matcher(dump);
            int start = headings.end();
            int stop = end.find(start) ? end.start() : dump.length();
            String block = dump.substring(start, stop);
            // ScreenType 2 and SourceMode 1 are virtual/mirrored panels in observed dumps.
            if ("2".equals(field(block, "ScreenType")) || "1".equals(field(block, "SourceMode"))
                    || "4294967295".equals(field(block, "RSScreenId"))) continue;
            var size = bounds(block);
            if (size.isEmpty()) continue;
            String displayId = field(block, "DisplayId");
            int priority = 0;
            if ("1".equals(field(block, "ScreenType"))) priority += 2;
            if ("0".equals(field(block, "SourceMode"))) priority += 2;
            if ("0".equals(field(block, "ScreenPowerState"))) priority += 2;
            if (id.equals(displayId)) priority++;
            if (displayId != null && displayId.equals(field(block, "MainDisplayIdOfGroup"))) priority += 3;
            if (selected == null || priority > best) {
                selected = new DisplayPanel(block, size.get()[0], size.get()[1]);
                best = priority;
                ambiguous = false;
            } else if (priority == best
                    && (selected.width() != size.get()[0] || selected.height() != size.get()[1])) {
                ambiguous = true;
            }
        }
        if (hasSections) return selected == null || ambiguous ? Optional.empty() : Optional.of(selected);
        // Older single-screen dumps have no section headings. Do not guess between panels.
        Matcher candidates = DISPLAY_BOUNDS.matcher(dump);
        int[] legacySize = null;
        while (candidates.find()) {
            int w = Integer.parseInt(candidates.group(1)), h = Integer.parseInt(candidates.group(2));
            if (!validDisplaySize(w, h)) continue;
            if (legacySize != null && (legacySize[0] != w || legacySize[1] != h)) return Optional.empty();
            legacySize = new int[]{w, h};
        }
        return legacySize == null ? Optional.empty() : Optional.of(new DisplayPanel(dump, legacySize[0], legacySize[1]));
    }

    static Optional<int[]> parseActiveDisplay(String dump) {
        return currentDisplay(dump).map(panel -> new int[]{
                Math.min(panel.width(), panel.height()), Math.max(panel.width(), panel.height())});
    }

    public Optional<int[]> activeDisplay(String sn) {
        String dump = shell(sn, "hidumper -s DisplayManagerService -a '-a'", 10);
        // An explicit but ambiguous dump cannot be resolved by SP_daemon, which may
        // report the fixed mode of an inactive panel.
        if (dump != null && dump.contains("Bounds<L,T,W,H>")) return parseActiveDisplay(dump);
        return screenSize(sn).map(s -> new int[]{Math.min(s[0], s[1]), Math.max(s[0], s[1])});
    }

    static Optional<Integer> parseRefreshRate(String output) {
        if (output == null) return Optional.empty();
        Matcher m = REFRESH_RATE.matcher(output);
        if (m.find()) {
            try {
                int rate = Integer.parseInt(m.group(1));
                if (rate >= 1 && rate <= 240) return Optional.of(rate);
            } catch (NumberFormatException ignored) {
                // Invalid device output is treated like a missing refresh rate.
            }
        }
        return Optional.empty();
    }

    /** Require HDC's transport and connection state, even for serial-looking network endpoints. */
    public List<String> listUsbTargets() {
        var result = runner.run(List.of(hdc.toString(), "list", "targets", "-v"), 15);
        if (!result.ok()) return List.of();
        return result.stdout().lines().map(row -> row.strip().split("\\s+"))
                .filter(row -> row.length >= 3 && row[1].equals("USB") && row[2].equals("Connected"))
                .map(row -> row[0]).filter(serial -> serial.matches("[A-Za-z0-9_-]{8,}"))
                .distinct().sorted().toList();
    }

    public List<String> listTargets() {
        ProcessRunner.Result r = runner.run(List.of(hdc.toString(), "list", "targets"), 30);
        if (!r.ok()) {
            log.warn("hdc list targets failed: {}", r.output().trim());
            return List.of();
        }
        return parseTargets(r.stdout());
    }

    /** 在指定设备执行 shell 命令（命令字符串由设备端 shell 解析，支持管道）。 */
    public String shell(String sn, String command) {
        return shell(sn, command, 30);
    }

    public String shell(String sn, String command, long timeoutSec) {
        ProcessRunner.Result r = runner.run(
                List.of(hdc.toString(), "-t", sn, "shell", command), timeoutSec);
        return r.output().trim();
    }

    /** 无线调试连接结果：ok 为 hdc 退出码，message 为输出或兜底提示。 */
    public record TconnResult(boolean ok, String message) { }

    /**
     * 无线调试连接：hdc tconn &lt;ip:port&gt;。
     * 成功后设备会以 ip:port 形式出现在 list targets，由设备轮询自动发现。
     */
    public TconnResult tconn(String addr) {
        ProcessRunner.Result r = runner.run(List.of(hdc.toString(), "tconn", addr), 15);
        String out = r.output().trim();
        boolean ok = acceptConnOutput(r.ok(), out);
        String message = out.isEmpty() ? (ok ? "已发起连接" : "连接失败") : out;
        log.info("tconn {}: {}", addr, message);
        return new TconnResult(ok, message);
    }

    /**
     * hdc tconn 家族结果判定——**退出码不可信**：真机实锤 `tconn 错误IP` 输出
     * `[Fail]Connect failed` 但**退出码=0**（hdc 3.2.0c），旧实现按 r.ok() 判
     * → 错误 IP 也「连接成功」（用户实测 2026-12-08）。成功输出=`Connect OK`；
     * 重复连接同一地址=`[Info]Target is connected`（目标已连上，按成功）；
     * 其余（空/未知版本措辞）退回退出码。
     */
    private static boolean acceptConnOutput(boolean exitOk, String out) {
        if (out.contains("[Fail]")) {
            return false;
        }
        if (out.contains("Connect OK") || out.contains("Target is connected")) {
            return true;
        }
        return exitOk;
    }

    /**
     * 无线调试断开：hdc tconn &lt;ip:port&gt; -remove。
     * 实测 hdc 无独立 tdisconnect 子命令（或无效），断开走 tconn -remove。
     */
    public TconnResult tdisconnect(String addr) {
        ProcessRunner.Result r = runner.run(
                List.of(hdc.toString(), "tconn", addr, "-remove"), 15);
        String out = r.output().trim();
        // 同 tconn：[Fail] 措辞优先于退出码（hdc 失败也返回 0，见 acceptConnOutput 注释）
        boolean ok = acceptConnOutput(r.ok(), out);
        String message = out.isEmpty() ? (ok ? "已断开" : "断开失败") : out;
        log.info("tconn {} -remove: {}", addr, message);
        return new TconnResult(ok, message);
    }

    public boolean fport(String sn, int localPort, String remote) {
        ProcessRunner.Result r = runner.run(
                List.of(hdc.toString(), "-t", sn, "fport", "tcp:" + localPort, remote), 15);
        if (!r.ok()) {
            log.warn("fport tcp:{} -> {} failed: {}", localPort, remote, r.output().trim());
        }
        return r.ok();
    }

    public boolean fportRemove(String sn, int localPort) {
        ProcessRunner.Result r = runner.run(
                List.of(hdc.toString(), "-t", sn, "fport", "rm", "tcp:" + localPort), 15);
        return r.ok();
    }

    public boolean fileSend(String sn, Path local, String remotePath) {
        ProcessRunner.Result r = runner.run(
                List.of(hdc.toString(), "-t", sn, "file", "send", local.toString(), remotePath), 60);
        if (!r.ok()) {
            log.warn("file send {} -> {} failed: {}", local, remotePath, r.output().trim());
        }
        return r.ok();
    }

    /** 读取设备参数（param get），返回去除换行的值。 */
    public String getParam(String sn, String name) {
        return shell(sn, "param get " + name).trim();
    }

    /** hdc 瞬时错误串（如 [Fail][E000004] 通道建立中）与空值都不算有效参数值。 */
    private static boolean invalidParam(String v) {
        return v.isBlank() || v.equals("null") || v.contains("[Fail]");
    }

    /** 填充设备详情（型号 / 系统版本）。 */
    public DeviceInfo describe(String sn) {
        String model = getParam(sn, "const.product.name");
        if (invalidParam(model)) {
            model = getParam(sn, "const.product.model");
        }
        if (invalidParam(model)) {
            // 设备刚上线时 hdc 报 [Fail][E000004]（communication channel is being
            // established），属瞬时态：等 2s 重试一次；仍失败则留空，不把错误串当型号
            try {
                Thread.sleep(2000);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
            model = getParam(sn, "const.product.name");
            if (invalidParam(model)) {
                model = getParam(sn, "const.product.model");
            }
        }
        if (invalidParam(model)) {
            model = "";
        }
        String os = getParam(sn, "const.product.software.version");
        if (invalidParam(os)) {
            os = "";
        }
        return new DeviceInfo(sn, model, os);
    }

    /**
     * 查询屏幕分辨率与刷新率。SP_daemon 输出格式见 HOS_SCRCPY_PROTOCOL.md。
     * 返回 int[]{width, height, refreshRate}，解析失败返回 empty。
     */
    public Optional<int[]> screenSize(String sn) {
        String out = shell(sn, "SP_daemon -screen", 10);
        Optional<int[]> size = parseScreenSize(out);
        if (size.isEmpty()) {
            log.warn("parse screen size failed");
            return Optional.empty();
        }
        int[] wh = size.get();
        int rate = parseRefreshRate(out).filter(value -> value >= 1 && value <= 240).orElse(60);
        return Optional.of(new int[]{wh[0], wh[1], rate});
    }

    /** 设备是否在线（带一次重试，规避 hdc 偶发超时）。 */
    public boolean isOnline(String sn) {
        if (listTargets().contains(sn)) {
            return true;
        }
        return listTargets().contains(sn);
    }

    public Path hdcPath() {
        return hdc;
    }
}
