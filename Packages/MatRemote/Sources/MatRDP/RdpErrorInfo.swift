import Foundation

// Matgate Mat.Remote/Rdp/RdpErrorInfo.cs: why a server ended a session, in words (the codes of its "set error info" message,
// MS-RDPBCGR 2.2.5.1.1).
enum RdpErrorInfo {
    /// ERRINFO_DISCONNECTED_BY_OTHERCONNECTION: another connection took over this session.
    static let takenOver: UInt32 = 0x0005

    static func describe(_ code: UInt32) -> String? {
        switch code {
        case 0: return nil
        case 0x0001: return "The session was ended from the server."
        case 0x0002: return "The user was signed out from the server."
        case 0x0003: return "The session ended because nothing happened in it for too long."
        case 0x0004: return "The session ended because it reached its time limit."
        case 0x0005: return "Another connection took over this session."
        case 0x0006: return "The server ran out of memory."
        case 0x0007: return "The server denied the connection."
        case 0x0009: return "This user is not allowed to sign in over Remote Desktop on this server."
        case 0x000A: return "The server does not accept saved credentials for this user."
        case 0x000B: return "The session was disconnected on the server."
        case 0x000C: return "You were signed out."
        case 0x0101: return "The server found no licence server for Remote Desktop."
        case 0x0102: return "The server has no free Remote Desktop licence for this connection."
        case 0x0100...0x010A: return "The server ended the connection for licensing reasons."
        case 0x0400...0x0412: return "The connection broker of the server farm could not place this session."
        // What is left are complaints about a message this client sent. The code is what a bug report needs.
        default: return "The server ended the connection because of a protocol error (code 0x\(String(code, radix: 16, uppercase: true)))."
        }
    }
}
