import Foundation
import os

/// Shared rolling diagnostic logger for both the iOS main app and keyboard
/// extension. Emits to OSLog and persists a bounded UTF-8 ring buffer (~16 KB)
/// in the shared Keychain via KeyStore so keyboard logs can be inspected and
/// copied from the main app's Settings screen. Never logs API keys or raw PCM.
final class LiveLog {
    static let shared = LiveLog()

    private static let maxBytes = 16 * 1024
    private let osLogger = Logger(subsystem: "org.wooc.live", category: "session")
    private let queue = DispatchQueue(label: "org.wooc.live.log", qos: .utility)
    private let stateLock = NSLock()
    private var enabled = false
    private var pending: [String] = []
    private var flushWork: DispatchWorkItem?
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    var isEnabled: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return enabled
    }

    func setEnabled(_ value: Bool) {
        stateLock.lock()
        enabled = value
        stateLock.unlock()
    }

    func append(tag: String, elapsedMs: Int? = nil, _ message: String, flushNow: Bool = false) {
        guard isEnabled else { return }
        let stamp = formatter.string(from: Date())
        let delta = elapsedMs.map { " +\($0)ms" } ?? ""
        let line = "[\(stamp)\(delta)] [\(tag)] \(Self.clean(message))"
        osLogger.info("\(line, privacy: .public)")
        queue.async { [weak self] in
            guard let self else { return }
            self.pending.append(line)
            if flushNow || self.pending.count >= 12 {
                self.flushLocked()
            } else if self.flushWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.flushLocked()
                }
                self.flushWork = work
                self.queue.asyncAfter(deadline: .now() + 0.35, execute: work)
            }
        }
    }

    func flush() {
        queue.sync {
            flushLocked()
        }
    }

    func readAll() -> String {
        queue.sync {
            flushLocked()
            return KeyStore.loadLog()
        }
    }

    func clear() {
        queue.sync {
            flushWork?.cancel()
            flushWork = nil
            pending.removeAll()
            KeyStore.clearLog()
        }
    }

    static func snippet(_ text: String, maxChars: Int = 180) -> String {
        let cleaned = clean(text)
        guard cleaned.count > maxChars else { return cleaned }
        return String(cleaned.prefix(maxChars)) + "...(len=\(cleaned.count))"
    }

    static func jsonSnippet(_ object: Any, maxChars: Int = 360) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return snippet(String(describing: object), maxChars: maxChars)
        }
        return snippet(text, maxChars: maxChars)
    }

    private static func clean(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || CharacterSet.controlCharacters.contains(scalar) {
                out.append(" ")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private func flushLocked() {
        flushWork?.cancel()
        flushWork = nil
        guard !pending.isEmpty else { return }
        let batch = pending.joined(separator: "\n")
        pending.removeAll()

        let existing = KeyStore.loadLog()
        var combined = existing.isEmpty ? batch : (existing + "\n" + batch)
        if combined.utf8.count > Self.maxBytes {
            let bytes = Array(combined.utf8)
            let drop = bytes.count - Self.maxBytes
            var start = drop
            while start < bytes.count && bytes[start] != 0x0A {
                start += 1
            }
            let sliceStart = (start + 1 < bytes.count) ? (start + 1) : drop
            combined = String(decoding: bytes[sliceStart...], as: UTF8.self)
        }
        KeyStore.saveLog(combined)
    }
}
