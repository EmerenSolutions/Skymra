import Foundation
import ImageIO

let original = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let pngcrush = URL(fileURLWithPath: CommandLine.arguments[3])

func compress(_ png: Data, offset: Int) throws -> Data {
    let input = original.deletingLastPathComponent().appendingPathComponent("source-\(offset).png")
    let output = original.deletingLastPathComponent().appendingPathComponent("compressed-\(offset).png")
    try png.write(to: input)
    defer {
        try? FileManager.default.removeItem(at: input)
        try? FileManager.default.removeItem(at: output)
    }
    let process = Process()
    process.executableURL = pngcrush
    // The Sub filter (method 8) handles the icon's smooth gradients well
    // and avoids trying several compression methods on every build.
    process.arguments = ["-q", "-m", "8", input.path, output.path]
    try process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "pngcrush failed")
    let optimized = try Data(contentsOf: output)
    return optimized.count < png.count ? optimized : png
}

// Both the ICNS container and each element have a four-byte type followed
// by a big-endian size including the eight-byte header.
func element(_ type: Data, _ payload: Data) -> Data {
    let size = UInt32(8 + payload.count).bigEndian
    return type + withUnsafeBytes(of: size) { Data($0) } + payload
}

let source = try Data(contentsOf: original)
precondition(source.starts(with: "icns".utf8))
var body = Data()
var offset = 8
while offset < source.count {
    precondition(offset + 8 <= source.count)
    let size = source.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).bigEndian) }
    precondition(size >= 8 && offset + size <= source.count)
    let payload = source[(offset + 8)..<(offset + size)]
    if payload.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
        body += element(source[offset..<(offset + 4)], try compress(payload, offset: offset))
    } else {
        body += source[offset..<(offset + size)]
    }
    offset += size
}
let result = element(source.prefix(4), body)

func pixels(_ image: CGImage) -> Data {
    let width = image.width, height = image.height
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return Data(bytes: context.data!, count: width * height * 4)
}

let before = CGImageSourceCreateWithData(source as CFData, nil)!
let after = CGImageSourceCreateWithData(result as CFData, nil)!
precondition(CGImageSourceGetCount(before) == 10 && CGImageSourceGetCount(after) == 10)
for index in 0..<CGImageSourceGetCount(before) {
    let a = CGImageSourceCreateImageAtIndex(before, index, nil)!
    let b = CGImageSourceCreateImageAtIndex(after, index, nil)!
    precondition(a.width == b.width && a.height == b.height && pixels(a) == pixels(b), "Icon changed")
}
try result.write(to: destination, options: .atomic)
