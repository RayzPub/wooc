use super::*;
use voice_core::provider::Eagerness;
use windows_sys::Win32::UI::{
    Controls::{
        InitCommonControlsEx, DRAWITEMSTRUCT, EM_SETCUEBANNER, ICC_BAR_CLASSES,
        INITCOMMONCONTROLSEX, ODS_FOCUS, ODS_SELECTED, TBM_SETPOS, TBM_SETRANGEMAX,
        TBM_SETRANGEMIN, TBS_NOTICKS,
    },
    Input::KeyboardAndMouse::{GetFocus, SetFocus},
};

// COLORREF uses BGR byte order.
const PAPER: u32 = 0xfcfaf9;
const INK: u32 = 0x302521;
const MUTED: u32 = 0x84766e;
const ACCENT: u32 = 0x71630a;
const BORDER: u32 = 0xe7e0dc;
pub(super) const HEIGHT: i32 = 574;

pub(super) unsafe fn value(h: HWND, id: i32) -> u8 {
    const TBM_GETPOS: u32 = WM_USER;
    SendMessageW(GetDlgItem(h, id), TBM_GETPOS, 0, 0) as u8
}
unsafe fn load_sliders(h: HWND, cfg: &Config) {
    for (id, n) in [
        (5, cfg.reply_percent),
        (6, cfg.idle_secs),
        (7, cfg.limit_secs),
    ] {
        SendMessageW(GetDlgItem(h, id), TBM_SETPOS, 1, n as isize);
    }
}

unsafe fn font(size: i32, weight: i32) -> HFONT {
    CreateFontW(
        -size,
        0,
        0,
        0,
        weight,
        0,
        0,
        0,
        DEFAULT_CHARSET as u32,
        0,
        0,
        CLEARTYPE_QUALITY as u32,
        0,
        w("Microsoft YaHei UI").as_ptr(),
    )
}

