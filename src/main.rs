#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
#[cfg(any(windows, target_os = "macos"))]
mod desktop;
#[cfg(any(windows, target_os = "macos"))]
fn main() {
    desktop::run()
}
#[cfg(not(any(windows, target_os = "macos")))]
fn main() {
    eprintln!("DesktopVoice requires Windows or macOS.")
}
