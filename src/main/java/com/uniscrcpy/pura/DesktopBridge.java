package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.*;
import com.uniscrcpy.adapter.harmony.PhoneGallery.Asset;
import tools.jackson.databind.json.JsonMapper;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;

/** Private stdio pipe from the signed Swift host. Never exposed via MCP or the command socket. */
final class DesktopBridge {
    record Range(String version, long offset, int count) {}
    record Request(long id, String op, long session, String folder, List<String> paths,
                   List<Asset> items, String destination, Range range, String targetName) {
        Request(long id, String op, long session, String folder, List<String> paths,
                List<Asset> items, String destination, Range range) {
            this(id, op, session, folder, paths, items, destination, range, null);
        }
        Request(long id, String op, long session, String folder, List<String> paths,
                List<Asset> items, String destination) {
            this(id, op, session, folder, paths, items, destination, null);
        }
    }
    // Only send display fields to the desktop. DeviceInfo also contains the USB serial.
    record Details(String brand, String modelNumber, String system, String osVersion) {
        static Details from(AutoConnect.Identity phone) {
            var device = phone.device();
            return new Details(phone.brand(),phone.modelNumber(),device.platform().displayName(),device.osVersion());
        }
    }
    record State(long session, String model, boolean online, boolean supported, boolean multiple,
                 boolean waiting, AutoConnect.Focus mirrorBlock, String mirror, String photos, boolean syncing, String checked, Details details, String deviceKey) {}

