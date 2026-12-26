import ActivityKit
import AVKit
import Foundation

@MainActor
final class CallActivity {
    private var activity: Activity<CallAttributes>?

    init() {
        for old in Activity<CallAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity != nil { update("Connected"); return }
        activity = try? Activity.request(attributes: CallAttributes(started: Date()),
            content: ActivityContent(state: .init(status: "Connected"), staleDate: nil))
    }

    func update(_ status: String) {
        guard let activity else { return }
        Task { await activity.update(ActivityContent(state: .init(status: status), staleDate: nil)) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}

@MainActor
final class PictureInPicture: NSObject, @preconcurrency AVPictureInPictureSampleBufferPlaybackDelegate {
    private var controller: AVPictureInPictureController?
    var supported: Bool { controller != nil }

    init(layer: AVSampleBufferDisplayLayer) {
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        controller = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        controller?.requiresLinearPlayback = true
    }

    func start() -> Bool {
        guard let controller, controller.isPictureInPicturePossible else { return false }
        controller.startPictureInPicture()
        return true
    }

    func stop() { controller?.stopPictureInPicture() }
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime,
                                    completion completionHandler: @escaping () -> Void) { completionHandler() }
}
