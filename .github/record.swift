import AVFoundation
import ScreenCaptureKit
// record.swift <dir>: records the screen at 60 frames a second until a file called stop is there.
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    let writer: AVAssetWriter, input: AVAssetWriterInput
    var started = false, count = 0, dropped = 0
    init(w: Int, h: Int) throws {
        writer = try AVAssetWriter(url: dir.appending(path: "rec.mov"), fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000]])
        input.expectsMediaDataInRealTime = true; super.init(); writer.add(input); writer.startWriting()
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(b)
        if !started {
            started = true; writer.startSession(atSourceTime: t)
            let began = Date.now.timeIntervalSince1970 - (CMClockGetTime(CMClockGetHostTimeClock()).seconds - t.seconds)
            try! String(began).write(to: dir.appending(path: "began"), atomically: true, encoding: .utf8)
        }
        if input.isReadyForMoreMediaData { input.append(b); count += 1 } else { dropped += 1 }
    }
}
let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
let display = content.displays[0], config = SCStreamConfiguration()
config.width = display.width; config.height = display.height
config.minimumFrameInterval = CMTime(value: 1, timescale: 60); config.queueDepth = 8; config.showsCursor = false
let recorder = try Recorder(w: display.width, h: display.height)
let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
try await stream.startCapture()
try await Task.sleep(for: .seconds(1))
FileManager.default.createFile(atPath: dir.appending(path: "go").path, contents: nil)
while !FileManager.default.fileExists(atPath: dir.appending(path: "stop").path) { try await Task.sleep(for: .milliseconds(200)) }
try await stream.stopCapture()
recorder.input.markAsFinished(); await recorder.writer.finishWriting()
print("recorded \(recorder.count) frames, dropped \(recorder.dropped), \(display.width)x\(display.height)")
