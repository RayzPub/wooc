use std::{
    fs::{self, OpenOptions},
    io::Write,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Mutex,
    },
    time::{Instant, SystemTime, UNIX_EPOCH},
};

const MAX_LOG_BYTES: u64 = 256 * 1024;
const KEEP_LOG_BYTES: usize = 128 * 1024;

static LOCK: Mutex<()> = Mutex::new(());
static ENABLED: AtomicBool = AtomicBool::new(false);
static NEXT_SESSION: AtomicU64 = AtomicU64::new(1);

pub fn set_enabled(on: bool) {
    ENABLED.store(on, Ordering::Relaxed);
}

pub fn is_enabled() -> bool {
    ENABLED.load(Ordering::Relaxed)
}

pub struct SessionLog {
    id: u64,
    started: Instant,
}

impl SessionLog {
    pub fn new() -> Self {
        Self {
            id: NEXT_SESSION.fetch_add(1, Ordering::Relaxed),
            started: Instant::now(),
        }
    }

    pub fn log(&self, msg: impl AsRef<str>) {
        if !is_enabled() {
            return;
        }
        let ms = self.started.elapsed().as_millis();
        write_line(&format!("[s{} +{ms}ms] {}", self.id, msg.as_ref()));
    }
}

pub fn event(tag: &str, msg: impl AsRef<str>) {
    if !is_enabled() {
        return;
    }
    write_line(&format!("[{tag}] {}", msg.as_ref()));
}

pub fn path() -> PathBuf {
    #[cfg(windows)]
    if let Some(root) = std::env::var_os("LOCALAPPDATA") {
        return PathBuf::from(root).join("wooc").join("wooc.log");
    }
    #[cfg(target_os = "macos")]
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home)
            .join("Library")
            .join("Logs")
            .join("wooc")
            .join("wooc.log");
    }
    std::env::temp_dir().join("wooc.log")
}

pub fn snippet(s: &str, max_chars: usize) -> String {
    let cleaned: String = s
        .chars()
        .map(|c| match c {
            '\n' | '\r' | '\t' => ' ',
            _ if c.is_control() => ' ',
            _ => c,
        })
        .collect();
    let count = cleaned.chars().count();
    if count <= max_chars {
        cleaned
    } else {
        let head: String = cleaned.chars().take(max_chars).collect();
        format!("{head}...(len={count})")
    }
}

fn timestamp_utc() -> String {
    let dur = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let total_secs = dur.as_secs();
    let millis = dur.subsec_millis();
    let days = (total_secs / 86_400) as i64;
    let secs_of_day = total_secs % 86_400;
    let hour = secs_of_day / 3600;
    let min = (secs_of_day % 3600) / 60;
    let sec = secs_of_day % 60;
    // Civil date from days since 1970-01-01 (Howard Hinnant algorithm).
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    format!("{year:04}-{m:02}-{d:02} {hour:02}:{min:02}:{sec:02}.{millis:03}Z")
}

fn write_line(body: &str) {
    let Ok(_guard) = LOCK.lock() else { return };
    let dest = path();
    if let Some(parent) = dest.parent() {
        let _ = fs::create_dir_all(parent);
    }
    if let Ok(meta) = fs::metadata(&dest) {
        if meta.len() > MAX_LOG_BYTES {
            if let Ok(bytes) = fs::read(&dest) {
                let start = bytes.len().saturating_sub(KEEP_LOG_BYTES);
                let slice = &bytes[start..];
                let aligned = slice
                    .iter()
                    .position(|&b| b == b'\n')
                    .map(|p| &slice[p + 1..])
                    .unwrap_or(slice);
                let _ = fs::write(&dest, aligned);
            }
        }
    }
    let line = format!("[{}] {body}\n", timestamp_utc());
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(&dest) {
        let _ = file.write_all(line.as_bytes());
    }
}
