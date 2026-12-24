use super::surface::*;
use super::*;
use std::cell::RefCell;
use voice_core::provider::Eagerness;
use windows_sys::Win32::UI::{
    Controls::EM_SETCUEBANNER,
    Input::KeyboardAndMouse::{GetFocus, ReleaseCapture, SetCapture, SetFocus},
};

pub(super) const WIDTH: i32 = 420;
pub(super) const HEIGHT: i32 = 620;

pub(super) const ID_MODEL: i32 = 1;
pub(super) const ID_KEY: i32 = 3;
pub(super) const CMD_SAVE: usize = 10;
pub(super) const CMD_REMOVE_KEY: usize = 11;
pub(super) const CMD_MEMORY: usize = 12;
pub(super) const CMD_CLOSE: usize = 100;

const R_CLOSE: RectF = RectF::new(374.0, 15.0, 30.0, 30.0);
const R_MEMORY: RectF = RectF::new(260.0, 16.0, 104.0, 28.0);
const R_REMOVE: RectF = RectF::new(322.0, 70.0, 62.0, 24.0);
const R_KEY_BOX: RectF = RectF::new(36.0, 98.0, 348.0, 36.0);
const R_MODEL_BOX: RectF = RectF::new(36.0, 181.0, 348.0, 36.0);
const R_ROW_PLAY: RectF = RectF::new(20.0, 244.0, 380.0, 48.0);
const R_SW_PLAY: RectF = RectF::new(344.0, 257.0, 40.0, 22.0);
const R_ROW_LOG: RectF = RectF::new(20.0, 292.0, 380.0, 48.0);
const R_SW_LOG: RectF = RectF::new(344.0, 305.0, 40.0, 22.0);
const R_SLIDERS: [RectF; 3] = [
    RectF::new(36.0, 384.0, 348.0, 22.0),
    RectF::new(36.0, 442.0, 348.0, 22.0),
    RectF::new(36.0, 500.0, 348.0, 22.0),
];
const SLIDER_BOUNDS: [(u8, u8); 3] = [(0, 100), (5, 60), (30, 180)];
const R_SAVE: RectF = RectF::new(20.0, 562.0, 380.0, 42.0);

#[derive(Clone, Copy, PartialEq, Eq)]
enum Hit {
    None,
    Close,
    Memory,
    RemoveKey,
    PlaySwitch,
    LogSwitch,
    Slider(usize),
    Save,
}

struct PrefsState {
    surface: Option<Surface>,
    input_brush: HBRUSH,
    has_key: bool,
    play_replies: bool,
    debug_log: bool,
    sliders: [u8; 3], // reply_percent, idle_secs, limit_secs
    hover: Hit,
    pressed: Hit,
    dragging: Option<usize>,
}

impl Default for PrefsState {
    fn default() -> Self {
        let cfg = Config::default();
        Self {
            surface: None,
            input_brush: null_mut(),
            has_key: false,
            play_replies: cfg.play_replies,
            debug_log: cfg.debug_log,
            sliders: [cfg.reply_percent, cfg.idle_secs, cfg.limit_secs],
            hover: Hit::None,
            pressed: Hit::None,
            dragging: None,
        }
    }
}

thread_local! {
    static STATE: RefCell<PrefsState> = RefCell::new(PrefsState::default());
}

fn hit_test(x: f32, y: f32, has_key: bool) -> Hit {
    if R_CLOSE.contains(x, y) {
        return Hit::Close;
    }
    if R_MEMORY.contains(x, y) {
        return Hit::Memory;
    }
    if has_key && R_REMOVE.contains(x, y) {
        return Hit::RemoveKey;
    }
    if R_ROW_PLAY.contains(x, y) {
        return Hit::PlaySwitch;
    }
    if R_ROW_LOG.contains(x, y) {
        return Hit::LogSwitch;
    }
    for (i, r) in R_SLIDERS.iter().enumerate() {
        let expanded = RectF::new(r.x - 4.0, r.y - 6.0, r.w + 8.0, r.h + 12.0);
        if expanded.contains(x, y) {
            return Hit::Slider(i);
        }
    }
    if R_SAVE.contains(x, y) {
        return Hit::Save;
    }
    Hit::None
}

fn slider_value_from_x(idx: usize, x: f32) -> u8 {
    let r = R_SLIDERS[idx];
    let pad = 9.0;
    let t = ((x - (r.x + pad)) / (r.w - pad * 2.0)).clamp(0.0, 1.0);
    let (min, max) = SLIDER_BOUNDS[idx];
    (min as f32 + t * (max - min) as f32).round() as u8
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
        w("Segoe UI").as_ptr(),
    )
}

