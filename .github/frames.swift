import AVFoundation
import AppKit
import CoreImage
// frames.swift <video> <dir> <video's start time>: how long the pane was empty after each step.
let a = CommandLine.arguments, dir = URL(fileURLWithPath: a[2])
func read(_ n: String) -> String { try! String(contentsOf: dir.appending(path: n), encoding: .utf8) }
let r = read("ready").split(separator: " ").map { Double($0)! }
let steps = read("steps").split(separator: "\n").map { $0.split(separator: " ") }
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let track = try await asset.loadTracks(withMediaType: .video)[0]
let reader = try AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out); reader.startReading()
struct F { let t: Double; let color: Double; let hue: Double }
var frames: [F] = [], images: [Int: CGImage] = [:]
let ctx = CIContext()
while let b = out.copyNextSampleBuffer(), let p = CMSampleBufferGetImageBuffer(b) {
    CVPixelBufferLockBaseAddress(p, .readOnly)
    let w = CVPixelBufferGetWidth(p), h = CVPixelBufferGetHeight(p), row = CVPixelBufferGetBytesPerRow(p), base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self)
    var n = 0, c = 0, hues: [Double] = []
    // The lower part of the pane, where only the email itself shows.
    for y in stride(from: Int(Double(h) * (r[1] + r[3] * 0.45)), to: Int(Double(h) * (r[1] + r[3] * 0.95)), by: 12) {
        for x in stride(from: Int(Double(w) * (r[0] + 0.02)), to: Int(Double(w) * (r[0] + r[2] - 0.02)), by: 12) {
            let i = y * row + x * 4, B = Int(base[i]), G = Int(base[i + 1]), R = Int(base[i + 2]); n += 1
            if max(R, G, B) - min(R, G, B) > 40 { c += 1; hues.append(NSColor(red: Double(R) / 255, green: Double(G) / 255, blue: Double(B) / 255, alpha: 1).hueComponent * 360) }
        }
    }
    CVPixelBufferUnlockBaseAddress(p, .readOnly)
    frames.append(F(t: CMSampleBufferGetPresentationTimeStamp(b).seconds, color: Double(c) / Double(max(n, 1)), hue: hues.sorted().isEmpty ? -1 : hues.sorted()[hues.count / 2]))
    if images.count < 4000 { images[frames.count - 1] = ctx.createCGImage(CIImage(cvPixelBuffer: p).transformed(by: .init(scaleX: 0.25, y: 0.25)), from: CGRect(x: 0, y: 0, width: w / 4, height: h / 4)) }
}
// The recording's own clock: its first change after the start is matched to the first step below.
let offset = Double(a[3])!
let end = Double(steps.last![1])! - offset
var odd: [Int] = []
var by: [String: [Double]] = [:], took: [String: [Double]] = [:]
for (k, s) in steps.dropLast().enumerated() {
    let from = Double(s[1])! - offset, to = Double(steps[k + 1][1])! - offset
    var empty = 0.0, last = 0.0
    for (i, f) in frames.enumerated() where f.t >= from && f.t < to {
        let next = min(i + 1 < frames.count ? frames[i + 1].t : end, to)
        if f.color < 0.3 { empty += next - f.t }
        if i > 0, abs(f.hue - frames[i - 1].hue) > 3 || (f.color < 0.3) != (frames[i - 1].color < 0.3) { last = f.t - from }
    }
    if empty > 0 { let b = frames.filter { $0.t >= from && $0.t < to }; print("EMPTY \(a[4]) step \(k) \(s[0]) \(s[2]): " + b.map { "\(Int(($0.t - from) * 1000))ms c\(Int($0.color * 100)) h\(Int($0.hue))" }.joined(separator: ", ")); odd.append(k) }
    by[String(s[0]), default: []].append(empty * 1000); took[String(s[0]), default: []].append(last * 1000)
}
let whole = frames.filter { $0.t > Double(steps[0][1])! - offset && $0.t < end }
print("RESULT frames \(frames.count), \(whole.count) while stepping; scroll at the end \(steps.last![2])")
for p in ["new", "again", "scrolled", "fast"] {
    let e = by[p]!, t = took[p]!.sorted()
    print("RESULT \(a[4]) | \(p) | steps with an empty pane \(e.filter { $0 > 0 }.count) of \(e.count) | empty median \(Int(e.sorted()[e.count / 2])) ms, longest \(Int(e.max()!)) ms | last change after a step, median \(Int(t[t.count / 2])) ms")
}
// The frames around one step of each kind, side by side.
for (p, k) in odd.prefix(3).enumerated().map({ ("new\($0.offset)", $0.element) }) {
    let at = Double(steps[k][1])! - offset
    let some = frames.indices.filter { frames[$0].t >= at - 0.03 && frames[$0].t < at + 0.62 }.prefix(12).compactMap { i in images[i].map { (frames[i].t - at, $0) } }
    guard let one = some.first?.1 else { continue }
    let sheet = NSImage(size: NSSize(width: one.width * 4, height: (one.height + 14) * ((some.count + 3) / 4)))
    sheet.lockFocus(); NSColor.black.setFill(); NSRect(origin: .zero, size: sheet.size).fill()
    for (i, (t, img)) in some.enumerated() {
        let y = Int(sheet.size.height) - (i / 4 + 1) * (one.height + 14)
        NSImage(cgImage: img, size: .zero).draw(in: NSRect(x: i % 4 * one.width, y: y, width: one.width, height: one.height))
        ("\(Int(t * 1000)) ms" as NSString).draw(at: NSPoint(x: i % 4 * one.width + 4, y: y + one.height), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11)])
    }
    sheet.unlockFocus()
    try NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .jpeg, properties: [.compressionFactor: 0.6])!.write(to: dir.appending(path: "\(p).jpg"))
}
