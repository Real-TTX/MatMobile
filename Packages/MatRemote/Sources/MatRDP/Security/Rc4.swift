// Matgate Mat.Remote/Rdp/Security/Rc4.cs.

/// RC4. NTLM seals its messages with it and keeps the cipher running across messages, so this is a stream with
/// a state rather than a one-shot function. .NET never had RC4 and OpenSSL 3 keeps it in the legacy provider (CommonCrypto
/// still has it, deprecated; this keeps the port the same on every system).
///
/// Not safe for use from several threads at once.
public final class Rc4 {
    private var state = [UInt8](repeating: 0, count: 256)
    private var i: UInt8 = 0
    private var j: UInt8 = 0
    private var disposed = false

    public init(key: [UInt8]) throws {
        if key.isEmpty || key.count > 256 {
            throw SecurityUsageError(.argument, "An RC4 key has between 1 and 256 bytes.")
        }

        for n in 0..<256 {
            state[n] = UInt8(n)
        }

        var j: UInt8 = 0
        for n in 0..<256 {
            j = j &+ state[n] &+ key[n % key.count]
            state.swapAt(n, Int(j))
        }
    }

    deinit {
        dispose()
    }

    /// Encrypting and decrypting are the same operation. The output must have room for the input.
    public func process(_ input: ArraySlice<UInt8>, into output: inout ArraySlice<UInt8>) throws {
        try checkNotDisposed()
        if output.count < input.count {
            throw SecurityUsageError(.argument, "The output is shorter than the input.")
        }

        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                run(source.baseAddress, target.baseAddress, source.count)
            }
        }
    }

    /// The same in place: input and output are the same memory.
    public func process(inPlace buffer: inout ArraySlice<UInt8>) throws {
        try checkNotDisposed()
        buffer.withUnsafeMutableBufferPointer { target in
            run(UnsafePointer(target.baseAddress), target.baseAddress, target.count)
        }
    }

    public func process(inPlace buffer: inout [UInt8]) throws {
        try checkNotDisposed()
        buffer.withUnsafeMutableBufferPointer { target in
            run(UnsafePointer(target.baseAddress), target.baseAddress, target.count)
        }
    }

    public func process(_ input: [UInt8]) throws -> [UInt8] {
        var output = input
        try process(inPlace: &output)
        return output
    }

    public func dispose() {
        // The state is as good as the key.
        SecurityPrimitives.zeroMemory(&state)
        i = 0
        j = 0
        disposed = true
    }

    private func checkNotDisposed() throws {
        // A cleared state would hand the input back unencrypted, so this must not pass silently.
        if disposed {
            throw SecurityUsageError(.disposed, "The RC4 cipher has been disposed.")
        }
    }

    private func run(_ input: UnsafePointer<UInt8>?, _ output: UnsafeMutablePointer<UInt8>?, _ count: Int) {
        guard count > 0, let input, let output else { return }
        state.withUnsafeMutableBufferPointer { s in
            var i = self.i
            var j = self.j
            for n in 0..<count {
                i = i &+ 1
                j = j &+ s[Int(i)]
                s.swapAt(Int(i), Int(j))
                output[n] = input[n] ^ s[Int(s[Int(i)] &+ s[Int(j)])]
            }
            self.i = i
            self.j = j
        }
    }
}