    static String deviceKey(String serial) {
        if (serial == null || serial.isBlank()) return null;
        try {
            var digest = java.security.MessageDigest.getInstance("SHA-256");
            return HexFormat.of().formatHex(digest.digest(("ScreenMoor/" + serial).getBytes(StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }
    record Reply(long id, Object value, String error) {}
    record Media(String album, String name, long size, long modified, boolean video, String receipt) {
        Media(Asset a, String receipt) { this(a.album(),a.name(),a.size(),a.modified(),a.video(),receipt); }
        Media(Asset a) { this(a,null); }
    }

    // Only the private desktop pipe receives a content digest. Never trust a
    // filename alone to identify a previously imported picture on this Mac.
    static List<Media> galleryMedia(List<Asset> items, String serial, Path receipts) {
        try {
            var log = new PhotoSync.Receipts(receipts);
            var result = new ArrayList<Media>(items.size());
            for (var item : items) {
                var hash = item.video() ? null : log.original(PhotoSync.key(serial,item));
                result.add(new Media(item,hash));
            }
            return result;
        } catch (Exception unavailable) {
            return items.stream().map(Media::new).toList();
        }
    }
    static final JsonMapper JSON = JsonMapper.builder().build();
    private final PrintStream pipe = System.out;
    private final ExecutorService tasks = Executors.newSingleThreadExecutor(Thread.ofVirtual().factory());
    private final ExecutorService documents = Executors.newFixedThreadPool(2, Thread.ofVirtual().factory());
    private final ExecutorService images = Executors.newFixedThreadPool(3,Thread.ofVirtual().factory());
    // Keep messages ordered and back-pressure producers when the desktop stops reading.
    private final ExecutorService output = new ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS,
            new ArrayBlockingQueue<>(128), Thread.ofVirtual().factory(), (message, writer) -> {
                try {
                    while (!writer.isShutdown() && !writer.getQueue().offer(message, 250, TimeUnit.MILLISECONDS)) {
                        // shutdownNow must also release producers blocked behind a full pipe.
                    }
                } catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); }
            });
    private static final class TransferControl {
        private Thread worker;
        private boolean cancelled;
        private boolean finished;

        synchronized void begin() {
            worker = Thread.currentThread();
            if (cancelled) worker.interrupt();
        }

        synchronized boolean cancel() {
            if (finished || cancelled) return false;
            cancelled = true;
            if (worker != null) worker.interrupt();
            return true;
        }

        synchronized void finish() {
            // This executor reuses the worker. A late cancel must not interrupt its next job.
            finished = true;
            worker = null;
        }
    }
    private final ConcurrentHashMap<Long, TransferControl> activeTransfers = new ConcurrentHashMap<>();
    // Index reads must not queue behind hardware diagnostics or long file previews.
    private final ExecutorService listings = Executors.newFixedThreadPool(2,Thread.ofVirtual().factory());

    // PhotoSync already lists the public gallery on attachment. Offer that
    // completed scan once to the browser, without waiting for the import.
    // Access this slot only from the workspace loop.
    record Gallery(List<Media> items, boolean recheck) {}
    record Scan(long session, long time, List<Asset> items) {
        boolean needsRefresh(long now) { return now - time >= TimeUnit.SECONDS.toNanos(8); }
    }
    private Scan scan;
    void offerScan(long session, List<Asset> items) {
        scan = new Scan(session, System.nanoTime(), items);
    }
    void discardScan() { scan = null; }
    Scan takeScan(long session, long now) {
        var candidate = scan;
        discardScan();
        return candidate != null && candidate.session() == session
                && now - candidate.time() < TimeUnit.SECONDS.toNanos(60) ? candidate : null;
    }

    // Metrics remain serial so the hardware report is read once per session.
    private long profileSession = -1;
    private SmartPerf profile;
    DeviceMetrics metrics(Request q, HdcClient hdc, String serial) {
        if (profileSession != q.session()) {
            profile = SmartPerf.read(hdc, serial);
            profileSession = q.session();
        }
        return DeviceMetrics.read(hdc, serial, "developer-metrics".equals(q.op()), profile);
    }

    void start(Consumer<Request> handle) {
        Thread.startVirtualThread(() -> {
            try (var reader = new BufferedReader(new InputStreamReader(System.in,StandardCharsets.UTF_8))) {
                for (String line; (line = reader.readLine()) != null;) {
                    var command = JSON.readValue(line,Request.class);
                    Workspace.dispatch(() -> handle.accept(command));
                }
            } catch (Exception ignored) {
                // A lost host must never leave a phone session or an import running.
            } finally { Workspace.dispatch(Workspace::exit); }
        });
    }
    void send(Object value) {
        if (!output.isShutdown()) output.execute(() -> pipe.println("SM "+JSON.writeValueAsString(value)));
    }
    void fail(Request q, String message) { send(new Reply(q.id(),null,message)); }
    static boolean transfer(Request q) {
        return Set.of("export","export-one","upload","upload-gallery","download",
                "file-create","file-rename","file-copy","file-move","file-delete","file-undo").contains(q.op());
    }
    boolean cancelTransfer(long requestID) {
        var control = activeTransfers.get(requestID);
        return control != null && control.cancel();
    }
    void submit(Request q, HdcClient hdc, String serial, Runnable done) {
        var recent = "gallery".equals(q.op()) ? takeScan(q.session(), System.nanoTime()) : null;
        var worker = switch (q.op()) {
            case "preview" -> images;
            case "file-version", "file-preview", "file-open", "file-range" -> documents;
            case "gallery", "files" -> listings;
            default -> tasks;
        };
        boolean cancellable = Set.of("export", "upload", "upload-gallery", "download").contains(q.op());
        TransferControl control = cancellable ? new TransferControl() : null;
        if (control != null && activeTransfers.putIfAbsent(q.id(), control) != null) {
            fail(q,"传输编号重复");
            Workspace.dispatch(done);
            return;
        }
        worker.submit(() -> {
            Reply reply;
            if (control != null) control.begin();
            try {
                Object result;
                if ("gallery".equals(q.op())) {
                    var assets = recent != null ? recent.items() : new PhoneGallery(hdc,serial).displayList();
                    var items = galleryMedia(assets, serial, PhotoSync.ROOT.resolve("imported.sha256"));
                    result = new Gallery(items, recent != null && recent.needsRefresh(System.nanoTime()));
                } else if (DeviceMetrics.isQuery(q.op())) {
                    result = metrics(q, hdc, serial);
                } else {
                    try (var meter = TransferMeter.track(q.op(), bytes ->
                            send(Map.of("progressID", q.id(), "byteCount", bytes)))) {
                        result = perform(q,new PhoneGallery(hdc,serial),new PhoneFiles(hdc,serial));
                    }
                }
                reply = new Reply(q.id(), result, null);
            } catch (Exception e) {
                reply = new Reply(q.id(), null, reason(e));
            } finally {
                if (control != null) {
                    control.finish();
                    activeTransfers.remove(q.id(), control);
                }
                // Release the transfer on the workspace queue before the next request can arrive.
                Workspace.dispatch(done);
            }
            send(reply);
        });
    }

    private static String reason(Exception e) {
        return e instanceof IOException && !(e instanceof FileSystemException) && e.getMessage()!=null
                ? e.getMessage() : "操作未完成，请检查设备连接和文件权限";
    }
    static Object perform(Request q, PhoneGallery gallery, PhoneFiles files) throws IOException {
        String dir = PhoneMcp.folder(q.folder()==null ? "" : q.folder());
        String nameOverride = q.targetName() == null ? null : PhoneMcp.component(q.targetName());
        return switch (q.op()) {
            case "file-create", "file-rename", "file-copy", "file-move", "file-delete" -> editFiles(q, files, dir);
            case "file-undo" -> {
                if (q.paths() == null || q.paths().size() != 1 || q.destination() == null
                        || q.targetName() == null || q.range() == null || q.range().version() == null)
                    throw new IOException("撤销参数无效");
                String source = dir + "/" + PhoneMcp.component(q.paths().getFirst());
                String destination = PhoneMcp.folder(q.destination()) + "/" + PhoneMcp.component(q.targetName());
                files.undoMove(source, destination, q.range().version());
                yield true;
            }
            case "files" -> files.list(dir).stream().sorted(Comparator.comparing(PhoneFiles.Entry::directory)
                    .reversed().thenComparing(PhoneFiles.Entry::name,String.CASE_INSENSITIVE_ORDER)).toList();
            case "preview" -> {
                Asset a = q.items().getFirst();
                if (a.size()>64L*1024*1024) throw new IOException("超过 64 MB 请保存原件");
                gallery.download(a,Path.of(q.destination()));
                yield true;
            }
            case "export" -> each(q.items(),item ->
                    gallery.download(item,Path.of(q.destination()).resolve(nameOverride == null ? PhoneMcp.component(item.name()) : nameOverride)));
            case "export-one" -> {
                if (q.items()==null || q.items().size()!=1 || q.destination()==null)
                    throw new IOException("导出参数无效");
                gallery.download(q.items().getFirst(),Path.of(q.destination()));
                yield true;
            }
            case "download" -> each(q.paths(),name -> {
                var component = PhoneMcp.component(name);
                Path target = Path.of(q.destination()).resolve(nameOverride == null ? component : nameOverride);
                if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) throw new TransferConflict("本地已有同名文件或文件夹");
                files.downloadTree(dir+"/"+component,target);
            });
            case "file-version", "file-preview", "file-open", "file-range" -> {
                if (q.paths() == null || q.paths().size() != 1) throw new IOException("文件参数无效");
                var remote = dir + "/" + PhoneMcp.component(q.paths().getFirst());
                if ("file-version".equals(q.op())) yield files.fileVersion(remote);
                if (q.destination() == null) throw new IOException("文件参数无效");
                if ("file-range".equals(q.op())) {
                    var range = q.range();
                    if (range == null) throw new IOException("文件读取范围无效");
                    files.readRange(remote, range.version(), range.offset(), range.count(), Path.of(q.destination()));
                    yield true;
                }
                yield files.readFile(remote, Path.of(q.destination()),
                        "file-preview".equals(q.op()) ? 64L * 1024 * 1024 : Long.MAX_VALUE);
            }
            case "download-one" -> {
                if (q.paths()==null || q.paths().size()!=1 || q.destination()==null)
                    throw new IOException("下载参数无效");
                var component = PhoneMcp.component(q.paths().getFirst());
                // The host supplies the complete target path. PhoneFiles verifies the
                // remote file, writes beside the target, and refuses to replace it.
                files.downloadTree(dir+"/"+component,Path.of(q.destination()));
                yield true;
            }
            case "upload" -> each(q.paths(),file -> files.uploadNewTree(Path.of(file),dir,nameOverride));
            case "upload-gallery" -> each(q.paths(),file -> gallery.upload(Path.of(file),q.folder(),nameOverride));
            default -> throw new IOException("未知操作");
        };
    }
    record UndoMove(String sourceFolder, String sourceName, String destinationFolder,
                    String destinationName, String version) {}
    record EditReceipt(boolean done, List<UndoMove> undo, String error) {}
    private static Object editFiles(Request q, PhoneFiles files, String dir) throws IOException {
        if (q.paths() == null || q.paths().isEmpty()) throw new IOException("未选择文件");
        var names = new LinkedHashSet<String>();
        for (String name : q.paths()) {
            if (!names.add(PhoneMcp.component(name))) throw new IOException("文件名重复");
        }
        List<UndoMove> undo = new ArrayList<>();
        String failure = null;
        switch (q.op()) {
            case "file-create", "file-rename" -> {
                if (names.size() != 1) throw new IOException("请指定一个名称");
                if (q.op().equals("file-create")) files.createDirectory(dir, names.getFirst());
                else {
                    String destination = dir + "/" + PhoneMcp.component(q.destination());
                    String source = dir + "/" + names.getFirst();
                    files.move(source, destination);
                    var version = files.undoVersion(destination);
                    if (version != null) undo.add(new UndoMove(q.folder(), names.getFirst(),
                            q.folder(), PhoneMcp.component(q.destination()), version));
                }
            }
            case "file-delete", "file-copy", "file-move" -> {
                boolean deleting = q.op().equals("file-delete");
                String target = deleting ? null : PhoneMcp.folder(q.destination());
                if (!deleting) {
                    for (String name : names) {
                        String source = dir + "/" + name;
                        if (target.equals(dir) || target.equals(source) || target.startsWith(source + "/"))
                            throw new IOException("目标文件夹无效");
                    }
                }
                int done = 0;
                for (String name : names) {
                    try {
                        if (Thread.currentThread().isInterrupted()) throw new IOException("操作已中断");
                        if (deleting) files.deleteFile(dir + "/" + name);
                        else if (q.op().equals("file-copy")) files.copy(dir + "/" + name, target + "/" + name);
                        else {
                            files.move(dir + "/" + name, target + "/" + name);
                            var version = files.undoVersion(target + "/" + name);
                            if (version != null) undo.add(new UndoMove(q.folder(), name, q.destination(), name, version));
                        }
                        done++;
                    } catch (IOException ex) {
                        failure = "已完成 " + done + " / " + names.size() + " 项 · " + reason(ex);
                        if (q.op().equals("file-move")) break;
                        throw new IOException(failure, ex);
                    }
                }
            }
            default -> throw new IOException("未知操作");
        }
        return q.op().equals("file-rename") || q.op().equals("file-move")
                ? new EditReceipt(failure == null, List.copyOf(undo), failure) : true;
    }

