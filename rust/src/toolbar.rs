use windows::{
    core::{w, Result},
    Win32::{
        Foundation::HWND,
        Graphics::{
            Direct2D::{Common::*, *},
            DirectWrite::*,
        },
    },
};
use windows_sys::Win32::{
    Foundation::SIZE,
    Graphics::Gdi::*,
    UI::WindowsAndMessaging::{UpdateLayeredWindow, ULW_ALPHA},
};

pub struct Frame {
    window: HWND,
    width: u32,
    height: u32,
    dpi: u32,
    mode: u32,
    seconds: f32,
    levels: [i32; 7],
}

impl Frame {
    pub fn for_window(
        window: HWND,
        width: u32,
        height: u32,
        dpi: u32,
        mode: u32,
        elapsed_ms: u32,
        levels: [i32; 7],
    ) -> Self {
        Self {
            window,
            width,
            height,
            dpi,
            mode,
            seconds: (elapsed_ms % 600_000) as f32 / 1000.,
            levels,
        }
    }
    pub fn eyes(&self) -> (f32, f32, f32) {
        if self.mode != 0 {
            return (0., 0., 6.5);
        }
        let t = self.seconds % 12.;
        let smooth = |x: f32| {
            let x = x.clamp(0., 1.);
            x * x * (3. - 2. * x)
        };
        let glance = |start: f32| smooth((t - start) / 0.32) - smooth((t - start - 0.95) / 0.4);
        let right = glance(2.2);
        let left = glance(8.1);
        let blink = smooth(1. - (t % 6. - 4.65).abs() / 0.13);
        (3.5 * (right - left), -1.6 * right + left, 6.5 - 5.4 * blink)
    }
    fn intensity(&self) -> f32 {
        let avg = self.levels.iter().map(|&v| v.clamp(0, 100)).sum::<i32>() as f32 / 7.;
        ((avg - 2.).max(0.) / 98.).sqrt()
    }
    fn wave(&self, u: f32, layer: f32) -> f32 {
        use std::f32::consts::{PI, TAU};
        let t = self.seconds;
        let pos = u * 6.;
        let i = (pos as usize).min(5);
        let mix = pos - i as f32;
        let level = self.levels[i] as f32 * (1. - mix) + self.levels[i + 1] as f32 * mix;
        let voice = ((level - 2.) / 98.).clamp(0., 1.).sqrt();
        let envelope = (PI * u).sin().powi(2);
        let phase = TAU * (u * (2.1 + layer * 0.32) - t * (0.55 + layer * 0.15)) + layer * 2.;
        let breath = 5. + (TAU * t * 0.25).sin();
        envelope * ((breath + voice * 9.) * phase.sin() + voice * 3. * (phase * 2.7).sin())
    }
}

#[test]
fn idle_eyes_glance_blink_and_rest() {
    let mut f = Frame::for_window(HWND::default(), 50, 50, 96, 0, 0, [0; 7]);
    assert_eq!(f.eyes(), (0., 0., 6.5));
    f.seconds = 2.8;
    assert!(f.eyes().0 > 3.);
    f.seconds = 8.8;
    assert!(f.eyes().0 < -3.);
    f.seconds = 4.65;
    assert!(f.eyes().2 < 1.2);
    f.mode = 3;
    assert_eq!(f.eyes(), (0., 0., 6.5));
}

#[test]
fn listening_wave_moves_in_silence_and_responds_to_volume() {
    let mut f = Frame::for_window(HWND::default(), 144, 50, 96, 2, 0, [0; 7]);
    let quiet = f.wave(0.5, 0.);
    f.seconds = 0.5;
    assert!((f.wave(0.5, 0.) - quiet).abs() > 1.);
    let peak = |f: &Frame| {
        (0..=100)
            .map(|i| f.wave(i as f32 / 100., 0.).abs())
            .fold(0., f32::max)
    };
    assert!(peak(&f) <= 6.);
    assert_eq!(f.intensity(), 0.);
    f.levels.fill(100);
    assert_eq!(f.intensity(), 1.);
    assert!((10.0..=18.).contains(&peak(&f)));
    assert!(f.wave(0., 0.).abs() < 0.01 && f.wave(1., 0.).abs() < 0.01);
}