pub(super) unsafe fn create(h: HWND) -> HFONT {
    let dpi = GetDpiForWindow(h) as i32;
    let px = |v: i32| (v * dpi + 48) / 96;
    let face = font(px(15), 400);
    SetWindowRgn(
        h,
        CreateRoundRectRgn(0, 0, px(400) + 1, px(HEIGHT) + 1, px(36), px(36)),
        1,
    );
    let child = |id: usize, class: &str, label: &str, x, y, width, height, style| {
        let c = CreateWindowExW(
            0,
            w(class).as_ptr(),
            w(label).as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_TABSTOP | style,
            px(x),
            px(y),
            px(width),
            px(height),
            h,
            id as HMENU,
            GetModuleHandleW(null()),
            null(),
        );
        SendMessageW(c, WM_SETFONT, face as usize, 1);
        c
    };
    let key = child(
        3,
        "EDIT",
        "",
        42,
        112,
        316,
        23,
        (ES_AUTOHSCROLL | ES_PASSWORD) as u32,
    );
    SendMessageW(key, 0xc5, 515, 0);
    let model = child(1, "EDIT", "", 42, 200, 316, 23, ES_AUTOHSCROLL as u32);
    SendMessageW(model, 0xc5, 101, 0);
    child(
        4,
        "BUTTON",
        "播放 Live 语音回复",
        28,
        250,
        180,
        26,
        BS_AUTOCHECKBOX as u32,
    );
    child(
        8,
        "BUTTON",
        "记录诊断日志",
        226,
        250,
        146,
        26,
        BS_AUTOCHECKBOX as u32,
    );
    InitCommonControlsEx(&INITCOMMONCONTROLSEX {
        dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
        dwICC: ICC_BAR_CLASSES,
    });
    for (id, name, y, min, max) in [
        (5, "接话积极性", 310, 0, 100),
        (6, "停顿后自动结束", 370, 5, 60),
        (7, "每轮强制结束", 430, 30, 180),
    ] {
        let slider = child(id, "msctls_trackbar32", name, 28, y, 344, 25, TBS_NOTICKS);
        SendMessageW(slider, TBM_SETRANGEMAX, 0, max);
        SendMessageW(slider, TBM_SETRANGEMIN, 0, min);
    }
    load_sliders(h, &Config::default());
    child(10, "BUTTON", "保存", 28, 502, 344, 44, BS_OWNERDRAW as u32);
    child(
        11,
        "BUTTON",
        "移除密钥",
        298,
        69,
        74,
        25,
        BS_OWNERDRAW as u32,
    );
    child(100, "BUTTON", "关闭", 340, 18, 36, 36, BS_OWNERDRAW as u32);
    face
}
pub(super) unsafe fn show(h: HWND) {
    let stored = store::key().is_ok();
    let key = GetDlgItem(h, 3);
    SetWindowTextW(key, w("").as_ptr());
    let cfg = store::config();
    SetWindowTextW(GetDlgItem(h, 1), w(&cfg.model).as_ptr());
    SendMessageW(GetDlgItem(h, 4), BM_SETCHECK, cfg.play_replies as usize, 0);
    SendMessageW(GetDlgItem(h, 8), BM_SETCHECK, cfg.debug_log as usize, 0);
    load_sliders(h, &cfg);
    ShowWindow(GetDlgItem(h, 11), if stored { SW_SHOW } else { SW_HIDE });
    let hint = if stored {
        "已保存，留空沿用当前密钥"
    } else {
        "粘贴 sk- 开头的密钥"
    };
    SendMessageW(key, EM_SETCUEBANNER, 1, w(hint).as_ptr() as isize);
    ShowWindow(h, SW_SHOW);
    SetForegroundWindow(h);
    SetFocus(key);
    InvalidateRect(h, null(), 1);
}
struct Canvas {
    dc: HDC,
    dpi: i32,
}
impl Canvas {
    fn px(&self, v: i32) -> i32 {
        (v * self.dpi + 48) / 96
    }
    unsafe fn rect(&self, [x, y, width, height]: [i32; 4], radius: i32, fill: u32, edge: u32) {
        let dc = self.dc;
        let brush = CreateSolidBrush(fill);
        let pen = CreatePen(PS_SOLID, 1, edge);
        let old_brush = SelectObject(dc, brush);
        let old_pen = SelectObject(dc, pen);
        RoundRect(
            dc,
            self.px(x),
            self.px(y),
            self.px(x + width),
            self.px(y + height),
            self.px(radius * 2),
            self.px(radius * 2),
        );
        SelectObject(dc, old_pen);
        SelectObject(dc, old_brush);
        DeleteObject(pen);
        DeleteObject(brush);
    }
    unsafe fn label(
        &self,
        s: &str,
        [x, y, width, height]: [i32; 4],
        size: i32,
        weight: i32,
        color: u32,
        center: bool,
    ) {
        let face = font(self.px(size), weight);
        let old = SelectObject(self.dc, face);
        SetBkMode(self.dc, TRANSPARENT as i32);
        SetTextColor(self.dc, color);
        let mut r = RECT {
            left: self.px(x),
            top: self.px(y),
            right: self.px(x + width),
            bottom: self.px(y + height),
        };
        DrawTextW(
            self.dc,
            w(s).as_ptr(),
            -1,
            &mut r,
            DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | if center { DT_CENTER } else { DT_LEFT },
        );
        SelectObject(self.dc, old);
        DeleteObject(face);
    }
}
pub(super) unsafe fn paint(h: HWND) {
    let mut ps = zeroed();
    draw(h, BeginPaint(h, &mut ps));
    EndPaint(h, &ps);
}
unsafe fn draw(h: HWND, dc: HDC) {
    let c = Canvas {
        dc,
        dpi: GetDpiForWindow(h) as i32,
    };
    c.rect([0, 0, 400, HEIGHT], 18, PAPER, BORDER);
    for (i, half) in [4, 8, 12, 6, 9, 4].into_iter().enumerate() {
        let color = [0xd87973, 0xc97561, 0xc68d3c, 0xb09815, 0x91a317, 0x7da124][i];
        c.rect([28 + i as i32 * 5, 36 - half, 3, 2 * half], 2, color, color);
    }
    c.label("wooc", [66, 14, 108, 42], 23, 700, INK, false);
    c.label("OpenAI API Key", [28, 68, 220, 26], 14, 600, INK, false);
    if GetWindowLongW(GetDlgItem(h, 11), GWL_STYLE) & WS_VISIBLE as i32 != 0 {
        c.label("已保存", [150, 68, 86, 26], 12, 400, ACCENT, false);
    }
    c.label("GPT Live 模型", [28, 156, 220, 26], 14, 600, INK, false);
    for (id, y) in [(3, 100), (1, 188)] {
        let active = GetFocus() == GetDlgItem(h, id);
        c.rect(
            [28, y, 344, 46],
            10,
            0xffffff,
            if active { ACCENT } else { BORDER },
        );
    }
    let percent = value(h, 5);
    let intent = match Eagerness::from_percent(percent) {
        Eagerness::Low => "听写优先",
        Eagerness::Medium => "结合上下文",
        Eagerness::High => "更快接话",
    };
    for (y, label, detail) in [
        (282, "接话积极性", format!("{percent}% · {intent}")),
        (342, "停顿后自动结束", format!("约 {} 秒", value(h, 6))),
        (402, "每轮强制结束", format!("{} 秒", value(h, 7))),
    ] {
        c.label(label, [28, y, 160, 26], 14, 600, INK, false);
        c.label(&detail, [186, y, 186, 26], 14, 500, ACCENT, true);
    }
    c.label(
        "密钥仅在本机加密保存。语音由 OpenAI 按量计费。",
        [28, 462, 350, 28],
        12,
        400,
        MUTED,
        false,
    );
}
pub(super) unsafe fn button(h: HWND, b: isize) {
    let item = &*(b as *const DRAWITEMSTRUCT);
    let c = Canvas {
        dc: item.hDC,
        dpi: GetDpiForWindow(h) as i32,
    };
    let pressed = item.itemState & ODS_SELECTED != 0;
    let bg = CreateSolidBrush(PAPER);
    FillRect(c.dc, &item.rcItem, bg);
    DeleteObject(bg);
    match item.CtlID {
        10 => {
            let fill = if pressed { ACCENT } else { INK };
            c.rect([0, 0, 344, 44], 11, fill, fill);
            c.label("保存", [0, 0, 344, 44], 15, 600, 0xffffff, true);
        }
        11 => c.label(
            "移除密钥",
            [0, 0, 74, 25],
            12,
            400,
            if pressed { INK } else { MUTED },
            true,
        ),
        100 => c.label(
            "×",
            [0, 0, 36, 36],
            22,
            400,
            if pressed { INK } else { MUTED },
            true,
        ),
        _ => {}
    }
    if item.itemState & ODS_FOCUS != 0 {
        DrawFocusRect(c.dc, &item.rcItem);
    }
}

