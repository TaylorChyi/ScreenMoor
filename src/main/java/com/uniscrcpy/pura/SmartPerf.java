package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import java.util.*;
import java.util.regex.Pattern;

/** One hardware report per USB session. The raw report includes a serial and must not be forwarded. */
record SmartPerf(Summary summary, Details details) {
    record Summary(String chip, Integer maxKHz, Integer width, Integer height) {}
    record Cluster(String policy, List<Integer> cpus, int minKHz, int maxKHz) {}
    record Details(List<Cluster> clusters, Long gpuMinHz, Long gpuMaxHz, String board,
                   String system, String version, String abi) {}

    static SmartPerf read(HdcClient hdc, String serial) {
        return parse(hdc.shell(serial, "SP_daemon -deviceinfo", 4));
    }

    static SmartPerf parse(String output) {
        if (output == null || output.isBlank()) return null;
        var fields = new HashMap<String,String>();
        output.lines().forEach(line -> {
            int colon = line.indexOf(':');
            if (colon <= 0) return;
            String key = line.substring(0, colon).strip();
            if (key.matches("deviceTypeName|activeMode|board|fullname|daemonPerfVersion|abilist|cpu_cluster_name"
                    + "|cpu_c[1-9]_(?:cluster|min|max)|gpu_(?:min|max)_freq"))
                fields.put(key, line.substring(colon + 1).strip());
        });
        var model = Pattern.compile("(?i)kirin\\h*(\\d{3,4}[a-z]{0,2}|[a-z]\\d{2,3})")
                .matcher(fields.getOrDefault("deviceTypeName", ""));
        String chip = model.matches() ? "Kirin " + model.group(1).toUpperCase(Locale.ROOT) : null;
        var mode = Pattern.compile("(\\d{3,4})[xX](\\d{3,4})").matcher(fields.getOrDefault("activeMode", ""));
        Integer width = null, height = null;
        if (mode.matches() && Integer.parseInt(mode.group(1)) >= 240 && Integer.parseInt(mode.group(2)) >= 240) {
            width = Integer.valueOf(mode.group(1));
            height = Integer.valueOf(mode.group(2));
        }

        var policies = fields.getOrDefault("cpu_cluster_name", "").split("\\s+");
        var clusters = new ArrayList<Cluster>();
        var seen = new HashSet<Integer>();
        for (int i = 1; i <= 9; i++) {
            String key = "cpu_c" + i + "_";
            var ids = valid(fields, key + "cluster", "\\d{1,2}(?:\\h+\\d{1,2}){0,63}");
            var low = valid(fields, key + "min", "[1-9]\\d{4,6}");
            var high = valid(fields, key + "max", "[1-9]\\d{4,6}");
            if (ids == null || low == null || high == null) continue;
            var cpus = Arrays.stream(ids.split("\\h+")).map(Integer::valueOf).toList();
            int min = Integer.parseInt(low), max = Integer.parseInt(high);
            if (min > max || new HashSet<>(cpus).size() != cpus.size() || !Collections.disjoint(seen, cpus)) continue;
            seen.addAll(cpus);
            var policy = i <= policies.length && policies[i-1].matches("policy\\d{1,2}") ? policies[i-1] : null;
            clusters.add(new Cluster(policy, cpus, min, max));
        }
        Integer peak = clusters.stream().map(Cluster::maxKHz).max(Integer::compare).orElse(null);
        var gpuLow = valid(fields, "gpu_min_freq", "[1-9]\\d{6,9}");
        var gpuHigh = valid(fields, "gpu_max_freq", "[1-9]\\d{6,9}");
        Long min = gpuLow == null ? null : Long.valueOf(gpuLow);
        Long max = gpuHigh == null ? null : Long.valueOf(gpuHigh);
        if (min == null || max == null || min > max) { min = null; max = null; }

        var board = valid(fields, "board", "[a-zA-Z0-9._-]{1,24}");
        var system = valid(fields, "fullname", "(?:OpenHarmony|HarmonyOS)-\\d{1,3}(?:\\.\\d{1,5}){1,4}");
        var version = valid(fields, "daemonPerfVersion", "\\d{1,3}(?:\\.\\d{1,5}){1,3}");
        var abi = valid(fields, "abilist", "(?:arm64-v8a|armeabi-v7a|x86_64|riscv64)(?:, ?armeabi-v7a)?");
        var summary = chip == null && width == null && peak == null ? null : new Summary(chip, peak, width, height);
        var details = clusters.isEmpty() && min == null && board == null && system == null && version == null && abi == null
                ? null : new Details(List.copyOf(clusters), min, max, board, system, version, abi);
        return summary == null && details == null ? null : new SmartPerf(summary, details);
    }

    private static String valid(Map<String,String> fields, String name, String regex) {
        var value = fields.get(name);
        return value != null && value.matches(regex) ? value : null;
    }
}