fn color(rgb: u32) -> D2D1_COLOR_F {
    let channel = |shift: u32| ((rgb >> shift) & 255) as f32 / 255.;
    D2D1_COLOR_F {
        r: channel(16),
        g: channel(8),
        b: channel(0),
        a: 1.,
    }
}

fn rounded(left: f32, top: f32, right: f32, bottom: f32, radius: f32) -> D2D1_ROUNDED_RECT {
    D2D1_ROUNDED_RECT {
        rect: D2D_RECT_F {
            left,
            top,
            right,
            bottom,
        },
        radiusX: radius,
        radiusY: radius,
    }
}

// Keep a 32-bit premultiplied surface for Windows to composite over the desktop.
struct Layer {
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
}

impl Layer {
    unsafe fn new(surface: &ID2D1DCRenderTarget, size: D2D_SIZE_U) -> Result<Self> {
        let mut info: BITMAPINFO = std::mem::zeroed();
        info.bmiHeader.biSize = std::mem::size_of::<BITMAPINFOHEADER>() as u32;
        info.bmiHeader.biWidth = size.width as i32;
        info.bmiHeader.biHeight = -(size.height as i32);
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        let dc = CreateCompatibleDC(std::ptr::null_mut());
        if dc.is_null() {
            return Err(windows::core::Error::from_win32());
        }
        let mut bits = std::ptr::null_mut();
        let bitmap = CreateDIBSection(
            dc,
            &info,
            DIB_RGB_COLORS,
            &mut bits,
            std::ptr::null_mut(),
            0,
        );
        if bitmap.is_null() {
            let err = windows::core::Error::from_win32();
            DeleteDC(dc);
            return Err(err);
        }
        let previous = SelectObject(dc, bitmap);
        let layer = Self {
            dc,
            bitmap,
            previous,
        };
        if previous.is_null() {
            return Err(windows::core::Error::from_win32());
        }
        surface.BindDC(
            windows::Win32::Graphics::Gdi::HDC(dc),
            &windows::Win32::Foundation::RECT {
                left: 0,
                top: 0,
                right: size.width as i32,
                bottom: size.height as i32,
            },
        )?;
        Ok(layer)
    }

    unsafe fn present(&self, f: &Frame) -> Result<()> {
        let blend = BLENDFUNCTION {
            BlendOp: AC_SRC_OVER as u8,
            BlendFlags: 0,
            SourceConstantAlpha: 255,
            AlphaFormat: AC_SRC_ALPHA as u8,
        };
        let size = SIZE {
            cx: f.width as i32,
            cy: f.height as i32,
        };
        if UpdateLayeredWindow(
            f.window.0,
            std::ptr::null_mut(),
            std::ptr::null(),
            &size,
            self.dc,
            &windows_sys::Win32::Foundation::POINT { x: 0, y: 0 },
            0,
            &blend,
            ULW_ALPHA,
        ) == 0
        {
            return Err(windows::core::Error::from_win32());
        }
        Ok(())
    }
}

impl Drop for Layer {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.previous);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

const LISTENING_BG: u32 = 0xeff2f7;

