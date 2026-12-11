import Foundation

// Matgate Mat.Remote/Rdp/Channels/FileGroupDescriptor.cs.

// One file or folder of a copied selection. name is a relative path with backslashes ("folder\file.txt" for a
// file inside a copied folder); a folder comes before what is in it. size is -1 when the other side did not
// say (ask with requestFileSize then). A decoded name is the server's word: see FileGroupDescriptor.pathParts
// before it goes anywhere near a file system.
//
// The time is kept as a FILETIME (100-nanosecond ticks since 1601, UTC; C#: DateTime) - a Date cannot hold
// every tick of one, and a file list read and written again must not move its times. lastWriteTime gives it as
// a Date.
public struct ClipFile: Equatable, Hashable, Sendable {
    public var name: String
    public var size: Int64
    public var isDirectory: Bool
    public var lastWriteFileTime: Int64?

    // FILE_ATTRIBUTE_* - what the other side sent, or what goes out next to the directory bit.
    public var attributes: UInt32

    public init(name: String, size: Int64, isDirectory: Bool = false, lastWriteFileTime: Int64? = nil, attributes: UInt32? = nil) {
        self.name = name
        self.size = size
        self.isDirectory = isDirectory
        self.lastWriteFileTime = lastWriteFileTime
        self.attributes = attributes ?? (isDirectory ? FileGroupDescriptor.attributeDirectory : FileGroupDescriptor.attributeNormal)
    }

    public init(name: String, size: Int64, isDirectory: Bool = false, lastWriteTime: Date?, attributes: UInt32? = nil) {
        self.init(
            name: name, size: size, isDirectory: isDirectory,
            lastWriteFileTime: lastWriteTime.map(FileGroupDescriptor.fileTime(from:)), attributes: attributes)
    }

    public var lastWriteTime: Date? {
        lastWriteFileTime.map(FileGroupDescriptor.date(fromFileTime:))
    }
}

// The list of files on a clipboard: FILEGROUPDESCRIPTORW, a count followed by one FILEDESCRIPTORW of 592 bytes
// per entry (MS-RDPECLIP 2.2.5.2.3). It travels as the data of the registered format "FileGroupDescriptorW";
// the files themselves are read with file contents requests that name an entry by its position in this list.
public enum FileGroupDescriptor {
    public static let formatName = ClipboardFormats.fileGroupDescriptor

    // Registered formats have no fixed id: the side that announces picks one for the session. This is the one
    // Matgate has always announced its file lists under.
    public static let defaultFormatId: UInt32 = 0xC0D0

    public static let descriptorLength = 592

    // cFileName has 260 UTF-16 units, the last one for the terminator.
    public static let maxNameLength = 259

    public static let attributeReadOnly: UInt32 = 0x0000_0001
    public static let attributeHidden: UInt32 = 0x0000_0002
    public static let attributeSystem: UInt32 = 0x0000_0004
    public static let attributeDirectory: UInt32 = 0x0000_0010
    public static let attributeArchive: UInt32 = 0x0000_0020
    public static let attributeNormal: UInt32 = 0x0000_0080

    private static let hasAttributes: UInt32 = 0x0000_0004
    private static let hasWriteTime: UInt32 = 0x0000_0020
    private static let hasFileSize: UInt32 = 0x0000_0040
    private static let showProgress: UInt32 = 0x0000_4000

    private static let attributesAt = 36
    private static let writeTimeAt = 56
    private static let sizeHighAt = 64
    private static let sizeLowAt = 68
    private static let nameAt = 72

    // DateTime.MaxValue.ToFileTimeUtc(): the last tick of the year 9999.
    public static let lastFileTime: Int64 = 2_650_467_743_999_999_999

    // The FILETIME of 2001-01-01 00:00 UTC, where a Date counts from.
    private static let referenceFileTime: Int64 = 126_227_808_000_000_000
    private static let ticksPerSecond: Int64 = 10_000_000

    private static let deviceNames = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    /// A FILETIME as a Date (C#: DateTime.FromFileTimeUtc).
    public static func date(fromFileTime fileTime: Int64) -> Date {
        let ticks = fileTime - referenceFileTime
        let seconds = ticks / ticksPerSecond
        let rest = ticks % ticksPerSecond
        return Date(timeIntervalSinceReferenceDate: Double(seconds) + Double(rest) / Double(ticksPerSecond))
    }

    /// A Date as a FILETIME, to the nearest tick (C#: ToFileTimeUtc); one before 1601 comes out zero or negative.
    public static func fileTime(from date: Date) -> Int64 {
        let interval = date.timeIntervalSinceReferenceDate
        let seconds = interval.rounded(.down)
        let ticks = ((interval - seconds) * Double(ticksPerSecond)).rounded()
        let limit = Double(lastFileTime / ticksPerSecond)
        guard seconds.isFinite, abs(seconds) < limit else { return seconds < 0 ? Int64.min : lastFileTime }
        return referenceFileTime + Int64(seconds) * ticksPerSecond + Int64(ticks)
    }

    // The id under which a format list offers a file list, or nil when it has none.
    public static func findFormat(_ formats: [ClipFormat]) -> UInt32? {
        for format in formats {
            if let name = format.name, ChannelText.equalsIgnoringCase(name, formatName) {
                return format.id
            }
        }

        return nil
    }

