import CallCore
import CoreMedia
import Foundation
import VideoToolbox

/// Hardware H.264 encoder tuned for low latency: real-time, no frame reordering, a keyframe at
/// least every 2 s, and on demand when a phone (re)connects.
final class VideoEncoder {
    private var session: VTCompressionSession?
    private var width: Int32 = 0
    private var height: Int32 = 0
    private var forceKeyframe = true
    private var lastImage: CVImageBuffer?
    private var lastTime = CMTime.invalid
    /// Capture calls encode() on its own queue while the server calls stop(); this keeps them apart.
    private let lock = NSLock()
    var onPacket: ((VideoPacket) -> Void)?

    private var bitRate = 2_500_000

    func setRate(_ rate: Int) {
        lock.withLock {
            guard bitRate != rate else { return }
            bitRate = rate
            if let session {
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: rate as CFNumber)
            }
        }
    }

    func requestKeyframe() { lock.withLock { forceKeyframe = true } }

    /// Sends the latest picture again as a keyframe. Needed after dropping video, because a screen that
    /// isn't changing produces no new frames.
    func resendLastImage() {
        lock.withLock {
            forceKeyframe = true
            if let lastImage { encodeLocked(lastImage, time: CMClockGetTime(CMClockGetHostTimeClock())) }
        }
    }

    func encode(_ imageBuffer: CVImageBuffer, time: CMTime) {
        lock.withLock { encodeLocked(imageBuffer, time: time) }
    }

    private func encodeLocked(_ imageBuffer: CVImageBuffer, time requestedTime: CMTime) {
        // Times must rise, and a resent picture can be newer than a frame already on its way.
        let time = lastTime.isValid ? max(requestedTime, lastTime + CMTime(value: 1, timescale: 1000)) : requestedTime
        lastTime = time
        lastImage = imageBuffer
        let w = Int32(CVPixelBufferGetWidth(imageBuffer))
        let h = Int32(CVPixelBufferGetHeight(imageBuffer))
        if session == nil || w != width || h != height {
            makeSession(width: w, height: h)
        }
        guard let session else { return }
        var properties: CFDictionary?
        if forceKeyframe {
            properties = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            forceKeyframe = false
        }
        VTCompressionSessionEncodeFrame(session, imageBuffer: imageBuffer, presentationTimeStamp: time,
                                        duration: .invalid, frameProperties: properties,
                                        infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let packet = Self.packet(from: sampleBuffer) else { return }
            self?.onPacket?(packet)
        }
    }

    func stop() {
        lock.withLock {
            invalidate()
            lastImage = nil
            lastTime = .invalid
        }
    }

    private func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }

    private func makeSession(width: Int32, height: Int32) {
        invalidate()
        self.width = width
        self.height = height
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: width, height: height,
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: kCFBooleanTrue as Any,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: kCFBooleanFalse as Any,
            kVTCompressionPropertyKey_AverageBitRate: bitRate,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
        ]
        for (key, value) in settings {
            VTSessionSetProperty(created, key: key, value: value as CFTypeRef)
        }
        VTCompressionSessionPrepareToEncodeFrames(created)
        session = created
        forceKeyframe = true
    }

    private static func packet(from sampleBuffer: CMSampleBuffer) -> VideoPacket? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]], let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKeyframe = !notSync
        }
        var sets: [Data] = []
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
                                                               parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                               parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index,
                                                                      parameterSetPointerOut: &pointer,
                                                                      parameterSetSizeOut: &size,
                                                                      parameterSetCountOut: nil,
                                                                      nalUnitHeaderLengthOut: nil) == noErr,
                   let pointer {
                    sets.append(Data(bytes: pointer, count: size))
                }
            }
        }
        let length = CMBlockBufferGetDataLength(dataBuffer)
        var avcc = Data(count: length)
        let status = avcc.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return nil }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let micros = time.isValid ? UInt64(max(0, time.seconds * 1_000_000)) : 0
        return VideoPacket(isKeyframe: isKeyframe, presentationMicros: micros, parameterSets: sets, avccData: avcc)
    }
}
