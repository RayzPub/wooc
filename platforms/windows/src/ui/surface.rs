use super::*;
use std::ffi::c_void;
use windows::{
    core::w as win_w,
    Win32::{
        Foundation::RECT as WinRect,
        Graphics::{
            Direct2D::{Common::*, *},
            DirectWrite::*,
            Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
            Gdi::HDC as WinHDC,
        },
    },
};
pub const MSG_MOUSELEAVE: u32 = 0x02A3;
use windows_sys::Win32::{
    System::LibraryLoader::{GetProcAddress, LoadLibraryW},
    UI::Input::KeyboardAndMouse::{TrackMouseEvent, TME_LEAVE, TRACKMOUSEEVENT},
};

// macOS-inspired light palette (RGB hex)
pub const BG: u32 = 0xf5f5f7;
pub const CARD: u32 = 0xffffff;
pub const INPUT_BG: u32 = 0xf2f2f7;
pub const BORDER: u32 = 0xe5e5ea;
pub const SEP: u32 = 0xededf0;
pub const INK: u32 = 0x1d1d1f;
pub const SUB: u32 = 0x6e6e73;
pub const MUTED: u32 = 0x8e8e93;
pub const BLUE: u32 = 0x007aff;
pub const BLUE_HOVER: u32 = 0x0066d6;
pub const BLUE_PRESS: u32 = 0x0055b8;
pub const BLUE_SOFT: u32 = 0xebf4ff;
pub const GREEN: u32 = 0x34c759;
pub const TRACK_OFF: u32 = 0xd1d1d6;
pub const RED: u32 = 0xff3b30;
pub const LISTENING_BG: u32 = 0xeff2f7;
pub const CLOSE_HOVER: u32 = 0xe5e5ea;

