import XCTest
@testable import MatRDP

private typealias B = ChannelBytes

// Matgate tests/unit/Channels.Tests/ClipboardHelperTests.cs: what an application needs around the clipboard channel - text, file lists and
// pictures in Windows' formats.
final class ClipboardHelperTests: XCTestCase {
    // ---- CF_UNICODETEXT -------------------------------------------------------------------------------------------

    // MS-RDPECLIP 4.4.2: the data of the Format Data Response PDU is "hello world" with its terminator.
    func testTextIsUtf16WithATerminator() {
        let data = ClipboardText.encode("hello world")

        ChannelHex.same("68 00 65 00 6c 00 6c 00 6f 00 20 00 77 00 6f 00 72 00 6c 00 64 00 00 00", data)
        XCTAssertEqual(ClipboardText.decode(data), "hello world")
    }

    func testTextGoesOutTheWayWindowsKeepsIt() {
        let cases = [
            ("", ""),
            ("a\nb", "a\r\nb"),
            ("\n", "\r\n"),
            ("\n\n", "\r\n\r\n"),
            ("a\r\nb", "a\r\nb"),
            ("a\rb", "a\rb"),
            ("a\r\n\nb\n", "a\r\n\r\nb\r\n"),
            ("cut\0here", "cut"),
            ("Größe: 5 €, 日本語, 😀", "Größe: 5 €, 日本語, 😀"),
        ]
        for (text, windows) in cases {
            let data = ClipboardText.encode(text)

            XCTAssertEqual(B.unicodeString(data), windows + "\0")
        }
    }

    func testTextComesInAsPlainLines() {
        let cases = [
            ("a\r\nb\0", "a\nb"),
            ("a\r\nb", "a\nb"),
            ("a\rb\0", "a\rb"),
            ("a\nb\0", "a\nb"),
            ("first\0second\0", "first"),
            ("\0", ""),
            ("", ""),
            ("Größe: 5 €, 日本語, 😀\r\n\0", "Größe: 5 €, 日本語, 😀\n"),
        ]
        for (windows, text) in cases {
            XCTAssertEqual(ClipboardText.decode(B.unicode(windows)), text)
        }
    }

    // C# also encodes "a\uD800b" (a lone surrogate) as "a\uFFFDb": a Swift string cannot hold half a surrogate pair, so that part is gone.
    func testTextThatIsNotQuiteTextStillDecodes() {
        // Half a character at the end, half a surrogate pair in the middle, nothing at all.
        XCTAssertEqual(ClipboardText.decode([0x61, 0x00, 0x62]), "a")
        XCTAssertEqual(ClipboardText.decode([0x61, 0x00, 0x00, 0xD8, 0x62, 0x00]), "a\u{FFFD}b")
        XCTAssertEqual(ClipboardText.decode([UInt8]()), "")
        XCTAssertEqual(ClipboardText.decode([0x41]), "")
    }

    func testTextSurvivesTheRoundTrip() {
        // Pairs of UTF-16 units, so the two halves of the emoji stay together (C#: "ab \n\tä€ß😀" taken two units at a time).
        let pairs = ["ab", " \n", "\tä", "€ß", "😀"]
        var random = ChannelRandom(7)
        for _ in 0..<200 {
            let text = (0..<random.next(0, 200)).map { _ in pairs[random.next(pairs.count)] }.joined()

            XCTAssertEqual(ClipboardText.decode(ClipboardText.encode(text)), text)
        }
    }

    // ---- FileGroupDescriptorW -------------------------------------------------------------------------------------

    func testAFileListSurvivesTheRoundTrip() throws {
        // 2026-03-04 05:06:07 UTC plus 1234567 ticks (C#: new DateTime(...).AddTicks(1234567)).
        let written = FileGroupDescriptor.fileTime(from: ISO8601DateFormatter().date(from: "2026-03-04T05:06:07Z")!) + 1_234_567
        let files = [
            ClipFile(name: "Bericht.pdf", size: 123456, lastWriteFileTime: written),
            ClipFile(name: "Ordner", size: 0, isDirectory: true, lastWriteFileTime: written),
            ClipFile(name: "Ordner\\Unterordner", size: 0, isDirectory: true),
            ClipFile(name: "Ordner\\Unterordner\\Größe.txt", size: 5 * 1024 * 1024 * 1024 + 1),
            ClipFile(name: "leer", size: 0),
            ClipFile(
                name: "versteckt.sys", size: 9, lastWriteFileTime: written,
                attributes: FileGroupDescriptor.attributeHidden | FileGroupDescriptor.attributeSystem | FileGroupDescriptor.attributeReadOnly),
            ClipFile(name: String(repeating: "x", count: 255) + ".txt", size: Int64.max),
        ]

        let data = try FileGroupDescriptor.encode(files)

        XCTAssertEqual(data.count, 4 + files.count * 592)
        XCTAssertEqual(FileGroupDescriptor.decode(data), files)

        // And as a Date, to the tick.
        XCTAssertEqual(FileGroupDescriptor.fileTime(from: FileGroupDescriptor.decode(data)![0].lastWriteTime!), written)
    }

