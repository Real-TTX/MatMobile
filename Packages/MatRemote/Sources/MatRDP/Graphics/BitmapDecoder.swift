import Foundation

// Matgate Mat.Remote/Rdp/Graphics/BitmapDecoder.cs.
//
// Decodes the rectangles of an RDP bitmap update (TS_BITMAP_DATA, MS-RDPBCGR 2.2.9.1.1.3.1.2.2) into the one framebuffer
// a session keeps. Everything in the data was written by the remote server: no length, run or coordinate is trusted, and
// a malformed rectangle ends with false, never with a crash.
public enum BitmapDecoder {
    // Width and height are 16 bits on the wire; anything beyond is not a bitmap update.
    private static let maxDimension = Int(UInt16.max)

    // TS_CD_HEADER (MS-RDPBCGR 2.2.9.1.1.3.1.2.3): four 16-bit fields in front of the compressed data.
    private static let compressionHeaderSize = 8

    /// Decodes one TS_BITMAP_DATA rectangle into a BGRX framebuffer (4 bytes a pixel, B first, top-down, stride =
    /// framebufferWidth * 4 – MatRemoteCore's Framebuffer inside `withLockedPixels`; the X byte is written as 0xFF).
    ///
    /// - data: the bitmapDataStream exactly as it is in the update, including the TS_CD_HEADER when hasCompressionHeader.
    /// - bitsPerPixel: 8, 15, 16, 24 or 32. Compressed data is Interleaved RLE up to 24 bits and RDP 6.0 planar at 32.
    /// - width/height: the size of the bitmap itself. It may be larger than the destination rectangle (servers pad the
    ///   width to a multiple of four); the bitmap's top-left pixel belongs at (destLeft, destTop) and only the part inside
    ///   the rectangle is written. The rectangle may reach outside the framebuffer (also to the left and above): it is
    ///   clipped. destRight/destBottom are inclusive, as on the wire.
    /// - framebuffer: the pixels, 4-byte aligned; at least framebufferWidth * framebufferHeight * 4 bytes.
    /// - palette: needed at 8 bits per pixel, 256 entries, each a framebuffer pixel as a UInt32 (0xFFRRGGBB).
    ///
    /// Returns false when the data is malformed; part of the rectangle may have been written by then. Bitmap data that ends
    /// before the bitmap is complete counts as malformed (the rows it did contain are written).
    public static func decode(_ data: UnsafeRawBufferPointer, bitsPerPixel: Int, compressed: Bool, hasCompressionHeader: Bool,
                              width: Int, height: Int, framebuffer: UnsafeMutableRawBufferPointer, framebufferWidth: Int, framebufferHeight: Int,
                              destLeft: Int, destTop: Int, destRight: Int, destBottom: Int,
                              palette: UnsafeBufferPointer<UInt32> = UnsafeBufferPointer(start: nil, count: 0)) -> Bool {
        if width <= 0 || height <= 0 || width > maxDimension || height > maxDimension {
            return false
        }

        return framebuffer.withFramebufferPixels { pixels, byteCount in
            guard let target = BitmapTarget.create(pixels: pixels, byteCount: byteCount, framebufferWidth: framebufferWidth,
                                                   framebufferHeight: framebufferHeight, width: width, height: height,
                                                   destLeft: destLeft, destTop: destTop, destRight: destRight, destBottom: destBottom) else {
                return false
            }

            if !compressed {
                return UncompressedBitmap.decode(data, bitsPerPixel: bitsPerPixel, width: width, height: height, palette: palette, target: target)
            }

            var data = data
            if hasCompressionHeader {
                if data.count < compressionHeaderSize {
                    return false
                }

                // cbCompMainBodySize is the length of the compressed data; the other three fields say nothing the decoder
                // does not find out by itself (and the first one must be zero anyway).
                let mainBodySize = Int(data[2]) | Int(data[3]) << 8
                if mainBodySize > data.count - compressionHeaderSize {
                    return false
                }

                data = UnsafeRawBufferPointer(rebasing: data[compressionHeaderSize..<(compressionHeaderSize + mainBodySize)])
            }

            return bitsPerPixel == 32
                ? PlanarDecoder.decode(data, width: width, height: height, target: target)
                : InterleavedRleDecoder.decode(data, bitsPerPixel: bitsPerPixel, width: width, height: height, palette: palette, target: target)
        }
    }

    /// The same with the data and the palette in anything that holds bytes ([UInt8], ArraySlice, Data) and an array.
    public static func decode<Bytes: ContiguousBytes>(_ data: Bytes, bitsPerPixel: Int, compressed: Bool, hasCompressionHeader: Bool,
                                                      width: Int, height: Int, framebuffer: UnsafeMutableRawBufferPointer,
                                                      framebufferWidth: Int, framebufferHeight: Int,
                                                      destLeft: Int, destTop: Int, destRight: Int, destBottom: Int, palette: [UInt32]? = nil) -> Bool {
        data.withUnsafeBytes { bytes in
            (palette ?? []).withUnsafeBufferPointer { colors in
                decode(bytes, bitsPerPixel: bitsPerPixel, compressed: compressed, hasCompressionHeader: hasCompressionHeader, width: width, height: height,
                       framebuffer: framebuffer, framebufferWidth: framebufferWidth, framebufferHeight: framebufferHeight,
                       destLeft: destLeft, destTop: destTop, destRight: destRight, destBottom: destBottom, palette: colors)
            }
        }
    }
}
