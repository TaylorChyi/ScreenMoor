package com.uniscrcpy.core.decode;

import java.lang.foreign.*;
import java.lang.invoke.MethodHandle;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Path;

import static java.lang.foreign.ValueLayout.*;

/** Swift owns the VT session. Java owns both alternating output surfaces. */
final class MacVideo implements AutoCloseable {
    private static final class Library {
        final MethodHandle available, create, decode, draw, release;

        Library(Path path) {
            // The Swift runtime can keep type metadata for the lifetime of the process.
            SymbolLookup symbols = SymbolLookup.libraryLookup(path, Arena.global());
            available = bind(symbols, "sm_avc_available", FunctionDescriptor.of(JAVA_INT));
            create = bind(symbols, "sm_avc_create", FunctionDescriptor.of(ADDRESS, ADDRESS, JAVA_INT, ADDRESS, JAVA_INT));
            decode = bind(symbols, "sm_avc_decode", FunctionDescriptor.of(JAVA_LONG, ADDRESS, ADDRESS, JAVA_INT));
            draw = bind(symbols, "sm_avc_draw", FunctionDescriptor.of(JAVA_INT, ADDRESS, ADDRESS, JAVA_INT, JAVA_INT, JAVA_INT));
            release = bind(symbols, "sm_avc_close", FunctionDescriptor.ofVoid(ADDRESS));
        }

        private static MethodHandle bind(SymbolLookup symbols, String name, FunctionDescriptor signature) {
            return Linker.nativeLinker().downcallHandle(symbols.find(name).orElseThrow(), signature);
        }
    }

    private static Library library;
    private static synchronized Library load(Path path) {
        if (!java.nio.file.Files.isRegularFile(path)) throw new IllegalStateException("Video library unavailable");
        if (library == null) library = new Library(path);
        return library;
    }

    static Path installedLibrary() {
        String launcher = System.getProperty("jpackage.app-path");
        return launcher == null ? null : Path.of(launcher).resolveSibling("../Frameworks/libMirrorVideo.dylib").normalize();
    }

    static boolean supported(Path library) {
        try { return (int) load(library).available.invokeExact() == 1; }
        catch (Throwable failure) { throw nativeError(failure); }
    }

    private final Library api;
    private MemorySegment handle;
    private ByteBuffer input;
    private final ByteBuffer[] surfaces = new ByteBuffer[2];
    private int next;

    MacVideo(Path path, byte[] sps, byte[] pps) {
        api = load(path);
        try (var arena = Arena.ofConfined()) {
            var sequence = arena.allocateFrom(JAVA_BYTE, sps);
            var picture = arena.allocateFrom(JAVA_BYTE, pps);
            handle = (MemorySegment) api.create.invokeExact(sequence, sps.length, picture, pps.length);
        } catch (Throwable failure) {
            throw nativeError(failure);
        }
        if (handle.equals(MemorySegment.NULL)) throw new IllegalStateException("Hardware decoder unavailable");
    }

    private static RuntimeException nativeError(Throwable failure) {
        if (failure instanceof Error error) throw error;
        return new IllegalStateException("macOS video bridge", failure);
    }

    VideoFrame decode(AvcAccessUnit sample, int maxWidth, int maxHeight) {
        if (handle == null) throw new IllegalStateException("Video session closed");
        if (input == null || input.capacity() < sample.sampleBytes())
            input = ByteBuffer.allocateDirect(Math.max(65536, Integer.highestOneBit(sample.sampleBytes() - 1) << 1));
        input.clear();
        sample.writeAvcc(input);
        input.flip();
        try {
            long size = (long) api.decode.invokeExact(handle, MemorySegment.ofBuffer(input), input.remaining());
            int width = (int) (size >>> 32), height = (int) size;
            if (width <= 0 || height <= 0 || width > 8192 || height > 8192 || (long) width * height > 16_777_216)
                throw new IllegalStateException("VideoToolbox returned no usable picture");
            if (maxWidth > 0 && maxHeight > 0 && (width > maxWidth || height > maxHeight)) {
                double scale = Math.min((double) maxWidth / width, (double) maxHeight / height);
                width = Math.max(2, (int) (width * scale) & ~1);
                height = Math.max(2, (int) (height * scale) & ~1);
            }
            int bytes = width * height * 4;
            ByteBuffer buffer = surfaces[next];
            if (buffer == null || buffer.capacity() < bytes) {
                buffer = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder());
                surfaces[next] = buffer;
            }
            buffer.clear().limit(bytes);
            int drawn = (int) api.draw.invokeExact(handle, MemorySegment.ofBuffer(buffer), bytes, width, height);
            if (drawn != 1) throw new IllegalStateException("Unable to render decoded frame");
            next ^= 1;
            return new VideoFrame(width, height, buffer.asIntBuffer(), System.nanoTime() / 1000, -1);
        } catch (Throwable failure) {
            throw nativeError(failure);
        }
    }

    @Override public void close() {
        if (handle == null) return;
        MemorySegment old = handle;
        handle = null;
        input = surfaces[0] = surfaces[1] = null;
        try {
            api.release.invokeExact(old);
        } catch (Throwable failure) {
            throw nativeError(failure);
        }
    }
}
