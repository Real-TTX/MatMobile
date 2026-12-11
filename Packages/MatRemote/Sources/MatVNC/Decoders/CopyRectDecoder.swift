import Foundation

// Matgate Mat.Remote/Vnc/Decoders/CopyRectDecoder.cs.
// CopyRect (1): the rectangle is a part of the picture the client already has, moved – a window that is dragged, a text that scrolls.
enum CopyRectDecoder {
    static func decode(_ reader: VncReader, _ target: VncFramebuffer, _ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        let sourceX = Int(try reader.readUInt16())
        let sourceY = Int(try reader.readUInt16())
        if !target.contains(sourceX, sourceY, width, height) {
            throw VncError("The VNC server asked to copy a part of the picture that lies outside the desktop.")
        }

        target.copy(sourceX: sourceX, sourceY: sourceY, width: width, height: height, x: x, y: y)
    }
}
