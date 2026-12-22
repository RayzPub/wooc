use super::*;
mod preferences;
mod tray;
use std::{
    mem::zeroed,
    ptr::{null, null_mut},
};
use voice_core::toolbar::{Bar, Frame};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{DragDetect, ReleaseCapture};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::{LibraryLoader::GetModuleHandleW, Threading::CreateMutexW},
    UI::{HiDpi::*, WindowsAndMessaging::*},
};
fn w(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}
unsafe fn text(h: HWND) -> String {
    let mut b = [0u16; 1024];
    let n = GetWindowTextW(h, b.as_mut_ptr(), 1024);
    String::from_utf16_lossy(&b[..n as usize]).trim().to_owned()
}
const CLICK: u32 = WM_APP + 1;
const RESTORE: u32 = WM_APP + 4;
const TRAY_CLICK: u32 = WM_APP + 5;
static TASKBAR: std::sync::OnceLock<u32> = std::sync::OnceLock::new();
unsafe extern "system" fn proc(h: HWND, m: u32, a: usize, b: isize) -> isize {
    let bar = GetWindowLongW(h, GWL_EXSTYLE) & WS_EX_NOACTIVATE as i32 != 0;
    match m {
        tray::EVENT if matches!(b as u32, WM_LBUTTONUP | WM_RBUTTONUP) => {
            // Sent callbacks bypass the outer message loop. Queue them for the UI state.
            PostMessageW(h, TRAY_CLICK, a, b);
            return 0;
        }
        _ if m != 0 && TASKBAR.get() == Some(&m) => {
            PostMessageW(h, RESTORE, 0, 0);
            return 0;
        }
        WM_NCHITTEST if bar && !GetWindow(h, GW_OWNER).is_null() => return HTTRANSPARENT as isize,
        WM_PAINT if !bar => {
            preferences::paint(h);
            return 0;
        }
        WM_DRAWITEM if !bar => {
            preferences::button(h, b);
            return 1;
        }
        WM_ERASEBKGND => return 1,
        WM_LBUTTONDOWN if !bar => {
            if (b >> 16) as i32 * 96 < 60 * GetDpiForWindow(h) as i32 {
                ReleaseCapture();
                SendMessageW(h, WM_NCLBUTTONDOWN, HTCAPTION as usize, 0);
            }
            return 0;
        }
        WM_MOUSEACTIVATE if bar => return MA_NOACTIVATE as isize,
        WM_LBUTTONDOWN if bar => {
            let mut p = zeroed();
            GetCursorPos(&mut p);
            if DragDetect(h, p) != 0 {
                ReleaseCapture();
                SendMessageW(h, WM_NCLBUTTONDOWN, HTCAPTION as usize, 0);
            } else {
                PostMessageW(h, CLICK, 0, 0);
            }
            return 0;
        }
        WM_RBUTTONDOWN | WM_RBUTTONUP | WM_CONTEXTMENU if bar => return 0,
        WM_HSCROLL if !bar => {
            InvalidateRect(h, null(), 0);
            return 0;
        }
        WM_COMMAND if !bar => {
            if a >> 16 == 0 {
                PostMessageW(h, CLICK, a & 65535, 0);
            } else if matches!(a >> 16, 256 | 512) {
                InvalidateRect(h, null(), 0);
            }
            return 0;
        }
        WM_CLOSE if !bar => {
            PostMessageW(h, CLICK, 100, 0);
            return 0;
        }
        WM_DESTROY if bar && GetWindow(h, GW_OWNER).is_null() => {
            PostQuitMessage(0);
            return 0;
        }
        _ => {}
    }
    DefWindowProcW(h, m, a, b)
}
unsafe fn setup(h: HWND, id: usize) -> Result<bool> {
    let get = |n| text(GetDlgItem(h, n));
    match id {
        10 => {
            let cfg = Config {
                model: get(1),
                play_replies: SendMessageW(GetDlgItem(h, 4), BM_GETCHECK, 0, 0) == 1,
                debug_log: SendMessageW(GetDlgItem(h, 8), BM_GETCHECK, 0, 0) == 1,
                reply_percent: preferences::value(h, 5),
                idle_secs: preferences::value(h, 6),
                limit_secs: preferences::value(h, 7),
                ..store::config()
            };
            cfg.start()?;
            let key = get(3);
            if !key.is_empty() {
                store::set_key(&key)?
            } else {
                store::key()?;
            }
            store::save("settings", &cfg)?;
            log::set_enabled(cfg.debug_log);
        }
        11 => {
            if MessageBoxW(
                h,
                w("删除此账户保存的 API Key？").as_ptr(),
                w("wooc").as_ptr(),
                MB_YESNO,
            ) != IDYES
            {
                return Ok(false);
            }
            store::delete()?;
        }
        100 => {}
        _ => return Ok(false),
    }
    SetWindowTextW(GetDlgItem(h, 3), w("").as_ptr());
    Ok(true)
}
fn bar_left(anchor: i32, width: i32, left: i32, right: i32) -> i32 {
    (anchor - width / 2).clamp(left, (right - width).max(left))
}

