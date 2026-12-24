package com.uniscrcpy.util;

/** ScreenMoor extracts taxiao's version reader so the shared UI can build without the upstream launcher. */
public final class AppVersion {
    private AppVersion() {}
    private static final org.slf4j.Logger log = org.slf4j.LoggerFactory.getLogger(AppVersion.class);
    public static final String VERSION = loadVersion();

    private static String loadVersion() {
        try (var in = AppVersion.class.getResourceAsStream("/app.properties")) {
            if (in != null) {
                var p = new java.util.Properties();
                p.load(in);
                String v = p.getProperty("app.version");
                // 含 ${ 说明资源过滤未生效（直接跑 classes 目录），按未知版本兜底
                if (v != null && !v.isBlank() && !v.contains("${")) {
                    return v.trim();
                }
            }
        } catch (java.io.IOException e) {
            log.warn("read app.properties failed: {}", e.toString());
        }
        return "0.0.0-dev";
    }
}
