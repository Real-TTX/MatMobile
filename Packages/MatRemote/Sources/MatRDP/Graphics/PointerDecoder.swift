import Foundation

// Matgate Mat.Remote/Rdp/Graphics/PointerDecoder.cs.
//
// Turns the two masks of an RDP pointer shape into a picture that can be shown as a cursor: the colour pointer
// (MS-RDPBCGR 2.2.9.1.1.4.4, always a 24-bit XOR mask), the new pointer (2.2.9.1.1.4.5, any depth) and the large pointer
// (2.2.9.1.2.1.11, up to 384 x 384) all carry the same pair - an XOR mask with the colours and a 1-bit AND mask. Windows
// draws them as "screen AND and-mask, XOR xor-mask"; a picture with alpha can say all of that except the inverting pixel.
public enum PointerDecoder {
    // The largest shape the protocol knows (LARGE_POINTER_FLAG_384x384). Sizes are 16 bits on the wire, and nothing bigger
    // than this is a pointer.
    private static let maxSize = 384

    private static let opaqueBlack: UInt32 = 0xFF00_0000
    private static let opaqueWhite: UInt32 = 0xFFFF_FFFF

    // The sixteen colours of a 4-bit Windows bitmap, for a 4-bit shape that comes without a palette.
    private static let standardColors: [UInt32] = [
        0xFF00_0000, 0xFF80_0000, 0xFF00_8000, 0xFF80_8000, 0xFF00_0080, 0xFF80_0080, 0xFF00_8080, 0xFFC0_C0C0,
        0xFF80_8080, 0xFFFF_0000, 0xFF00_FF00, 0xFFFF_FF00, 0xFF00_00FF, 0xFFFF_00FF, 0xFF00_FFFF, 0xFFFF_FFFF,
    ]

    /// A pointer shape as RGBA (R first, straight alpha), top-down, width * height * 4 bytes (`CursorImage.rgba`); nil when
    /// malformed. A shape without pixels (width or height zero) is an empty array.
    ///
    /// - xorBitsPerPixel: 1, 4, 8, 16, 24 or 32 (24 for the colour pointer). Masks as on the wire, every scan line padded to
    ///   two bytes, bottom-up - except at 1 bit per pixel, where servers send both masks top-down.
    /// - andMask may be empty: the shape is then opaque wherever the XOR mask does not say otherwise.
    /// - palette: for 8 and 4 bits per pixel, each entry a pixel as a UInt32 (0xFFRRGGBB). Without a palette a 4-bit shape is
    ///   read with the sixteen standard colours and an 8-bit shape is malformed.
    ///
    /// 32 bits carry their own alpha. For the other depths a set AND bit makes the pixel transparent, except over a white
    /// XOR pixel: that one inverts the screen, which no picture can do - it becomes a black and white checker pattern,
    /// visible on any background, as other clients draw it.
    public static func decode(xorBitsPerPixel: Int, width: Int, height: Int, xorMask: UnsafeRawBufferPointer, andMask: UnsafeRawBufferPointer,
                              palette: UnsafeBufferPointer<UInt32> = UnsafeBufferPointer(start: nil, count: 0)) -> [UInt8]? {
        if width < 0 || height < 0 || width > maxSize || height > maxSize {
            return nil
        }

        if ![1, 4, 8, 16, 24, 32].contains(xorBitsPerPixel) {
            return nil
        }

        if width == 0 || height == 0 {
            return []
        }

        let xorStride = (width * xorBitsPerPixel + 15) / 16 * 2
        let andStride = (width + 15) / 16 * 2
        if xorMask.count < xorStride * height || (andMask.count != 0 && andMask.count < andStride * height) {
            return nil
        }

        if xorBitsPerPixel == 4 && palette.isEmpty {
            return standardColors.withUnsafeBufferPointer { colors in
                decodeShape(xorBitsPerPixel: xorBitsPerPixel, width: width, height: height, xorMask: xorMask, andMask: andMask,
                            xorStride: xorStride, andStride: andStride, palette: colors)
            }
        }

        return decodeShape(xorBitsPerPixel: xorBitsPerPixel, width: width, height: height, xorMask: xorMask, andMask: andMask,
                           xorStride: xorStride, andStride: andStride, palette: palette)
    }

