package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import java.util.HashMap;
import java.util.Map;
import java.util.regex.Pattern;

/** A small, validated snapshot of non-identifying phone diagnostics. */
record DeviceMetrics(Integer batteryPercent, Integer chargingStatus, Integer temperatureTenths,
                     Long storageTotalKiB, Long storageUsedKiB, Long storageFreeKiB,
                     Long memoryTotalKiB, Long memoryAvailableKiB,
                     Integer width, Integer height, Integer refreshRate, String foldStatus,
                     String systemVersion, Integer uptimeMinutes, SmartPerf.Summary hardware, Diagnostics diagnostics) {
    record Diagnostics(String architecture, String kernel, Integer apiVersion, String hardware,
                       String abi, Integer processors, String securityPatch, String hdcVersion,
                       Integer health, String technology, Integer microvolts, Integer virtualWidth,
                       Integer virtualHeight, Integer physicalWidth, Integer physicalHeight,
                       Long swapTotalKiB, Long swapFreeKiB, SmartPerf.Details performance) {}

    static boolean isQuery(String op) {
        return "metrics".equals(op) || "developer-metrics".equals(op);
    }

    private static final String COMMAND = "printf 'SM_METRICS_BATTERY\\n'; hidumper -s BatteryService -a '-i'; "
            + "printf 'SM_METRICS_STORAGE\\n'; df -k /data | while read fs total used free tail; do echo \"$total $used $free\"; done; "
            + "printf 'SM_METRICS_MEMORY\\n'; cat /proc/meminfo | grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):'; "
            + "printf 'SM_METRICS_DISPLAY\\n'; hidumper -s DisplayManagerService -a '-a'; "
            + "printf 'SM_METRICS_OS\\n'; param get const.product.os.dist.version; "
            + "printf 'SM_METRICS_UPTIME\\n'; uptime -p; ";
    private static final String EXTRA = "printf 'SM_METRICS_ARCH\\n'; uname -m; "
            + "printf 'SM_METRICS_KERNEL\\n'; uname -r; "
            + "printf 'SM_METRICS_API\\n'; param get const.ohos.apiversion; "
            + "printf 'SM_METRICS_HW\\n'; param get const.product.hardwareversion; "
            + "printf 'SM_METRICS_ABI\\n'; param get const.product.cpu.abilist; "
            + "printf 'SM_METRICS_CPU\\n'; nproc; "
            + "printf 'SM_METRICS_PATCH\\n'; param get const.ohos.version.security_patch; "
            + "printf 'SM_METRICS_HDC\\n'; param get const.hdc.version; ";
    private static final Pattern MARKER = Pattern.compile("(?m)^SM_METRICS_([A-Z]+)\\h*$");

    static DeviceMetrics read(HdcClient hdc, String serial, boolean developer, SmartPerf profile) {
        String command = COMMAND + (developer ? EXTRA : "") + "printf 'SM_METRICS_END\\n'";
        return parse(hdc.shell(serial, command, 6), developer, profile);
    }

    static DeviceMetrics parse(String output, boolean developer, SmartPerf profile) {
        if (output == null) return null;
        var sections = new HashMap<String,String>();
        var markers = MARKER.matcher(output);
        String previous = null;
        int start = 0;
        while (markers.find()) {
            if (previous != null) sections.put(previous, output.substring(start, markers.start()));
            previous = markers.group(1);
            start = markers.end();
            if (previous.equals("END")) break;
        }
        var battery = sections.getOrDefault("BATTERY", "");
        var storage = sections.getOrDefault("STORAGE", "");
        var memory = sections.getOrDefault("MEMORY", "");
        var display = sections.getOrDefault("DISPLAY", "");
        var panel = HdcClient.currentDisplay(display);
        var currentDisplay = panel.map(HdcClient.DisplayPanel::section).orElse("");
        Integer percent = integer(battery, "(?m)^\\h*capacity:\\h*(\\d{1,3})\\h*$", 0, 100);
        Integer charging = integer(battery, "(?m)^\\h*chargingStatus:\\h*(\\d)\\h*$", 0, 3);
        Integer temperature = integer(battery, "(?m)^\\h*temperature:\\h*(-?\\d{1,4})\\h*$", -400, 1000);
        Long total = null, used = null, free = null;
        for (String line : storage.lines().toList()) {
            if (!line.matches("\\h*\\d{1,12}\\h+\\d{1,12}\\h+\\d{1,12}\\h*")) continue;
            var numbers = line.strip().split("\\h+");
            long t = Long.parseLong(numbers[0]), u = Long.parseLong(numbers[1]), f = Long.parseLong(numbers[2]);
            if (t > 0 && u <= t && f <= t-u) { total = t; used = u; free = f; }
            break;
        }
        Long memoryTotal = longValue(memory, "(?m)^MemTotal:\\h*(\\d{1,12})\\h+kB\\h*$", false);
        Long memoryAvailable = longValue(memory, "(?m)^MemAvailable:\\h*(\\d{1,12})\\h+kB\\h*$", true);
        if (memoryTotal == null || memoryAvailable == null || memoryAvailable > memoryTotal) {
            memoryTotal = null;
            memoryAvailable = null;
        }
        Integer width = panel.map(HdcClient.DisplayPanel::width).orElse(null);
        Integer height = panel.map(HdcClient.DisplayPanel::height).orElse(null);
        Integer refresh = integer(currentDisplay, "(?m)^\\h*RefreshRate:\\h*(\\d{1,3})\\h*$", 1, 240);
        var fold = foldStatus(currentDisplay);
        var version = text(sections.getOrDefault("OS",""), "(?m)^(\\d{1,3}(?:\\.\\d{1,4}){1,3})\\h*$");
        var uptime = uptimeMinutes(sections.getOrDefault("UPTIME",""));
        var hardware = profile == null ? null : profile.summary();
        var diagnostics = developer ? diagnostics(sections,battery,memory,currentDisplay,profile == null ? null : profile.details()) : null;
        if (percent == null && total == null && memoryTotal == null && width == null && refresh == null
                && fold == null && version == null && uptime == null && hardware == null && diagnostics == null) return null;
        return new DeviceMetrics(percent,charging,temperature,total,used,free,
                memoryTotal,memoryAvailable,width,height,refresh,fold,version,uptime,hardware,diagnostics);
    }

    // FoldStatus is descriptive only. On dual-hinge phones EXPAND can mean just two panels.
    private static String foldStatus(String display) {
        String raw = text(display, "(?m)^\\h*DisplayFoldStatus:\\h*(?:FOLD_STATUS_)?([A-Z_0-9]{1,48})\\h*$");
        if (raw == null) return null;
        return switch (raw.replace("EXPANDED", "EXPAND").replace("FOLDED", "FOLD")) {
            case "1", "EXPAND" -> "EXPAND";
            case "2", "FOLD" -> "FOLD";
            case "3", "HALF_FOLD" -> "HALF_FOLD";
            case "11", "EXPAND_WITH_SECOND_EXPAND" -> "EXPAND_BOTH";
            case "12", "FOLD_WITH_SECOND_EXPAND" -> "FOLD_EXPAND";
            case "13", "HALF_FOLD_WITH_SECOND_EXPAND" -> "HALF_EXPAND";
            case "21", "EXPAND_WITH_SECOND_HALF_FOLD" -> "EXPAND_HALF";
            case "22", "FOLD_WITH_SECOND_HALF_FOLD" -> "FOLD_HALF";
            case "23", "HALF_FOLD_WITH_SECOND_HALF_FOLD" -> "HALF_BOTH";
            default -> null;
        };
    }

    private static Integer uptimeMinutes(String output) {
        var match = Pattern.compile("(?m)^up (?:(\\d{1,4}) weeks?, )?(?:(\\d{1,2}) days?, )?"
                + "(?:(\\d{1,2}) hours?, )?(\\d{1,2}) minutes?\\h*$").matcher(output);
        if (!match.find()) return null;
        int result = 0;
        int[] scale = {10080,1440,60,1};
        for (int i=0; i<scale.length; i++)
            if (match.group(i+1)!=null) result += Integer.parseInt(match.group(i+1)) * scale[i];
        return result;
    }

    private static Diagnostics diagnostics(Map<String,String> sections, String battery, String memory, String display,
                                           SmartPerf.Details performance) {
        var arch = text(sections.getOrDefault("ARCH",""), "(?m)^(aarch64|arm64|armv7l|riscv64|x86_64)\\h*$");
        var kernel = text(sections.getOrDefault("KERNEL",""), "(?m)^(HongMeng Kernel [0-9]+(?:\\.[0-9]+){1,3})\\h*$");
        var api = integer(sections.getOrDefault("API",""), "(?m)^(\\d{1,3})\\h*$", 1, 200);
        var hardware = text(sections.getOrDefault("HW",""), "(?m)^([A-Z0-9][A-Z0-9._-]{1,18})\\h*$");
        var abi = text(sections.getOrDefault("ABI",""), "(?m)^((?:arm64-v8a|armeabi-v7a|x86_64|riscv64)(?:, ?armeabi-v7a)?)\\h*$");
        if (abi == null && performance != null) abi = performance.abi();
        var cores = integer(sections.getOrDefault("CPU",""), "(?m)^(\\d{1,3})\\h*$", 1, 256);
        var patch = text(sections.getOrDefault("PATCH",""), "(?m)^(20\\d\\d[-/]\\d\\d[-/]\\d\\d)\\h*$");
        var hdc = text(sections.getOrDefault("HDC",""), "(?m)^(?:Ver: *)?(\\d+(?:\\.\\d+){1,3}[a-z]?)\\h*$");
        var health = integer(battery,"(?m)^\\h*healthState:\\h*(\\d)\\h*$", 1, 5);
        var technology = text(battery,"(?im)^\\h*technology:\\h*(Li-poly|Li-ion|LiPo|Li-ion-polymer)\\h*$");
        var voltage = integer(battery,"(?m)^\\h*voltage:\\h*(\\d{7,8})\\h*$",1_000_000,12_000_000);
        Integer vw = dimension(display,"VirtualWidth"), vh = dimension(display,"VirtualHeight");
        Integer pw = dimension(display,"PhyWidth"), ph = dimension(display,"PhyHeight");
        var swap = longValue(memory,"(?m)^SwapTotal:\\h*(\\d{1,12})\\h+kB\\h*$",false);
        var free = longValue(memory,"(?m)^SwapFree:\\h*(\\d{1,12})\\h+kB\\h*$",true);
        if (swap == null || free == null || free > swap) { swap = null; free = null; }
        if (arch == null && kernel == null && api == null && hardware == null && abi == null
                && cores == null && patch == null && hdc == null && health == null && technology == null
                && voltage == null && vw == null && pw == null && swap == null && performance == null) return null;
        return new Diagnostics(arch,kernel,api,hardware,abi,cores,patch,hdc,health,technology,voltage,
                vw,vh,pw,ph,swap,free,performance);
    }

    private static Integer dimension(String display, String name) {
        return integer(display,"(?m)^\\h*" + name + ":\\h*(\\d{1,5})\\h*$",1,10000);
    }

    private static String text(String input, String regex) {
        var matcher = Pattern.compile(regex).matcher(input);
        return matcher.find() ? matcher.group(1) : null;
    }
    private static Integer integer(String input, String regex, int min, int max) {
        var value = text(input,regex);
        if (value == null) return null;
        try {
            int parsed = Integer.parseInt(value);
            return parsed >= min && parsed <= max ? parsed : null;
        } catch (NumberFormatException ignored) { return null; }
    }
    private static Long longValue(String input, String regex, boolean allowZero) {
        var value = text(input,regex);
        if (value == null) return null;
        try {
            long parsed = Long.parseLong(value);
            return parsed > 0 || allowZero && parsed == 0 ? parsed : null;
        } catch (NumberFormatException ignored) { return null; }
    }
}
