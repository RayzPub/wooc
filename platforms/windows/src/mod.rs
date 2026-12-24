use super::*;
use std::sync::mpsc as stdchan;

#[cfg(test)]
#[path = "../tests/live_fixture.rs"]
mod live_fixture;

mod audio;
mod field;
mod store;
mod ui;

pub use audio::Speaker;
pub use ui::run;

struct Desktop {
    field: field::Field,
    mic: Option<audio::Mic>,
    tx: stdchan::Sender<Update>,
}
impl Host for Desktop {
    fn current(&self) -> bool {
        self.field.current()
    }
    fn write(&mut self, e: &voice_core::editor::Effect) -> Result<()> {
        let res = self.field.apply(e);
        match &res {
            Ok(()) => log::event("win.field", format!("write ok effect={e:?}")),
            Err(err) => log::event("win.field", format!("write err={err} effect={e:?}")),
        }
        res
    }
    fn frame(&mut self) -> Result<Option<Vec<u8>>> {
        self.mic.as_mut().ok_or("麦克风已关闭")?.frame()
    }
    fn notify(&mut self, u: Update) {
        let _ = self.tx.send(u);
    }
    fn start(&mut self) -> Result<()> {
        if self.mic.is_none() {
            self.mic = Some(audio::Mic::start()?);
        }
        self.notify(Update::Ready);
        Ok(())
    }
    fn stop(&mut self) {
        if self.mic.take().is_some() {
            self.notify(Update::Stopped);
        }
    }
    fn save_memory(&mut self, book: &MemoryBook) -> Result<()> {
        store::save_memory(book)
    }
}

struct MemoryHost {
    mic: Option<audio::Mic>,
    tx: stdchan::Sender<Update>,
}
impl Host for MemoryHost {
    fn current(&self) -> bool {
        true
    }
    fn write(&mut self, _e: &voice_core::editor::Effect) -> Result<()> {
        Ok(())
    }
    fn frame(&mut self) -> Result<Option<Vec<u8>>> {
        self.mic.as_mut().ok_or("麦克风已关闭")?.frame()
    }
    fn notify(&mut self, u: Update) {
        let _ = self.tx.send(u);
    }
    fn start(&mut self) -> Result<()> {
        if self.mic.is_none() {
            self.mic = Some(audio::Mic::start()?);
        }
        self.notify(Update::Ready);
        Ok(())
    }
    fn stop(&mut self) {
        if self.mic.take().is_some() {
            self.notify(Update::Stopped);
        }
    }
    fn clipboard(&mut self) -> Option<String> {
        read_clipboard_text()
    }
    fn save_memory(&mut self, book: &MemoryBook) -> Result<()> {
        store::save_memory(book)
    }
}

fn read_clipboard_text() -> Option<String> {
    use windows_sys::Win32::System::{
        DataExchange::{CloseClipboard, GetClipboardData, OpenClipboard},
        Memory::{GlobalLock, GlobalUnlock},
    };
    const CF_UNICODETEXT: u32 = 13;
    unsafe {
        if OpenClipboard(std::ptr::null_mut()) == 0 {
            return None;
        }
        let result = (|| {
            let handle = GetClipboardData(CF_UNICODETEXT);
            if handle.is_null() {
                return None;
            }
            let ptr = GlobalLock(handle as _) as *const u16;
            if ptr.is_null() {
                return None;
            }
            let mut len = 0usize;
            while len < 4096 && *ptr.add(len) != 0 {
                len += 1;
            }
            let text = String::from_utf16_lossy(std::slice::from_raw_parts(ptr, len));
            GlobalUnlock(handle as _);
            Some(text)
        })();
        CloseClipboard();
        result
    }
}

