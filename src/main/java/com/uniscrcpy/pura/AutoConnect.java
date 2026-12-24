package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import java.util.Locale;
import com.uniscrcpy.device.DeviceInfo;
import java.util.regex.Pattern;

/** Only an authorized physical Huawei phone may trigger connection actions. */
final class AutoConnect {
    private static final Pattern FOCUS = Pattern.compile("Focus window:\\s*(\\d+)");
    record Identity(DeviceInfo device, boolean supported, String brand, String modelNumber) {}
    // A single HDC invocation avoids four command startups on each connection.
    private static final String IDENTITY = "printf 'SM1\\n'; param get const.product.brand; "
            + "param get const.product.devicetype; param get const.product.name; "
            + "param get const.product.model; param get const.product.software.version; printf 'SM2\\n'";

    private static boolean eligible(String serial, String brand, String type) {
        return serial.matches("[A-Za-z0-9_-]{8,}") && "HUAWEI".equalsIgnoreCase(brand.strip())
                && "phone".equalsIgnoreCase(type.strip());
    }

    static boolean supported(HdcClient hdc,String serial) {
        return serial.matches("[A-Za-z0-9_-]{8,}") && eligible(serial,hdc.getParam(serial,"const.product.brand"),
                hdc.getParam(serial,"const.product.devicetype"));
    }

    private static String value(String text) {
        return text.isBlank() || text.equals("null") || text.contains("[Fail]") ? "" : text;
    }

    static Identity identify(HdcClient hdc,String serial) {
        String[] fields = hdc.shell(serial,IDENTITY,10).lines().map(String::strip).toArray(String[]::new);
        if (fields.length == 7 && fields[0].equals("SM1") && fields[6].equals("SM2")
                && java.util.Arrays.stream(fields).noneMatch(v -> v.startsWith("[Fail]"))) {
            var name = value(fields[3]);
            var model = value(fields[4]);
            var device = new DeviceInfo(serial,name.isEmpty() ? model : name,value(fields[5]));
            return new Identity(device,eligible(serial,fields[1],fields[2]),value(fields[1]),model);
        }
        // Older shells can omit a missing value or not support multiple commands.
        return new Identity(hdc.describe(serial),supported(hdc,serial),"","");
    }

    enum Focus { READY, LOCKED, WECHAT, UNKNOWN }

    static Focus focus(HdcClient hdc, String serial) {
        return classify(hdc.shell(serial, "hidumper -s WindowManagerService -a '-a'", 10));
    }
    static boolean safeFocus(String dump) {
        return classify(dump) == Focus.READY;
    }
    static Focus classify(String dump) {
        var focus = FOCUS.matcher(dump);
        if (!focus.find()) return Focus.UNKNOWN;
        String app = dump.lines().map(line -> line.strip().split("\\s+"))
                .filter(t -> t.length > 7 && t[3].equals(focus.group(1))).map(t -> t[0]).findFirst()
                .orElse("").toLowerCase(Locale.ROOT);
        if (app.isBlank()) return Focus.UNKNOWN;
        if (app.matches(".*(wechat|tencent.mm|微信).*")) return Focus.WECHAT;
        if (app.matches(".*(screenlock|lockscreen|keyguard).*")) return Focus.LOCKED;
        return Focus.READY;
    }
    private AutoConnect() {}
}