pub(super) fn read_values() -> (bool, bool, u8, u8, u8) {
    STATE.with(|s| {
        let st = s.borrow();
        (
            st.play_replies,
            st.debug_log,
            st.sliders[0],
            st.sliders[1],
            st.sliders[2],
        )
    })
}

pub(super) unsafe fn create(h: HWND) -> HFONT {
    enable_win11_chrome(h);
    let dpi = GetDpiForWindow(h).max(96) as i32;
    let px = |v: i32| (v * dpi + 48) / 96;
    let face = font(px(14), 400);
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        if st.input_brush.is_null() {
            // COLORREF is BGR
            st.input_brush = CreateSolidBrush(0xf7f2f2);
        }
    });
    let edit = |id: i32, x, y, width, height, style| {
        let c = CreateWindowExW(
            0,
            w("EDIT").as_ptr(),
            w("").as_ptr(),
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
    let key = edit(
        ID_KEY,
        48,
        107,
        324,
        20,
        (ES_AUTOHSCROLL | ES_PASSWORD) as u32,
    );
    SendMessageW(key, 0xc5, 515, 0);
    let model = edit(ID_MODEL, 48, 190, 324, 20, ES_AUTOHSCROLL as u32);
    SendMessageW(model, 0xc5, 101, 0);
    face
}

pub(super) unsafe fn destroy_resources() {
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.surface = None;
        if !st.input_brush.is_null() {
            DeleteObject(st.input_brush);
            st.input_brush = null_mut();
        }
    });
}

pub(super) unsafe fn show(h: HWND) {
    let stored = store::key().is_ok();
    let cfg = store::config();
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.has_key = stored;
        st.play_replies = cfg.play_replies;
        st.debug_log = cfg.debug_log;
        st.sliders = [cfg.reply_percent, cfg.idle_secs, cfg.limit_secs];
        st.hover = Hit::None;
        st.pressed = Hit::None;
        st.dragging = None;
    });
    let key = GetDlgItem(h, ID_KEY);
    SetWindowTextW(key, w("").as_ptr());
    SetWindowTextW(GetDlgItem(h, ID_MODEL), w(&cfg.model).as_ptr());
    let hint = if stored {
        "已保存，留空沿用当前密钥"
    } else {
        "粘贴 sk- 开头的密钥"
    };
    SendMessageW(key, EM_SETCUEBANNER, 1, w(hint).as_ptr() as isize);
    ShowWindow(h, SW_SHOW);
    SetForegroundWindow(h);
    SetFocus(key);
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe extern "system" fn proc(h: HWND, m: u32, a: usize, b: isize) -> isize {
    match m {
        WM_PAINT => {
            paint(h);
            return 0;
        }
        WM_ERASEBKGND => return 1,
        WM_CTLCOLOREDIT => {
            let dc = a as HDC;
            SetBkColor(dc, 0xf7f2f2); // BGR for #F2F2F7
            SetTextColor(dc, 0x1f1d1d); // BGR for #1D1D1F
            let brush = STATE.with(|s| s.borrow().input_brush);
            if !brush.is_null() {
                return brush as isize;
            }
        }
        WM_COMMAND => {
            if matches!(a >> 16, 256 | 512) {
                InvalidateRect(h, null(), 0);
            }
            return 0;
        }
        WM_SETCURSOR => {
            let interactive =
                STATE.with(|s| s.borrow().hover != Hit::None || s.borrow().dragging.is_some());
            if interactive {
                SetCursor(LoadCursorW(null_mut(), IDC_HAND));
                return 1;
            }
        }
        WM_MOUSEMOVE => {
            track_leave(h);
            let (x, y) = dip_from_lparam(h, b);
            let changed = STATE.with(|s| {
                let mut st = s.borrow_mut();
                if let Some(idx) = st.dragging {
                    let next = slider_value_from_x(idx, x);
                    if st.sliders[idx] != next {
                        st.sliders[idx] = next;
                        return true;
                    }
                    return false;
                }
                let next_hover = hit_test(x, y, st.has_key);
                if st.hover != next_hover {
                    st.hover = next_hover;
                    return true;
                }
                false
            });
            if changed {
                InvalidateRect(h, null(), 0);
            }
            return 0;
        }
        MSG_MOUSELEAVE => {
            let changed = STATE.with(|s| {
                let mut st = s.borrow_mut();
                if st.dragging.is_none() && (st.hover != Hit::None || st.pressed != Hit::None) {
                    st.hover = Hit::None;
                    st.pressed = Hit::None;
                    return true;
                }
                false
            });
            if changed {
                InvalidateRect(h, null(), 0);
            }
            return 0;
        }
        WM_LBUTTONDOWN => {
            let (x, y) = dip_from_lparam(h, b);
            let has_key = STATE.with(|s| s.borrow().has_key);
            let hit = hit_test(x, y, has_key);
            match hit {
                Hit::Slider(idx) => {
                    SetCapture(h);
                    STATE.with(|s| {
                        let mut st = s.borrow_mut();
                        st.dragging = Some(idx);
                        st.sliders[idx] = slider_value_from_x(idx, x);
                    });
                    InvalidateRect(h, null(), 0);
                }
                Hit::PlaySwitch => {
                    STATE.with(|s| {
                        let mut st = s.borrow_mut();
                        st.play_replies = !st.play_replies;
                    });
                    InvalidateRect(h, null(), 0);
                }
                Hit::LogSwitch => {
                    STATE.with(|s| {
                        let mut st = s.borrow_mut();
                        st.debug_log = !st.debug_log;
                    });
                    InvalidateRect(h, null(), 0);
                }
                Hit::Close | Hit::Memory | Hit::RemoveKey | Hit::Save => {
                    SetCapture(h);
                    STATE.with(|s| s.borrow_mut().pressed = hit);
                    InvalidateRect(h, null(), 0);
                }
                Hit::None => {
                    if R_KEY_BOX.contains(x, y) {
                        SetFocus(GetDlgItem(h, ID_KEY));
                    } else if R_MODEL_BOX.contains(x, y) {
                        SetFocus(GetDlgItem(h, ID_MODEL));
                    } else if y < 58.0 {
                        ReleaseCapture();
                        SendMessageW(h, WM_NCLBUTTONDOWN, HTCAPTION as usize, 0);
                    }
                }
            }
            return 0;
        }
        WM_LBUTTONUP => {
            let (x, y) = dip_from_lparam(h, b);
            let cmd = STATE.with(|s| {
                let mut st = s.borrow_mut();
                if st.dragging.take().is_some() {
                    return None;
                }
                let was = st.pressed;
                st.pressed = Hit::None;
                let now_hit = hit_test(x, y, st.has_key);
                st.hover = now_hit;
                if was == now_hit {
                    match was {
                        Hit::Close => Some(CMD_CLOSE),
                        Hit::Memory => Some(CMD_MEMORY),
                        Hit::RemoveKey => Some(CMD_REMOVE_KEY),
                        Hit::Save => Some(CMD_SAVE),
                        _ => None,
                    }
                } else {
                    None
                }
            });
            ReleaseCapture();
            InvalidateRect(h, null(), 0);
            if let Some(id) = cmd {
                PostMessageW(h, CLICK, id, 0);
            }
            return 0;
        }
        WM_CLOSE => {
            PostMessageW(h, CLICK, CMD_CLOSE, 0);
            return 0;
        }
        _ => {}
    }
    DefWindowProcW(h, m, a, b)
}