#[test]
fn rounded_edges_and_wave_ends_are_soft() {
    use std::ptr::{null, null_mut};
    use windows_sys::Win32::UI::WindowsAndMessaging::*;
    unsafe {
        let hwnd = CreateWindowExW(
            WS_EX_LAYERED,
            w!("STATIC").as_ptr(),
            null(),
            WS_POPUP,
            0,
            0,
            50,
            50,
            null_mut(),
            null_mut(),
            null_mut(),
            null(),
        );
        assert!(!hwnd.is_null());
        let mut bar = None;
        for (width, height, dpi, mode, level) in [
            (50, 50, 96, 0),
            (144, 50, 96, 2),
            (180, 63, 120, 2),
            (288, 100, 192, 2),
            (100, 100, 192, 3),
        ]
        .into_iter()
        .flat_map(|(w, h, d, m)| [0, 100].map(|v| (w, h, d, m, v)))
        {
            let f = Frame::for_window(HWND(hwnd), width, height, dpi, mode, 0, [level; 7]);
            Bar::render(&mut bar, &f, "").unwrap();
            let mut bitmap: BITMAP = std::mem::zeroed();
            assert_ne!(
                GetObjectW(
                    bar.as_ref().unwrap().layer.bitmap,
                    std::mem::size_of::<BITMAP>() as i32,
                    (&mut bitmap as *mut BITMAP).cast()
                ),
                0
            );
            GdiFlush();
            assert!(!bitmap.bmBits.is_null());
            let pixels =
                std::slice::from_raw_parts(bitmap.bmBits.cast::<u32>(), (width * height) as usize);
            assert_eq!(pixels[0], 0);
            if mode == 2 {
                let contrast = |x: u32| {
                    pixels
                        .chunks_exact(width as usize)
                        .skip(height as usize * 2 / 5)
                        .take(height as usize / 5)
                        .map(|row| (row[x as usize] >> 8 & 255).abs_diff(LISTENING_BG >> 8 & 255))
                        .max()
                        .unwrap()
                };
                for right in [false, true] {
                    let sample = |dip| {
                        let x = dip * dpi / 96;
                        contrast(if right { width - 1 - x } else { x })
                    };
                    assert!(sample(10) < 8);
                    assert!(sample(19) > sample(10) + 8);
                    assert!(sample(34) > 35);
                }
            }
            assert_eq!(
                pixels[((height / 2) * width + width / 2) as usize] >> 24,
                255
            );
            assert!(
                pixels
                    .iter()
                    .filter(|&&p| (1..255).contains(&(p >> 24)))
                    .count()
                    > height as usize
            );
        }
        drop(bar);
        DestroyWindow(hwnd);
    }
}

pub struct Bar {
    factory: ID2D1Factory,
    surface: ID2D1DCRenderTarget,
    layer: Layer,
    brush: ID2D1SolidColorBrush,
    spectrum: ID2D1LinearGradientBrush,
    wave_fade: ID2D1LinearGradientBrush,
    finishing: ID2D1LinearGradientBrush,
    write: IDWriteFactory,
    layouts: Vec<(D2D_POINT_2F, IDWriteTextLayout, u32)>,
    status: Vec<u16>,
    size: D2D_SIZE_U,
    dpi: u32,
}

