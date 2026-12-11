import Foundation

// Matgate Mat.Remote/Vnc/IVncHandler.cs: what a VncClient tells whoever shows the desktop. Everything but `credentials` is called on the
// client's read loop (a thread of its own), between two messages of the server: it must return quickly and must not wait for the client –
// to end the session from in here, call `VncClient.close()`, never wait for `dispose()`.
public protocol VncHandler: AnyObject, Sendable {
    /// A part of the framebuffer changed (it is already in VncClient.framebuffer). Called once for every update of the server, with the
    /// rectangle around everything that update touched – so a picture taken after this call never shows half an update.
    func updated(x: Int, y: Int, width: Int, height: Int)

    /// The desktop has a new size; VncClient.framebuffer has it already.
    func resized(width: Int, height: Int)

    /// The pointer's shape as RGBA (R first, straight alpha, top-down); width == 0 means the server hides it.
    func cursor(hotX: Int, hotY: Int, width: Int, height: Int, rgba: [UInt8])

    /// Text was copied on the remote desktop. Lines end with a line feed, whatever the server sent.
    func clipboardText(_ text: String)

    /// The server wants credentials the options did not carry, or refused the ones given (failed = true). needUsername: this security type
    /// takes a user name as well. Return nil to give up.
    func credentials(needUsername: Bool, failed: Bool) async -> VncCredentials?
}
