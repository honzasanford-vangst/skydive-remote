import AVFoundation
import CallCore
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Captures the main display and the Mac's system audio (Skydive's voice) with ScreenCaptureKit.
/// This process's own audio is excluded, so the phone's voice that we play into Phone Mic is
/// never sent back to the phone. Needs Screen & System Audio Recording permission, which the user
/// grants; we don't request or change it.
final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    static let maxWidth = 1440

    private let lock = NSLock()
    private var lockedStream: SCStream?
    /// Set by the server's tasks and read on ScreenCaptureKit's own thread.
    private var stream: SCStream? {
        get { lock.withLock { lockedStream } }
        set { lock.withLock { lockedStream = newValue } }
    }
    private let queue = DispatchQueue(label: "capture")
    private let audioOut = CallAudioConverter()
    var onVideo: ((CVImageBuffer, CMTime) -> Void)?
    var onAudio: (([Int16]) -> Void)?
    var onStopped: ((Error?) -> Void)?

    static let displayKey = "displayID"
    static let appOnlyKey = "skydiveOnly"

    func start(displayID: UInt32, appOnly: Bool, replacing: pid_t?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = displayID == 0 ? CGMainDisplayID() : displayID
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        let filter: SCContentFilter
        if appOnly {
            // Never fall back to the desktop while Skydive launches.
            var apps = content.applications
            for attempt in 0..<52 {
                // The launcher gives an existing instance five seconds to quit.
                if apps.contains(where: { $0.bundleIdentifier == SkydiveKeys.skydiveBundleID
                    && ($0.processID != replacing || attempt >= 20) }) { break }
                try await Task.sleep(for: .milliseconds(300))
                apps = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).applications
            }
            guard let app = apps.first(where: { $0.bundleIdentifier == SkydiveKeys.skydiveBundleID }) else {
                throw CaptureError.noSkydive
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let config = SCStreamConfiguration()
        let scale = min(1.0, Double(Self.maxWidth) / Double(display.width))
        config.width = Int(Double(display.width) * scale) & ~1
        config.height = Int(Double(display.height) * scale) & ~1
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 5
        config.showsCursor = !appOnly
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(CallAudio.sampleRate)
        config.channelCount = 1

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try Task.checkCancellation()
        self.stream = stream // before starting, so a stream that dies at once is noticed
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw error
        }
    }

    func stop() async {
        let previous = stream
        stream = nil
        try? await previous?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard stream === self.stream, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard Self.isCompleteFrame(sampleBuffer), let image = sampleBuffer.imageBuffer else { return }
            onVideo?(image, sampleBuffer.presentationTimeStamp)
        case .audio:
            let samples = audioOut.convert(sampleBuffer)
            if !samples.isEmpty { onAudio?(samples) }
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Ignore a late error from a previous call's stream, so it can't end the current call.
        guard stream === self.stream else { return }
        onStopped?(error)
    }

    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}

enum CaptureError: Error {
    case noDisplay, noSkydive
}

/// Converts captured audio (whatever format ScreenCaptureKit delivers) to call audio:
/// 24 kHz mono Int16.
final class CallAudioConverter {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CallAudio.sampleRate,
                                       channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    func convert(_ sampleBuffer: CMSampleBuffer) -> [Int16] {
        guard let description = sampleBuffer.formatDescription else { return [] }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        if format != sourceFormat {
            sourceFormat = format
            converter = AVAudioConverter(from: format, to: target)
        }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let converter, frames > 0,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return [] }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                           into: input.mutableAudioBufferList) == noErr else { return [] }
        let ratio = target.sampleRate / format.sampleRate
        let capacity = AVAudioFrameCount(Double(frames) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
    }
}
