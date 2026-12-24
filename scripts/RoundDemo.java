import java.awt.image.BufferedImage;
import java.awt.image.IndexColorModel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageTypeSpecifier;
import javax.imageio.metadata.IIOMetadataNode;

// Retain FFmpeg's palette, frame deltas, timing and loop. Markdown viewers
// need the transparent corners in the GIF itself, including in dark mode.
class RoundDemo {
    static void main(String[] paths) throws Exception {
        for (String file : paths) {
            Path source = Path.of(file);
            Path temp = Files.createTempFile(source.getParent(), ".rounded-", ".gif");
            try {
                round(source, temp);
                Files.setPosixFilePermissions(temp, Files.getPosixFilePermissions(source));
                Files.move(temp, source, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
            } finally {
                Files.deleteIfExists(temp);
            }
        }
    }

    static void round(Path source, Path target) throws Exception {
        var reader = ImageIO.getImageReadersByFormatName("gif").next();
        var writer = ImageIO.getImageWritersByFormatName("gif").next();
        try (var input = ImageIO.createImageInputStream(source.toFile());
             var output = ImageIO.createImageOutputStream(target.toFile())) {
            reader.setInput(input);
            writer.setOutput(output);
            var stream = reader.getStreamMetadata();
            var root = (IIOMetadataNode) stream.getAsTree(stream.getNativeMetadataFormatName());
            var screen = (IIOMetadataNode) root.getElementsByTagName("LogicalScreenDescriptor").item(0);
            int width = Integer.parseInt(screen.getAttribute("logicalScreenWidth"));
            int height = Integer.parseInt(screen.getAttribute("logicalScreenHeight"));
            int radius = Math.round(width / 32f);
            writer.prepareWriteSequence(stream);
            int count = reader.getNumImages(true);
            for (int i = 0; i < count; i++) {
                BufferedImage frame = reader.read(i);
                var metadata = reader.getImageMetadata(i);
                String format = metadata.getNativeMetadataFormatName();
                var nodes = (IIOMetadataNode) metadata.getAsTree(format);
                var desc = (IIOMetadataNode) nodes.getElementsByTagName("ImageDescriptor").item(0);
                int left = Integer.parseInt(desc.getAttribute("imageLeftPosition"));
                int top = Integer.parseInt(desc.getAttribute("imageTopPosition"));
                var pixels = frame.getRaster();
                var palette = (IndexColorModel) frame.getColorModel();
                int clear = palette.getTransparentPixel();
                if (clear < 0) {
                    // palettegen reserves the last entry. The opaque first frame
                    // doesn't advertise it until the first corner is cut out.
                    clear = palette.getMapSize() - 1;
                    int[] rgb = new int[clear + 1];
                    palette.getRGBs(rgb);
                    var transparent = new IndexColorModel(8, rgb.length, rgb, 0, false, clear, pixels.getTransferType());
                    frame = new BufferedImage(transparent, pixels, false, null);
                    var control = (IIOMetadataNode) nodes.getElementsByTagName("GraphicControlExtension").item(0);
                    control.setAttribute("transparentColorFlag", "TRUE");
                    control.setAttribute("transparentColorIndex", String.valueOf(clear));
                    metadata = writer.getDefaultImageMetadata(new ImageTypeSpecifier(frame), null);
                    metadata.setFromTree(format, nodes);
                }
                for (int y = 0; y < frame.getHeight(); y++) {
                    double dy = radius - Math.min(top + y + .5, height - top - y - .5);
                    if (dy <= 0) continue;
                    int inset = (int) Math.round(radius - Math.sqrt(radius * radius - dy * dy));
                    for (int x = 0; x < frame.getWidth(); x++) {
                        if (left + x < inset || left + x >= width - inset) pixels.setSample(x, y, 0, clear);
                    }
                }
                writer.writeToSequence(new IIOImage(frame, null, metadata), null);
            }
            writer.endWriteSequence();
        } finally {
            reader.dispose();
            writer.dispose();
        }
    }
}