    // C# also writes a DateTime of the kinds Local and Unspecified; a Date has no kind (it is a moment), so those cases are one here.
    func testAFileListSaysWhatItKnows() throws {
        let local = ISO8601DateFormatter().date(from: "2026-03-04T11:00:00Z")!
        let data = try FileGroupDescriptor.encode([
            ClipFile(name: "unbekannt.bin", size: -1),
            ClipFile(name: "lokal.txt", size: 1, lastWriteTime: local),
            ClipFile(name: "ohne/Art\\der.txt", size: 2, lastWriteTime: ISO8601DateFormatter().date(from: "2026-03-04T12:00:00Z")!),
            ClipFile(name: "/vorn.txt", size: 3, lastWriteTime: ISO8601DateFormatter().date(from: "1500-01-01T00:00:00Z")!),
            ClipFile(name: "Ordner", size: 77, isDirectory: true, attributes: FileGroupDescriptor.attributeArchive),
        ])

        // A size that is not known is not claimed; a time before 1601 cannot be said.
        XCTAssertEqual(B.read32(data, 4), 0x4004)
        XCTAssertEqual(B.read32(data, 4 + 592), 0x4064)
        XCTAssertEqual(B.read32(data, 4 + 3 * 592), 0x4044)

        let files = FileGroupDescriptor.decode(data)!
        XCTAssertEqual(files[0].size, -1)
        XCTAssertEqual(files[1].lastWriteTime, local)
        XCTAssertEqual(files[2].lastWriteTime, ISO8601DateFormatter().date(from: "2026-03-04T12:00:00Z"))
        XCTAssertEqual(files[2].name, "ohne\\Art\\der.txt")
        XCTAssertEqual(files[3].name, "vorn.txt")
        XCTAssertNil(files[3].lastWriteTime)

        // A folder has no size, and it is a folder whatever else its attributes say.
        XCTAssertEqual(files[4].size, 0)
        XCTAssertTrue(files[4].isDirectory)
        XCTAssertEqual(files[4].attributes, FileGroupDescriptor.attributeArchive | FileGroupDescriptor.attributeDirectory)
    }

    func testANameThatCannotBeSentIsRefused() {
        for name in ["", "\\", "a\0b"] {
            XCTAssertThrowsError(try FileGroupDescriptor.encode([ClipFile(name: name, size: 1)]), name)
        }
    }

    // C#: Encode(null) throws ArgumentNullException - there is no null list in Swift.
    func testANameFills259CharactersAndNotOneMore() throws {
        let longest = String(repeating: "n", count: FileGroupDescriptor.maxNameLength)

        XCTAssertEqual(FileGroupDescriptor.decode(try FileGroupDescriptor.encode([ClipFile(name: longest, size: 1)]))?[0].name, longest)
        XCTAssertThrowsError(try FileGroupDescriptor.encode([ClipFile(name: longest + "n", size: 1)]))
    }

    func testAFileListFromTheServerIsReadWithSuspicion() throws {
        let one = try FileGroupDescriptor.encode([ClipFile(name: "a.txt", size: 5)])

        // Too short for its count, a count beyond the data, a count that would be gigabytes.
        XCTAssertNil(FileGroupDescriptor.decode([UInt8]()))
        XCTAssertNil(FileGroupDescriptor.decode([1, 0, 0] as [UInt8]))
        XCTAssertNil(FileGroupDescriptor.decode(one[0..<(one.count - 1)]))
        XCTAssertNil(FileGroupDescriptor.decode([2, 0, 0, 0] + one[4...]))
        XCTAssertNil(FileGroupDescriptor.decode([0xFF, 0xFF, 0xFF, 0xFF] + one[4...]))

        // No files, and bytes after the last file.
        XCTAssertEqual(FileGroupDescriptor.decode([0, 0, 0, 0] as [UInt8])?.count, 0)
        XCTAssertEqual(FileGroupDescriptor.decode(one + [1, 2, 3])?.map(\.name), ["a.txt"])

        // An entry that claims nothing: no size, no time, no attributes - whatever its bytes are.
        var blank: [UInt8] = [1, 0, 0, 0] + [UInt8](repeating: 0xFF, count: 592)
        blank.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        var file = ChannelBytes.single(FileGroupDescriptor.decode(blank) ?? [])
        XCTAssertEqual(file?.size, -1)
        XCTAssertNil(file?.lastWriteTime)
        XCTAssertEqual(file?.isDirectory, false)
        XCTAssertEqual(file?.attributes, 0)

        // A name without its terminator ends where the field ends.
        XCTAssertEqual(file?.name, String(repeating: "\u{FFFF}", count: 260))

        // A size beyond what a file can have and a time beyond the calendar are not passed on.
        blank.replaceSubrange(4..<8, with: B.le32(0x64))
        file = ChannelBytes.single(FileGroupDescriptor.decode(blank) ?? [])
        XCTAssertEqual(file?.size, -1)
        XCTAssertNil(file?.lastWriteTime)
        XCTAssertEqual(file?.isDirectory, true)
    }

