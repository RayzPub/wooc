use live::{Control, Host, SessionMode, Update};
use std::time::Duration;
use tokio::sync::mpsc;
use voice_core::memory::MemoryBook;
use voice_core::provider::Config;

type Result<T> = std::result::Result<T, &'static str>;

mod ending;
mod live;
mod log;

#[cfg_attr(windows, path = "../../platforms/windows/src/mod.rs")]
#[cfg_attr(target_os = "macos", path = "../../platforms/macos/src/mod.rs")]
mod platform;

pub use platform::run;

fn run_session(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    memory: MemoryBook,
    categories: Vec<&'static str>,
    controls: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    run_with_mode(
        host,
        key,
        cfg,
        SessionMode::Dictation { memory, categories },
        controls,
    )
}

fn run_memory_session(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    memory: MemoryBook,
    controls: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    run_with_mode(host, key, cfg, SessionMode::MemoryManager(memory), controls)
}

fn run_with_mode(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    mode: SessionMode,
    controls: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "连接服务不可用")?;
    rt.block_on(live::session_with_mode(host, key, cfg, mode, controls))
}
