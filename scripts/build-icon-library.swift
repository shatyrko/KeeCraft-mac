#!/usr/bin/env swift
// Builds KeeForgeMac/IconLibrary from checkouts of the two icon sets:
//   swift scripts/build-icon-library.swift <@fluentui/svg-icons>/icons <dashboard-icons> KeeForgeMac/IconLibrary
// Needs `cwebp`. Everything is redrawn at 128 pixels, so no metadata of the
// originals is kept. The sources and versions are in KeeForgeMac/IconLibrary/README.md.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fatalError("usage: build-icon-library.swift <fluent icons> <dashboard-icons> <output>") }
let fluent = URL(fileURLWithPath: arguments[1])
let dashboard = URL(fileURLWithPath: arguments[2])
let output = URL(fileURLWithPath: arguments[3])
let files = FileManager.default
let edge = 128

struct Icon: Codable {
    let file: String
    let name: String
    let terms: [String]
}

/// Other words people look for.
let synonyms: [String: [String]] = [
    "animal_paw_print": ["pet", "dog", "cat"], "paw": ["pet", "dog", "cat"], "beach": ["travel", "holiday", "vacation"],
    "bot": ["ai", "robot"], "briefcase": ["work", "job"], "building": ["office", "company"],
    "building_government": ["bank", "state", "tax"], "building_home": ["house", "rent"], "building_store": ["shop", "shopping"],
    "camera": ["photo"], "certificate": ["license", "diploma"], "coin_multiple": ["money", "finance", "coins"],
    "contact_card": ["identity", "passport", "id"], "database": ["server"], "food": ["restaurant", "delivery"],
    "form": ["document"], "game_chat": ["gaming", "play"], "gauge": ["speed"], "gift_card": ["voucher", "credit card"],
    "globe": ["website", "internet", "world"], "headphones": ["music", "audio"], "heart": ["health"], "home": ["house"],
    "image": ["photo", "picture"], "laptop": ["computer"], "library": ["books"], "lock_closed": ["password", "secure"],
    "mail": ["email"], "mic": ["microphone"], "molecule": ["science"], "news": ["newspaper"], "patient": ["doctor", "health"],
    "person_key": ["passkey", "login"], "phone": ["mobile"], "planet": ["space"], "puzzle_piece": ["plugin", "extension"],
    "receipt": ["invoice", "bill"], "savings": ["bank", "money", "piggy bank"], "shield": ["security"], "sport": ["ball", "football"],
    "toolbox": ["tools"], "vault": ["safe", "bank"], "video": ["film", "movie"], "wifi": ["wireless", "network"], "wrench": ["tool"],
]

@Sendable func pixels(_ draw: (CGContext) -> Void) -> CGContext {
    let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    draw(context)
    return context
}

@Sendable func fitted(_ size: CGSize, into side: CGFloat) -> CGRect {
    let scale = side / max(size.width, size.height)
    let width = size.width * scale, height = size.height * scale
    return CGRect(x: (CGFloat(edge) - width) / 2, y: (CGFloat(edge) - height) / 2, width: width, height: height)
}

/// The share of the opaque pixels that are nearly black, and nearly white.
@Sendable func extremes(_ context: CGContext) -> (dark: Double, light: Double) {
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    var opaque = 0.0, dark = 0.0, light = 0.0
    for index in stride(from: 0, to: edge * edge * 4, by: 4) where bytes[index + 3] > 40 {
        let alpha = Double(bytes[index + 3])
        let luminance = (0.2126 * Double(bytes[index]) + 0.7152 * Double(bytes[index + 1]) + 0.0722 * Double(bytes[index + 2])) / alpha
        opaque += 1
        if luminance < 0.24 { dark += 1 } else if luminance > 0.8 { light += 1 }
    }
    return opaque == 0 ? (0, 0) : (dark / opaque, light / opaque)
}

/// How much of the picture's edge is filled: a logo with its own tile needs no other.
@Sendable func isTile(_ context: CGContext) -> Bool {
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    let opaque = stride(from: 3, to: edge * edge * 4, by: 4).reduce(0) { $0 + (bytes[$1] > 200 ? 1 : 0) }
    return Double(opaque) / Double(edge * edge) > 0.72
}