    func testTheFileListFormatIsFoundByItsName() {
        XCTAssertEqual(
            FileGroupDescriptor.findFormat([ClipFormat(13), ClipFormat(0xC123, "FileGroupDescriptorW"), ClipFormat(0xC124, "FileContents")]), 0xC123)
        XCTAssertEqual(FileGroupDescriptor.findFormat([ClipFormat(0xC001, "filegroupdescriptorw")]), 0xC001)
        XCTAssertNil(FileGroupDescriptor.findFormat([ClipFormat(13), ClipFormat(0xC123, "FileGroupDescriptor")]))
        XCTAssertNil(FileGroupDescriptor.findFormat([]))
        XCTAssertEqual(FileGroupDescriptor.defaultFormatId, 0xC0D0)
    }

    func testAPlainRelativePathHasParts() {
        let cases = [
            ("a.txt", "a.txt"),
            ("Ordner\\a.txt", "Ordner|a.txt"),
            ("Ordner/Unter ordner\\ä.txt", "Ordner|Unter ordner|ä.txt"),
            (".verborgen", ".verborgen"),
            ("console.log", "console.log"),
        ]
        for (name, parts) in cases {
            XCTAssertEqual(FileGroupDescriptor.pathParts(name), parts.components(separatedBy: "|"))
        }
    }

    func testAnythingElseHasNone() {
        let names = [
            "", "..", "..\\..\\Windows\\System32\\evil.dll", "a\\..\\b", "a\\.\\b", "\\a.txt", "/etc/passwd", "a\\\\b", "a\\",
            "C:\\Windows\\a.txt", "C:a.txt", "\\\\server\\share\\a.txt", "a.txt:stream", "a?.txt", "a*.txt", "a<b", "a>b", "a|b", "a\"b",
            "a\nb", "a\u{7F}b", "ende.", "ende ", "NUL", "nul.txt", "Ordner\\COM1", "Ordner\\lpt9.log", "con .txt",
        ]
        for name in names {
            XCTAssertNil(FileGroupDescriptor.pathParts(name), name)
        }
    }

    func testAPathLongerThanANameCanBeHasNoParts() {
        XCTAssertNotNil(FileGroupDescriptor.pathParts(String(repeating: "a", count: 259)))
        XCTAssertNil(FileGroupDescriptor.pathParts(String(repeating: "a", count: 260)))
    }

    // ---- CF_DIB ---------------------------------------------------------------------------------------------------

    // A BITMAPINFOHEADER (or a longer header of that family) for 4 x 4 pixels, and "rest" bytes of whatever
    // follows it. (The cross-check program builds the same bitmaps for WinPR.)
    static func dib(_ header: UInt32, _ bits: UInt16, _ compression: UInt32, _ used: UInt32, _ rest: Int) -> [UInt8] {
        var dib = [UInt8](repeating: 0, count: Int(header) + rest)
        dib.replaceSubrange(0..<4, with: B.le32(header))
        dib.replaceSubrange(4..<8, with: B.le32(4))
        dib.replaceSubrange(8..<12, with: B.le32(4))
        dib.replaceSubrange(12..<14, with: B.le16(1))
        dib.replaceSubrange(14..<16, with: B.le16(bits))
        dib.replaceSubrange(16..<20, with: B.le32(compression))
        dib.replaceSubrange(32..<36, with: B.le32(used))
        for i in Int(header)..<dib.count {
            dib[i] = UInt8(truncatingIfNeeded: i * 7)
        }

        return dib
    }

