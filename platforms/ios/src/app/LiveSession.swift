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
final class LiveSession {
    private var socket: URLSessionWebSocketTask?
    private var engine: AVAudioEngine?
    private var speaker: ReplyPlayer?
    private var reply = ""
    private var writer: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var draft = LiveDraft()
    private var transcript = ""
    private var sessionID: UUID?
    var active: Bool { sessionID != nil }
    private(set) var finishing = false
    private(set) var recording = false
    var update: (String, String) -> Void = { _, _ in }
    var levelChanged: (CGFloat) -> Void = { _ in }

    var phase: VoiceWave.Phase {
        if !active { return .idle }
        if finishing { return .finishing }
        if !recording { return .connecting }
        return .listening
    }

    func start(key: String) {
        guard !active else { return }
        reply = ""
        draft = LiveDraft()
        transcript = ""
        let id = UUID()
        sessionID = id
        update("", "等待麦克风授权…")
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self, self.sessionID == id else { return }
                guard granted else { self.stop("请在系统设置中允许麦克风访问"); return }
                await self.connect(key, id)
            }
        }
    }

    private func deadline(_ seconds: UInt64, _ reason: String) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            self?.stop(reason)
        }
    }

    private func connect(_ key: String, _ id: UUID) async {
        var request = URLRequest(url: URL(string:"wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let ws = URLSession(configuration: .ephemeral).webSocketTask(with: request)
        socket = ws
        update("", "正在连接 GPT Live…")
        deadline(15, "连接超时，请检查网络")
        ws.resume()
        do {
            try await send(LiveDraft.start, ws)
            while sessionID == id {
                let frame = try await ws.receive()
                guard sessionID == id else { return }
                let data: Data
                switch frame {
                case .string(let s): data = Data(s.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                guard let event = try JSONSerialization.jsonObject(with: data) as? Event else { continue }
                switch event["type"] as? String {
                case "session.started" where engine == nil && !finishing:
                    do { try record(ws) } catch { stop("麦克风启动失败，请检查音频设备"); return }
                    deadline(180, "已达到 3 分钟上限")
                    update("", "正在听写 · 说完请稍候")
                case "session.input_transcript.delta" where !finishing:
                    transcript = String((transcript + (event["delta"] as? String ?? "")).suffix(55))
                    reply = ""
                    update(draft.text, "听到 · " + transcript)
                case "session.output_audio.delta":
                    do { try speaker?.enqueue(event["delta"] as? String) }
                    catch { update(draft.text, "回复音频异常，请查看文字回复") }
                case "session.output_transcript.delta":
                    reply = String((reply + (event["delta"] as? String ?? "")).suffix(80))
                    update(draft.text, "助手 · " + reply)
                case "session.closed": stop("会话已结束")
                case "error": stop("Live 请求失败，请检查密钥、余额和模型权限")
                default:
                    if let reply = try draft.receive(event) {
                        update(draft.text, draft.answer.isEmpty ? "已处理 · 可以继续说" : draft.answer)
                        try await send(reply, ws)
                    }
                }
            }
        } catch {
            guard sessionID == id else { return }
            switch error {
            case LiveDraft.Failure.limit: stop("已达到 20 次操作上限")
            case is LiveDraft.Failure: stop("编辑失败，已保留当前草稿")
            default: stop("连接中断，请检查网络和 API 密钥")
            }
        }
    }

    private func send(_ event: Event, _ ws: URLSessionWebSocketTask) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: event)
        try await ws.send(.string(String(decoding: bytes, as: UTF8.self)))
    }

    private func record(_ ws: URLSessionWebSocketTask) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        speaker = ReplyPlayer(engine: engine)
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: pcm) else { throw LiveDraft.Failure.invalid }
        let packets = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(24)) { sink in
            input.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in
                let count = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 24000 / source.sampleRate)) + 64
                guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: count) else { sink.finish(); return }
                var supplied = false
                let status = converter.convert(to: out, error: nil) { _, flag in
                    if supplied { flag.pointee = .noDataNow; return nil }
                    supplied = true
                    flag.pointee = .haveData
                    return buffer
                }
                guard status != .error, let samples = out.int16ChannelData else { sink.finish(); return }
                if out.frameLength > 0 {
                    let count = Int(out.frameLength)
                    var energy: Float = 0
                    for index in 0..<count {
                        let sample = Float(Int16(littleEndian: samples[0][index])) / 32768
                        energy += sample * sample
                    }
                    let level = CGFloat(min(1, sqrt(energy / Float(count)) * 6))
                    Task { @MainActor [weak self] in
                        guard let self, self.socket === ws, self.recording else { return }
                        self.levelChanged(level)
                    }
                    if case .dropped = sink.yield(Data(bytes: samples[0], count: count * 2)) {
                        sink.finish()
                    }
                }
            }
        }
        self.engine = engine
        recording = true
        try engine.start()
        writer = Task { [weak self] in
            for await packet in packets {
                guard let self, self.socket === ws, !Task.isCancelled else { return }
                do {
                    try await self.send(["type":"session.input_audio.append","audio":packet.base64EncodedString()], ws)
                } catch { break }
            }
            if self?.socket === ws, !Task.isCancelled { self?.stop("音频传输中断，请检查网络后重试") }
        }
    }

    func finish() {
        guard engine != nil, !finishing else { stop("已结束"); return }
        finishing = true
        stopAudio()
        update(draft.text, "麦克风已关闭，等待最后的修改…")
        deadline(5, "已结束 · 已保留完成的修改")
    }

    private func stopAudio() {
        writer?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        speaker?.stop()
        speaker = nil
        engine?.stop()
        engine = nil
        recording = false
        levelChanged(0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stop(_ message: String) {
        guard active else { return }
        sessionID = nil
        timer?.cancel()
        stopAudio()
        finishing = false
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        update(draft.text, message)
    }
}