impl Bar {
    /// # Safety
    /// The frame must reference a live window on this UI thread.
    pub unsafe fn render(slot: &mut Option<Self>, f: &Frame, status: &str) -> Result<()> {
        if slot.is_none() {
            *slot = Some(Self::new(f)?)
        }
        let result = slot
            .as_mut()
            .unwrap()
            .paint(f, &status.encode_utf16().collect::<Vec<_>>());
        if result.is_err() {
            *slot = None
        }
        result
    }
    unsafe fn new(f: &Frame) -> Result<Self> {
        let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
        let size = D2D_SIZE_U {
            width: f.width,
            height: f.height,
        };
        let surface = factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
            r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            },
            dpiX: f.dpi as f32,
            dpiY: f.dpi as f32,
            ..Default::default()
        })?;
        let layer = Layer::new(&surface, size)?;
        let linear = |stops: &[D2D1_GRADIENT_STOP], extend| -> Result<ID2D1LinearGradientBrush> {
            let stops = surface.CreateGradientStopCollection(stops, D2D1_GAMMA_2_2, extend)?;
            surface.CreateLinearGradientBrush(
                &D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
                    startPoint: D2D_POINT_2F { x: 0., y: 0. },
                    endPoint: D2D_POINT_2F { x: 1., y: 0. },
                },
                None,
                &stops,
            )
        };
        let gradient = |palette: &[u32]| {
            let stops: Vec<_> = palette
                .iter()
                .enumerate()
                .map(|(i, &rgb)| D2D1_GRADIENT_STOP {
                    position: i as f32 / (palette.len() - 1) as f32,
                    color: color(rgb),
                })
                .collect();
            linear(&stops, D2D1_EXTEND_MODE_WRAP)
        };
        // Fade the combined strokes and glow together so overlapping colors
        // cannot leave a visible seam where the three paths end.
        let fade: [_; 41] = std::array::from_fn(|i| {
            let position = i as f32 / 40.;
            let t = (position.min(1. - position) / 0.20).min(1.);
            let mut color = color(LISTENING_BG);
            color.a = 1. - t * t * (3. - 2. * t);
            D2D1_GRADIENT_STOP { position, color }
        });
        Ok(Self {
            factory,
            wave_fade: linear(&fade, D2D1_EXTEND_MODE_CLAMP)?,
            spectrum: gradient(&[
                0x00b99d, 0x009de9, 0x4755ed, 0x9a41f5, 0xf04b9c, 0xff8858, 0x00b99d,
            ])?,
            finishing: gradient(&[0x426bea, 0x48baff, 0x4deac0])?,
            brush: surface.CreateSolidColorBrush(&color(0), None)?,
            surface,
            layer,
            size,
            dpi: f.dpi,
            write: DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?,
            layouts: Vec::new(),
            status: Vec::new(),
        })
    }

    unsafe fn label(
        &mut self,
        text: &[u16],
        bounds: [f32; 4],
        size: f32,
        rgb: u32,
        wrap: bool,
    ) -> Result<()> {
        if text.is_empty() {
            return Ok(());
        }
        let [x, y, width, height] = bounds;
        let weight = if size >= 15. {
            DWRITE_FONT_WEIGHT_SEMI_BOLD
        } else {
            DWRITE_FONT_WEIGHT_NORMAL
        };
        let format = self.write.CreateTextFormat(
            w!("Microsoft YaHei UI"),
            None,
            weight,
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            size,
            w!("zh-CN"),
        )?;
        if !wrap {
            format.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
            format.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER)?;
            format.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER)?;
        }
        let ellipsis = self.write.CreateEllipsisTrimmingSign(&format)?;
        format.SetTrimming(
            &DWRITE_TRIMMING {
                granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                ..Default::default()
            },
            &ellipsis,
        )?;
        let layout = self.write.CreateTextLayout(text, &format, width, height)?;
        self.layouts.push((D2D_POINT_2F { x, y }, layout, rgb));
        Ok(())
    }

    unsafe fn curve(&self, points: &[D2D_POINT_2F]) -> Result<ID2D1PathGeometry> {
        let path = self.factory.CreatePathGeometry()?;
        let sink = path.Open()?;
        sink.BeginFigure(points[0], D2D1_FIGURE_BEGIN_HOLLOW);
        sink.AddLines(&points[1..]);
        sink.EndFigure(D2D1_FIGURE_END_OPEN);
        sink.Close()?;
        Ok(path)
    }

    unsafe fn assistant(&self, f: &Frame, width: f32, height: f32) -> Result<()> {
        let (cx, cy) = (width * 0.5, height * 0.5);
        let pill = |x: f32, y: f32, r: f32, h: f32, rgb| {
            self.brush.SetColor(&color(rgb));
            self.surface
                .FillRoundedRectangle(&rounded(x - r, y - h, x + r, y + h, r), &self.brush);
        };
        match f.mode {
            2 => {
                let inset = 10.;
                let energy = f.intensity();
                for (layer, opacity, stroke) in [(2., 0.38, 1.8), (1., 0.56, 2.1), (0., 0.84, 2.7)]
                {
                    let points: [_; 129] = std::array::from_fn(|i| {
                        let u = i as f32 / 128.;
                        D2D_POINT_2F {
                            x: inset + u * (width - 2. * inset),
                            y: cy + f.wave(u, layer),
                        }
                    });
                    let path = self.curve(&points)?;
                    let span = width * 1.15;
                    let offset = span * ((f.seconds / 8. + layer * 0.28).fract() - 1.);
                    let brush = &self.spectrum;
                    brush.SetStartPoint(D2D_POINT_2F { x: offset, y: cy });
                    brush.SetEndPoint(D2D_POINT_2F {
                        x: offset + span,
                        y: cy,
                    });
                    brush.SetOpacity(0.07 + energy * 0.08);
                    self.surface.DrawGeometry(&path, brush, stroke + 5., None);
                    brush.SetOpacity(opacity + energy * 0.16);
                    self.surface
                        .DrawGeometry(&path, brush, stroke + energy * 0.7, None);
                }
                self.wave_fade
                    .SetStartPoint(D2D_POINT_2F { x: inset, y: cy });
                self.wave_fade.SetEndPoint(D2D_POINT_2F {
                    x: width - inset,
                    y: cy,
                });
                self.surface.FillRoundedRectangle(
                    &rounded(2., 2., width - 2., height - 2., cy - 2.),
                    &self.wave_fade,
                );
            }
            _ => {
                let (dx, dy, half) = f.eyes();
                for x in [cx - 6., cx + 6.] {
                    pill(x + dx, cy + dy, 2.8, half, 0xf6f8ff);
                }
                if matches!(f.mode, 1 | 3) {
                    let finishing = f.mode == 3;
                    let speed = if finishing { 0.55 } else { 0.8 };
                    let arc: [_; 49] = std::array::from_fn(|i| {
                        let a = f.seconds * std::f32::consts::TAU * speed + i as f32 * 0.045;
                        D2D_POINT_2F {
                            x: cx + 20. * a.cos(),
                            y: cy + 20. * a.sin(),
                        }
                    });
                    let path = self.curve(&arc)?;
                    if finishing {
                        let brush = &self.finishing;
                        brush.SetStartPoint(arc[0]);
                        brush.SetEndPoint(arc[48]);
                        brush.SetOpacity(0.14);
                        self.surface.DrawGeometry(&path, brush, 6., None);
                        brush.SetOpacity(1.);
                        self.surface.DrawGeometry(&path, brush, 2.6, None);
                        pill(arc[0].x, arc[0].y, 1.3, 1.3, 0x426bea);
                        pill(arc[48].x, arc[48].y, 1.3, 1.3, 0x4deac0);
                    } else {
                        self.brush.SetColor(&color(0xc1cee7));
                        self.surface.DrawGeometry(&path, &self.brush, 2., None);
                        for p in [arc[0], arc[48]] {
                            pill(p.x, p.y, 1., 1., 0xc1cee7);
                        }
                    }
                }
            }
        }
        Ok(())
    }

    unsafe fn paint(&mut self, f: &Frame, status: &[u16]) -> Result<()> {
        let size = D2D_SIZE_U {
            width: f.width,
            height: f.height,
        };
        let scale = 96. / f.dpi as f32;
        let (width, height) = (f.width as f32 * scale, f.height as f32 * scale);
        let resized = size != self.size || f.dpi != self.dpi;
        if resized {
            self.layer = Layer::new(&self.surface, size)?;
            self.surface.SetDpi(f.dpi as f32, f.dpi as f32);
            self.size = size;
            self.dpi = f.dpi;
        }
        let listening = status.is_empty() && f.mode == 2;
        let background = if listening { LISTENING_BG } else { 0x252831 };
        if resized || self.status != status {
            self.layouts.clear();
            if !status.is_empty() {
                self.label(
                    status,
                    [16., 10., width - 32., height - 18.],
                    14.,
                    0xe6e5f0,
                    true,
                )?;
            }
            self.status = status.to_vec();
        }
        let rt = &self.surface;
        let brush = &self.brush;
        rt.BeginDraw();
        rt.Clear(Some(&D2D1_COLOR_F::default()));
        brush.SetColor(&color(if listening { 0xb2bac8 } else { 0x515663 }));
        let radius = if status.is_empty() { height / 2. } else { 12. };
        rt.FillRoundedRectangle(&rounded(0., 0., width, height, radius), brush);
        brush.SetColor(&color(background));
        let inset = 1.25;
        rt.FillRoundedRectangle(
            &rounded(inset, inset, width - inset, height - inset, radius - inset),
            brush,
        );
        if status.is_empty() {
            if let Err(e) = self.assistant(f, width, height) {
                let _ = rt.EndDraw(None, None);
                return Err(e);
            }
        }
        for (origin, layout, rgb) in &self.layouts {
            brush.SetColor(&color(*rgb));
            rt.DrawTextLayout(*origin, layout, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
        }
        rt.EndDraw(None, None)?;
        self.layer.present(f)
    }
}