#[test]
fn capsule_stays_on_screen_and_returns_to_anchor() {
    assert_eq!(bar_left(25, 144, 0, 1920), 0);
    assert_eq!(bar_left(1895, 144, 0, 1920), 1776);
    assert_eq!(bar_left(1895, 50, 0, 1920), 1870);
    assert_eq!(bar_left(-500, 144, -1920, 0), -572);
}

pub fn run() {
    unsafe {
        let lock = CreateMutexW(null(), 0, w("Local\\wooc-1").as_ptr());
        if lock.is_null() || GetLastError() == ERROR_ALREADY_EXISTS {
            return;
        }
        SetProcessDPIAware();
        let dpi = GetDpiForSystem().max(96) as i32;
        let px = |n: i32| (n * dpi + 48) / 96;
        let class = w("WoocLiveRust");
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSW {
            lpfnWndProc: Some(proc),
            hInstance: instance,
            hIcon: LoadIconW(instance, 1 as *const u16),
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            lpszClassName: class.as_ptr(),
            hbrBackground: (COLOR_WINDOW + 1) as HBRUSH,
            ..zeroed()
        };
        if RegisterClassW(&wc) == 0 {
            return;
        }
        let mut area: RECT = zeroed();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut area as *mut RECT).cast(), 0);
        let bar = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED,
            class.as_ptr(),
            w("wooc · GPT Live").as_ptr(),
            WS_POPUP,
            (area.right - px(50)) / 2,
            area.bottom - px(100),
            px(50),
            px(50),
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        let prefs = CreateWindowExW(
            0,
            class.as_ptr(),
            w("wooc · 设置").as_ptr(),
            WS_POPUP | WS_CLIPCHILDREN,
            (area.right - px(400)) / 2,
            (area.bottom - px(preferences::HEIGHT)) / 2,
            px(400),
            px(preferences::HEIGHT),
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        if bar.is_null() || prefs.is_null() {
            return;
        }
        let font = preferences::create(prefs);
        TASKBAR.get_or_init(|| RegisterWindowMessageW(w("TaskbarCreated").as_ptr()));
        let side = px(50);
        let mut bar_width = side;
        let mut anchor = None;
        let mut last_left = 0;
        let clock = std::time::Instant::now();
        let mut last_tick = clock;
        let mut last_eyes = None;
        let mut expansion = 0.0_f32;
        let tip = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT | WS_EX_LAYERED,
            class.as_ptr(),
            w("").as_ptr(),
            WS_POPUP,
            0,
            0,
            0,
            0,
            bar,
            null_mut(),
            instance,
            null(),
        );
        let tray_icon = tray::Tray::new(bar);
        tray_icon.add();
        let mut worker: Option<Worker> = None;
        let mut restart = None;
        let mut status = String::new();
        let mut levels = [0; 7];
        let mut surface = None;
        let mut mode = 0;
        let mut tip_surface = None;
        let mut tip_until = std::time::Instant::now();
        let mut dirty = true;
        SetTimer(bar, 1, 30, None);
        ShowWindow(bar, SW_SHOWNOACTIVATE);
        let mut msg: MSG = zeroed();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            if msg.hwnd == bar && msg.message == RESTORE {
                tray_icon.add();
                continue;
            }
            if msg.hwnd == tip && msg.message == WM_PAINT {
                ValidateRect(tip, null());
                dirty = true;
                continue;
            }
            if msg.hwnd == bar && matches!(msg.message, tray::EVENT | TRAY_CLICK) {
                let action = match msg.lParam as u32 {
                    WM_LBUTTONUP => tray::SETTINGS,
                    WM_RBUTTONUP => tray::menu(bar, worker.is_some()),
                    _ => continue,
                };
                if action == tray::EXIT {
                    break;
                }
                if action == tray::FORCE {
                    restart = None;
                    if let Some(active) = &worker {
                        let _ = active.tx.send(Control::Cancel);
                    }
                    continue;
                }
                if action == tray::SETTINGS && worker.is_none() {
                    ShowWindow(bar, SW_HIDE);
                    if IsWindowVisible(prefs) == 0 {
                        preferences::show(prefs)
                    } else {
                        SetForegroundWindow(prefs);
                    }
                }
                continue;
            }
            if IsWindowVisible(prefs) != 0
                && msg.message == WM_KEYDOWN
                && matches!(msg.wParam, 13 | 27)
            {
                let id = GetDlgCtrlID(windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus());
                let action = if msg.wParam == 27 {
                    100
                } else if matches!(id, 11 | 100) {
                    id
                } else {
                    10
                };
                PostMessageW(prefs, CLICK, action as usize, 0);
                continue;
            }
            if msg.message == CLICK && msg.hwnd == prefs {
                match setup(prefs, msg.wParam) {
                    Ok(true) => {
                        status.clear();
                        ShowWindow(prefs, SW_HIDE);
                        ShowWindow(bar, SW_SHOWNOACTIVATE);
                        dirty = true;
                    }
                    Err(e) => {
                        MessageBoxW(prefs, w(e).as_ptr(), w("wooc").as_ptr(), MB_OK);
                    }
                    _ => {}
                }
                continue;
            }
            if msg.message == CLICK && msg.hwnd == bar {
                if let Some(active) = worker.as_ref() {
                    match mode {
                        1 | 2 => {
                            let ctl = if mode == 1 {
                                Control::Cancel
                            } else {
                                Control::Finish
                            };
                            mode = if mode == 1 { 3 } else { 4 };
                            let _ = active.tx.send(ctl);
                        }
                        3 | 4 => {
                            restart = if restart.is_some() {
                                None
                            } else {
                                field::Target::current()
                            };
                        }
                        _ => continue,
                    }
                } else if store::key().is_err() {
                    ShowWindow(bar, SW_HIDE);
                    preferences::show(prefs);
                } else {
                    status.clear();
                    levels = [0; 7];
                    tip_until = std::time::Instant::now() + Duration::from_secs(6);
                    match Worker::spawn() {
                        Ok(active) => {
                            worker = Some(active);
                            mode = 1
                        }
                        Err(e) => status = e.into(),
                    }
                }
                dirty = true;
            }
            if msg.hwnd == bar && matches!(msg.message, WM_TIMER | WM_PAINT | CLICK) {
                if msg.message == WM_PAINT {
                    ValidateRect(bar, null());
                    dirty = true
                }
                if IsWindowVisible(bar) != 0 {
                    while let Some(ref active) = worker {
                        match active.rx.try_recv() {
                            Ok(Update::Ready) => {
                                if mode == 1 {
                                    mode = 2
                                }
                            }
                            Ok(Update::Stopped) => mode = 3,
                            Ok(Update::Status(s)) => {
                                status = s;
                                tip_until = std::time::Instant::now() + Duration::from_secs(12);
                            }
                            Ok(Update::Level(n)) => {
                                levels.rotate_left(1);
                                levels[6] = n;
                            }
                            Ok(Update::Closed(s)) => {
                                tip_until = std::time::Instant::now() + Duration::from_secs(6);
                                status = s;
                                mode = 0;
                                worker = None;
                                if let Some(target) = restart.take() {
                                    if status.is_empty() && field::Target::current() == Some(target)
                                    {
                                        match Worker::spawn_for(target) {
                                            Ok(active) => {
                                                levels.fill(0);
                                                worker = Some(active);
                                                mode = 1;
                                            }
                                            Err(e) => status = e.into(),
                                        }
                                    } else if status.is_empty() {
                                        status = "输入位置已变化，未重新开启".into();
                                    }
                                }
                            }
                            Err(stdchan::TryRecvError::Disconnected) => {
                                restart = None;
                                tip_until = std::time::Instant::now() + Duration::from_secs(6);
                                worker = None;
                                mode = 0;
                                status = "连接中断".into()
                            }
                            Err(_) => break,
                        }
                        dirty = true;
                    }
                    let now = std::time::Instant::now();
                    let listening = matches!(mode, 2 | 4);
                    let step = now.duration_since(last_tick).as_secs_f32().min(0.05) / 0.22;
                    last_tick = now;
                    expansion = (expansion + if listening { step } else { -step }).clamp(0., 1.);
                    let ease = expansion * expansion * (3. - 2. * expansion);
                    let width = side + ((px(144) - side) as f32 * ease).round() as i32;
                    if width != bar_width {
                        let mut r = zeroed();
                        GetWindowRect(bar, &mut r);
                        // Preserve the original center even when expansion hits a screen edge.
                        if anchor.is_none() || r.left != last_left {
                            anchor = Some(r.left + bar_width / 2);
                        }
                        let mut monitor: MONITORINFO = zeroed();
                        monitor.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
                        GetMonitorInfoW(
                            MonitorFromWindow(bar, MONITOR_DEFAULTTONEAREST),
                            &mut monitor,
                        );
                        let work = monitor.rcWork;
                        last_left = bar_left(anchor.unwrap(), width, work.left, work.right);
                        SetWindowPos(
                            bar,
                            null_mut(),
                            last_left,
                            r.top,
                            width,
                            side,
                            SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOCOPYBITS,
                        );
                        bar_width = width;
                        if width == side {
                            anchor = None;
                        }
                        dirty = true;
                    }
                    if !tip.is_null() {
                        let message = match mode {
                            3 | 4 if restart.is_some() => "处理后开启，点击取消",
                            1 | 3 | 4 => "",
                            _ if std::time::Instant::now() < tip_until => status.as_str(),
                            _ => "",
                        };
                        if message.is_empty() {
                            if IsWindowVisible(tip) != 0 {
                                ShowWindow(tip, SW_HIDE);
                            }
                        } else if dirty {
                            let mut r = zeroed();
                            GetWindowRect(bar, &mut r);
                            let mut monitor: MONITORINFO = zeroed();
                            monitor.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
                            GetMonitorInfoW(
                                MonitorFromWindow(bar, MONITOR_DEFAULTTONEAREST),
                                &mut monitor,
                            );
                            let work = monitor.rcWork;
                            let count = message.chars().count() as i32;
                            let width = px(32 + 15 * count.clamp(6, 22));
                            let height = px(20 + 23 * ((count + 21) / 22).clamp(1, 5));
                            let x = (r.left + (bar_width - width) / 2)
                                .clamp(work.left, (work.right - width).max(work.left));
                            let y = if r.top - px(8) - height >= work.top {
                                r.top - px(8) - height
                            } else {
                                r.bottom + px(8)
                            };
                            SetWindowPos(
                                tip,
                                HWND_TOPMOST,
                                x,
                                y,
                                width,
                                height,
                                SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOREDRAW,
                            );
                            let f = Frame::for_window(
                                windows::Win32::Foundation::HWND(tip),
                                width as u32,
                                height as u32,
                                dpi as u32,
                                0,
                                0,
                                [0; 7],
                            );
                            let _ = Bar::render(&mut tip_surface, &f, message);
                        }
                    }
                    if dirty || msg.message == WM_TIMER {
                        let f = Frame::for_window(
                            windows::Win32::Foundation::HWND(bar),
                            bar_width as u32,
                            side as u32,
                            dpi as u32,
                            if mode == 4 { 2 } else { mode },
                            clock.elapsed().as_millis() as u32,
                            levels,
                        );
                        let eyes = f.eyes();
                        if dirty || mode != 0 || last_eyes != Some(eyes) {
                            dirty = Bar::render(&mut surface, &f, "").is_err();
                            last_eyes = Some(eyes);
                        }
                    }
                }
                continue;
            }
            if IsWindowVisible(prefs) != 0 && IsDialogMessageW(prefs, &msg) != 0 {
                continue;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        drop(worker);
        drop(tray_icon);
        drop(tip_surface);
        drop(surface);
        DestroyWindow(bar);
        DestroyWindow(prefs);
        DeleteObject(font);
        CloseHandle(lock);
    }
}