    /// The same with the masks in anything that holds bytes ([UInt8], ArraySlice, Data) and the palette as an array.
    public static func decode<Xor: ContiguousBytes, And: ContiguousBytes>(xorBitsPerPixel: Int, width: Int, height: Int, xorMask: Xor, andMask: And,
                                                                          palette: [UInt32]? = nil) -> [UInt8]? {
        xorMask.withUnsafeBytes { xor in
            andMask.withUnsafeBytes { and in
                (palette ?? []).withUnsafeBufferPointer { colors in
                    decode(xorBitsPerPixel: xorBitsPerPixel, width: width, height: height, xorMask: xor, andMask: and, palette: colors)
                }
            }
        }
    }

    private static func decodeShape(xorBitsPerPixel: Int, width: Int, height: Int, xorMask: UnsafeRawBufferPointer, andMask: UnsafeRawBufferPointer,
                                    xorStride: Int, andStride: Int, palette: UnsafeBufferPointer<UInt32>) -> [UInt8]? {
        // The specification calls every mask bottom-up. Windows sends the masks of a monochrome pointer top-down, and
        // FreeRDP and IronRDP read them so.
        let topDown = xorBitsPerPixel == 1
        let hasAndMask = andMask.count != 0
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let complete: Bool = pixels.withUnsafeMutableBufferPointer { out in
            for y in 0..<height {
                let line = topDown ? y : height - 1 - y
                let xorLine = UnsafeRawBufferPointer(rebasing: xorMask[(line * xorStride)..<(line * xorStride + xorStride)])
                let andLine = hasAndMask ? UnsafeRawBufferPointer(rebasing: andMask[(line * andStride)..<(line * andStride + andStride)]) : nil
                let row = y * width * 4
                for x in 0..<width {
                    // 0xAARRGGBB
                    var color: UInt32
                    switch xorBitsPerPixel {
                    case 1:
                        color = xorLine[x >> 3] & (0x80 >> UInt8(x & 7)) != 0 ? opaqueWhite : opaqueBlack

                    case 4, 8:
                        // Two palette indices per byte at 4 bits, the left pixel in the high bits.
                        let index = xorBitsPerPixel == 8 ? Int(xorLine[x]) : (x & 1 == 0 ? Int(xorLine[x >> 1] >> 4) : Int(xorLine[x >> 1] & 0x0F))
                        if index >= palette.count {
                            return false
                        }

                        color = palette[index] | Bgrx.opaque

                    case 16:
                        // A 16-bit XOR mask is 5-5-5 like a 16-bit Windows bitmap, not the 5-6-5 of a 16-bit session.
                        color = Bgrx.fromRgb555(UInt32(xorLine[x * 2]) | UInt32(xorLine[x * 2 + 1]) << 8)

                    case 24:
                        color = Bgrx.opaque | UInt32(xorLine[x * 3 + 2]) << 16 | UInt32(xorLine[x * 3 + 1]) << 8 | UInt32(xorLine[x * 3])

                    default:
                        color = UInt32(xorLine[x * 4 + 3]) << 24 | UInt32(xorLine[x * 4 + 2]) << 16 | UInt32(xorLine[x * 4 + 1]) << 8 | UInt32(xorLine[x * 4])
                    }

                    if let andLine, andLine[x >> 3] & (0x80 >> UInt8(x & 7)) != 0 {
                        if color == opaqueWhite {
                            color = (x + y) & 1 == 0 ? opaqueWhite : opaqueBlack
                        } else if xorBitsPerPixel != 32 || color == opaqueBlack {
                            // "Keep the screen, XOR nothing onto it". With alpha of its own a shape says with the XOR mask
                            // what it wants to show, so only black is taken as nothing there.
                            color = 0
                        }
                    }

                    out[row + x * 4] = UInt8(truncatingIfNeeded: color >> 16)
                    out[row + x * 4 + 1] = UInt8(truncatingIfNeeded: color >> 8)
                    out[row + x * 4 + 2] = UInt8(truncatingIfNeeded: color)
                    out[row + x * 4 + 3] = UInt8(truncatingIfNeeded: color >> 24)
                }
            }

            return true
        }

        return complete ? pixels : nil
    }
}
