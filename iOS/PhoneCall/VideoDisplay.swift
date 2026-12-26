import AVFoundation
import CallCore
import CoreMedia

/// Turns H.264 packets from the Mac into sample buffers for AVSampleBufferDisplayLayer.
/// The format is rebuilt from the SPS/PPS carried on every keyframe; frames before the first
/// keyframe are skipped.
@MainActor
final class AVSampleBufferDisplayLayerBox {
    let layer = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?

    init() {
        layer.videoGravity = .resizeAspect
    }

    func enqueue(_ packet: VideoPacket) {
        if packet.isKeyframe, packet.parameterSets.count >= 2 {
            format = Self.makeFormat(packet.parameterSets) ?? format
        }
        guard let format, let sample = Self.makeSample(packet, format: format) else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    func flush() {
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        format = nil
    }

    private static func makeFormat(_ sets: [Data]) -> CMVideoFormatDescription? {
        let pointers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }
        let constPointers = pointers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: nil, parameterSetCount: sets.count, parameterSetPointers: constPointers,
            parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        return status == noErr ? format : nil
    }

    private static func makeSample(_ packet: VideoPacket, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = packet.avccData.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: length, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = packet.avccData.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: length)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var sizes = [length]
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &sizes,
                                        sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Show each frame as soon as it arrives: live view, not smooth playback.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

import SwiftUI

struct VideoView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayerBox
    let tap: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView(layer.layer, tap: tap) }
    func updateUIView(_ view: ZoomView, context: Context) { view.tap = tap }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let canvas = UIView()
        let video: CALayer
        var tap: () -> Void
        private var previous = CGSize.zero

        init(_ video: CALayer, tap: @escaping () -> Void) {
            self.video = video
            self.tap = tap
            super.init(frame: .zero)
            contentInsetAdjustmentBehavior = .never
            maximumZoomScale = 6
            delegate = self
            addSubview(canvas)
            canvas.layer.addSublayer(video)
            let single = UITapGestureRecognizer(target: self, action: #selector(toggle))
            let double = UITapGestureRecognizer(target: self, action: #selector(reset))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            addGestureRecognizer(single)
            addGestureRecognizer(double)
            isAccessibilityElement = true
            accessibilityLabel = "Mac screen"
            accessibilityHint = "Shows or hides the controls"
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError() }
        override func accessibilityActivate() -> Bool { tap(); return true }
        @objc func toggle() { tap() }
        @objc func reset() { setZoomScale(1, animated: true) }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard previous != bounds.size else { return }
            previous = bounds.size
            zoomScale = 1
            canvas.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            video.frame = canvas.bounds
        }
    }
}
