use super::surface::*;
use super::*;
use std::cell::RefCell;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{ReleaseCapture, SetCapture};

pub(super) const WIDTH: i32 = 460;
pub(super) const HEIGHT: i32 = 636;
pub(super) const BTN_VOICE: usize = 21;
pub(super) const BTN_CLOSE: usize = 100;

const R_CLOSE: RectF = RectF::new(414.0, 15.0, 30.0, 30.0);
const R_STATUS: RectF = RectF::new(20.0, 62.0, 420.0, 48.0);
const FILTER_Y: f32 = 120.0;
const FILTER_H: f32 = 26.0;
const R_VIEWPORT: RectF = RectF::new(20.0, 156.0, 420.0, 374.0);
const R_DOCK: RectF = RectF::new(20.0, 542.0, 420.0, 54.0);
const R_FOOTER: RectF = RectF::new(20.0, 604.0, 420.0, 22.0);

#[derive(Clone, PartialEq, Eq)]
enum Filter {
    All,
    Terms,
    Snippets,
    Category(String),
}

#[derive(Clone, PartialEq, Eq)]
enum Hit {
    None,
    Close,
    Voice,
    Filter(usize),
}

struct FilterChip {
    filter: Filter,
    label: String,
    rect: RectF,
}

struct ViewState {
    surface: Option<Surface>,
    book: MemoryBook,
    filter: Filter,
    chips: Vec<FilterChip>,
    status: String,
    mode: i32,
    levels: [i32; 7],
    scroll_y: f32,
    max_scroll: f32,
    hover: Hit,
    pressed: Hit,
    clock: std::time::Instant,
}

impl Default for ViewState {
    fn default() -> Self {
        Self {
            surface: None,
            book: MemoryBook::default(),
            filter: Filter::All,
            chips: Vec::new(),
            status: "轻点下方按钮，直接说出要记住的专名、易错词或常用信息".into(),
            mode: 0,
            levels: [0; 7],
            scroll_y: 0.0,
            max_scroll: 0.0,
            hover: Hit::None,
            pressed: Hit::None,
            clock: std::time::Instant::now(),
        }
    }
}

thread_local! {
    static STATE: RefCell<ViewState> = RefCell::new(ViewState::default());
}

fn hit_test(x: f32, y: f32, chips: &[FilterChip]) -> Hit {
    if R_CLOSE.contains(x, y) {
        return Hit::Close;
    }
    if R_DOCK.contains(x, y) {
        return Hit::Voice;
    }
    for (i, chip) in chips.iter().enumerate() {
        if chip.rect.contains(x, y) {
            return Hit::Filter(i);
        }
    }
    Hit::None
}

pub(super) unsafe fn create(h: HWND) {
    enable_win11_chrome(h);
}

pub(super) unsafe fn destroy_resources() {
    STATE.with(|s| {
        s.borrow_mut().surface = None;
    });
}

pub(super) unsafe fn show(h: HWND, book: &MemoryBook) {
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.book = book.sorted_for_display();
        st.filter = Filter::All;
        st.status = "轻点下方按钮，直接说出要记住的专名、易错词或常用信息".into();
        st.mode = 0;
        st.levels = [0; 7];
        st.scroll_y = 0.0;
        st.hover = Hit::None;
        st.pressed = Hit::None;
    });
    ShowWindow(h, SW_SHOW);
    SetForegroundWindow(h);
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe fn set_book(h: HWND, book: &MemoryBook) {
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.book = book.sorted_for_display();
        if let Filter::Category(ref cat) = st.filter {
            if !st.book.categories().iter().any(|c| c == cat) {
                st.filter = Filter::All;
            }
        }
    });
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe fn set_status(h: HWND, status: &str) {
    let text = if status.trim().is_empty() {
        "轻点下方按钮，直接说出要记住的专名、易错词或常用信息"
    } else {
        status
    };
    STATE.with(|s| s.borrow_mut().status = text.to_string());
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe fn set_phase(h: HWND, mode: i32) {
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.mode = mode;
        if mode != 2 {
            st.levels = [0; 7];
        }
    });
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe fn push_level(h: HWND, level: i32) {
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        st.levels.rotate_left(1);
        st.levels[6] = level.clamp(0, 100);
    });
    InvalidateRect(h, null(), 0);
}

pub(super) unsafe fn tick_animation(h: HWND) {
    if IsWindowVisible(h) == 0 {
        return;
    }
    let active = STATE.with(|s| s.borrow().mode == 2);
    if active {
        InvalidateRect(h, null(), 0);
    }
}

