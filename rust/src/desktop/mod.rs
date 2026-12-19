use voice_core::provider::Config;
type Result<T> = std::result::Result<T, &'static str>;
mod ending;
mod live;
#[cfg(target_os = "macos")]
mod mac;
#[cfg(target_os = "macos")]
use mac as audio;
#[cfg(target_os = "macos")]
pub use mac::run;
#[cfg(windows)]
mod audio;
#[cfg(windows)]
mod field;
#[cfg(windows)]
mod store;
#[cfg(windows)]
mod ui;
use live::{Control, Host, Update};
#[cfg(windows)]
use std::sync::mpsc as stdchan;
use std::time::Duration;
use tokio::sync::mpsc;
#[cfg(windows)]
pub use ui::run;
#[cfg(windows)]
struct Desktop {
    field: field::Field,
    mic: Option<audio::Mic>,
    tx: stdchan::Sender<Update>,
}
#[cfg(windows)]
impl Host for Desktop {
    fn current(&self) -> bool {
        self.field.current()
    }
    fn write(&mut self, e: &voice_core::editor::Effect) -> Result<()> {
        self.field.apply(e)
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
fn run_session(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    controls: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "连接服务不可用")?;
    rt.block_on(live::session(host, key, cfg, controls))
}

#[cfg(windows)]
struct Worker {
    tx: mpsc::UnboundedSender<Control>,
    rx: stdchan::Receiver<Update>,
}
#[cfg(windows)]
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
                let field = field::Field::bind(target)?;
                let mut host = Desktop {
                    field,
                    tx: events.clone(),
                    mic: None,
                };
                let key = store::key()?;
                run_session(&mut host, key, store::config(), controls)
            })();
            let _ = events.send(Update::Closed(result.unwrap_or_else(|e| e).into()));
        });
        Ok(Self { tx, rx })
    }
}
