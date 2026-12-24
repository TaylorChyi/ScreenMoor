package com.uniscrcpy.pura;

import javafx.application.Application;

/** Local Apple Silicon launcher. Keep the upstream multi-platform app available separately. */
public final class PuraLink {
    public static void main(String[] args) {
        // Match the upstream macOS glyph rendering workaround before JavaFX starts.
        System.setProperty("prism.order", "sw");
        System.setProperty("prism.lcdtext", "false");
        System.setProperty("prism.text", "t2k");
        System.setProperty("puralink.local", "true");
        System.setProperty("logback.configurationFile", "pura-log.xml");
        if (args.length == 1 && args[0].equals("--mcp")) {
            PhoneMcp.serve();
            return;
        }
        if (args.length!=1 || !(args[0].equals("--desktop") || args[0].equals("--desktop-fallback"))) return;
        System.setProperty("screenmoor.nativeUSB",Boolean.toString(args[0].equals("--desktop")));
        System.setProperty("glass.taskbarApplication","false");
        Application.launch(Workspace.class, args);
        // The Huawei SDK can leave a non-daemon executor parked after a successful stop.
        // Wait for our own shutdown work first, including pending temporary file cleanup.
        Workspace.awaitShutdown();
        System.exit(0);
    }
}
