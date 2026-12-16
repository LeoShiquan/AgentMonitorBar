import Foundation
import ImageIO

// Modern ICNS stores these PNG representations verbatim. Keeping the packing
// local avoids iconutil's dependency on system icon services in build sandboxes.
// Type definitions: https://github.com/fiahfy/icns#supported-icon-types
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else {
    fputs("Usage: pack_icon.swift <iconset> <output.icns>\n", stderr)
    exit(2)
}
let entries: [(String, String, Int)] = [
    ("icp4", "icon_16x16.png", 16), ("ic11", "icon_16x16@2x.png", 32),
    ("icp5", "icon_32x32.png", 32), ("ic12", "icon_32x32@2x.png", 64),
    ("ic07", "icon_128x128.png", 128), ("ic13", "icon_128x128@2x.png", 256),
    ("ic08", "icon_256x256.png", 256), ("ic14", "icon_256x256@2x.png", 512),
    ("ic09", "icon_512x512.png", 512), ("ic10", "icon_512x512@2x.png", 1024),
]
func length(_ size: Int) -> Data {
    var value = UInt32(size).bigEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}
var chunks = Data()
for (type, name, size) in entries {
    let url = URL(fileURLWithPath: arguments[0]).appendingPathComponent(name)
    let png = try Data(contentsOf: url)
    guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let source = CGImageSourceCreateWithData(png as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == size, image.height == size else {
        fputs("Invalid icon representation: \(name)\n", stderr)
        exit(1)
    }
    chunks.append(Data(type.utf8))
    chunks.append(length(png.count + 8))
    chunks.append(png)
}
var icon = Data("icns".utf8)
icon.append(length(chunks.count + 8))
icon.append(chunks)
// Decode every packed representation before writing the artifact.
guard let decoded = CGImageSourceCreateWithData(icon as CFData, nil),
      CGImageSourceGetCount(decoded) == entries.count else {
    fputs("Failed to decode packed ICNS\n", stderr)
    exit(1)
}
for index in entries.indices {
    guard CGImageSourceCreateImageAtIndex(decoded, index, nil) != nil else {
        fputs("Unreadable ICNS representation\n", stderr)
        exit(1)
    }
}
try icon.write(to: URL(fileURLWithPath: arguments[1]), options: .atomic)
