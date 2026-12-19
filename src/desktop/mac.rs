use super::*;
use std::cell::Cell;
use std::ffi::{c_char, CStr, CString};
use std::time::Instant;
use voice_core::editor::Effect;

// AppKit owns one session at a time. Native callbacks copy their arguments
// before returning; the worker never holds a pointer to an AppKit object.
extern "C" {
    fn dv_run();
    fn dv_current() -> bool;
    fn dv_replace(text: *const c_char) -> bool;
    fn dv_mic_start() -> bool;
    fn dv_mic_stop();
    fn dv_frame(out: *mut u8, capacity: usize) -> i32;
    fn dv_event(kind: i32, level: i32, text: *const c_char);
    fn dv_speaker_open() -> bool;
    fn dv_speaker_play(data: *const u8, len: usize) -> i32;
    fn dv_speaker_close();
}

pub struct Speaker;
impl Speaker {
    pub fn open() -> Result<Self> {
        if !unsafe { dv_speaker_open() } {
            return Err("无法打开扬声器，已切换到文字回复");
        }
        Ok(Self)
    }
    pub fn play(&mut self, pcm: Vec<u8>) -> Result<()> {
        let queued = unsafe { dv_speaker_play(pcm.as_ptr(), pcm.len()) };
        if queued < 0 {
            return Err("播放中断，已切换到文字回复");
        }
        Ok(())
    }
}
impl Drop for Speaker {
    fn drop(&mut self) {
        unsafe { dv_speaker_close() }
    }
}

pub fn run() {
    unsafe { dv_run() }
}

#[derive(Default)]
struct Mac {
    checked: Cell<Option<Instant>>,
    recording: bool,
}
impl Host for Mac {
    fn current(&self) -> bool {
        // AX reads are synchronous cross-process calls. Writes and microphone
        // startup always recheck independently of this periodic focus check.
        if self
            .checked
            .get()
            .is_some_and(|t| t.elapsed() < Duration::from_millis(100))
        {
            return true;
        }
        let ok = unsafe { dv_current() };
        self.checked.set(ok.then(Instant::now));
        ok
    }
    fn write(&mut self, effect: &Effect) -> Result<()> {
        let Effect::ReplaceOwned { text } = effect else {
            return Err("输入框不支持此操作");
        };
        CString::new(text.as_str())
            .is_ok_and(|s| unsafe { dv_replace(s.as_ptr()) })
            .then_some(())
            .ok_or("无法确认写入位置，请核对最后一句")
    }
    fn start(&mut self) -> Result<()> {
        if !unsafe { dv_current() } {
            return Err("输入位置已变化");
        }
        if !unsafe { dv_mic_start() } {
            return Err("无法启动麦克风，请检查录音设备");
        }
        self.recording = true;
        self.notify(Update::Ready);
        Ok(())
    }
    fn stop(&mut self) {
        if self.recording {
            unsafe { dv_mic_stop() }
            self.recording = false;
            self.notify(Update::Stopped);
        }
    }
    fn frame(&mut self) -> Result<Option<Vec<u8>>> {
        let mut pcm = vec![0; 1920];
        match unsafe { dv_frame(pcm.as_mut_ptr(), pcm.len()) } {
            0 => Ok(None),
            1920 => Ok(Some(pcm)),
            _ => Err("录音中断，请检查设备或网络"),
        }
    }
    fn notify(&mut self, update: Update) {
        let (kind, level, text) = match update {
            Update::Ready => (1, 0, String::new()),
            Update::Level(n) => (2, n, String::new()),
            Update::Status(s) => (3, 0, s),
            Update::Closed(s) => (4, 0, s),
            Update::Stopped => (5, 0, String::new()),
        };
        let text = CString::new(text).unwrap_or_default();
        unsafe { dv_event(kind, level, text.as_ptr()) }
    }
}

type Sender = mpsc::UnboundedSender<Control>;

unsafe fn string(p: *const c_char) -> String {
    CStr::from_ptr(p).to_string_lossy().into_owned()
}

#[no_mangle]
unsafe extern "C" fn dv_valid(
    key: *const c_char,
    model: *const c_char,
    editor: *const c_char,
) -> bool {
    let k = string(key);
    (k.starts_with("sk-")
        && (19..=515).contains(&k.len())
        && k.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b)))
        && config(model, editor).start().is_ok()
}

unsafe fn config(model: *const c_char, editor: *const c_char) -> Config {
    Config {
        model: string(model),
        editor: string(editor),
        play_replies: false,
        ..Config::default()
    }
}

#[no_mangle]
unsafe extern "C" fn dv_begin(
    key: *const c_char,
    model: *const c_char,
    editor: *const c_char,
    play_replies: bool,
    eagerness: i32,
    idle: i32,
    limit: i32,
) -> *mut Sender {
    let key = string(key);
    let mut cfg = config(model, editor);
    cfg.play_replies = play_replies;
    cfg.reply_percent = eagerness.clamp(0, 100) as u8;
    cfg.idle_secs = idle.clamp(5, 60) as u8;
    cfg.limit_secs = limit.clamp(30, 180) as u8;
    let (tx, rx) = mpsc::unbounded_channel();
    std::thread::spawn(move || {
        let mut host = Mac::default();
        let result = run_session(&mut host, key, cfg, rx);
        host.notify(Update::Closed(result.unwrap_or_else(|e| e).into()));
    });
    Box::into_raw(Box::new(tx))
}

// Main thread only. The Closed event releases the handle exactly once.
#[no_mangle]
unsafe extern "C" fn dv_control(handle: *mut Sender, finish: bool) {
    let _ = (*handle).send(if finish {
        Control::Finish
    } else {
        Control::Cancel
    });
}

#[no_mangle]
unsafe extern "C" fn dv_release(handle: *mut Sender) {
    drop(Box::from_raw(handle));
}
