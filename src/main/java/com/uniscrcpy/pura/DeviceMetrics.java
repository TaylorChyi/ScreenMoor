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
                     String systemVersion, Integer uptimeMinutes, Diagnostics diagnostics) {
    record Diagnostics(String architecture, String kernel, Integer apiVersion, String hardware,
                       String abi, Integer processors, String securityPatch, String hdcVersion,
                       Integer health, String technology, Integer microvolts, Integer virtualWidth,
                       Integer virtualHeight, Integer physicalWidth, Integer physicalHeight,
                       Long swapTotalKiB, Long swapFreeKiB) {}

    static boolean isQuery(String op) {
        return "metrics".equals(op) || "developer-metrics".equals(op);
    }

    // SmartPerf also reports the serial. Keep only a recognised chip name, never the full reply.
    static String readChip(HdcClient hdc, String serial) {
        String report = hdc.shell(serial, "SP_daemon -deviceinfo", 4);
        if (report == null) return null;
        String model = text(report, "(?im)^\\h*deviceTypeName:\\h*kirin\\h*(\\d{3,4}[a-z]{0,2}|[a-z]\\d{2,3})\\h*$");
        return model == null ? null : "Kirin " + model.toUpperCase(java.util.Locale.ROOT);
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

    static DeviceMetrics read(HdcClient hdc, String serial, boolean developer) {
        String command = COMMAND + (developer ? EXTRA : "") + "printf 'SM_METRICS_END\\n'";
        return parse(hdc.shell(serial, command, 6), developer);
    }

    static DeviceMetrics parse(String output, boolean developer) {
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
        Integer width = null, height = null;
        var bounds = Pattern.compile("(?m)^\\h*Bounds<L,T,W,H>:\\h*0,\\h*0,\\h*(\\d{1,5}),\\h*(\\d{1,5}),?\\h*$").matcher(display);
        while (bounds.find()) {
            int a = Integer.parseInt(bounds.group(1)), b = Integer.parseInt(bounds.group(2));
            if (a >= 240 && a <= 10000 && b >= 240 && b <= 10000) {
                width = Math.min(a,b);
                height = Math.max(a,b);
                break;
            }
        }
        Integer refresh = integer(display, "(?m)^\\h*RefreshRate:\\h*(\\d{1,3})\\h*$", 1, 240);
        var fold = text(display, "(?m)^\\h*DisplayFoldStatus:\\h*(FOLD|EXPAND|HALF_FOLD)\\h*$");
        var version = text(sections.getOrDefault("OS",""), "(?m)^(\\d{1,3}(?:\\.\\d{1,4}){1,3})\\h*$");
        var uptime = uptimeMinutes(sections.getOrDefault("UPTIME",""));
        var diagnostics = developer ? diagnostics(sections,battery,memory,display) : null;
        if (percent == null && total == null && memoryTotal == null && width == null && refresh == null
                && fold == null && version == null && uptime == null && diagnostics == null) return null;
        return new DeviceMetrics(percent,charging,temperature,total,used,free,
                memoryTotal,memoryAvailable,width,height,refresh,fold,version,uptime,diagnostics);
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

    private static Diagnostics diagnostics(Map<String,String> sections, String battery, String memory, String display) {
        var arch = text(sections.getOrDefault("ARCH",""), "(?m)^(aarch64|arm64|armv7l|riscv64|x86_64)\\h*$");
        var kernel = text(sections.getOrDefault("KERNEL",""), "(?m)^(HongMeng Kernel [0-9]+(?:\\.[0-9]+){1,3})\\h*$");
        var api = integer(sections.getOrDefault("API",""), "(?m)^(\\d{1,3})\\h*$", 1, 200);
        var hardware = text(sections.getOrDefault("HW",""), "(?m)^([A-Z0-9][A-Z0-9._-]{1,18})\\h*$");
        var abi = text(sections.getOrDefault("ABI",""), "(?m)^((?:arm64-v8a|armeabi-v7a|x86_64|riscv64)(?:, ?armeabi-v7a)?)\\h*$");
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
                && voltage == null && vw == null && pw == null && swap == null) return null;
        return new Diagnostics(arch,kernel,api,hardware,abi,cores,patch,hdc,health,technology,voltage,
                vw,vh,pw,ph,swap,free);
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