#[derive(Clone, Copy, Debug, Default)]
pub struct RectF {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl RectF {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self { x, y, w, h }
    }
    pub fn contains(self, px: f32, py: f32) -> bool {
        px >= self.x && px <= self.x + self.w && py >= self.y && py <= self.y + self.h
    }
    pub fn d2d(self) -> D2D_RECT_F {
        D2D_RECT_F {
            left: self.x,
            top: self.y,
            right: self.x + self.w,
            bottom: self.y + self.h,
        }
    }
    pub fn rounded(self, r: f32) -> D2D1_ROUNDED_RECT {
        D2D1_ROUNDED_RECT {
            rect: self.d2d(),
            radiusX: r,
            radiusY: r,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Align {
    Left,
    Center,
    Right,
}

pub fn rgba(rgb: u32, a: f32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((rgb >> 16) & 255) as f32 / 255.0,
        g: ((rgb >> 8) & 255) as f32 / 255.0,
        b: (rgb & 255) as f32 / 255.0,
        a,
    }
}

pub unsafe fn dip_from_lparam(h: HWND, lparam: isize) -> (f32, f32) {
    let dpi = (GetDpiForWindow(h).max(96)) as f32;
    let x = (lparam & 0xffff) as i16 as f32 * 96.0 / dpi;
    let y = ((lparam >> 16) & 0xffff) as i16 as f32 * 96.0 / dpi;
    (x, y)
}

pub unsafe fn track_leave(h: HWND) {
    let mut tme = TRACKMOUSEEVENT {
        cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
        dwFlags: TME_LEAVE,
        hwndTrack: h,
        dwHoverTime: 0,
    };
    TrackMouseEvent(&mut tme);
}

/// Applies Windows 11 hardware rounded corners, hairline border, and soft DWM drop shadow.
pub unsafe fn enable_win11_chrome(h: HWND) {
    #[repr(C)]
    struct Margins {
        left: i32,
        right: i32,
        top: i32,
        bottom: i32,
    }
    type SetAttrFn = unsafe extern "system" fn(HWND, u32, *const c_void, u32) -> i32;
    type ExtendFn = unsafe extern "system" fn(HWND, *const Margins) -> i32;

    let dll = LoadLibraryW(w("dwmapi.dll").as_ptr());
    if dll.is_null() {
        return;
    }
    if let Some(p) = GetProcAddress(dll, b"DwmSetWindowAttribute\0".as_ptr()) {
        let set_attr: SetAttrFn = std::mem::transmute(p);
        // DWMWA_WINDOW_CORNER_PREFERENCE = 33, DWMWCP_ROUND = 2
        let pref: u32 = 2;
        let _ = set_attr(h, 33, (&pref as *const u32).cast(), 4);
        // DWMWA_BORDER_COLOR = 34 (BGR subtle macOS hairline)
        let border_bgr: u32 = 0x00dedce0;
        let _ = set_attr(h, 34, (&border_bgr as *const u32).cast(), 4);
    }
    if let Some(p) = GetProcAddress(dll, b"DwmExtendFrameIntoClientArea\0".as_ptr()) {
        let extend: ExtendFn = std::mem::transmute(p);
        let margins = Margins {
            left: 0,
            right: 0,
            top: 0,
            bottom: 1,
        };
        let _ = extend(h, &margins);
    }
}

pub struct Surface {
    _factory: ID2D1Factory,
    target: ID2D1DCRenderTarget,
    brush: ID2D1SolidColorBrush,
    write: IDWriteFactory,
    mem_dc: HDC,
    bitmap: HBITMAP,
    prev_obj: HGDIOBJ,
    width: i32,
    height: i32,
    dpi: u32,
}

impl Surface {
    pub unsafe fn ensure(slot: &mut Option<Self>, h: HWND) -> Option<&mut Self> {
        let mut r: RECT = zeroed();
        GetClientRect(h, &mut r);
        let width = (r.right - r.left).max(1);
        let height = (r.bottom - r.top).max(1);
        let dpi = GetDpiForWindow(h).max(96);

        let needs_rebuild = match slot.as_ref() {
            Some(s) => s.width != width || s.height != height || s.dpi != dpi,
            None => true,
        };
        if needs_rebuild {
            *slot = Self::new(width, height, dpi).ok();
        }
        slot.as_mut()
    }

    unsafe fn new(width: i32, height: i32, dpi: u32) -> windows::core::Result<Self> {
        let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
        let target = factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
            r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_IGNORE,
            },
            dpiX: dpi as f32,
            dpiY: dpi as f32,
            ..Default::default()
        })?;
        target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
        target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
        let brush = target.CreateSolidColorBrush(&rgba(INK, 1.0), None)?;
        let write: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;

        let mut info: BITMAPINFO = zeroed();
        info.bmiHeader.biSize = std::mem::size_of::<BITMAPINFOHEADER>() as u32;
        info.bmiHeader.biWidth = width;
        info.bmiHeader.biHeight = -height;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        let mem_dc = CreateCompatibleDC(null_mut());
        if mem_dc.is_null() {
            return Err(windows::core::Error::from_win32());
        }
        let mut bits = null_mut();
        let bitmap = CreateDIBSection(mem_dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        if bitmap.is_null() {
            DeleteDC(mem_dc);
            return Err(windows::core::Error::from_win32());
        }
        let prev_obj = SelectObject(mem_dc, bitmap);
        target.BindDC(
            WinHDC(mem_dc),
            &WinRect {
                left: 0,
                top: 0,
                right: width,
                bottom: height,
            },
        )?;
        Ok(Self {
            _factory: factory,
            target,
            brush,
            write,
            mem_dc,
            bitmap,
            prev_obj,
            width,
            height,
            dpi,
        })
    }

    pub unsafe fn paint_to(&mut self, dest_dc: HDC, draw_fn: impl FnOnce(&mut Draw<'_>)) -> bool {
        self.target.BeginDraw();
        let mut draw = Draw {
            rt: &self.target,
            brush: &self.brush,
            write: &self.write,
        };
        draw_fn(&mut draw);
        if self.target.EndDraw(None, None).is_err() {
            return false;
        }
        BitBlt(
            dest_dc,
            0,
            0,
            self.width,
            self.height,
            self.mem_dc,
            0,
            0,
            SRCCOPY,
        ) != 0
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.mem_dc, self.prev_obj);
            DeleteObject(self.bitmap);
            DeleteDC(self.mem_dc);
        }
    }
}

