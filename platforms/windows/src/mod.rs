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
        self.mic = Some(audio::Mic::start()?);
        self.notify(Update::Ready);
        Ok(())
    }
    fn stop(&mut self) {
        if self.mic.take().is_some() {
            self.notify(Update::Stopped);
        }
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
        let (tx, controls) = mpsc::unbounded_channel();
        let (events, rx) = stdchan::channel();
        std::thread::spawn(move || {
            use windows::Win32::System::Com::*;
            let result = (|| -> Result<&'static str> {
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
                    mic: None,
                };
                let key = store::key()?;
                run_session(&mut host, key, cfg, controls)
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
}