fn foreground_app_hint() -> (String, String) {
    use windows_sys::Win32::{
        Foundation::CloseHandle,
        System::Threading::{
            OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION,
        },
        UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowTextW, GetWindowThreadProcessId},
    };
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.is_null() {
            return (String::new(), String::new());
        }
        let mut title_buf = [0u16; 256];
        let tlen = GetWindowTextW(hwnd, title_buf.as_mut_ptr(), title_buf.len() as i32);
        let title = if tlen > 0 {
            String::from_utf16_lossy(&title_buf[..tlen as usize])
        } else {
            String::new()
        };
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, &mut pid);
        let mut app = String::new();
        if pid != 0 {
            let proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if !proc.is_null() {
                let mut path_buf = [0u16; 512];
                let mut size = path_buf.len() as u32;
                if QueryFullProcessImageNameW(proc, 0, path_buf.as_mut_ptr(), &mut size) != 0 {
                    let full = String::from_utf16_lossy(&path_buf[..size as usize]);
                    app = full.rsplit(['\\', '/']).next().unwrap_or(&full).to_string();
                }
                CloseHandle(proc);
            }
        }
        (app, title)
    }
}

struct Worker {
    tx: mpsc::UnboundedSender<Control>,
    rx: stdchan::Receiver<Update>,
}
impl Worker {
    fn spawn() -> Result<Self> {
        let target = field::Target::current().ok_or("请先点进输入框")?;
        Self::spawn_for(target)
    }
    fn spawn_for(target: field::Target) -> Result<Self> {
        let (app_name, win_title) = foreground_app_hint();
        let categories = voice_core::memory::infer_categories(&app_name, &win_title);
        let (tx, controls) = mpsc::unbounded_channel();
        let (events, rx) = stdchan::channel();
        std::thread::spawn(move || {
            use windows::Win32::System::Com::*;
            let result = (|| -> Result<&'static str> {
                // Open the microphone immediately before COM / UIA Field::bind / store I/O
                // so speech starting right after clicking the orb is captured without gap.
                let mic = audio::Mic::start()?;
                let _ = events.send(Update::Ready);
                unsafe {
                    CoInitializeEx(None, COINIT_MULTITHREADED)
                        .ok()
                        .map_err(|_| "输入服务不可用")?
                }
                struct Com;
                impl Drop for Com {
                    fn drop(&mut self) {
                        unsafe { CoUninitialize() }
                    }
                }
                let _com = Com;
                let cfg = store::config();
                let memory = store::memory();
                log::set_enabled(cfg.debug_log);
                let field = match field::Field::bind(target) {
                    Ok(f) => {
                        log::event("win.worker", "Field::bind ok");
                        f
                    }
                    Err(e) => {
                        log::event("win.worker", format!("Field::bind err={e}"));
                        return Err(e);
                    }
                };
                let mut host = Desktop {
                    field,
                    tx: events.clone(),
                    mic: Some(mic),
                };
                let key = store::key()?;
                run_session(&mut host, key, cfg, memory, categories, controls)
            })();
            log::event(
                "win.worker",
                match &result {
                    Ok(msg) => format!("session ended ok=\"{msg}\""),
                    Err(err) => format!("session ended err=\"{err}\""),
                },
            );
            let _ = events.send(Update::Closed(result.unwrap_or_else(|e| e).into()));
        });
        Ok(Self { tx, rx })
    }
    fn spawn_memory() -> Result<Self> {
        let key = store::key()?;
        let (tx, controls) = mpsc::unbounded_channel();
        let (events, rx) = stdchan::channel();
        std::thread::spawn(move || {
            use windows::Win32::System::Com::*;
            let result = (|| -> Result<&'static str> {
                let mic = audio::Mic::start()?;
                let _ = events.send(Update::Ready);
                unsafe {
                    CoInitializeEx(None, COINIT_MULTITHREADED)
                        .ok()
                        .map_err(|_| "音频服务不可用")?
                }
                struct Com;
                impl Drop for Com {
                    fn drop(&mut self) {
                        unsafe { CoUninitialize() }
                    }
                }
                let _com = Com;
                let cfg = store::config();
                let memory = store::memory();
                log::set_enabled(cfg.debug_log);
                let mut host = MemoryHost {
                    tx: events.clone(),
                    mic: Some(mic),
                };
                run_memory_session(&mut host, key, cfg, memory, controls)
            })();
            log::event(
                "win.memory",
                match &result {
                    Ok(msg) => format!("memory session ended ok=\"{msg}\""),
                    Err(err) => format!("memory session ended err=\"{err}\""),
                },
            );
            let _ = events.send(Update::Closed(result.unwrap_or_else(|e| e).into()));
        });
        Ok(Self { tx, rx })
    }
}