pub struct Draw<'a> {
    rt: &'a ID2D1DCRenderTarget,
    brush: &'a ID2D1SolidColorBrush,
    write: &'a IDWriteFactory,
}

impl<'a> Draw<'a> {
    pub unsafe fn clear(&self, rgb: u32) {
        self.rt.Clear(Some(&rgba(rgb, 1.0)));
    }

    pub unsafe fn fill_rounded(&self, r: RectF, radius: f32, rgb: u32, alpha: f32) {
        self.brush.SetColor(&rgba(rgb, alpha));
        self.rt.FillRoundedRectangle(&r.rounded(radius), self.brush);
    }

    pub unsafe fn stroke_rounded(&self, r: RectF, radius: f32, rgb: u32, alpha: f32, width: f32) {
        self.brush.SetColor(&rgba(rgb, alpha));
        self.rt
            .DrawRoundedRectangle(&r.rounded(radius), self.brush, width, None);
    }

    pub unsafe fn fill_circle(&self, cx: f32, cy: f32, radius: f32, rgb: u32, alpha: f32) {
        self.brush.SetColor(&rgba(rgb, alpha));
        let e = D2D1_ELLIPSE {
            point: D2D_POINT_2F { x: cx, y: cy },
            radiusX: radius,
            radiusY: radius,
        };
        self.rt.FillEllipse(&e, self.brush);
    }

    pub unsafe fn stroke_circle(
        &self,
        cx: f32,
        cy: f32,
        radius: f32,
        rgb: u32,
        alpha: f32,
        width: f32,
    ) {
        self.brush.SetColor(&rgba(rgb, alpha));
        let e = D2D1_ELLIPSE {
            point: D2D_POINT_2F { x: cx, y: cy },
            radiusX: radius,
            radiusY: radius,
        };
        self.rt.DrawEllipse(&e, self.brush, width, None);
    }

    pub unsafe fn line(&self, x1: f32, y1: f32, x2: f32, y2: f32, rgb: u32, alpha: f32, w: f32) {
        self.brush.SetColor(&rgba(rgb, alpha));
        self.rt.DrawLine(
            D2D_POINT_2F { x: x1, y: y1 },
            D2D_POINT_2F { x: x2, y: y2 },
            self.brush,
            w,
            None,
        );
    }

