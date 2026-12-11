import Foundation

// Matgate Mat.Remote/Rdp/Channels/ClipFormat.cs.

// One format on a clipboard: its id on the side that announced it and, for a format an application registered
// by name, that name. The ids of registered formats differ from machine to machine - only the name says what
// the format is - so a request always carries the id of the side that offers the data.
public struct ClipFormat: Equatable, Hashable, Sendable {
    public let id: UInt32
    public let name: String?

    public init(_ id: UInt32, _ name: String? = nil) {
        self.id = id
        self.name = name
    }
}

// The clipboard formats with a fixed id (winuser.h) and the registered names this client deals in.
public enum ClipboardFormats {
    public static let text: UInt32 = 1
    public static let bitmap: UInt32 = 2
    public static let metafilePicture: UInt32 = 3
    public static let oemText: UInt32 = 7
    public static let dib: UInt32 = 8
    public static let palette: UInt32 = 9
    public static let unicodeText: UInt32 = 13
    public static let fileDrop: UInt32 = 15
    public static let locale: UInt32 = 16
    public static let dibV5: UInt32 = 17

    // A list of files (MS-RDPECLIP 1.3.1.2); see FileGroupDescriptor.
    public static let fileGroupDescriptor = "FileGroupDescriptorW"

    // What Windows registers next to a file list for the files' contents; they travel as file contents
    // requests, never as format data.
    public static let fileContents = "FileContents"
}

// The server reads a file this side offered (MS-RDPECLIP 2.2.5.3): its size, or a range of its bytes.
//
// index counts through the file list that was sent as FileGroupDescriptorW. For a range, count is the most the
// server takes; an answer with fewer bytes reads as the end of the file over there, so it must only be shorter
// where the file ends. clipDataId names the file list the server locked earlier, when it did.
public struct FileContentsRequest: Equatable, Hashable, Sendable {
    public let streamId: UInt32
    public let index: Int
    public let isSizeRequest: Bool
    public let offset: Int64
    public let count: Int
    public let clipDataId: UInt32?

    public init(streamId: UInt32, index: Int, isSizeRequest: Bool, offset: Int64, count: Int, clipDataId: UInt32?) {
        self.streamId = streamId
        self.index = index
        self.isSizeRequest = isSizeRequest
        self.offset = offset
        self.count = count
        self.clipDataId = clipDataId
    }
}
