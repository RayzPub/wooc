import Foundation
import UIKit

enum AudioCaptureError: Error {
    case failed(String)
}

struct LivePreview: Equatable {
    enum Kind: Equatable {
        case none
        case ghost
        case streaming
    }

    var text = ""
    var kind: Kind = .none

    var isEmpty: Bool { text.isEmpty || kind == .none }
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
    private let sourceTag: String
    private let urlSession: URLSession
    private var socket: URLSessionWebSocketTask?
    private var sessionTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var audioStream: AsyncStream<Data>?
    private var audioSink: AsyncStream<Data>.Continuation?
    private var reply = ""
    private var writer: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var draft = LiveDraft()
    private var dictationMemory = LiveMemory()
    private var memoryDirty = false
    private var memoryDriver: LiveMemoryDriver?
    private var transcript = ""
    private var ghostTranscript = ""
    private var sessionID: UUID?
    private var sessionStartedAt: TimeInterval = 0
    private var settings = LiveSettings()
    private var playbackEnabled = true
    private var ending: LiveEnding?
    private var previousCheck: LiveEndingCheck = .listen
    private var hardDeadline: TimeInterval = 0
    private var connectDeadline: TimeInterval = 0
    private var finishStartedAt: TimeInterval = 0
    private var lastActivity: TimeInterval = 0
    private var delegationCompletedDuringFinish = false
    private var lastDelegationCompletedAt: TimeInterval = 0
    private var autoEnded = false
    private var sessionReady = false
    private var finishAfterStart = false
    var active: Bool { sessionID != nil }
    private(set) var finishing = false
    private(set) var recording = false
    private(set) var preview = LivePreview()
    var update: (String, String) -> Void = { _, _ in }
    var levelChanged: (CGFloat) -> Void = { _ in }
    var commitEdit: (String, String) -> Bool = { _, _ in true }
    var memoryChanged: (LiveMemory) -> Void = { _ in }
    var readClipboard: () -> String? = { nil }
    var saveMemory: (LiveMemory) -> Bool = { KeyStore.saveMemory($0) == errSecSuccess }

    private var isMemoryMode: Bool { memoryDriver != nil }
    private var hasPendingDelegations: Bool {
        memoryDriver?.hasPendingDelegations ?? draft.hasPendingDelegations
    }

