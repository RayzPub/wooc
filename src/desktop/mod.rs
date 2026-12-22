use live::{Control, Host, Update};
use std::time::Duration;
use tokio::sync::mpsc;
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
    controls: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "连接服务不可用")?;
    rt.block_on(live::session(host, key, cfg, controls))
}