@Sendable func write(_ context: CGContext, to url: URL, quality: String) throws {
    let png = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? files.removeItem(at: png) }
    try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: png)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["cwebp", "-quiet", "-q", quality, "-alpha_q", "90", "-m", "6", png.path, "-o", url.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("cwebp failed for \(url.lastPathComponent)") }
}

for folder in ["general", "logos"] {
    try? files.removeItem(at: output.appendingPathComponent(folder))
    try files.createDirectory(at: output.appendingPathComponent(folder), withIntermediateDirectories: true)
}

// Fluent: the largest drawing of each color icon.
var largest: [String: (size: Int, file: String)] = [:]
for file in try files.contentsOfDirectory(atPath: fluent.path) {
    guard let match = file.wholeMatch(of: #/(.+)_(\d+)_color\.svg/#), let size = Int(match.2) else { continue }
    let name = String(match.1)
    if size > largest[name]?.size ?? 0 { largest[name] = (size, file) }
}
var general: [Icon] = []
for (name, source) in largest.sorted(by: { $0.key < $1.key }) {
    guard let image = NSImage(contentsOf: fluent.appendingPathComponent(source.file)) else { fatalError(source.file) }
    let context = pixels { context in
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: fitted(image.size, into: CGFloat(edge)))
        NSGraphicsContext.current = nil
    }
    let file = name.replacingOccurrences(of: "_", with: "-")
    try write(context, to: output.appendingPathComponent("general/\(file).webp"), quality: "85")
    general.append(Icon(file: file, name: name.replacingOccurrences(of: "_", with: " ").capitalized, terms: synonyms[name] ?? []))
}

// Dashboard Icons: each logo once, without its variants for light and dark pages.
let metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: dashboard.appendingPathComponent("metadata.json"))) as! [String: [String: Any]]
let names = metadata.keys.sorted()
let lock = NSLock()
nonisolated(unsafe) var found: [String: Icon] = [:]
nonisolated(unsafe) let entries = metadata
@Sendable func pack(_ name: String) throws {
    let details = entries[name]!
    let url = dashboard.appendingPathComponent("webp/\(name).webp")
    guard name.wholeMatch(of: #/[a-z0-9.+_-]+/#) != nil,
          let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        print("skipped \(name)")
        return
    }
    let size = CGSize(width: image.width, height: image.height)
    var context = pixels { $0.draw(image, in: fitted(size, into: CGFloat(edge))) }
    let (dark, light) = extremes(context)
    // Black on a dark window, or white on a light one, would not show.
    if isTile(context) == false, max(dark, light) > 0.55 {
        context = pixels { context in
            let tile = CGRect(x: 0, y: 0, width: edge, height: edge)
            context.addPath(CGPath(roundedRect: tile, cornerWidth: 28, cornerHeight: 28, transform: nil))
            context.setFillColor(dark > light ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : CGColor(srgbRed: 0.17, green: 0.18, blue: 0.21, alpha: 1))
            context.fillPath()
            context.draw(image, in: fitted(size, into: CGFloat(edge) * 0.72))
        }
    }
    try write(context, to: output.appendingPathComponent("logos/\(name).webp"), quality: "80")
    let aliases = (details["aliases"] as? [String] ?? []) + (details["categories"] as? [String] ?? []).map { $0.replacingOccurrences(of: "-", with: " ") }
    let icon = Icon(file: name, name: name.replacingOccurrences(of: "-", with: " ").capitalized, terms: aliases)
    lock.withLock { found[name] = icon }
}
DispatchQueue.concurrentPerform(iterations: names.count) { index in
    do { try autoreleasepool { try pack(names[index]) } } catch { fatalError("\(names[index]): \(error)") }
}
let logos = names.compactMap { found[$0] }

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
try encoder.encode(["general": general, "logos": logos]).write(to: output.appendingPathComponent("index.json"))
print("\(general.count) general icons, \(logos.count) logos")
