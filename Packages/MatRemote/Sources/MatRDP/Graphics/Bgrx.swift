import Foundation

// Matgate Mat.Remote/Rdp/Graphics/Bgrx.cs.
//
// The framebuffer's pixel: four bytes B, G, R, X. Inside the decoders a pixel is one UInt32 with blue in the lowest
// byte (0xXXRRGGBB), which is the same four bytes on a little-endian machine.
//
// The C# runs several pixels at a time with System.Numerics.Vector in the loops over whole rows; here they are plain
// loops over unsafe pointers, which the optimiser vectorises itself (release builds). The measurements are in the
// tests' SpeedTests.
public enum Bgrx {
    /// The X byte is always written as 0xFF: the renderer and the encoders take the buffer as opaque.
    public static let opaque: UInt32 = 0xFF00_0000

    /// 5-6-5 as RDP sends it at 16 bits per pixel: red in the high bits.
    @inline(__always)
    public static func fromRgb565(_ pixel: UInt32) -> UInt32 {
        let red = (pixel >> 11) & 0x1F
        let green = (pixel >> 5) & 0x3F
        let blue = pixel & 0x1F

        // Replicating the high bits into the low ones maps the full range onto 0..255: 0x1F becomes 0xFF, not 0xF8.
        return opaque
            | (((red << 3) | (red >> 2)) << 16)
            | (((green << 2) | (green >> 4)) << 8)
            | ((blue << 3) | (blue >> 2))
    }

    /// 5-5-5 as RDP sends it at 15 bits per pixel; the sixteenth bit means nothing.
    @inline(__always)
    public static func fromRgb555(_ pixel: UInt32) -> UInt32 {
        let red = (pixel >> 10) & 0x1F
        let green = (pixel >> 5) & 0x1F
        let blue = pixel & 0x1F
        return opaque
            | (((red << 3) | (red >> 2)) << 16)
            | (((green << 3) | (green >> 2)) << 8)
            | ((blue << 3) | (blue >> 2))
    }

    /// A pixel value as it has to be stored through a UInt32 view of the framebuffer so that the bytes come out as
    /// B, G, R, X on any machine (every Apple machine is little-endian: the value itself).
    @inline(__always)
    public static func store(_ pixel: UInt32) -> UInt32 { pixel.littleEndian }

    /// Pixels packed as on the wire (1, 2, 3 or 4 bytes each, little-endian) into `count` framebuffer pixels.
    /// The caller has checked the palette (256 entries at 8 bits per pixel) and the length of the source.
    static func fromWire(_ source: UnsafeRawPointer, _ destination: UnsafeMutablePointer<UInt32>, count: Int, bitsPerPixel: Int,
                         palette: UnsafeBufferPointer<UInt32>) {
        switch bitsPerPixel {
        case 8:
            let bytes = source.assumingMemoryBound(to: UInt8.self)
            let colors = palette.baseAddress!
            for i in 0..<count {
                destination[i] = store(colors[Int(bytes[i])] | opaque)
            }

        case 15, 16:
            if bitsPerPixel == 16 {
                for i in 0..<count {
                    destination[i] = store(fromRgb565(UInt32(UInt16(littleEndian: source.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))))
                }
            } else {
                for i in 0..<count {
                    destination[i] = store(fromRgb555(UInt32(UInt16(littleEndian: source.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)))))
                }
            }

        case 24:
            packedBgr(source, byteCount: count * 3, destination, opaque: opaque)

        case 32:
            // The fourth byte of a 32-bit pixel is alpha or padding; neither belongs in the framebuffer.
            let opaqueBits = store(opaque)
            for i in 0..<count {
                destination[i] = source.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) | opaqueBits
            }

        default:
            break
        }
    }

    /// A row the RLE decoder holds as one value per pixel (the wire value, not yet a colour) into `count` framebuffer pixels.
    static func fromValues(_ source: UnsafePointer<UInt32>, _ destination: UnsafeMutablePointer<UInt32>, count: Int, bitsPerPixel: Int,
                           palette: UnsafeBufferPointer<UInt32>) {
        switch bitsPerPixel {
        case 8:
            let colors = palette.baseAddress!
            for i in 0..<count {
                destination[i] = store(colors[Int(source[i] & 0xFF)] | opaque)
            }

        case 15:
            for i in 0..<count {
                destination[i] = store(fromRgb555(source[i]))
            }

        case 16:
            for i in 0..<count {
                destination[i] = store(fromRgb565(source[i]))
            }

        case 24:
            // At 24 bits the decoder already keeps finished pixels.
            UnsafeMutableRawPointer(destination).copyMemory(from: source, byteCount: count * 4)

        default:
            break
        }
    }

    /// Three bytes a pixel, blue first (`byteCount` of them), into pixel values (not yet in the framebuffer's byte order), each
    /// with the given X byte.
    static func packedBgr(_ source: UnsafeRawPointer, byteCount: Int, _ destination: UnsafeMutablePointer<UInt32>, opaque: UInt32) {
        // Four bytes are read at a time and the one that belongs to the next pixel is dropped; the last pixel has no
        // next one to read into.
        var i = 0
        var offset = 0
        while offset + 4 <= byteCount {
            destination[i] = opaque | (UInt32(littleEndian: source.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) & 0x00FF_FFFF)
            i += 1
            offset += 3
        }

        let bytes = source.assumingMemoryBound(to: UInt8.self)
        while offset + 3 <= byteCount {
            destination[i] = opaque | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 1]) << 8) | UInt32(bytes[offset])
            i += 1
            offset += 3
        }
    }
}
