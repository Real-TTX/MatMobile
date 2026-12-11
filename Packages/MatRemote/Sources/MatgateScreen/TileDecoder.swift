import Foundation
import MatRemoteCore

/// The picture of a session on Matgate (ThixGate MatgateScreen.Tile/Allocate, Matgate's ScreenTiles): "screen.tiles" carries a rectangle of
/// the screen - data seq, key (the whole screen), format, x, y, width, height, screenWidth, screenHeight - whose payload is its rows of `width * 4`
/// bytes (blue, green, red, unused) without gaps, zlib (RFC 1950: the 2-byte header and Adler-32, not raw deflate).
public enum TileDecoder {
    /// How a tile is packed.
    public static let format = "bgrx-zlib"
    /// The largest side of a picture taken (ThixGate's Allocate).
    public static let maxSide = 8192

    /// A new size for the picture: nothing when it is no size or the same (ThixGate's Allocate). Returns the new size when it changed.
    @discardableResult
    public static func allocate(_ framebuffer: Framebuffer, width: Int, height: Int) -> PixelSize? {
        let size = PixelSize(width: width, height: height)
        if width <= 0 || height <= 0 || width > maxSide || height > maxSide || size == framebuffer.size {
            return nil
        }
        framebuffer.resize(size)
        return size
    }

    public struct Outcome: Equatable, Sendable {
        /// Where the tile went (already marked changed); nil = not drawn (another format, outside the picture).
        public var rect: PixelRect?
        /// The picture took the tile's screen size first (tiles may come before screen.ready and before screen.monitor).
        public var resized: PixelSize?
    }

    /// A piece of the screen into the picture. Throws ProtocolError when the payload does not unpack into exactly `width * height * 4` bytes.
    public static func apply(_ data: [String: ScreenJSON], payload: [UInt8], to framebuffer: Framebuffer) throws -> Outcome {
        var outcome = Outcome(rect: nil, resized: nil)
        if data.text("format") != format {
            return outcome
        }
        let (x, y, width, height) = (data.number("x"), data.number("y"), data.number("width"), data.number("height"))
        let (screenWidth, screenHeight) = (data.number("screenWidth"), data.number("screenHeight"))
        if PixelSize(width: screenWidth, height: screenHeight) != framebuffer.size {
            outcome.resized = allocate(framebuffer, width: screenWidth, height: screenHeight)
        }
        let size = framebuffer.size
        if size.isEmpty || framebuffer.generation == 0 || width <= 0 || height <= 0 || x < 0 || y < 0
            || x + width > size.width || y + height > size.height {
            return outcome
        }
        let rows = try Inflater.uncompress(payload, outputCount: width * height * 4)
        let rect = PixelRect(x: x, y: y, width: width, height: height)
        rows.withUnsafeBytes { framebuffer.blit($0, sourceStride: width * 4, to: rect) }
        outcome.rect = rect
        return outcome
    }
}