    pub unsafe fn push_clip(&self, r: RectF) {
        self.rt
            .PushAxisAlignedClip(&r.d2d(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    }

    pub unsafe fn pop_clip(&self) {
        self.rt.PopAxisAlignedClip();
    }

    unsafe fn text_format(
        &self,
        size: f32,
        weight: DWRITE_FONT_WEIGHT,
        align: Align,
        wrap: bool,
    ) -> Option<IDWriteTextFormat> {
        let fmt = self
            .write
            .CreateTextFormat(
                win_w!("Segoe UI"),
                None,
                weight,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                size,
                win_w!("zh-CN"),
            )
            .ok()?;
        let _ = fmt.SetTextAlignment(match align {
            Align::Left => DWRITE_TEXT_ALIGNMENT_LEADING,
            Align::Center => DWRITE_TEXT_ALIGNMENT_CENTER,
            Align::Right => DWRITE_TEXT_ALIGNMENT_TRAILING,
        });
        let _ = fmt.SetParagraphAlignment(if wrap {
            DWRITE_PARAGRAPH_ALIGNMENT_NEAR
        } else {
            DWRITE_PARAGRAPH_ALIGNMENT_CENTER
        });
        let _ = fmt.SetWordWrapping(if wrap {
            DWRITE_WORD_WRAPPING_EMERGENCY_BREAK
        } else {
            DWRITE_WORD_WRAPPING_NO_WRAP
        });
        if !wrap {
            if let Ok(ellipsis) = self.write.CreateEllipsisTrimmingSign(&fmt) {
                let _ = fmt.SetTrimming(
                    &DWRITE_TRIMMING {
                        granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                        delimiter: 0,
                        delimiterCount: 0,
                    },
                    &ellipsis,
                );
            }
        }
        Some(fmt)
    }

    pub unsafe fn text(
        &self,
        s: &str,
        r: RectF,
        size: f32,
        bold: bool,
        rgb: u32,
        align: Align,
        wrap: bool,
    ) {
        let weight = if bold {
            DWRITE_FONT_WEIGHT_SEMI_BOLD
        } else {
            DWRITE_FONT_WEIGHT_REGULAR
        };
        self.text_w(s, r, size, weight, rgb, align, wrap);
    }

    pub unsafe fn text_w(
        &self,
        s: &str,
        r: RectF,
        size: f32,
        weight: DWRITE_FONT_WEIGHT,
        rgb: u32,
        align: Align,
        wrap: bool,
    ) {
        let Some(fmt) = self.text_format(size, weight, align, wrap) else {
            return;
        };
        let wide: Vec<u16> = s.encode_utf16().collect();
        self.brush.SetColor(&rgba(rgb, 1.0));
        self.rt.DrawText(
            &wide,
            &fmt,
            &r.d2d(),
            self.brush,
            D2D1_DRAW_TEXT_OPTIONS_CLIP,
            DWRITE_MEASURING_MODE_NATURAL,
        );
    }

    pub unsafe fn measure_height(&self, s: &str, max_w: f32, size: f32, bold: bool) -> f32 {
        let weight = if bold {
            DWRITE_FONT_WEIGHT_SEMI_BOLD
        } else {
            DWRITE_FONT_WEIGHT_REGULAR
        };
        let Some(fmt) = self.text_format(size, weight, Align::Left, true) else {
            return size * 1.4;
        };
        let wide: Vec<u16> = s.encode_utf16().collect();
        let Ok(layout) = self
            .write
            .CreateTextLayout(&wide, &fmt, max_w.max(10.0), 4000.0)
        else {
            return size * 1.4;
        };
        let mut metrics = DWRITE_TEXT_METRICS::default();
        if layout.GetMetrics(&mut metrics).is_ok() {
            metrics.height.ceil()
        } else {
            size * 1.4
        }
    }

    pub unsafe fn measure_width(&self, s: &str, size: f32, bold: bool) -> f32 {
        let weight = if bold {
            DWRITE_FONT_WEIGHT_SEMI_BOLD
        } else {
            DWRITE_FONT_WEIGHT_REGULAR
        };
        let Some(fmt) = self.text_format(size, weight, Align::Left, false) else {
            return s.chars().count() as f32 * size * 0.7;
        };
        let wide: Vec<u16> = s.encode_utf16().collect();
        let Ok(layout) = self.write.CreateTextLayout(&wide, &fmt, 2000.0, 200.0) else {
            return s.chars().count() as f32 * size * 0.7;
        };
        let mut metrics = DWRITE_TEXT_METRICS::default();
        if layout.GetMetrics(&mut metrics).is_ok() {
            metrics.widthIncludingTrailingWhitespace.ceil()
        } else {
            s.chars().count() as f32 * size * 0.7
        }
    }

    // --- macOS-inspired reusable controls ---

    pub unsafe fn brand_bars(&self, x: f32, cy: f32) {
        let heights = [4.0f32, 8.0, 11.5, 6.0, 9.0, 4.0];
        let colors = [0x00b99d, 0x009de9, 0x4755ed, 0x9a41f5, 0xf04b9c, 0xff8858];
        for i in 0..6 {
            let h = heights[i];
            self.fill_rounded(
                RectF::new(x + i as f32 * 5.0, cy - h, 3.0, h * 2.0),
                1.5,
                colors[i],
                1.0,
            );
        }
    }

    pub unsafe fn card(&self, r: RectF, radius: f32) {
        // Subtle macOS bottom ambient elevation
        self.fill_rounded(RectF::new(r.x, r.y + 1.0, r.w, r.h), radius, 0x000000, 0.04);
        self.fill_rounded(r, radius, CARD, 1.0);
        self.stroke_rounded(r, radius, BORDER, 0.9, 1.0);
    }

    pub unsafe fn close_button(&self, r: RectF, hovered: bool, pressed: bool) {
        let cx = r.x + r.w / 2.0;
        let cy = r.y + r.h / 2.0;
        if pressed {
            self.fill_circle(cx, cy, 13.0, TRACK_OFF, 0.9);
        } else if hovered {
            self.fill_circle(cx, cy, 13.0, CLOSE_HOVER, 0.85);
        }
        let d = 4.5;
        let col = if hovered || pressed { INK } else { SUB };
        self.line(cx - d, cy - d, cx + d, cy + d, col, 1.0, 1.6);
        self.line(cx + d, cy - d, cx - d, cy + d, col, 1.0, 1.6);
    }

    pub unsafe fn mac_switch(&self, r: RectF, on: bool, hovered: bool) {
        let radius = r.h / 2.0;
        let track = if on { GREEN } else { TRACK_OFF };
        self.fill_rounded(r, radius, track, if hovered { 0.92 } else { 1.0 });
        let pad = 2.0;
        let knob_r = (r.h - pad * 2.0) / 2.0;
        let cx = if on {
            r.x + r.w - pad - knob_r
        } else {
            r.x + pad + knob_r
        };
        let cy = r.y + r.h / 2.0;
        self.fill_circle(cx, cy + 0.8, knob_r, 0x000000, 0.14);
        self.fill_circle(cx, cy, knob_r, 0xffffff, 1.0);
    }

    pub unsafe fn mac_slider(&self, r: RectF, ratio: f32, hovered: bool, dragging: bool) {
        let t = ratio.clamp(0.0, 1.0);
        let cy = r.y + r.h / 2.0;
        let pad = 9.0;
        let track_x = r.x + pad;
        let track_w = (r.w - pad * 2.0).max(1.0);
        let track_h = 4.0;
        self.fill_rounded(
            RectF::new(track_x, cy - track_h / 2.0, track_w, track_h),
            2.0,
            BORDER,
            1.0,
        );
        let fill_w = (track_w * t).max(0.0);
        if fill_w > 0.5 {
            self.fill_rounded(
                RectF::new(track_x, cy - track_h / 2.0, fill_w, track_h),
                2.0,
                BLUE,
                1.0,
            );
        }
        let thumb_x = track_x + fill_w;
        let thumb_r = if dragging {
            9.5
        } else if hovered {
            9.0
        } else {
            8.5
        };
        self.fill_circle(thumb_x, cy + 1.2, thumb_r, 0x000000, 0.16);
        self.fill_circle(thumb_x, cy, thumb_r, 0xffffff, 1.0);
        self.stroke_circle(
            thumb_x,
            cy,
            thumb_r,
            if dragging { BLUE } else { TRACK_OFF },
            1.0,
            if dragging { 1.4 } else { 1.0 },
        );
    }

    pub unsafe fn pill_button(
        &self,
        r: RectF,
        radius: f32,
        bg: u32,
        border: Option<u32>,
        fg: u32,
        label: &str,
        size: f32,
        bold: bool,
    ) {
        self.fill_rounded(r, radius, bg, 1.0);
        if let Some(edge) = border {
            self.stroke_rounded(r, radius, edge, 1.0, 1.0);
        }
        self.text(label, r, size, bold, fg, Align::Center, false);
    }

    pub unsafe fn voice_dock(
        &self,
        r: RectF,
        mode: i32,
        t_secs: f32,
        levels: &[i32; 7],
        hovered: bool,
        pressed: bool,
    ) {
        let radius = r.h / 2.0;
        match mode {
            2 => {
                // Listening: bright frosted macOS-style capsule with colorful 3-layer waveform
                self.fill_rounded(RectF::new(r.x, r.y + 1.5, r.w, r.h), radius, 0x000000, 0.06);
                self.fill_rounded(r, radius, LISTENING_BG, 1.0);
                self.stroke_rounded(r, radius, BLUE, if hovered { 0.55 } else { 0.35 }, 1.2);

                // Draw animated colorful wave in the left/center area
                let avg = levels.iter().map(|&v| v.clamp(0, 100)).sum::<i32>() as f32 / 7.0;
                let intensity = ((avg - 2.0).max(0.0) / 98.0).sqrt();
                let wave_colors = [0x009de9, 0x7b5cf5, 0xf04b9c];
                let wave_left = r.x + 22.0;
                let wave_w = r.w - 44.0;
                let cy = r.y + r.h / 2.0;
                for (layer, &col) in wave_colors.iter().enumerate() {
                    let lf = layer as f32;
                    self.brush.SetColor(&rgba(col, 0.32 + 0.38 * intensity));
                    let steps = 48;
                    let mut prev: Option<D2D_POINT_2F> = None;
                    for s in 0..=steps {
                        let u = s as f32 / steps as f32;
                        let pos = u * 6.0;
                        let idx = (pos as usize).min(5);
                        let mix = pos - idx as f32;
                        let lvl = levels[idx] as f32 * (1.0 - mix) + levels[idx + 1] as f32 * mix;
                        let v = ((lvl - 2.0).max(0.0) / 98.0).sqrt();
                        let phase = std::f32::consts::TAU
                            * (u * (2.2 + lf * 0.35) - t_secs * (0.65 + lf * 0.16))
                            + lf * 1.9;
                        let env = (std::f32::consts::PI * u).sin().powi(2);
                        let amp = (4.5 + (std::f32::consts::TAU * t_secs * 0.3).sin() + v * 12.0)
                            * phase.sin();
                        let pt = D2D_POINT_2F {
                            x: wave_left + wave_w * u,
                            y: cy - env * amp,
                        };
                        if let Some(p0) = prev {
                            self.rt
                                .DrawLine(p0, pt, self.brush, 1.8 + intensity * 0.8, None);
                        }
                        prev = Some(pt);
                    }
                }
                self.text(
                    "聆听中 · 点击结束",
                    r,
                    14.0,
                    true,
                    INK,
                    Align::Center,
                    false,
                );
            }
            1 => {
                let bg = if pressed { 0x48484a } else { 0x636366 };
                self.fill_rounded(r, radius, bg, 1.0);
                self.text(
                    "连接中 · 点击取消",
                    r,
                    14.0,
                    true,
                    0xffffff,
                    Align::Center,
                    false,
                );
            }
            3 | 4 => {
                let bg = if pressed { BLUE_PRESS } else { BLUE };
                self.fill_rounded(r, radius, bg, 1.0);
                self.text(
                    "整理保存中 · 点击取消",
                    r,
                    14.0,
                    true,
                    0xffffff,
                    Align::Center,
                    false,
                );
            }
            _ => {
                let bg = if pressed {
                    0x000000
                } else if hovered {
                    0x2c2c2e
                } else {
                    INK
                };
                self.fill_rounded(RectF::new(r.x, r.y + 2.0, r.w, r.h), radius, 0x000000, 0.12);
                self.fill_rounded(r, radius, bg, 1.0);
                // Mini spectrum emblem to the left of label
                let cx = r.x + r.w / 2.0 - 78.0;
                let cy = r.y + r.h / 2.0;
                for (i, &(h, col)) in [
                    (4.0, 0x00b99d),
                    (8.5, 0x009de9),
                    (6.0, 0x9a41f5),
                    (4.5, 0xf04b9c),
                ]
                .iter()
                .enumerate()
                {
                    self.fill_rounded(
                        RectF::new(cx + i as f32 * 4.5, cy - h, 2.5, h * 2.0),
                        1.25,
                        col,
                        1.0,
                    );
                }
                self.text(
                    "点击开始语音管理",
                    RectF::new(r.x + 12.0, r.y, r.w - 12.0, r.h),
                    14.5,
                    true,
                    0xffffff,
                    Align::Center,
                    false,
                );
            }
        }
    }
}
