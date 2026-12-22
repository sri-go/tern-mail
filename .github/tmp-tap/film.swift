import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
// Every frame of the film that differs from the one before, small, in sheets of 24.
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out); reader.startReading()
let w = 200, h = 434, rgb = CGColorSpaceCreateDeviceRGB()
let ci = CIContext()
var last: [UInt8] = [], kept: [(Double, CGImage)] = []
while let s = out.copyNextSampleBuffer() {
    guard let px = CMSampleBufferGetImageBuffer(s) else { continue }
    let im = CIImage(cvPixelBuffer: px); guard let cg = ci.createCGImage(im, from: im.extent) else { continue }
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .medium; c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    var diff = 0; if !last.isEmpty { for i in stride(from: 0, to: data.count, by: 4) where abs(Int(data[i]) - Int(last[i])) > 24 { diff += 1 } } else { diff = 9999 }
    if diff > 60 { last = data; kept.append((CMSampleBufferGetPresentationTimeStamp(s).seconds, c.makeImage()!)) }
}
print("TAP \(CommandLine.arguments[2]) kept \(kept.count): " + kept.map { String(format: "%.2f", $0.0) }.joined(separator: " "))
for (n, start) in stride(from: 0, to: min(kept.count, 72), by: 24).enumerated() {
    let part = kept[start..<min(start + 24, kept.count)]
    let c = CGContext(data: nil, width: 8 * (w + 6), height: 3 * (h + 6), bitsPerComponent: 8, bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (i, f) in part.enumerated() { c.draw(f.1, in: CGRect(x: (i % 8) * (w + 6), y: (2 - i / 8) * (h + 6), width: w, height: h)) }
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "shots/\(CommandLine.arguments[2])-\(n).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}