pub(super) unsafe extern "system" fn proc(h: HWND, m: u32, a: usize, b: isize) -> isize {
    match m {
        WM_PAINT => {
            paint(h);
            return 0;
        }
        WM_ERASEBKGND => return 1,
        WM_SETCURSOR => {
            let interactive = STATE.with(|s| s.borrow().hover != Hit::None);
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
                let next = hit_test(x, y, &st.chips);
                if st.hover != next {
                    st.hover = next;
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
                if st.hover != Hit::None || st.pressed != Hit::None {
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
        WM_MOUSEWHEEL => {
            let delta = ((a >> 16) as i16) as f32 / 120.0;
            let changed = STATE.with(|s| {
                let mut st = s.borrow_mut();
                let prev = st.scroll_y;
                st.scroll_y = (st.scroll_y - delta * 48.0).clamp(0.0, st.max_scroll);
                (st.scroll_y - prev).abs() > 0.1
            });
            if changed {
                InvalidateRect(h, null(), 0);
            }
            return 0;
        }
        WM_LBUTTONDOWN => {
            let (x, y) = dip_from_lparam(h, b);
            let hit = STATE.with(|s| hit_test(x, y, &s.borrow().chips));
            match hit {
                Hit::Filter(idx) => {
                    STATE.with(|s| {
                        let mut st = s.borrow_mut();
                        if let Some(chip) = st.chips.get(idx) {
                            st.filter = chip.filter.clone();
                            st.scroll_y = 0.0;
                        }
                    });
                    InvalidateRect(h, null(), 0);
                }
                Hit::Close | Hit::Voice => {
                    SetCapture(h);
                    STATE.with(|s| s.borrow_mut().pressed = hit);
                    InvalidateRect(h, null(), 0);
                }
                Hit::None => {
                    if y < 58.0 {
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
                let was = st.pressed.clone();
                st.pressed = Hit::None;
                let now_hit = hit_test(x, y, &st.chips);
                st.hover = now_hit.clone();
                if was == now_hit {
                    match was {
                        Hit::Close => Some(BTN_CLOSE),
                        Hit::Voice => Some(BTN_VOICE),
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
            PostMessageW(h, CLICK, BTN_CLOSE, 0);
            return 0;
        }
        _ => {}
    }
    DefWindowProcW(h, m, a, b)
}

fn filtered_book(book: &MemoryBook, filter: &Filter) -> MemoryBook {
    match filter {
        Filter::All => book.clone(),
        Filter::Terms => MemoryBook {
            terms: book.terms.clone(),
            snippets: Vec::new(),
        },
        Filter::Snippets => MemoryBook {
            terms: Vec::new(),
            snippets: book.snippets.clone(),
        },
        Filter::Category(cat) => MemoryBook {
            terms: book
                .terms
                .iter()
                .filter(|t| t.category == *cat)
                .cloned()
                .collect(),
            snippets: book
                .snippets
                .iter()
                .filter(|s| s.category == *cat)
                .cloned()
                .collect(),
        },
    }
}

unsafe fn build_chips(d: &Draw<'_>, book: &MemoryBook) -> Vec<FilterChip> {
    let mut specs = vec![
        (Filter::All, "全部".to_string()),
        (Filter::Terms, "专名".to_string()),
        (Filter::Snippets, "常用信息".to_string()),
    ];
    for cat in book.categories().into_iter().take(4) {
        specs.push((Filter::Category(cat.clone()), cat));
    }
    let mut chips = Vec::new();
    let mut x = 20.0f32;
    let max_x = 440.0f32;
    for (filter, label) in specs {
        let w = (d.measure_width(&label, 12.0, true) + 20.0).clamp(44.0, 96.0);
        if x + w > max_x {
            break;
        }
        chips.push(FilterChip {
            filter,
            label,
            rect: RectF::new(x, FILTER_Y, w, FILTER_H),
        });
        x += w + 6.0;
    }
    chips
}

unsafe fn paint(h: HWND) {
    let mut ps = zeroed();
    let dc = BeginPaint(h, &mut ps);
    STATE.with(|s| {
        let mut st = s.borrow_mut();
        let book = st.book.clone();
        let active_filter = st.filter.clone();
        let status = st.status.clone();
        let mode = st.mode;
        let levels = st.levels;
        let hover = st.hover.clone();
        let pressed = st.pressed.clone();
        let t_secs = st.clock.elapsed().as_secs_f32();
        let mut scroll_y = st.scroll_y;
        let mut content_h = 0.0f32;
        let mut new_chips = Vec::new();

        if let Some(surf) = Surface::ensure(&mut st.surface, h) {
            let ok = surf.paint_to(dc, |d| {
                d.clear(BG);

                // Header
                d.brand_bars(22.0, 30.0);
                d.text(
                    "词库与常用信息",
                    RectF::new(58.0, 14.0, 170.0, 32.0),
                    18.0,
                    true,
                    INK,
                    Align::Left,
                    false,
                );
                let count = book.count_summary();
                let badge_w = (d.measure_width(&count, 11.5, true) + 20.0).clamp(64.0, 140.0);
                let badge_r = RectF::new(404.0 - badge_w, 19.0, badge_w, 22.0);
                d.fill_rounded(badge_r, 11.0, BLUE_SOFT, 1.0);
                d.text(&count, badge_r, 11.5, true, BLUE, Align::Center, false);
                d.close_button(R_CLOSE, hover == Hit::Close, pressed == Hit::Close);

                // Live status card
                d.card(R_STATUS, 12.0);
                let dot_color = match mode {
                    1 => BLUE,
                    2 => GREEN,
                    3 | 4 => BLUE,
                    _ => MUTED,
                };
                d.fill_circle(
                    R_STATUS.x + 18.0,
                    R_STATUS.y + R_STATUS.h / 2.0,
                    4.5,
                    dot_color,
                    1.0,
                );
                let is_streaming = status.starts_with("听到 · ")
                    || status.starts_with("记录 · ")
                    || status.starts_with("助手 · ");
                d.text(
                    &status,
                    RectF::new(
                        R_STATUS.x + 32.0,
                        R_STATUS.y + 6.0,
                        R_STATUS.w - 44.0,
                        R_STATUS.h - 12.0,
                    ),
                    12.8,
                    false,
                    if mode == 0 { SUB } else { INK },
                    Align::Left,
                    !is_streaming,
                );

                // Filter chips row
                new_chips = build_chips(d, &book);
                for (i, chip) in new_chips.iter().enumerate() {
                    let selected = chip.filter == active_filter;
                    let hovered = hover == Hit::Filter(i);
                    let (bg, border, fg) = if selected {
                        (BLUE, None, 0xffffff)
                    } else if hovered {
                        (BLUE_SOFT, Some(BLUE), BLUE)
                    } else {
                        (CARD, Some(BORDER), SUB)
                    };
                    d.pill_button(chip.rect, 13.0, bg, border, fg, &chip.label, 12.0, selected);
                }

                // Filtered list view
                let view_book = filtered_book(&book, &active_filter);
                let inner_w = R_VIEWPORT.w - 8.0;
                content_h = measure_content(d, &book, &view_book, inner_w);
                let max_scroll = (content_h - R_VIEWPORT.h).max(0.0);
                scroll_y = scroll_y.clamp(0.0, max_scroll);

                d.push_clip(R_VIEWPORT);
                draw_content(
                    d,
                    &book,
                    &view_book,
                    R_VIEWPORT.x,
                    R_VIEWPORT.y - scroll_y,
                    inner_w,
                );
                d.pop_clip();

                if max_scroll > 0.5 {
                    let ratio = R_VIEWPORT.h / content_h;
                    let bar_h = (R_VIEWPORT.h * ratio).clamp(28.0, R_VIEWPORT.h - 8.0);
                    let bar_y = R_VIEWPORT.y + (scroll_y / max_scroll) * (R_VIEWPORT.h - bar_h);
                    d.fill_rounded(
                        RectF::new(R_VIEWPORT.x + R_VIEWPORT.w - 4.0, bar_y, 3.5, bar_h),
                        1.75,
                        SUB,
                        0.38,
                    );
                }

                // Bottom Voice Dock
                d.voice_dock(
                    R_DOCK,
                    mode,
                    t_secs,
                    &levels,
                    hover == Hit::Voice,
                    pressed == Hit::Voice,
                );

                // Footer note
                d.text(
                    "纯语音管理 · 支持分类、置顶与「把剪贴板存为…」· 请勿保存密码或密钥",
                    R_FOOTER,
                    11.2,
                    false,
                    MUTED,
                    Align::Center,
                    false,
                );
            });
            if !ok {
                st.surface = None;
            } else {
                st.chips = new_chips;
                st.max_scroll = (content_h - R_VIEWPORT.h).max(0.0);
                st.scroll_y = scroll_y;
            }
        }
    });
    EndPaint(h, &ps);
}

unsafe fn term_row_height(d: &Draw<'_>, entry: &voice_core::memory::TermEntry, w: f32) -> f32 {
    let mut h = 12.0 + d.measure_height(&entry.term, w - 130.0, 14.0, true);
    if !entry.aliases.is_empty() {
        let mut x = 0.0f32;
        let max_x = w - 32.0;
        let mut rows = 1;
        for a in &entry.aliases {
            let pw = d.measure_width(a, 11.5, false) + 16.0;
            if x > 0.0 && x + pw > max_x {
                rows += 1;
                x = pw + 6.0;
            } else {
                x += pw + 6.0;
            }
        }
        h += 6.0 + rows as f32 * 24.0;
    }
    if !entry.note.is_empty() {
        h += 4.0 + d.measure_height(&entry.note, w - 32.0, 12.0, false);
    }
    h + 12.0
}

unsafe fn snippet_row_height(
    d: &Draw<'_>,
    entry: &voice_core::memory::SnippetEntry,
    w: f32,
) -> f32 {
    let label_h = d.measure_height(&entry.label, w - 130.0, 12.5, true);
    let val_h = d.measure_height(&entry.value, w - 32.0, 13.5, false);
    12.0 + label_h + 4.0 + val_h + 12.0
}

unsafe fn measure_content(
    d: &Draw<'_>,
    full_book: &MemoryBook,
    view_book: &MemoryBook,
    w: f32,
) -> f32 {
    if full_book.is_empty() {
        return 24.0 + 4.0 * 44.0 + 36.0;
    }
    if view_book.is_empty() {
        return 80.0;
    }
    let mut y = 2.0;
    if !view_book.terms.is_empty() {
        y += 24.0;
        for entry in &view_book.terms {
            y += term_row_height(d, entry, w);
        }
        y += 14.0;
    }
    if !view_book.snippets.is_empty() {
        y += 24.0;
        for entry in &view_book.snippets {
            y += snippet_row_height(d, entry, w);
        }
        y += 8.0;
    }
    y
}

unsafe fn draw_meta_badges(
    d: &Draw<'_>,
    right_x: f32,
    y: f32,
    pinned: bool,
    category: &str,
    hits: u32,
) {
    let mut rx = right_x;
    if hits > 0 {
        let label = format!("{}次", hits);
        let bw = d.measure_width(&label, 10.5, false) + 12.0;
        rx -= bw;
        d.text(
            &label,
            RectF::new(rx, y, bw, 18.0),
            10.5,
            false,
            MUTED,
            Align::Center,
            false,
        );
        rx -= 4.0;
    }
    if !category.is_empty() {
        let bw = (d.measure_width(category, 10.5, false) + 14.0).clamp(32.0, 74.0);
        rx -= bw;
        let r = RectF::new(rx, y, bw, 18.0);
        d.fill_rounded(r, 9.0, INPUT_BG, 1.0);
        d.text(category, r, 10.5, false, SUB, Align::Center, false);
        rx -= 5.0;
    }
    if pinned {
        let bw = 36.0;
        rx -= bw;
        let r = RectF::new(rx, y, bw, 18.0);
        d.fill_rounded(r, 9.0, BLUE_SOFT, 1.0);
        d.text("置顶", r, 10.5, true, BLUE, Align::Center, false);
    }
}

unsafe fn draw_content(
    d: &Draw<'_>,
    full_book: &MemoryBook,
    view_book: &MemoryBook,
    x: f32,
    mut y: f32,
    w: f32,
) {
    if full_book.is_empty() {
        d.text(
            "试试直接这样说",
            RectF::new(x + 8.0, y, w - 16.0, 22.0),
            12.0,
            true,
            SUB,
            Align::Left,
            false,
        );
        y += 26.0;
        let examples = [
            "「记住 Tailscale 和 Wooc，归到开发类」",
            "「我经常把‘设置’听成‘色纸’，记一条纠偏」",
            "「把 Wooc 置顶」",
            "「把剪贴板存成我的个人邮箱」",
        ];
        let row_h = 44.0;
        d.card(RectF::new(x, y, w, row_h * examples.len() as f32), 12.0);
        for (i, ex) in examples.iter().enumerate() {
            let ry = y + i as f32 * row_h;
            if i > 0 {
                d.line(x + 16.0, ry, x + w - 16.0, ry, SEP, 1.0, 1.0);
            }
            d.text(
                ex,
                RectF::new(x + 16.0, ry, w - 32.0, row_h),
                13.0,
                false,
                SUB,
                Align::Left,
                false,
            );
        }
        y += row_h * examples.len() as f32 + 12.0;
        d.text(
            "听写时会自动按置顶、当前应用与使用热度动态注入热词。",
            RectF::new(x + 8.0, y, w - 16.0, 20.0),
            12.0,
            false,
            MUTED,
            Align::Left,
            false,
        );
        return;
    }

    if view_book.is_empty() {
        d.card(RectF::new(x, y + 8.0, w, 56.0), 12.0);
        d.text(
            "当前筛选下暂无条目",
            RectF::new(x, y + 8.0, w, 56.0),
            13.0,
            false,
            MUTED,
            Align::Center,
            false,
        );
        return;
    }

    y += 2.0;
    if !view_book.terms.is_empty() {
        let title = format!("专名与易错纠偏（{}）", view_book.terms.len());
        d.text(
            &title,
            RectF::new(x + 8.0, y, w - 16.0, 20.0),
            12.0,
            true,
            SUB,
            Align::Left,
            false,
        );
        y += 24.0;

        let heights: Vec<f32> = view_book
            .terms
            .iter()
            .map(|e| term_row_height(d, e, w))
            .collect();
        let total_h: f32 = heights.iter().sum();
        d.card(RectF::new(x, y, w, total_h), 12.0);

        let mut ry = y;
        for (i, (entry, &rh)) in view_book.terms.iter().zip(&heights).enumerate() {
            if i > 0 {
                d.line(x + 16.0, ry, x + w - 16.0, ry, SEP, 1.0, 1.0);
            }
            let mut cy = ry + 12.0;
            let th = d.measure_height(&entry.term, w - 130.0, 14.0, true);
            d.text(
                &entry.term,
                RectF::new(x + 16.0, cy, w - 130.0, th + 2.0),
                14.0,
                true,
                INK,
                Align::Left,
                true,
            );
            draw_meta_badges(
                d,
                x + w - 14.0,
                cy,
                entry.pinned,
                &entry.category,
                entry.hits,
            );
            cy += th;

            if !entry.aliases.is_empty() {
                cy += 6.0;
                let mut px = x + 16.0;
                let max_x = x + w - 16.0;
                for alias in &entry.aliases {
                    let pw = d.measure_width(alias, 11.5, false) + 16.0;
                    if px > x + 16.0 && px + pw > max_x {
                        px = x + 16.0;
                        cy += 24.0;
                    }
                    let pr = RectF::new(px, cy, pw, 20.0);
                    d.fill_rounded(pr, 10.0, INPUT_BG, 1.0);
                    d.text(alias, pr, 11.5, false, SUB, Align::Center, false);
                    px += pw + 6.0;
                }
                cy += 24.0;
            }
            if !entry.note.is_empty() {
                cy += 4.0;
                let nh = d.measure_height(&entry.note, w - 32.0, 12.0, false);
                d.text(
                    &entry.note,
                    RectF::new(x + 16.0, cy, w - 32.0, nh + 2.0),
                    12.0,
                    false,
                    MUTED,
                    Align::Left,
                    true,
                );
            }
            ry += rh;
        }
        y += total_h + 14.0;
    }

    if !view_book.snippets.is_empty() {
        let title = format!("常用信息（{}）", view_book.snippets.len());
        d.text(
            &title,
            RectF::new(x + 8.0, y, w - 16.0, 20.0),
            12.0,
            true,
            SUB,
            Align::Left,
            false,
        );
        y += 24.0;

        let heights: Vec<f32> = view_book
            .snippets
            .iter()
            .map(|e| snippet_row_height(d, e, w))
            .collect();
        let total_h: f32 = heights.iter().sum();
        d.card(RectF::new(x, y, w, total_h), 12.0);

        let mut ry = y;
        for (i, (entry, &rh)) in view_book.snippets.iter().zip(&heights).enumerate() {
            if i > 0 {
                d.line(x + 16.0, ry, x + w - 16.0, ry, SEP, 1.0, 1.0);
            }
            let lh = d.measure_height(&entry.label, w - 130.0, 12.5, true);
            d.text(
                &entry.label,
                RectF::new(x + 16.0, ry + 12.0, w - 130.0, lh + 2.0),
                12.5,
                true,
                SUB,
                Align::Left,
                true,
            );
            draw_meta_badges(
                d,
                x + w - 14.0,
                ry + 12.0,
                entry.pinned,
                &entry.category,
                entry.hits,
            );
            let vh = d.measure_height(&entry.value, w - 32.0, 13.5, false);
            d.text(
                &entry.value,
                RectF::new(x + 16.0, ry + 12.0 + lh + 4.0, w - 32.0, vh + 2.0),
                13.5,
                false,
                INK,
                Align::Left,
                true,
            );
            ry += rh;
        }
    }
}
