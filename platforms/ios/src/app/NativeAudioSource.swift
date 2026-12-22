import AVFoundation
import UIKit

// Live delivers mono PCM16LE. The engine mixer resamples float audio for the current route.
@MainActor
final class ReplyPlayer {
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var queued = 0

    init(engine: AVAudioEngine) {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func enqueue(_ delta: String?) throws {
        guard let delta, delta.utf8.count <= 256000, let data = Data(base64Encoded: delta),
              data.count.isMultiple(of: 2) else { throw LiveDraft.Failure.invalid }
        let count = data.count / 2
        guard count > 0 else { return }
        guard queued + count <= 24000 * 12,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { throw LiveDraft.Failure.limit }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in 0..<count {
                let raw = bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                samples[index] = Float(Int16(littleEndian: raw)) / 32768
            }
        }
        queued += count
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                self?.queued -= count
            }
        }
        if !node.isPlaying { node.play() }
    }

    func stop() { node.stop() }
}

@MainActor
final class NativeAudioSource: LiveAudioSource {
    private var engine: AVAudioEngine?
    private var speaker: ReplyPlayer?

    func requestPermission() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        if session.recordPermission == .granted { return true }
        return await withCheckedContinuation { continuation in
            session.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start(onPacket: @escaping @Sendable (Data, CGFloat) -> Void,
               onError: @escaping @MainActor (String) -> Void) async throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let engine = AVAudioEngine()
            let speaker = ReplyPlayer(engine: engine)
            let input = engine.inputNode
            let source = input.outputFormat(forBus: 0)
            guard source.sampleRate > 0, source.channelCount > 0,
                  let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000,
                                          channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: source, to: pcm) else {
                throw AudioCaptureError.failed("麦克风启动失败，请检查音频设备")
            }
            input.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in
                let count = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 24000 / source.sampleRate)) + 64
                guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: count) else { return }
                var supplied = false
                let status = converter.convert(to: out, error: nil) { _, flag in
                    if supplied { flag.pointee = .noDataNow; return nil }
                    supplied = true
                    flag.pointee = .haveData
                    return buffer
                }
                guard status != .error, let samples = out.int16ChannelData, out.frameLength > 0 else { return }
                let frames = Int(out.frameLength)
                var energy: Float = 0
                for index in 0..<frames {
                    let sample = Float(Int16(littleEndian: samples[0][index])) / 32768
                    energy += sample * sample
                }
                let level = CGFloat(min(1, sqrt(energy / Float(frames)) * 6))
                onPacket(Data(bytes: samples[0], count: frames * 2), level)
            }
            self.engine = engine
            self.speaker = speaker
            try engine.start()
        } catch let error as AudioCaptureError {
            stop()
            throw error
        } catch {
            stop()
            throw AudioCaptureError.failed("麦克风启动失败，请检查音频设备")
        }
    }

    func playReply(_ base64PCM: String?) throws {
        try speaker?.enqueue(base64PCM)
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        speaker?.stop()
        speaker = nil
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