    init(audio: LiveAudioSource, sourceTag: String = "APP") {
        self.audio = audio
        self.sourceTag = sourceTag
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: config)
    }

    private func log(_ message: String, flushNow: Bool = false) {
        let elapsed = sessionStartedAt > 0 ? Int((now() - sessionStartedAt) * 1000) : nil
        LiveLog.shared.append(tag: sourceTag, elapsedMs: elapsed, message, flushNow: flushNow)
    }

    deinit {
        urlSession.invalidateAndCancel()
    }

    var phase: VoiceWave.Phase {
        if !active { return .idle }
        if finishing || finishAfterStart { return .finishing }
        if !recording { return .connecting }
        return .listening
    }

    private func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func compactStreamingText(_ text: String, limit: Int) -> String {
        var normalized = ""
        normalized.reserveCapacity(text.count)
        var lastWasSpace = false
        for scalar in text.unicodeScalars {
            if CharacterSet.newlines.contains(scalar) || scalar == "\t" {
                if !lastWasSpace && !normalized.isEmpty {
                    normalized.append(" ")
                    lastWasSpace = true
                }
            } else {
                normalized.unicodeScalars.append(scalar)
                lastWasSpace = (scalar == " ")
            }
        }
        return String(normalized.suffix(limit))
    }

    private func refreshPreview() {
        if !draft.streamingAppend.isEmpty {
            preview = LivePreview(text: draft.streamingAppend, kind: .streaming)
        } else if !ghostTranscript.isEmpty {
            preview = LivePreview(text: ghostTranscript, kind: .ghost)
        } else {
            preview = LivePreview()
        }
    }

    func start(
        key: String,
        settings: LiveSettings = KeyStore.loadSettings(),
        memory: LiveMemory = KeyStore.loadMemory()
    ) {
        beginSession(key: key, settings: settings, memory: memory, memoryManager: false)
    }

    func startMemoryManager(
        key: String,
        settings: LiveSettings = KeyStore.loadSettings(),
        memory: LiveMemory = KeyStore.loadMemory()
    ) {
        beginSession(key: key, settings: settings, memory: memory, memoryManager: true)
    }

    private func beginSession(
        key: String,
        settings: LiveSettings,
        memory: LiveMemory,
        memoryManager: Bool
    ) {
        guard !active else { return }
        let normalized = settings.normalized()
        guard normalized.isValid else {
            update("", "模型 ID 无效，请在设置中检查")
            return
        }
        let normalizedMemory = memory.normalized()
        self.settings = normalized
        LiveLog.shared.setEnabled(normalized.debugLog)
        playbackEnabled = normalized.playReplies
        reply = ""
        draft = LiveDraft()
        dictationMemory = normalizedMemory
        memoryDirty = false
        memoryDriver = memoryManager ? LiveMemoryDriver(book: normalizedMemory) : nil
        transcript = ""
        ghostTranscript = ""
        preview = LivePreview()
        ending = nil
        previousCheck = .listen
        finishing = false
        recording = false
        sessionReady = false
        finishAfterStart = false
        autoEnded = false
        delegationCompletedDuringFinish = false
        lastDelegationCompletedAt = 0
        let current = now()
        sessionStartedAt = current
        hardDeadline = current + TimeInterval(normalized.clampedLimitSecs)
        connectDeadline = current + 15.0
        lastActivity = current
        let id = UUID()
        sessionID = id
        log(
            "session.init mode=\(memoryManager ? "memory" : "dictation") model=\(normalized.model) editor=\(normalized.editor) reasoning=\(normalized.editorReasoningEffort ?? "omitted") playReplies=\(normalized.playReplies) replyPct=\(normalized.clampedReplyPercent) idle=\(normalized.clampedIdleSecs)s limit=\(normalized.clampedLimitSecs)s terms=\(normalizedMemory.terms.count) snippets=\(normalizedMemory.snippets.count)",
            flushNow: true
        )
        update("", memoryManager ? "正在连接语音管家…" : "正在连接 GPT Live…")
        sessionTask = Task { [weak self] in
            guard let self else { return }
            let granted = await self.audio.requestPermission()
            guard self.sessionID == id, !Task.isCancelled else { return }
            guard granted else {
                self.log("mic permission denied", flushNow: true)
                self.stop("请在系统设置中允许麦克风访问")
                return
            }
            // Start microphone capture and WebSocket handshake in parallel.
            // Audio packets captured before `session.started` stay buffered in
            // `audioStream` (up to 60 packets) and flush immediately on ready.
            self.audioTask = Task { [weak self] in
                await self?.prepareCapture(id)
            }
            await self.connect(key, id)
        }
    }

    private func startMonitor(_ id: UUID) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while let self, self.sessionID == id, !Task.isCancelled {
                let intervalNs: UInt64 = self.finishing ? 100_000_000 : 200_000_000
                do { try await Task.sleep(nanoseconds: intervalNs) } catch { return }
                guard self.sessionID == id, !Task.isCancelled else { return }
                let t = self.now()
                if !(self.recording && self.sessionReady) && !self.finishing {
                    if t >= self.hardDeadline {
                        self.stop("已达本轮时长上限，已强制断开")
                        return
                    }
                    if t >= self.connectDeadline {
                        self.stop("连接超时，请检查网络")
                        return
                    }
                    continue
                }
                if self.finishing {
                    if t >= self.hardDeadline {
                        self.stop("已达本轮时长上限，已强制断开")
                        return
                    }
                    if t - self.finishStartedAt >= 10.0 {
                        self.stop("已结束，请核对最后一句")
                        return
                    }
                    let doneAfterDelegation = self.delegationCompletedDuringFinish
                        && !self.hasPendingDelegations
                        && (t - self.lastDelegationCompletedAt) >= 0.25
                    let minFinishWait: TimeInterval = self.autoEnded ? 1.2 : 2.2
                    let minIdleWait: TimeInterval = self.autoEnded ? 2.0 : 2.5
                    let idleSettled = !self.hasPendingDelegations
                        && (t - self.finishStartedAt) >= minFinishWait
                        && (t - self.lastActivity) >= minIdleWait
                    if doneAfterDelegation || idleSettled {
                        self.log("finish close doneAfterDelegation=\(doneAfterDelegation) idleSettled=\(idleSettled) elapsedMs=\(Int((t - self.finishStartedAt) * 1000)) lastMs=\(Int((t - self.lastActivity) * 1000))", flushNow: true)
                        await self.closeGracefully(self.autoEnded ? "已自动结束本轮口述" : "已结束")
                        return
                    }
                    continue
                }
                guard let ending = self.ending else { continue }
                let next = LiveEnding.check(now: t, idle: ending.deadline(), hard: self.hardDeadline)
                if next != self.previousCheck {
                    let prior = self.previousCheck
                    self.previousCheck = next
                    switch next {
                    case .force:
                        self.stop("已达本轮时长上限，已强制断开")
                        return
                    case .finish:
                        await self.beginFinishing(auto: true, id: id)
                        if self.sessionID != id { return }
                    case .warn(let seconds, let isHardLimit):
                        let notice = isHardLimit
                            ? "本轮还剩 \(seconds) 秒，到时强制断开"
                            : "\(seconds) 秒后结束，继续说话可取消"
                        self.update(self.draft.text, notice)
                    case .listen:
                        if case .warn = prior {
                            self.update(
                                self.draft.text,
                                self.isMemoryMode ? "聆听中 · 继续说出词库管理指令" : "正在听写 · 继续说话"
                            )
                        }
                    }
                }
            }
        }
    }

    private func connect(_ key: String, _ id: UUID) async {
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let ws = urlSession.webSocketTask(with: request)
        socket = ws
        connectDeadline = now() + 15.0
        startMonitor(id)
        ws.resume()
        do {
            let startPayload: Event = if let driver = memoryDriver {
                LiveMemory.startManagerEvent(for: settings, memory: driver.book)
            } else {
                LiveDraft.startEvent(for: settings, memory: dictationMemory)
            }
            try await send(startPayload, ws)
            log("ws.send session.start ok")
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
                case "session.started" where !sessionReady && !finishing:
                    sessionReady = true
                    log("ws.recv session.started recording=\(recording) finishAfterStart=\(finishAfterStart)", flushNow: true)
                    startWriterIfReady(id)
                    if finishAfterStart {
                        await beginFinishing(auto: false, id: id)
                    } else if recording {
                        let current = now()
                        lastActivity = current
                        ending = LiveEnding(now: current, idleSecs: settings.clampedIdleSecs)
                        previousCheck = .listen
                        update(
                            draft.text,
                            isMemoryMode ? "请说话：新增、修改或删除词条与常用信息" : "正在听写 · 说完请稍候"
                        )
                    } else {
                        update(draft.text, "已连接，正在启动麦克风…")
                    }
                case "session.input_transcript.delta":
                    let delta = event["delta"] as? String ?? ""
                    let current = now()
                    lastActivity = current
                    ending?.transcript(at: current, delta: delta)
                    if !delta.isEmpty {
                        log("in.transcript delta=\"\(LiveLog.snippet(delta, maxChars: 60))\" finishing=\(finishing)")
                    }
                    if !finishing, !delta.isEmpty {
                        transcript = Self.compactStreamingText(transcript + delta, limit: 80)
                        ghostTranscript = Self.compactStreamingText(ghostTranscript + delta, limit: 200)
                        reply = ""
                        refreshPreview()
                        update(draft.text, "听到 · " + transcript)
                    }
                case "session.output_audio.delta":
                    guard playbackEnabled, !finishing else { continue }
                    do { try audio.playReply(event["delta"] as? String) }
                    catch {
                        playbackEnabled = false
                        update(draft.text, "回复音频异常，请查看文字回复")
                    }
                case "session.output_transcript.delta":
                    lastActivity = now()
                    let delta = event["delta"] as? String ?? ""
                    if !delta.isEmpty {
                        log("out.transcript delta=\"\(LiveLog.snippet(delta, maxChars: 60))\"")
                    }
                    reply = Self.compactStreamingText(reply + delta, limit: 80)
                    update(draft.text, "助手 · " + reply)
                case "session.closed":
                    log("ws.recv session.closed raw=\(LiveLog.jsonSnippet(event, maxChars: 400))", flushNow: true)
                    stop("会话已结束")
                case "error":
                    log("ws.recv ERROR raw=\(LiveLog.jsonSnippet(event, maxChars: 500))", flushNow: true)
                    stop("Live 请求失败，请检查密钥、余额和模型权限")
                default:
                    let type = event["type"] as? String
                    if type == "session.delegation.created" {
                        lastActivity = now()
                    } else if type != "response.event" {
                        log("ws.recv other type=\(type ?? "nil") raw=\(LiveLog.jsonSnippet(event, maxChars: 240))")
                    }
                    let wasPending = hasPendingDelegations
                    let isFunctionDone = type == "response.event"
                        && ((event["event"] as? Event)?["type"] as? String) == "response.output_item.done"
                        && (((event["event"] as? Event)?["item"] as? Event)?["type"] as? String) == "function_call"

                    if var driver = memoryDriver {
                        let prevStreaming = driver.streamingPreview
                        let prevStatus = driver.status
                        let replyEvent = try driver.receive(
                            event,
                            finishing: finishing,
                            clipboard: readClipboard,
                            save: saveMemory,
                            onChanged: { [weak self] updated in
                                self?.memoryChanged(updated)
                            },
                            log: { [weak self] msg in
                                self?.log(msg, flushNow: true)
                            }
                        )
                        memoryDriver = driver
                        if isFunctionDone {
                            ghostTranscript = ""
                            transcript = ""
                        }
                        if let replyEvent {
                            let current = now()
                            lastActivity = current
                            if !driver.status.isEmpty {
                                update("", driver.status)
                            }
                            try await send(replyEvent, ws)
                        } else if isFunctionDone {
                            let current = now()
                            lastActivity = current
                            if !driver.status.isEmpty {
                                update("", driver.status)
                            }
                        } else if driver.streamingPreview != prevStreaming {
                            lastActivity = now()
                            let msg = driver.streamingPreview.isEmpty
                                ? (driver.status.isEmpty ? "已处理 · 可以继续说" : driver.status)
                                : "记录 · " + Self.compactStreamingText(driver.streamingPreview, limit: 60)
                            update("", msg)
                        } else if driver.status != prevStatus, !driver.status.isEmpty {
                            lastActivity = now()
                            update("", driver.status)
                        }
                        if finishing && wasPending && !driver.hasPendingDelegations {
                            let current = now()
                            lastActivity = current
                            delegationCompletedDuringFinish = true
                            lastDelegationCompletedAt = current
                        }
                        continue
                    }

                    let prevStreaming = draft.streamingAppend
                    let prevText = draft.text
                    let prevAnswer = draft.answer
                    let prevSuggestion = draft.suggestion

                    let replyEvent = try draft.receive(
                        event,
                        finishing: finishing,
                        commit: commitEdit,
                        lookupSnippet: { [weak self] label in
                            guard let self else {
                                return SnippetLookupResult(
                                    ok: false,
                                    changed: false,
                                    status: "",
                                    outputJSON: #"{"ok":false}"#
                                )
                            }
                            let res = self.dictationMemory.lookupSnippet(label: label)
                            if res.changed { self.memoryDirty = true }
                            return res
                        }
                    ) { [weak self] msg in
                        self?.log(msg, flushNow: msg.contains("ERROR") || msg.contains("NON_TOOL") || msg.contains("apply "))
                    }

                    if isFunctionDone {
                        ghostTranscript = ""
                        transcript = ""
                    }
                    refreshPreview()

                    if let replyEvent {
                        let current = now()
                        lastActivity = current
                        update(draft.text, editStatus())
                        try await send(replyEvent, ws)
                    } else if isFunctionDone {
                        let current = now()
                        lastActivity = current
                        update(draft.text, editStatus())
                        if finishing && !draft.hasPendingDelegations {
                            delegationCompletedDuringFinish = true
                            lastDelegationCompletedAt = current
                        }
                    } else if draft.streamingAppend != prevStreaming {
                        lastActivity = now()
                        let status = draft.streamingAppend.isEmpty
                            ? editStatus()
                            : "整理 · " + Self.compactStreamingText(draft.streamingAppend, limit: 80)
                        update(draft.text, status)
                    } else if draft.text != prevText || draft.answer != prevAnswer || draft.suggestion != prevSuggestion {
                        lastActivity = now()
                        update(draft.text, editStatus())
                    }

                    if finishing && wasPending && !draft.hasPendingDelegations {
                        let current = now()
                        lastActivity = current
                        delegationCompletedDuringFinish = true
                        lastDelegationCompletedAt = current
                    }
                }
            }
        } catch {
            guard sessionID == id else { return }
            log("connect catch err=\(String(describing: error))", flushNow: true)
            switch error {
            case LiveDraft.Failure.limit, LiveMemoryDriver.Failure.limit:
                stop("已达到 20 次操作上限")
            case LiveMemoryDriver.Failure.saveFailed:
                stop("保存词库失败，请检查共享钥匙串权限")
            case is LiveDraft.Failure, is LiveMemoryDriver.Failure:
                stop(isMemoryMode ? "词库操作失败，请重试" : "编辑失败，已保留当前草稿")
            default:
                stop("连接中断，请检查网络和 API 密钥")
            }
        }
    }

    private func editStatus() -> String {
        if !draft.suggestion.isEmpty {
            return "建议：" + draft.suggestion
        }
        if !draft.answer.isEmpty {
            return draft.answer
        }
        return finishing ? "已完成最后一句…" : "已处理 · 可以继续说"
    }

    private func prepareCapture(_ id: UUID) async {
        var streamContinuation: AsyncStream<Data>.Continuation?
        // Buffer up to ~15 s of audio while WS + session.started completes so
        // speech right after tapping the wave is never cut off on slow links.
        let packets = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(375)) { sink in
            streamContinuation = sink
        }
        guard let sink = streamContinuation else {
            if sessionID == id { stop("音频流初始化失败") }
            return
        }
        audioStream = packets
        audioSink = sink
        startWriterIfReady(id)
        do {
            try await audio.start(
                onPacket: { [weak self] data, level in
                    _ = sink.yield(data)
                    guard let session = self else { return }
                    Task { @MainActor [weak session] in
                        guard let session, session.sessionID == id, session.recording, !session.finishing else { return }
                        session.ending?.audio(at: session.now(), pcm: data)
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
            return
        } catch is CancellationError {
            return
        } catch {
            if sessionID == id { stop("麦克风启动失败，请检查音频设备") }
            return
        }
        guard sessionID == id, !finishing else {
            stopAudio()
            return
        }
        recording = true
        log("audio.start ok sessionReady=\(sessionReady)")
        if sessionReady {
            let current = now()
            lastActivity = current
            ending = LiveEnding(now: current, idleSecs: settings.clampedIdleSecs)
            previousCheck = .listen
            startWriterIfReady(id)
            update(
                draft.text,
                isMemoryMode ? "请说话：新增、修改或删除词条与常用信息" : "正在听写 · 说完请稍候"
            )
        } else {
            update(draft.text, "连接中，可直接说话（已缓冲录音）")
        }
    }

    private func startWriterIfReady(_ id: UUID) {
        guard sessionID == id, sessionReady, !finishing, writer == nil,
              let ws = socket, let stream = audioStream else { return }
        audioStream = nil
        writer = Task { [weak self] in
            for await packet in stream {
                guard let self, self.socket === ws, !Task.isCancelled else { return }
                do {
                    try await self.send(["type": "session.input_audio.append",
                                         "audio": packet.base64EncodedString()], ws)
                } catch { break }
            }
            if let self, self.socket === ws, !Task.isCancelled, !self.finishing, !self.finishAfterStart {
                self.stop("音频传输中断，请检查网络后重试")
            }
        }
    }

    private func send(_ event: Event, _ ws: URLSessionWebSocketTask) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: event)
        try await ws.send(.string(String(decoding: bytes, as: UTF8.self)))
    }

    private func beginFinishing(auto: Bool, id: UUID) async {
        guard sessionID == id, (recording || finishAfterStart), sessionReady, !finishing else { return }
        finishing = true
        playbackEnabled = false
        autoEnded = auto
        delegationCompletedDuringFinish = false
        lastDelegationCompletedAt = 0
        let current = now()
        finishStartedAt = current
        log("beginFinishing auto=\(auto) finishAfterStart=\(finishAfterStart) pendingDel=\(hasPendingDelegations)", flushNow: true)
        if finishAfterStart {
            // Let writer flush any remaining prebuffered audio before silence frames.
            audioSink?.finish()
            audioSink = nil
            await writer?.value
            writer = nil
            audio.stop()
            recording = false
            levelChanged(0)
        } else {
            stopAudio()
        }
        if auto && !hasPendingDelegations && current - lastActivity >= 2.5 {
            await closeGracefully(isMemoryMode ? "已自动结束语音管理" : "已自动结束本轮口述")
            return
        }
        update(
            draft.text,
            isMemoryMode
                ? (auto ? "停顿自动结束，正在保存最后一条…" : "正在整理并保存…")
                : (auto ? "停顿自动结束，等待最后一句…" : "麦克风已关闭，等待最后的修改…")
        )
        startSilenceFlush(id)
    }

    private func startSilenceFlush(_ id: UUID) {
        silenceTask?.cancel()
        let silenceBase64 = Data(count: 1920).base64EncodedString()
        silenceTask = Task { [weak self] in
            while let self, self.sessionID == id, self.finishing, !Task.isCancelled {
                if let ws = self.socket {
                    try? await self.send(["type": "session.input_audio.append", "audio": silenceBase64], ws)
                }
                do { try await Task.sleep(nanoseconds: 40_000_000) } catch { return }
            }
        }
    }

    private func closeGracefully(_ message: String) async {
        guard active else { return }
        if let ws = socket {
            try? await send(["type": "session.close"], ws)
        }
        stop(message)
    }

    func finish() {
        guard let id = sessionID, recording, !finishing else { stop("已结束"); return }
        guard sessionReady else {
            // Stop recording but keep buffered audio until session.started flushes it.
            finishAfterStart = true
            audioTask?.cancel()
            audioTask = nil
            audio.stop()
            recording = false
            levelChanged(0)
            audioSink?.finish()
            audioSink = nil
            log("finish deferred until session.started", flushNow: true)
            update(draft.text, "连接中，已保留刚才的录音，连上后自动写入…")
            return
        }
        Task { [weak self] in
            await self?.beginFinishing(auto: false, id: id)
        }
    }

    private func stopAudio() {
        audioTask?.cancel()
        audioTask = nil
        audioSink?.finish()
        audioSink = nil
        audioStream = nil
        writer?.cancel()
        writer = nil
        audio.stop()
        recording = false
        levelChanged(0)
    }

    func stop(_ message: String) {
        guard active else { return }
        if !isMemoryMode {
            if dictationMemory.recordUsage(fromText: draft.text) {
                memoryDirty = true
            }
            if memoryDirty {
                _ = saveMemory(dictationMemory)
                memoryDirty = false
            }
        }
        log("session.stop message=\"\(message)\" draft_len=\(draft.text.count)", flushNow: true)
        LiveLog.shared.flush()
        sessionID = nil
        sessionStartedAt = 0
        sessionReady = false
        finishAfterStart = false
        monitorTask?.cancel()
        monitorTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        sessionTask?.cancel()
        sessionTask = nil
        stopAudio()
        finishing = false
        ghostTranscript = ""
        preview = LivePreview()
        ending = nil
        previousCheck = .listen
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        update(draft.text, message)
    }
}
