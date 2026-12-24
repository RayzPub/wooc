use super::*;
use windows_sys::Win32::UI::Shell::*;

pub(super) const EVENT: u32 = WM_APP + 2;
pub(super) const SETTINGS: usize = 1;
pub(super) const EXIT: usize = 2;
pub(super) const FORCE: usize = 3;
pub(super) const MEMORY: usize = 4;

pub(super) struct Tray(NOTIFYICONDATAW);

fn icon_pixels() -> [u32; 32 * 32] {
    std::array::from_fn(|i| {
        let x = (i % 32) as f32 - 15.5;
        let y = (i / 32) as f32 - 15.5;
        let distance = x.hypot(y);
        let alpha = (16. - distance).clamp(0., 1.);
        let rim = (distance - 13.8).clamp(0., 1.);
        let eye = (2.5 - (x.abs() - 4.).hypot((y.abs() - 2.5).max(0.))).clamp(0., 1.);
        let channel = |base: f32, border: f32, white: f32| {
            let face = base + (border - base) * rim;
            ((face + (white - face) * eye) * alpha).round() as u32
        };
        ((alpha * 255.).round() as u32) << 24
            | channel(37., 108., 246.) << 16
            | channel(40., 115., 248.) << 8
            | channel(49., 133., 255.)
    })
}

#[test]
fn tray_face_has_two_eyes_and_smooth_edges() {
    let pixels = icon_pixels();
    assert_eq!(pixels[0], 0);
    assert_eq!(pixels[16 * 32 + 15], 0xff252831);
    for x in [11, 20] {
        assert_eq!(pixels[16 * 32 + x], 0xfff6f8ff);
    }
    assert!(pixels.iter().any(|p| (1..255).contains(&(p >> 24))));
}

impl Tray {
    pub(super) unsafe fn new(h: HWND) -> Self {
        let mut data: NOTIFYICONDATAW = zeroed();
        data.hWnd = h;
        data.uID = 1;
        data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
        data.uCallbackMessage = EVENT;
        for (dest, src) in data.szTip.iter_mut().zip(w("wooc · 设置与退出")) {
            *dest = src;
        }
        let pixels = icon_pixels();
        data.hIcon = CreateIcon(
            GetModuleHandleW(null()),
            32,
            32,
            1,
            32,
            [0u8; 128].as_ptr(),
            pixels.as_ptr().cast(),
        );
        Self(data)
    }

    pub(super) unsafe fn add(&self) -> bool {
        Shell_NotifyIconW(NIM_ADD, &self.0) != 0
    }
}

impl Drop for Tray {
    fn drop(&mut self) {
        unsafe {
            Shell_NotifyIconW(NIM_DELETE, &self.0);
            DestroyIcon(self.0.hIcon);
        }
    }
}

pub(super) unsafe fn menu(h: HWND, busy: bool) -> usize {
    let menu = CreatePopupMenu();
    if menu.is_null() {
        return 0;
    }
    let mut p = zeroed();
    GetCursorPos(&mut p);
    AppendMenuW(
        menu,
        if busy { MF_GRAYED } else { MF_STRING },
        SETTINGS,
        w("设置").as_ptr(),
    );
    AppendMenuW(
        menu,
        if busy { MF_GRAYED } else { MF_STRING },
        MEMORY,
        w("词库与常用信息").as_ptr(),
    );
    if busy {
        AppendMenuW(menu, MF_STRING, FORCE, w("立即断开本轮").as_ptr());
    }
    AppendMenuW(menu, MF_STRING, EXIT, w("退出").as_ptr());
    SetForegroundWindow(h);
    let command = TrackPopupMenu(
        menu,
        TPM_RETURNCMD | TPM_RIGHTBUTTON,
        p.x,
        p.y,
        0,
        h,
        null(),
    );
    PostMessageW(h, WM_NULL, 0, 0);
    DestroyMenu(menu);
    command as usize
}