    interface Copy<T> { void accept(T item) throws IOException; }
    record TransferReceipt(int succeeded, int total, String lastError, boolean cancelled, boolean conflict) {
        TransferReceipt(int succeeded, int total, String lastError, boolean cancelled) {
            this(succeeded,total,lastError,cancelled,false);
        }
    }
    static <T> TransferReceipt each(List<T> list, Copy<T> copy) {
        int count=0;
        String last="";
        boolean conflict=false;
        for (var entry:list) {
            if (Thread.currentThread().isInterrupted()) break;
            try { copy.accept(entry); count++; }
            catch (IOException ex) { last=reason(ex); conflict = ex instanceof TransferConflict; }
        }
        boolean cancelled = Thread.currentThread().isInterrupted() && count < list.size();
        if (cancelled) last = "已停止当前传输。手机上可能留有未完成文件或文件夹，请检查后再重试";
        return new TransferReceipt(count,list.size(),last,cancelled,conflict);
    }
    void close() { documents.shutdownNow(); listings.shutdownNow(); images.shutdownNow(); tasks.shutdownNow(); output.shutdownNow(); }
    void await() throws InterruptedException {
        documents.awaitTermination(10,TimeUnit.SECONDS);
        listings.awaitTermination(10,TimeUnit.SECONDS);
        images.awaitTermination(10,TimeUnit.SECONDS);
        tasks.awaitTermination(10,TimeUnit.SECONDS);
    }
}
