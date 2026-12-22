import Foundation
import UIKit

enum AudioCaptureError: Error {
    case failed(String)
}

@MainActor
protocol LiveAudioSource: AnyObject {
    func requestPermission() async -> Bool
    func start(onPacket: @escaping @Sendable (Data, CGFloat) -> Void,
               onError: @escaping @MainActor (String) -> Void) async throws
    func playReply(_ base64PCM: String?) throws
    func stop()
}

@MainActor
final class LiveSession {
    private let audio: LiveAudioSource
    private var socket: URLSessionWebSocketTask?
    private var sessionTask: Task<Void, Never>?
    private var audioSink: AsyncStream<Data>.Continuation?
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

    init(audio: LiveAudioSource) {
        self.audio = audio
    }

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
        finishing = false
        recording = false
        let id = UUID()
        sessionID = id
        update("", "等待麦克风授权…")
        sessionTask = Task { [weak self] in
            guard let self else { return }
            let granted = await self.audio.requestPermission()
            guard self.sessionID == id, !Task.isCancelled else { return }
            guard granted else {
                self.stop("请在系统设置中允许麦克风访问")
                return
            }
            await self.connect(key, id)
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
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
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
                case "session.started" where !recording && !finishing:
                    update(draft.text, "正在启动麦克风…")
                    let started = await startCapture(ws, id)
                    guard started else { return }
                    deadline(180, "已达到 3 分钟上限")
                    update(draft.text, "正在听写 · 说完请稍候")
                case "session.input_transcript.delta" where !finishing:
                    transcript = String((transcript + (event["delta"] as? String ?? "")).suffix(55))
                    reply = ""
                    update(draft.text, "听到 · " + transcript)
                case "session.output_audio.delta":
                    do { try audio.playReply(event["delta"] as? String) }
                    catch { update(draft.text, "回复音频异常，请查看文字回复") }
                case "session.output_transcript.delta":
                    reply = String((reply + (event["delta"] as? String ?? "")).suffix(80))
                    update(draft.text, "助手 · " + reply)
                case "session.closed":
                    stop("会话已结束")
                case "error":
                    stop("Live 请求失败，请检查密钥、余额和模型权限")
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

    private func startCapture(_ ws: URLSessionWebSocketTask, _ id: UUID) async -> Bool {
        var streamContinuation: AsyncStream<Data>.Continuation?
        let packets = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(24)) { sink in
            streamContinuation = sink
        }
        guard let sink = streamContinuation else {
            stop("音频流初始化失败")
            return false
        }
        audioSink = sink
        writer = Task { [weak self] in
            for await packet in packets {
                guard let self, self.socket === ws, !Task.isCancelled else { return }
                do {
                    try await self.send(["type": "session.input_audio.append",
                                         "audio": packet.base64EncodedString()], ws)
                } catch { break }
            }
            if let self, self.socket === ws, !Task.isCancelled, !self.finishing {
                self.stop("音频传输中断，请检查网络后重试")
            }
        }
        do {
            try await audio.start(
                onPacket: { [weak self] data, level in
                    if case .dropped = sink.yield(data) {
                        sink.finish()
                    }
                    guard let session = self else { return }
                    Task { @MainActor [weak session] in
                        guard let session, session.sessionID == id, session.recording, !session.finishing else { return }
                        session.levelChanged(level)
                    }
                },
                onError: { [weak self] message in
                    guard let self, self.sessionID == id else { return }
                    self.stop(message)
                }
            )
        } catch AudioCaptureError.failed(let message) {
            if sessionID == id { stop(message) }
            return false
        } catch {
            if sessionID == id { stop("麦克风启动失败，请检查音频设备") }
            return false
        }
        guard sessionID == id, !finishing else {
            stopAudio()
            return false
        }
        recording = true
        return true
    }

    private func send(_ event: Event, _ ws: URLSessionWebSocketTask) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: event)
        try await ws.send(.string(String(decoding: bytes, as: UTF8.self)))
    }

    func finish() {
        guard recording, !finishing else { stop("已结束"); return }
        finishing = true
        stopAudio()
        update(draft.text, "麦克风已关闭，等待最后的修改…")
        deadline(5, "已结束 · 已保留完成的修改")
    }

    private func stopAudio() {
        audioSink?.finish()
        audioSink = nil
        writer?.cancel()
        writer = nil
        audio.stop()
        recording = false
        levelChanged(0)
    }

    func stop(_ message: String) {
        guard active else { return }
        sessionID = nil
        timer?.cancel()
        timer = nil
        sessionTask?.cancel()
        sessionTask = nil
        stopAudio()
        finishing = false
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        update(draft.text, message)
    }
}
