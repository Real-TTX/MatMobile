import Foundation

/// A `multipart/form-data` body written into a file – a background upload of URLSession sends only files – with the text fields first and one file after them.
public struct MultipartBody: Sendable {
    public let boundary: String

    public init(boundary: String = "MatKit-" + UUID().uuidString) {
        self.boundary = boundary
    }

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    /// Writes the fields and the file (copied in pieces, never whole in memory) into `output`; answers the length of the body.
    @discardableResult
    public func write(fields: [(name: String, value: String)], fileField: String, fileName: String, mimeType: String, file: URL, to output: URL) throws -> Int64 {
        let writer = try Writer(self, output: output, fields: fields, fileField: fileField, fileName: fileName, mimeType: mimeType)
        do {
            let source = try FileHandle(forReadingFrom: file)
            defer { try? source.close() }
            while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty {
                try writer.append(chunk)
            }

            return try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
    }

    /// Writes a body whose file comes in pieces (the data of a photo the system hands over bit by bit): the head at once, `append` for every piece,
    /// `finish` for the end. Not for several threads at once.
    public final class Writer: @unchecked Sendable {
        private let handle: FileHandle
        private let boundary: String
        private let output: URL
        private var closed = false

        public init(_ body: MultipartBody, output: URL, fields: [(name: String, value: String)], fileField: String, fileName: String, mimeType: String) throws {
            boundary = body.boundary
            self.output = output
            FileManager.default.createFile(atPath: output.path, contents: nil)
            handle = try FileHandle(forWritingTo: output)

            var head = ""
            for field in fields {
                head += "--\(boundary)\r\n"
                head += "Content-Disposition: form-data; name=\"\(MultipartBody.quoted(field.name))\"\r\n\r\n"
                head += "\(field.value)\r\n"
            }

            head += "--\(boundary)\r\n"
            head += "Content-Disposition: form-data; name=\"\(MultipartBody.quoted(fileField))\"; filename=\"\(MultipartBody.asciiName(fileName))\"; "
            head += "filename*=UTF-8''\(MultipartBody.percentEncoded(fileName))\r\n"
            head += "Content-Type: \(mimeType)\r\n\r\n"
            do {
                try handle.write(contentsOf: Data(head.utf8))
            } catch {
                cancel()
                throw error
            }
        }

        public func append(_ data: Data) throws {
            try handle.write(contentsOf: data)
        }

        /// The content of a file as the file part, read a piece at a time (4 MB, each piece released at once: a video of gigabytes never fills
        /// the memory); answers the number of bytes.
        @discardableResult
        public func append(contentsOf file: URL) throws -> Int64 {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var total: Int64 = 0
            while true {
                let done: Bool = try autoreleasepool {
                    guard let piece = try input.read(upToCount: 4 * 1024 * 1024), !piece.isEmpty else {
                        return true
                    }

                    try handle.write(contentsOf: piece)
                    total += Int64(piece.count)
                    return false
                }

                if done {
                    return total
                }
            }
        }

        /// Writes the end; answers the length of the body.
        @discardableResult
        public func finish() throws -> Int64 {
            try handle.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            let length = Int64(try handle.offset())
            try handle.close()
            closed = true
            return length
        }

        /// Stops and removes what was written.
        public func cancel() {
            if !closed {
                try? handle.close()
                closed = true
            }

            try? FileManager.default.removeItem(at: output)
        }
    }

    /// A name inside quotes: no quote, no backslash, no line break.
    static func quoted(_ text: String) -> String {
        String(text.map { $0 == "\"" || $0 == "\\" || $0.isNewline ? "_" : $0 })
    }

    /// The name for servers that read only `filename`: ASCII, what is not becomes `_`.
    static func asciiName(_ text: String) -> String {
        String(text.unicodeScalars.map { $0.isASCII && $0.value >= 32 && $0 != "\"" && $0 != "\\" ? Character($0) : "_" })
    }

    /// RFC 5987: the name in UTF-8, everything but the unreserved characters percent-encoded.
    static func percentEncoded(_ text: String) -> String {
        // ASCII only: CharacterSet.alphanumerics would let ü and ß through
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? asciiName(text)
    }
}