#[test]
#[ignore = "opens a temporary local edit control on the interactive desktop"]
fn native_window() {
    unsafe {
        // A single-line edit without horizontal scrolling may silently
        // truncate EM_REPLACESEL even below its character limit.
        let narrow = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w("EDIT").as_ptr(),
            w("").as_ptr(),
            WS_POPUP | WS_BORDER,
            20,
            20,
            180,
            44,
            null_mut(),
            null_mut(),
            GetModuleHandleW(null()),
            null(),
        );
        assert!(!narrow.is_null());
        windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(narrow);
        let mut limited = field::Field::bind(field::Target::current().unwrap()).unwrap();
        let long = "单次插入".repeat(60);
        assert_eq!(
            limited.apply(&voice_core::editor::Effect::ReplaceOwned { text: long.clone() }),
            Err("输入框只接收了部分文字，请核对最后一句")
        );
        let truncated = text(narrow);
        assert!(!truncated.is_empty() && truncated != long && long.starts_with(&truncated));
        DestroyWindow(narrow);
        let h = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w("EDIT").as_ptr(),
            w("前后").as_ptr(),
            WS_POPUP | WS_BORDER | ES_AUTOHSCROLL as u32,
            20,
            20,
            280,
            44,
            null_mut(),
            null_mut(),
            GetModuleHandleW(null()),
            null(),
        );
        assert!(!h.is_null());
        windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(h);
        let t = field::Target::current().unwrap();
        assert_eq!(
            windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus(),
            h
        );
        SendMessageW(h, 0xb1, 1, 1);
        let mut f = field::Field::bind(t).unwrap();
        for s in [
            "首都是悉尼。",
            "首都是悉尼。周三出发。",
            "首都是堪培拉。周三出发。",
            "首都是堪培拉。周三出发。🙂请带护照。",
            "首都是堪培拉。周三出发。",
            "",
        ] {
            f.apply(&voice_core::editor::Effect::ReplaceOwned { text: s.into() })
                .unwrap_or_else(|e| {
                    panic!(
                        "{e}: expected 前{s}后, got {}, selection {:#x}",
                        text(h),
                        SendMessageW(h, 0xb0, 0, 0)
                    )
                });
            assert_eq!(text(h), format!("前{s}后"));
            let caret = 1 + s.encode_utf16().count();
            assert_eq!(SendMessageW(h, 0xb0, 0, 0) as usize, caret | (caret << 16));
        }
        SendMessageW(h, 0xc5, 4, 0);
        assert_eq!(
            f.apply(&voice_core::editor::Effect::ReplaceOwned {
                text: "超过限制".into()
            }),
            Err("本次写入会超过输入框字数上限，已停止")
        );
        assert_eq!(text(h), "前后");
        SendMessageW(h, 0xc5, 100, 0);
        SendMessageW(h, 0xb1, 0, 1);
        assert!(f
            .apply(&voice_core::editor::Effect::ReplaceOwned {
                text: "拒绝".into()
            })
            .is_err());
        assert!(field::Field::bind(t).is_err());
        assert_eq!(text(h), "前后");
        SetWindowLongW(h, GWL_EXSTYLE, (WS_EX_TOOLWINDOW | WS_EX_LAYERED) as i32);
        let mut surface = None;
        for mode in 0..=3 {
            let frame = Frame::for_window(
                windows::Win32::Foundation::HWND(h),
                370,
                164,
                96,
                mode,
                0,
                [50; 7],
            );
            let icon = Frame::for_window(
                windows::Win32::Foundation::HWND(h),
                if mode == 2 { 144 } else { 50 },
                50,
                96,
                mode,
                0,
                [50; 7],
            );
            Bar::render(&mut surface, &icon, "").unwrap();
            Bar::render(&mut surface, &frame, "合成测试").unwrap();
        }
        drop(surface);
        DestroyWindow(h);
    }
}
