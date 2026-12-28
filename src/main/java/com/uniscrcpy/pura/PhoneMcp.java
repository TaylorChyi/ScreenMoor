package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.*;
import io.modelcontextprotocol.json.jackson3.JacksonMcpJsonMapper;
import io.modelcontextprotocol.server.McpServer;
import io.modelcontextprotocol.server.McpServerFeatures.SyncToolSpecification;
import io.modelcontextprotocol.server.transport.StdioServerTransportProvider;
import io.modelcontextprotocol.spec.McpSchema.*;
import tools.jackson.databind.json.JsonMapper;

import java.io.*;
import java.nio.file.*;
import java.time.Duration;
import java.util.*;
import java.util.concurrent.CountDownLatch;


/** Local Codex tools. No shell passthrough, app-private paths, UI dumps or screen capture. */
public final class PhoneMcp {
    private static final JacksonMcpJsonMapper JSON = new JacksonMcpJsonMapper(JsonMapper.builder().build());
    private static final Path EXCHANGE = Path.of(System.getProperty("user.home"), "Downloads", "PuraLink");
    private static final Map<String,Object> PAGE = Map.of("type","integer","minimum",1,"maximum",100000,
            "description","页码，从 1 起，每页最多 40 项");
    private static final Map<String,Object> FOLDER = text("相对于手机公共文件的文件夹，例如 Download。根目录用空字符串");
    private static final Map<String,Object> NAME = text("单个文件名，不能包含路径");
    private static final Map<String,Object> ALBUM = text("手机相册的精确名称");
    private static final String APP = Path.of(System.getProperty("user.home"), "Applications","ScreenMoor.app").toString();

    private PhoneMcp() {}