#[test]
#[ignore = "renders a hidden Win32 settings window with synthetic values"]
fn settings_preview() {
    unsafe {
        SetProcessDPIAware();
        let class = w("WoocSettingsTest");
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSW {
            lpfnWndProc: Some(proc),
            hInstance: instance,
            lpszClassName: class.as_ptr(),
            ..zeroed()
        };
        assert_ne!(RegisterClassW(&wc), 0);
        let dpi = GetDpiForSystem() as i32;
        let (width, height) = (400 * dpi / 96, HEIGHT * dpi / 96);
        let h = CreateWindowExW(
            0,
            class.as_ptr(),
            w("Test").as_ptr(),
            WS_POPUP | WS_CLIPCHILDREN,
            0,
            0,
            width,
            height,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        assert!(!h.is_null());
        let face = create(h);
        SetWindowPos(
            h,
            HWND_BOTTOM,
            -30000,
            -30000,
            width,
            height,
            SWP_NOACTIVATE | SWP_SHOWWINDOW,
        );
        assert!(GetDlgItem(h, 2).is_null());
        assert_eq!((value(h, 5), value(h, 6), value(h, 7)), (0, 12, 120));
        load_sliders(
            h,
            &Config {
                reply_percent: 23,
                idle_secs: 8,
                limit_secs: 90,
                ..Config::default()
            },
        );
        assert_eq!((value(h, 5), value(h, 6), value(h, 7)), (23, 8, 90));
        // Render the documented defaults after testing custom slider values.
        load_sliders(h, &Config::default());
        let checkbox = GetDlgItem(h, 4);
        SendMessageW(checkbox, BM_SETCHECK, 1, 0);
        assert_eq!(SendMessageW(checkbox, BM_GETCHECK, 0, 0), 1);
        SendMessageW(checkbox, BM_CLICK, 0, 0);
        assert_eq!(SendMessageW(checkbox, BM_GETCHECK, 0, 0), 0);
        SendMessageW(checkbox, BM_CLICK, 0, 0);
        assert_eq!(SendMessageW(checkbox, BM_GETCHECK, 0, 0), 1);
        let key = GetDlgItem(h, 3);
        assert_ne!(GetWindowLongW(key, GWL_STYLE) & ES_PASSWORD, 0);
        SetWindowTextW(GetDlgItem(h, 1), w(&Config::default().model).as_ptr());
        assert_eq!(text(GetDlgItem(h, 1)), Config::default().model);
        SendMessageW(
            key,
            EM_SETCUEBANNER,
            1,
            w("已保存，留空沿用当前密钥").as_ptr() as isize,
        );
        let dc = CreateCompatibleDC(null_mut());
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width,
                biHeight: -height,
                biPlanes: 1,
                biBitCount: 32,
                ..zeroed()
            },
            ..zeroed()
        };
        let mut bits = null_mut();
        let bm = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        assert!(!bm.is_null());
        let old = SelectObject(dc, bm);
        draw(h, dc);
        for id in [1, 3, 4, 8, 5, 6, 7, 10, 11, 100] {
            let saved = SaveDC(dc);
            let child = GetDlgItem(h, id);
            let mut p: POINT = zeroed();
            MapWindowPoints(child, h, &mut p, 1);
            SetViewportOrgEx(dc, p.x, p.y, null_mut());
            SendMessageW(
                child,
                WM_PRINT,
                dc as usize,
                (PRF_CLIENT | PRF_ERASEBKGND) as isize,
            );
            RestoreDC(dc, saved);
        }
        GdiFlush();
        if let Some(path) = std::env::var_os("DV_SETTINGS_PREVIEW") {
            let pixels =
                std::slice::from_raw_parts(bits.cast::<u8>(), (width * height * 4) as usize);
            std::fs::write(path, pixels).unwrap();
        }
        SelectObject(dc, old);
        DeleteObject(bm);
        DeleteDC(dc);
        DestroyWindow(h);
        DeleteObject(face);
    }
}