unsafe fn paint(h: HWND) {
    let mut ps = zeroed();
    let dc = BeginPaint(h, &mut ps);
    let focused = GetFocus();
    let key_focused = focused == GetDlgItem(h, ID_KEY);
    let model_focused = focused == GetDlgItem(h, ID_MODEL);
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        let has_key = st.has_key;
        let play_replies = st.play_replies;
        let debug_log = st.debug_log;
        let sliders = st.sliders;
        let hover = st.hover;
        let pressed = st.pressed;
        let dragging = st.dragging;
        if let Some(surf) = Surface::ensure(&mut st.surface, h) {
            let ok = surf.paint_to(dc, |d| {
                d.clear(BG);

                // Header
                d.brand_bars(22.0, 30.0);
                d.text(
                    "wooc 设置",
                    RectF::new(58.0, 14.0, 180.0, 32.0),
                    18.0,
                    true,
                    INK,
                    Align::Left,
                    false,
                );
                let mem_bg = if pressed == Hit::Memory {
                    BORDER
                } else if hover == Hit::Memory {
                    BLUE_SOFT
                } else {
                    CARD
                };
                d.pill_button(
                    R_MEMORY,
                    14.0,
                    mem_bg,
                    Some(if hover == Hit::Memory { BLUE } else { BORDER }),
                    BLUE,
                    "词库管理 ›",
                    12.5,
                    true,
                );
                d.close_button(R_CLOSE, hover == Hit::Close, pressed == Hit::Close);

                // Card 1: API Key & Model
                d.card(RectF::new(20.0, 62.0, 380.0, 168.0), 12.0);
                d.text(
                    "OpenAI API Key",
                    RectF::new(36.0, 72.0, 140.0, 20.0),
                    13.0,
                    true,
                    INK,
                    Align::Left,
                    false,
                );
                if has_key {
                    d.fill_rounded(RectF::new(146.0, 73.0, 48.0, 18.0), 9.0, 0xe8f8ee, 1.0);
                    d.text(
                        "已保存",
                        RectF::new(146.0, 73.0, 48.0, 18.0),
                        11.0,
                        true,
                        0x1f8a4c,
                        Align::Center,
                        false,
                    );
                    d.text(
                        "移除密钥",
                        R_REMOVE,
                        12.0,
                        false,
                        if pressed == Hit::RemoveKey || hover == Hit::RemoveKey {
                            RED
                        } else {
                            SUB
                        },
                        Align::Right,
                        false,
                    );
                }
                d.fill_rounded(R_KEY_BOX, 8.0, INPUT_BG, 1.0);
                d.stroke_rounded(
                    R_KEY_BOX,
                    8.0,
                    if key_focused { BLUE } else { BORDER },
                    1.0,
                    if key_focused { 1.6 } else { 1.0 },
                );

                d.line(36.0, 146.0, 384.0, 146.0, SEP, 1.0, 1.0);

                d.text(
                    "GPT Live 模型",
                    RectF::new(36.0, 155.0, 160.0, 20.0),
                    13.0,
                    true,
                    INK,
                    Align::Left,
                    false,
                );
                d.fill_rounded(R_MODEL_BOX, 8.0, INPUT_BG, 1.0);
                d.stroke_rounded(
                    R_MODEL_BOX,
                    8.0,
                    if model_focused { BLUE } else { BORDER },
                    1.0,
                    if model_focused { 1.6 } else { 1.0 },
                );

                // Card 2: Switches
                d.card(RectF::new(20.0, 244.0, 380.0, 96.0), 12.0);
                d.text(
                    "播放 Live 语音回复",
                    RectF::new(36.0, 244.0, 260.0, 48.0),
                    13.5,
                    false,
                    INK,
                    Align::Left,
                    false,
                );
                d.mac_switch(R_SW_PLAY, play_replies, hover == Hit::PlaySwitch);
                d.line(36.0, 292.0, 384.0, 292.0, SEP, 1.0, 1.0);
                d.text(
                    "记录诊断日志",
                    RectF::new(36.0, 292.0, 260.0, 48.0),
                    13.5,
                    false,
                    INK,
                    Align::Left,
                    false,
                );
                d.mac_switch(R_SW_LOG, debug_log, hover == Hit::LogSwitch);

                // Card 3: Threshold Sliders
                d.card(RectF::new(20.0, 354.0, 380.0, 174.0), 12.0);
                let percent = sliders[0];
                let intent = match Eagerness::from_percent(percent) {
                    Eagerness::Low => "听写优先",
                    Eagerness::Medium => "结合上下文",
                    Eagerness::High => "更快接话",
                };
                let rows = [
                    ("接话积极性", format!("{percent}% · {intent}")),
                    ("停顿后自动结束", format!("约 {} 秒", sliders[1])),
                    ("每轮强制结束", format!("{} 秒", sliders[2])),
                ];
                for (i, (title, detail)) in rows.iter().enumerate() {
                    let y = 354.0 + i as f32 * 58.0;
                    if i > 0 {
                        d.line(36.0, y, 384.0, y, SEP, 1.0, 1.0);
                    }
                    d.text(
                        title,
                        RectF::new(36.0, y + 8.0, 160.0, 22.0),
                        13.0,
                        true,
                        INK,
                        Align::Left,
                        false,
                    );
                    d.text(
                        detail,
                        RectF::new(196.0, y + 8.0, 188.0, 22.0),
                        12.5,
                        true,
                        BLUE,
                        Align::Right,
                        false,
                    );
                    let (min, max) = SLIDER_BOUNDS[i];
                    let ratio = (sliders[i].saturating_sub(min)) as f32 / (max - min) as f32;
                    d.mac_slider(
                        R_SLIDERS[i],
                        ratio,
                        hover == Hit::Slider(i),
                        dragging == Some(i),
                    );
                }

                // Footer & Primary Save Button
                d.text(
                    "密钥仅在本机加密保存 · 语音由 OpenAI 按量计费",
                    RectF::new(20.0, 536.0, 380.0, 20.0),
                    11.5,
                    false,
                    MUTED,
                    Align::Center,
                    false,
                );
                let save_bg = if pressed == Hit::Save {
                    BLUE_PRESS
                } else if hover == Hit::Save {
                    BLUE_HOVER
                } else {
                    BLUE
                };
                d.pill_button(R_SAVE, 10.0, save_bg, None, 0xffffff, "保存", 14.5, true);
            });
            if !ok {
                st.surface = None;
            }
        }
    });
    EndPaint(h, &ps);
}
