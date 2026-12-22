import Foundation
import UIKit
import WebKit

/// Captures microphone audio inside an iOS keyboard extension by hosting an
/// invisible WKWebView that invokes navigator.mediaDevices.getUserMedia inside
/// WebKit's media process, resamples to 24 kHz mono PCM16LE, and streams chunks
/// back over WKScriptMessageHandler.
///
/// The WKWebView page can be pre-warmed via `prepare()` when the keyboard
/// appears (without touching the microphone) and kept warm across consecutive
/// dictation turns to eliminate WebKit cold-start latency.
@MainActor
final class WebAudioSource: NSObject, LiveAudioSource {
    private static let handlerName = "woocMic"
    private weak var hostView: UIView?
    private var webView: WKWebView?
    private var isPageLoaded = false
    private var startRequested = false
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var startTimer: Task<Void, Never>?
    private var onPacket: (@Sendable (Data, CGFloat) -> Void)?
    private var onError: (@MainActor (String) -> Void)?

    init(hostView: UIView) {
        self.hostView = hostView
        super.init()
    }

    /// Preloads the invisible WKWebView page without requesting microphone access.
    func prepare() {
        guard webView == nil, let host = hostView else { return }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakScriptHandler(target: self), name: Self.handlerName)

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.uiDelegate = self
        web.navigationDelegate = self
        host.addSubview(web)
        self.webView = web
        self.isPageLoaded = false
        web.loadHTMLString(Self.page, baseURL: URL(string: "https://wooc.invalid/"))
    }

    func requestPermission() async -> Bool {
        // WebKit enforces the containing app's microphone permission when
        // getUserMedia runs; surface NotAllowedError during start().
        true
    }

    func start(onPacket: @escaping @Sendable (Data, CGFloat) -> Void,
               onError: @escaping @MainActor (String) -> Void) async throws {
        stop()
        guard hostView != nil else {
            throw AudioCaptureError.failed("键盘视图尚未就绪")
        }
        self.onPacket = onPacket
        self.onError = onError
        self.startRequested = true

        if webView == nil {
            prepare()
        }
        guard let web = webView else {
            self.onPacket = nil
            self.onError = nil
            self.startRequested = false
            throw AudioCaptureError.failed("录音组件初始化失败")
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.startContinuation = continuation
            self.startTimer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
                self?.failStart("麦克风启动超时，请先在 wooc 主应用授权麦克风", resetWebView: true)
            }
            if self.isPageLoaded {
                web.evaluateJavaScript("window.startMic?.()")
            }
        }
    }

    func playReply(_ base64PCM: String?) throws {
        // Assistant replies are shown as text in the keyboard status bar so
        // playback does not disturb WebKit microphone routing.
    }

    /// Stops microphone capture and releases the audio stream while keeping the
    /// warmed WKWebView process ready for the next turn.
    func stop() {
        startRequested = false
        startTimer?.cancel()
        startTimer = nil
        if let pending = startContinuation {
            startContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        onPacket = nil
        onError = nil
        if isPageLoaded {
            webView?.evaluateJavaScript("window.stopMic?.()")
        }
    }

    /// Fully destroys the WKWebView (called when the keyboard disappears).
    func teardown() {
        stop()
        teardownWebView()
    }

    private func teardownWebView() {
        guard let web = webView else { return }
        webView = nil
        isPageLoaded = false
        startRequested = false
        web.evaluateJavaScript("window.stopMic?.()")
        web.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        web.uiDelegate = nil
        web.navigationDelegate = nil
        web.removeFromSuperview()
    }

    private func succeedStart() {
        startRequested = false
        startTimer?.cancel()
        startTimer = nil
        if let pending = startContinuation {
            startContinuation = nil
            pending.resume(returning: ())
        }
    }

    private func failStart(_ message: String, resetWebView: Bool) {
        startRequested = false
        startTimer?.cancel()
        startTimer = nil
        let pending = startContinuation
        startContinuation = nil
        onPacket = nil
        onError = nil
        if resetWebView {
            teardownWebView()
        } else if isPageLoaded {
            webView?.evaluateJavaScript("window.stopMic?.()")
        }
        pending?.resume(throwing: AudioCaptureError.failed(message))
    }

    private func reportRuntimeError(_ message: String, resetWebView: Bool) {
        if startContinuation != nil {
            failStart(message, resetWebView: resetWebView)
            return
        }
        let errorHandler = onError
        if resetWebView {
            teardown()
        } else {
            stop()
        }
        errorHandler?(message)
    }

    fileprivate func handle(message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "started":
            succeedStart()
        case "audio":
            guard let pcm = body["pcm"] as? String,
                  let data = Data(base64Encoded: pcm),
                  !data.isEmpty else { return }
            let rawLevel = (body["level"] as? Double) ?? ((body["level"] as? NSNumber)?.doubleValue ?? 0)
            let level = CGFloat(max(0, min(1, rawLevel)))
            onPacket?(data, level)
        case "error":
            let name = body["name"] as? String ?? ""
            let detail = body["message"] as? String ?? ""
            reportRuntimeError(Self.friendlyError(name: name, detail: detail), resetWebView: false)
        default:
            break
        }
    }

    private static func friendlyError(name: String, detail: String) -> String {
        switch name {
        case "NotAllowedError", "PermissionDeniedError":
            return "麦克风未授权：请先打开 wooc 主应用点一次波形授权，或在系统设置中允许 wooc 访问麦克风"
        case "NotFoundError":
            return "未检测到可用麦克风"
        case "NotReadableError", "AbortError":
            return "麦克风正被其他应用占用，请稍后重试"
        case "TrackEnded":
            return "麦克风输入已中断"
        default:
            let suffix = detail.isEmpty ? name : detail
            return suffix.isEmpty ? "麦克风启动失败" : "麦克风启动失败：\(suffix)"
        }
    }

    private static let page = """
    <!doctype html>
    <meta name="viewport" content="width=device-width">
    <script>
    (() => {
      const TARGET_RATE = 24000;
      const CHUNK_SAMPLES = 2400;
      const WORKLET_CODE =
        'class WoocMicProcessor extends AudioWorkletProcessor {' +
        '  process(inputs) {' +
        '    const ch = inputs[0] && inputs[0][0];' +
        '    if (ch && ch.length) {' +
        '      const copy = new Float32Array(ch.length);' +
        '      copy.set(ch);' +
        '      this.port.postMessage(copy.buffer, [copy.buffer]);' +
        '    }' +
        '    return true;' +
        '  }' +
        '}' +
        'registerProcessor("wooc-mic", WoocMicProcessor);';
      let workletBlobUrl = null;
      try {
        workletBlobUrl = URL.createObjectURL(new Blob([WORKLET_CODE], { type: 'application/javascript' }));
      } catch (_) {}

      let stream = null;
      let ctx = null;
      let source = null;
      let processor = null;
      let zeroGain = null;
      let stopped = false;

      function post(payload) {
        try {
          window.webkit?.messageHandlers?.woocMic?.postMessage(payload);
        } catch (_) {}
      }

      function toBase64(bytes) {
        let bin = '';
        for (let i = 0; i < bytes.length; i++) {
          bin += String.fromCharCode(bytes[i]);
        }
        return btoa(bin);
      }

      function createResampler(sourceRate) {
        const step = sourceRate / TARGET_RATE;
        let phase = 0;
        let prev = 0;
        const out = new Uint8Array(CHUNK_SAMPLES * 2);
        let outLen = 0;
        let energy = 0;

        return function push(input) {
          const n = input.length;
          if (n === 0 || stopped) return;
          while (phase < n - 1) {
            const idx = Math.floor(phase);
            const frac = phase - idx;
            const s0 = idx < 0 ? prev : input[idx];
            const s1 = input[idx + 1];
            let v = s0 + (s1 - s0) * frac;
            if (v < -1) v = -1;
            else if (v > 1) v = 1;
            energy += v * v;
            const s16 = v < 0 ? Math.round(v * 32768) : Math.round(v * 32767);
            out[outLen++] = s16 & 0xff;
            out[outLen++] = (s16 >> 8) & 0xff;
            if (outLen === CHUNK_SAMPLES * 2) {
              const level = Math.min(1, Math.sqrt(energy / CHUNK_SAMPLES) * 6);
              post({ type: 'audio', pcm: toBase64(out), level });
              outLen = 0;
              energy = 0;
            }
            phase += step;
          }
          prev = input[n - 1];
          phase -= n;
        };
      }

      window.stopMic = () => {
        stopped = true;
        try { if (processor && processor.port) processor.port.onmessage = null; } catch (_) {}
        try { if (processor && 'onaudioprocess' in processor) processor.onaudioprocess = null; } catch (_) {}
        try { source?.disconnect(); } catch (_) {}
        try { processor?.disconnect(); } catch (_) {}
        try { zeroGain?.disconnect(); } catch (_) {}
        try { stream?.getTracks().forEach(t => t.stop()); } catch (_) {}
        try { if (ctx && ctx.state !== 'closed') ctx.close(); } catch (_) {}
        stream = null;
        ctx = null;
        source = null;
        processor = null;
        zeroGain = null;
      };

      window.startMic = async () => {
        window.stopMic();
        stopped = false;
        try {
          if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
            post({ type: 'error', name: 'UnsupportedError', message: 'getUserMedia 不可用' });
            return;
          }
          try {
            stream = await navigator.mediaDevices.getUserMedia({
              audio: {
                channelCount: 1,
                echoCancellation: true,
                noiseSuppression: true,
                autoGainControl: true
              }
            });
          } catch (constraintErr) {
            if (constraintErr && (constraintErr.name === 'OverconstrainedError' || constraintErr.name === 'TypeError')) {
              stream = await navigator.mediaDevices.getUserMedia({ audio: true });
            } else {
              throw constraintErr;
            }
          }
          if (stopped) { window.stopMic(); return; }

          const AudioCtx = window.AudioContext || window.webkitAudioContext;
          ctx = new AudioCtx();
          source = ctx.createMediaStreamSource(stream);
          zeroGain = ctx.createGain();
          zeroGain.gain.value = 0;
          const push = createResampler(ctx.sampleRate);

          let attached = false;
          if (ctx.audioWorklet && typeof AudioWorkletNode !== 'undefined' && workletBlobUrl) {
            try {
              await ctx.audioWorklet.addModule(workletBlobUrl);
              if (stopped) { window.stopMic(); return; }
              const worklet = new AudioWorkletNode(ctx, 'wooc-mic', {
                numberOfInputs: 1,
                numberOfOutputs: 1,
                channelCount: 1
              });
              worklet.port.onmessage = (ev) => {
                if (!stopped && ev.data) push(new Float32Array(ev.data));
              };
              processor = worklet;
              attached = true;
            } catch (_) {
              attached = false;
            }
          }

          if (!attached) {
            const script = ctx.createScriptProcessor(2048, 1, 1);
            script.onaudioprocess = (ev) => {
              if (!stopped) push(ev.inputBuffer.getChannelData(0));
            };
            processor = script;
          }

          source.connect(processor);
          processor.connect(zeroGain);
          zeroGain.connect(ctx.destination);
          if (ctx.state === 'suspended') {
            await ctx.resume();
          }
          if (stopped) { window.stopMic(); return; }

          const track = stream.getAudioTracks()[0];
          if (track) {
            track.onended = () => {
              if (!stopped) post({ type: 'error', name: 'TrackEnded', message: '麦克风输入已中断' });
            };
          }
          post({ type: 'started', sampleRate: ctx.sampleRate });
        } catch (e) {
          if (!stopped) {
            post({ type: 'error', name: e?.name || 'Error', message: e?.message || String(e) });
          }
          window.stopMic();
        }
      };
    })();
    </script>
    """
}

extension WebAudioSource: WKUIDelegate, WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let allow = self.webView === webView
            && origin.host == "wooc.invalid"
            && origin.protocol == "https"
            && frame.isMainFrame
            && type == .microphone
        decisionHandler(allow ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        isPageLoaded = true
        if startRequested {
            webView.evaluateJavaScript("window.startMic?.()")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView else { return }
        if startContinuation != nil {
            failStart("录音组件加载失败", resetWebView: true)
        } else {
            teardownWebView()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView else { return }
        if startContinuation != nil {
            failStart("录音组件加载失败", resetWebView: true)
        } else {
            teardownWebView()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        if startContinuation != nil || onError != nil {
            reportRuntimeError("录音进程异常退出，请重试", resetWebView: true)
        } else {
            teardownWebView()
        }
    }
}

@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WebAudioSource?

    init(target: WebAudioSource) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.handle(message: message)
    }
}