    func testABitmapBecomesAFileWhoseHeaderPointsAtThePixels() {
        let cases: [(UInt32, UInt16, UInt32, UInt32, Int, Int)] = [
            (40, 24, 0, 0, 48, 54),               // true colour: the pixels follow the header
            (40, 32, 0, 0, 64, 54),
            (40, 8, 0, 0, 1024 + 16, 54 + 1024),  // 256 colours
            (40, 8, 0, 16, 64 + 16, 54 + 64),     // of which only 16 are used
            (40, 4, 0, 0, 64 + 8, 54 + 64),       // 16 colours
            (40, 1, 0, 0, 8 + 16, 54 + 8),        // black and white
            (40, 32, 3, 0, 12 + 64, 54 + 12),     // BI_BITFIELDS: three masks after a 40-byte header
            (40, 16, 3, 0, 12 + 32, 54 + 12),
            (40, 32, 6, 0, 16 + 64, 54 + 16),     // BI_ALPHABITFIELDS: four
            (40, 24, 0, 3, 12 + 48, 54 + 12),     // true colour with a palette for poor displays
            (108, 32, 3, 0, 64, 14 + 108),        // BITMAPV4HEADER: the masks are inside
            (124, 32, 3, 0, 64, 14 + 124),        // BITMAPV5HEADER
            (124, 8, 0, 0, 1024 + 16, 14 + 124 + 1024),
        ]
        for (header, bits, compression, used, rest, pixels) in cases {
            let dib = Self.dib(header, bits, compression, used, rest)

            guard let bmp = DeviceIndependentBitmap.toBmp(dib) else {
                XCTFail("no file for header \(header), \(bits) bits")
                continue
            }

            XCTAssertEqual(bmp.count, 14 + dib.count)
            XCTAssertEqual(bmp[0], UInt8(ascii: "B"))
            XCTAssertEqual(bmp[1], UInt8(ascii: "M"))
            XCTAssertEqual(B.read32(bmp, 2), UInt32(bmp.count))
            XCTAssertEqual(B.read32(bmp, 6), 0)
            XCTAssertEqual(B.read32(bmp, 10), UInt32(pixels))
            ChannelHex.same(dib, bmp[14...])

            // And back.
            ChannelHex.same(dib, DeviceIndependentBitmap.fromBmp(bmp))
        }
    }

    func testDataThatIsNoBitmapBecomesNoFile() {
        XCTAssertNil(DeviceIndependentBitmap.toBmp([UInt8]()))
        XCTAssertNil(DeviceIndependentBitmap.toBmp([UInt8](repeating: 0, count: 39)))
        XCTAssertNil(DeviceIndependentBitmap.toBmp([UInt8](repeating: 0, count: 100)))                // a header of 0 bytes
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 24, 0, 0, 48)[0..<39]))
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(12, 24, 0, 0, 100)))                      // BITMAPCOREHEADER
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(124, 24, 0, 0, 0)[0..<100]))              // a header longer than the data
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 3, 0, 0, 48)))
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 0, 0, 0, 48)))
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 8, 0, 0, 1023)))                      // a palette that is not all there
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 8, 0, 257, 4096)))                    // more colours than 8 bits have
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 24, 0, UInt32.max, 48)))
        XCTAssertNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 32, 3, 0, 11)))                       // masks that are not all there

        // A bitmap without a single pixel is still a bitmap.
        XCTAssertNotNil(DeviceIndependentBitmap.toBmp(Self.dib(40, 24, 0, 0, 0)))
    }

    func testAFileBecomesABitmapWithoutItsFileHeader() {
        let dib = Self.dib(40, 8, 0, 4, 16 + 32)
        let bmp = DeviceIndependentBitmap.toBmp(dib)!

        // A file that keeps its pixels further back than they have to be: without the file header nothing
        // would say where they are, so the gap is closed.
        var loose = Array(bmp[0..<(14 + 40 + 16)]) + [UInt8](repeating: 0, count: 100) + bmp[(14 + 40 + 16)...]
        loose.replaceSubrange(2..<6, with: B.le32(UInt32(loose.count)))
        loose.replaceSubrange(10..<14, with: B.le32(14 + 40 + 16 + 100))
        ChannelHex.same(dib, DeviceIndependentBitmap.fromBmp(loose))

        // A file that does not say where its pixels are is taken at its word otherwise.
        var silent = bmp
        silent.replaceSubrange(10..<14, with: [0, 0, 0, 0])
        ChannelHex.same(dib, DeviceIndependentBitmap.fromBmp(silent))
    }

    func testAFileThatIsNoBitmapBecomesNoData() {
        let bmp = DeviceIndependentBitmap.toBmp(Self.dib(40, 8, 0, 4, 16 + 32))!

        XCTAssertNil(DeviceIndependentBitmap.fromBmp([UInt8]()))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp(bmp[0..<13]))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp(bmp[0..<53]))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp([UInt8(ascii: "P"), UInt8(ascii: "N")] + bmp[2...]))

        // Pixels that would start inside the palette, and pixels that would start behind the file.
        var inside = bmp
        inside.replaceSubrange(10..<14, with: B.le32(14 + 40 + 15))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp(inside))
        var beyond = bmp
        beyond.replaceSubrange(10..<14, with: B.le32(UInt32(bmp.count) + 1))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp(beyond))
        beyond.replaceSubrange(10..<14, with: B.le32(UInt32.max))
        XCTAssertNil(DeviceIndependentBitmap.fromBmp(beyond))
    }
}
