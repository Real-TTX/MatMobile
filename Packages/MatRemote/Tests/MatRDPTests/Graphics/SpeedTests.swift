import Foundation
import XCTest
@testable import MatRDP

// Matgate tests/unit/Graphics.Tests/SpeedTests.cs.
//
// Measures how fast the decoders are, in megapixels per second. Does nothing in a normal run; to measure (release, the way
// the app is built):
//
//   MATGATE_GRAPHICS_BENCHMARK=1 MAC_PKG_DIR=Development/MatRemote-<lane> scripts/mac-package.sh MatRemote test -c release \
//     -Xswiftc -enable-testing --filter MatRDPTests.SpeedTests
//
// The streams are the ones FreeRDP's encoders made of the test pictures (TestData), in the two sizes a server typically
// sends: a 64 x 64 tile and a strip of 1920 x 8.
final class SpeedTests: XCTestCase {
    private static let pictures = ["flat", "gradient", "text", "lines", "speckle", "dither", "mix", "noise"]

    func testSpeed() throws {
        guard ProcessInfo.processInfo.environment["MATGATE_GRAPHICS_BENCHMARK"] == "1" else {
            throw XCTSkip("MATGATE_GRAPHICS_BENCHMARK not set")
        }

        for (prefix, title) in [
            ("rle16/encoder", "Interleaved RLE, 16 bits"),
            ("rle24/encoder", "Interleaved RLE, 24 bits"),
            ("rle15/encoder", "Interleaved RLE, 15 bits"),
            ("planar/encoder/rle", "RDP 6.0 planar, RLE, no alpha (what Windows sends at 32 bits)"),
            ("planar/encoder/rle+alpha", "RDP 6.0 planar, RLE, with alpha plane"),
            ("planar/encoder/raw", "RDP 6.0 planar, raw planes"),
            ("planar/generated/cll1+cs+rle", "RDP 6.0 planar, AYCoCg with subsampled chroma, RLE"),
            ("planar/generated/cll3+rle+alpha", "RDP 6.0 planar, AYCoCg, RLE, with alpha plane"),
            ("raw32/padded", "uncompressed, 32 bits"),
            ("raw16/padded", "uncompressed, 16 bits"),
        ] {
            speed(prefix, title)
        }
    }

    private func speed(_ prefix: String, _ title: String) {
        print(title)
        var pixels = 0.0
        var seconds = 0.0
        for picture in SpeedTests.pictures {
            var line = "  " + picture.padding(toLength: 9, withPad: " ", startingAt: 0)
            for size in ["64x64", "1920x8"] {
                // A strip the RLE encoder split in two is two vectors. What FreeRDP's planar encoder wrote is the picture
                // only sometimes (see Matgate's harness/vectors.c); where it is not, the stream of the harness's own encoder
                // is the one to measure.
                var vectors = Vectors.bitmaps.filter { $0.name.hasPrefix(prefix + "/" + picture + "/" + size) }
                if prefix.hasPrefix("planar/encoder/") {
                    let format = "cll0" + (prefix.contains("rle") ? "+rle" : "") + (prefix.contains("alpha") ? "+alpha" : "")
                    let generated = Vectors.bitmaps.filter { $0.name == "planar/generated/\(format)/\(picture)/\(size)" }
                    if !generated.isEmpty {
                        vectors = generated
                    }
                }

                if vectors.isEmpty {
                    line += "  \(size): -"
                    continue
                }

                let (megapixels, elapsed) = measure(vectors)
                pixels += megapixels
                seconds += elapsed
                line += "  \(size): \(Int(megapixels / elapsed)) MP/s"
            }

            print(line)
        }

        print("  all pictures: \(Int(pixels / seconds)) MP/s")
    }

    /// Megapixels decoded and the seconds that took.
    private func measure(_ vectors: [TestVector]) -> (megapixels: Double, seconds: Double) {
        let framebuffer = TestFramebuffer(vectors.map(\.width).max()!, vectors.map(\.height).reduce(0, +))
        let megapixels = vectors.map { Double($0.width * $0.height) }.reduce(0, +) / 1e6

        // Warm up.
        for _ in 0..<300 {
            decode(framebuffer, vectors)
        }

        // The best of several short runs: the machine has other work.
        var best = Double.greatestFiniteMagnitude
        let rounds = max(20, Int(8.0 / megapixels))
        for _ in 0..<7 {
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<rounds {
                decode(framebuffer, vectors)
            }

            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
        }

        return (megapixels * Double(rounds), best)
    }

    private func decode(_ framebuffer: TestFramebuffer, _ vectors: [TestVector]) {
        var top = 0
        for vector in vectors {
            if !framebuffer.decode(vector, 0, top, vector.width, vector.height) {
                XCTFail(vector.name)
            }

            top += vector.height
        }
    }
}