    // The data to answer a request for the file list with. Throws ChannelArgumentError for a name that cannot be
    // sent (empty, a NUL in it, more than 259 UTF-16 units): a name cut short would be another file.
    public static func encode(_ files: [ClipFile]) throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4 + files.count * descriptorLength)
        put32(&data, 0, UInt32(files.count))
        for (i, file) in files.enumerated() {
            let entry = 4 + i * descriptorLength
            var units = file.name.utf16.map { $0 == 0x2F ? 0x5C : $0 }
            while units.first == 0x5C { units.removeFirst() }
            if units.isEmpty || units.count > maxNameLength || units.contains(0) {
                throw ChannelArgumentError("The name of file \(i) cannot go into a file list: 1 to \(maxNameLength) characters, no NUL.")
            }

            var flags = hasAttributes | showProgress
            var attributes = file.attributes & ~attributeDirectory
            if file.isDirectory {
                attributes |= attributeDirectory
            } else if attributes == 0 {
                attributes = attributeNormal
            }

            put32(&data, entry + attributesAt, attributes)
            if file.size >= 0 {
                flags |= hasFileSize
                let size: UInt64 = file.isDirectory ? 0 : UInt64(file.size)
                put32(&data, entry + sizeHighAt, UInt32(size >> 32))
                put32(&data, entry + sizeLowAt, UInt32(truncatingIfNeeded: size))
            }

            // A time before 1601 cannot be said.
            if let written = file.lastWriteFileTime, written > 0 {
                flags |= hasWriteTime
                put32(&data, entry + writeTimeAt, UInt32(truncatingIfNeeded: written))
                put32(&data, entry + writeTimeAt + 4, UInt32(truncatingIfNeeded: written >> 32))
            }

            put32(&data, entry, flags)
            let name = ChannelText.utf16LE(units)
            data.replaceSubrange(entry + nameAt..<entry + nameAt + name.count, with: name)
        }

        return data
    }

    // The file list out of the data the server answered with, or nil when it is not one. Entries keep their
    // place - file contents requests go by it - so an entry with an odd name is still an entry.
    public static func decode<C: Collection>(_ bytes: C) -> [ClipFile]? where C.Element == UInt8 {
        let data = Array(bytes)
        if data.count < 4 {
            return nil
        }

        let count = read32(data, 0)
        if count > UInt32((data.count - 4) / descriptorLength) {
            return nil
        }

        var files: [ClipFile] = []
        files.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let entry = 4 + i * descriptorLength
            let flags = read32(data, entry)
            let attributes = flags & hasAttributes != 0 ? read32(data, entry + attributesAt) : 0

            var size: Int64 = -1
            if flags & hasFileSize != 0 {
                let wide = UInt64(read32(data, entry + sizeHighAt)) << 32 | UInt64(read32(data, entry + sizeLowAt))
                size = wide <= UInt64(Int64.max) ? Int64(wide) : -1
            }

            var written: Int64?
            if flags & hasWriteTime != 0 {
                let time = Int64(bitPattern: UInt64(read32(data, entry + writeTimeAt)) | UInt64(read32(data, entry + writeTimeAt + 4)) << 32)
                if time > 0 && time <= lastFileTime {
                    written = time
                }
            }

            let nameStart = entry + nameAt
            let nameBytes = (maxNameLength + 1) * 2
            var length = nameBytes
            var at = 0
            while at < nameBytes {
                if data[nameStart + at] == 0 && data[nameStart + at + 1] == 0 {
                    length = at
                    break
                }
                at += 2
            }

            files.append(ClipFile(
                name: ChannelText.string(utf16LE: data[nameStart..<nameStart + length]), size: size,
                isDirectory: attributes & attributeDirectory != 0, lastWriteFileTime: written, attributes: attributes))
        }

        return files
    }

    // The parts of a name from a file list when it is a plain relative path, nil when it is anything else: a
    // drive or a share, a way up ("..") or nowhere ("."), an empty part, a character or a device name Windows
    // does not allow in file names. The name comes from the remote side; this is the check to pass before it
    // is used as a path or as a name in an archive.
    public static func pathParts(_ name: String) -> [String]? {
        let units = Array(name.utf16)
        if units.isEmpty || units.count > maxNameLength {
            return nil
        }

        let parts = units.split(omittingEmptySubsequences: false, whereSeparator: { $0 == 0x5C || $0 == 0x2F })
        for part in parts {
            if part.isEmpty || part.elementsEqual([0x2E]) || part.elementsEqual([0x2E, 0x2E]) || part.last == 0x20 || part.last == 0x2E {
                return nil
            }

            for character in part {
                if character < 0x20 || [0x3C, 0x3E, 0x3A, 0x22, 0x7C, 0x3F, 0x2A, 0x7F].contains(character) {
                    return nil
                }
            }

            var stem = Array(part.split(separator: 0x2E, omittingEmptySubsequences: false)[0])
            while stem.last == 0x20 { stem.removeLast() }
            let stemText = String(decoding: stem, as: UTF16.self)
            for device in deviceNames where ChannelText.equalsIgnoringCase(stemText, device) {
                return nil
            }
        }

        return parts.map { String(decoding: $0, as: UTF16.self) }
    }

    private static func read32(_ data: [UInt8], _ at: Int) -> UInt32 {
        UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }

    private static func put32(_ data: inout [UInt8], _ at: Int, _ value: UInt32) {
        for i in 0..<4 { data[at + i] = UInt8((value >> (8 * UInt32(i))) & 0xFF) }
    }
}
