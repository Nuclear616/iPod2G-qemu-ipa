import AVFoundation

/// Plays what a device in Light Touch's engine plays.
final class GuestAudio {
    private let output = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    private let queue = DispatchQueue(label: "Guest audio", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let packet = UnsafeMutableRawPointer.allocate(byteCount: Int(LIGHTTOUCH_AUDIO_PACKET), alignment: 16)
    // Only for the queue
    private var queuedFrames = 0
    private var isStarted = false
    private var isPaused = false

    /// More than this would be heard as a delay, so it gets skipped.
    private let longestQueue = 44_100 * 3 / 10

    init() {
        output.attach(player)
        output.connect(player, to: output.mainMixerNode, format: format)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: .milliseconds(20), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.move() }
        timer.resume()
    }

    deinit {
        timer.cancel()
        packet.deallocate()
    }

    func stop() {
        timer.cancel()
        queue.async { [self] in
            player.stop()
            output.stop()
        }
    }

    func setPaused(_ paused: Bool) {
        queue.async { [self] in
            isPaused = paused
            if paused {
                player.stop()
                output.stop()
                isStarted = false
                queuedFrames = 0
            }
        }
    }

    /// Takes what the guest has played since the last time to the speaker.
    private func move() {
        while !isPaused {
            let bytes = Int(lighttouch_read_audio(packet, Int32(LIGHTTOUCH_AUDIO_PACKET)))
            let frames = bytes / 4
            guard frames > 0 else { return }
            guard queuedFrames < longestQueue, start(),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let channels = buffer.floatChannelData else { continue }
            let samples = packet.assumingMemoryBound(to: Int16.self)
            for frame in 0..<frames {
                channels[0][frame] = Float(samples[2 * frame]) / 32_768
                channels[1][frame] = Float(samples[2 * frame + 1]) / 32_768
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            queuedFrames += frames
            player.scheduleBuffer(buffer) { [weak self] in
                self?.queue.async { self?.finished(frames) }
            }
        }
    }

    private func finished(_ frames: Int) {
        queuedFrames = max(0, queuedFrames - frames)
    }

    /// Not before there is something to play, so that a silent guest does not interrupt other apps.
    private func start() -> Bool {
        if isStarted && output.isRunning { return true }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            try output.start()
            player.play()
            isStarted = true
        } catch {
            isStarted = false
        }
        return isStarted
    }
}