    static void serve() {
        var ended = new CountDownLatch(1);
        InputStream input = new FilterInputStream(System.in) {
            @Override public int read(byte[] b, int off, int len) throws IOException {
                var n = super.read(b, off, len);
                if (n < 0) ended.countDown();
                return n;
            }
            @Override public int read() throws IOException {
                var n = super.read();
                if (n < 0) ended.countDown();
                return n;
            }
        };
        var transport = new StdioServerTransportProvider(JSON, input, System.out);
        var server = McpServer.sync(transport).serverInfo("screenmoor", com.uniscrcpy.util.AppVersion.VERSION)
                .capabilities(ServerCapabilities.builder().tools(false).build())
                .requestTimeout(Duration.ofMinutes(12))
                .tools(
                    tool("pura_status", "查询 USB 鸿蒙设备型号、投屏和 Apple 照片同步状态。不会打开手机画面。", true, Map.of()),
                    tool("pura_window", "打开 ScreenMoor 窗口，或按用户明确要求开始或结束投屏。仅在 Mac 显示画面，不将画面发回对话。", false,
                            Map.of("action",Map.of("type","string","enum",List.of("show","start","stop"))),"action"),
                    tool("pura_files", "列出指定公共文件夹。仅在用户要求时查询。", true,
                            Map.of("folder",FOLDER,"page",PAGE)),
                    tool("pura_gallery", "按相册列出本地照片和视频的元数据，不读取图片内容。", true,
                            Map.of("album",ALBUM,"page",PAGE)),
                    tool("pura_receive", "按用户要求，从手机公共文件夹下载一个文件到 Mac 下载/PuraLink，不覆盖。", false,
                            Map.of("folder",FOLDER,"name",NAME),"folder","name"),
                    tool("pura_send", "按用户要求，把 Mac 下载/PuraLink 中指定文件发送到手机公共文件夹，拒绝同名。", false,
                            Map.of("folder",FOLDER,"name",NAME),"folder","name"),
                    tool("pura_create_folder", "在手机公共文件夹中创建一个空文件夹。", false,
                            Map.of("folder",FOLDER,"name",NAME),"folder","name"),
                    tool("pura_move", "在手机公共文件目录中移动一个文件或文件夹，拒绝覆盖同名目标。", false,
                            Map.of("sourceFolder",FOLDER,"sourceName",NAME,"destinationFolder",FOLDER,"destinationName",NAME),
                            "sourceFolder","sourceName","destinationFolder","destinationName"),
                    tool("pura_delete", "永久删除手机公共文件目录中的一个普通文件；不允许删除文件夹或批量文件。", false,
                            Map.of("folder",FOLDER,"name",NAME),"folder","name"),
                    tool("pura_export", "按用户要求，按相册和文件名将单个原件导出到 Mac 下载/PuraLink，不覆盖。", false,
                            Map.of("album",ALBUM,"name",NAME),"album","name"))
                .build();
        try { ended.await(); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        finally { server.close(); }
    }

    private static Map<String,Object> text(String help) {
        return Map.of("type","string","description",help,"maxLength",1024);
    }

    private static SyncToolSpecification tool(String name, String description, boolean readOnly,
            Map<String,Object> props, String... required) {
        var schema = Map.<String,Object>of("type","object","properties",props,
                "required",List.of(required),"additionalProperties",false);
        var definition = Tool.builder().name(name).description(description).inputSchema(schema)
                .annotations(ToolAnnotations.builder().readOnlyHint(readOnly)
                        .destructiveHint(name.equals("pura_delete") || name.equals("pura_move"))
                        .openWorldHint(false).idempotentHint(readOnly).build()).build();
        return SyncToolSpecification.builder().tool(definition).callHandler((exchange,request) -> {
            try {
                var args = request.arguments() == null ? Map.<String,Object>of() : request.arguments();
                if (!props.keySet().containsAll(args.keySet()) || !args.keySet().containsAll(List.of(required)))
                    throw new IOException("请核对参数");
                var result = dispatch(name, args);
                return CallToolResult.builder().addTextContent(JSON.writeValueAsString(result)).isError(false).build();
            } catch (Exception e) {
                var message = e instanceof IOException && !(e instanceof FileSystemException)
                        ? e.getMessage() : "操作失败，请检查设备、参数和文件权限";
                return CallToolResult.builder().addTextContent(Objects.toString(message,"操作未完成")).isError(true).build();
            }
        }).build();
    }

    static String component(Object value) throws IOException {
        if (!(value instanceof String s) || s.isBlank() || s.startsWith(".") || s.contains("/") ||
                s.contains("\\") || s.contains(":") || s.chars().anyMatch(Character::isISOControl))
            throw new IOException("请使用单个公开文件或相册名称");
        return s;
    }

    static String folder(Object value) throws IOException {
        if (!(value instanceof String f)) throw new IOException("文件夹参数无效");
        if (f.isEmpty()) return PhoneFiles.ROOT;
        for (var part : f.split("/", -1)) component(part);
        return PhoneFiles.ROOT + "/" + f;
    }

    static Map<String,Object> page(List<?> items, Object number) throws IOException {
        if (!(number instanceof Number n) || n.intValue() < 1 || n.intValue() > 100000 || n.doubleValue() != n.intValue())
            throw new IOException("页码无效");
        int start = Math.min(items.size(), (n.intValue()-1) * 40);
        int end = Math.min(items.size(), start + 40);
        return Map.of("page",n.intValue(),"total",items.size(),"hasMore",end < items.size(),"items",items.subList(start,end));
    }

    private static Path exchange(String name) throws IOException {
        if (!Files.isDirectory(EXCHANGE.getParent(), LinkOption.NOFOLLOW_LINKS))
            throw new IOException("下载文件夹不可用");
        Files.createDirectories(EXCHANGE);
        if (!Files.isDirectory(EXCHANGE, LinkOption.NOFOLLOW_LINKS))
            throw new IOException("文件交换目录不可用");
        return EXCHANGE.resolve(component(name));
    }

    // Serialize calls within a server so a listing or check-and-send cannot race another transfer.
    private static synchronized Object dispatch(String op, Map<String,Object> args) throws Exception {
        if (op.equals("pura_window") && !"start".equals(args.get("action"))) {
            return window(switch (Objects.toString(args.get("action"))) {
                case "show" -> LocalWindow.Action.SHOW;
                case "stop" -> LocalWindow.Action.STOP;
                default -> throw new IOException("窗口操作无效");
            });
        }
        var hdc = new HdcClient();
        var devices = hdc.listUsbTargets();
        if (op.equals("pura_status")) {
            String activity = LocalWindow.request(LocalWindow.Action.ACTIVITY);
            return Map.of("activity",activity.startsWith("{") ? JSON.readValue(activity, Map.class) : Map.of(),
                    "usbCount",devices.size(),"model",devices.size() == 1
                            ? hdc.getParam(devices.getFirst(),"const.product.name") : "",
                    "mirror",LocalWindow.request(LocalWindow.Action.STATUS),
                    "photos",LocalWindow.request(LocalWindow.Action.SYNC),"exchange",EXCHANGE.toString());
        }
        if (devices.size() != 1) throw new IOException("请只连接一台已授权 USB 调试的鸿蒙手机");
        String serial = devices.getFirst();
        var docs = new PhoneFiles(hdc,serial);
        var gallery = new PhoneGallery(hdc,serial);
        String dir = folder(args.getOrDefault("folder",""));
        Object pageNo = args.getOrDefault("page",1);
        if (op.equals("pura_window")) {
            return switch (AutoConnect.focus(hdc,serial)) {
                case READY -> window(LocalWindow.Action.START);
                case LOCKED -> throw new IOException("请先解锁手机");
                case PROTECTED -> throw new IOException("当前页面受保护，请切换到其他页面后重试");
                case UNKNOWN -> throw new IOException("无法识别前台应用，请回到手机桌面后重试");
            };
        }
        if (op.equals("pura_files")) return page(docs.list(dir).stream()
                .sorted(Comparator.comparing(PhoneFiles.Entry::name)).toList(),pageNo);
        if (op.equals("pura_gallery")) {
            String album = args.containsKey("album") ? component(args.get("album")) : null;
            return page(gallery.list().stream().filter(a -> album == null || album.equals(a.album())).toList(),pageNo);
        }
        if (op.equals("pura_move")) {
            String sourceFolder = folder(args.get("sourceFolder"));
            String sourceName = component(args.get("sourceName"));
            String destinationFolder = folder(args.get("destinationFolder"));
            String destinationName = component(args.get("destinationName"));
            docs.move(sourceFolder + "/" + sourceName, destinationFolder + "/" + destinationName);
            return Map.of("source", sourceName, "destination", destinationName, "result", "moved");
        }
        var name = component(args.get("name"));
        if (op.equals("pura_create_folder")) {
            docs.createDirectory(dir,name);
            return Map.of("folder",dir + "/" + name,"result","created");
        }
        if (op.equals("pura_delete")) {
            docs.deleteFile(dir + "/" + name);
            return Map.of("file",name,"result","deleted");
        }
        Path path = exchange(name);
        switch (op) {
            case "pura_send" -> docs.upload(path,dir);
            case "pura_receive" -> docs.download(dir + "/" + name,path);
            case "pura_export" -> {
                var album = component(args.get("album"));
                var media = gallery.list().stream().filter(a -> album.equals(a.album()) && name.equals(a.name()))
                        .findFirst().orElseThrow(() -> new IOException("找不到该媒体，请刷新相册"));
                gallery.download(media,path);
            }
            default -> throw new IOException("未知操作");
        }
        return Map.of("file",name,"bytes",Files.size(path),"destination",op.equals("pura_send") ? "phone" : "Mac");
    }

    private static Object window(LocalWindow.Action action) throws Exception {
        String state = LocalWindow.request(action);
        if (action != LocalWindow.Action.STOP && state.equals("closed")) {
            var open = new ProcessBuilder("/usr/bin/open", APP).redirectOutput(ProcessBuilder.Redirect.DISCARD).start();
            if (open.waitFor() != 0) throw new IOException("无法打开已安装的 ScreenMoor");
        }
        for (int n = 0; action != LocalWindow.Action.STOP && (state.equals("no_device") || state.equals("closed")) && n < 30; n++) {
            Thread.sleep(400);
            state = LocalWindow.request(action);
        }
        return Map.of("mirror",state);
    }
}
