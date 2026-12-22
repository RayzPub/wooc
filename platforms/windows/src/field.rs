use super::*;
use std::{
    mem::{size_of, zeroed},
    time::{Duration, Instant},
};
use voice_core::editor::Effect;
use windows::Win32::{System::Com::*, UI::Accessibility::*};
use windows_sys::Win32::{
    Foundation::{CloseHandle, HWND},
    System::Threading::*,
    UI::{Controls::EM_GETLIMITTEXT, Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

#[derive(Clone, Copy, PartialEq)]
pub struct Target {
    window: usize,
    focus: usize,
    pid: u32,
}
impl Target {
    pub fn current() -> Option<Self> {
        unsafe {
            #[cfg(test)]
            if !GetFocus().is_null() {
                // Native fixture owns its own thread's edit, never the user's window.
                let focus = GetFocus() as usize;
                return Some(Self {
                    window: focus,
                    focus,
                    pid: std::process::id(),
                });
            }
            let window = GetForegroundWindow();
            let mut info = GUITHREADINFO {
                cbSize: size_of::<GUITHREADINFO>() as u32,
                ..zeroed()
            };
            let mut pid = 0;
            if window.is_null()
                || GetWindowThreadProcessId(window, &mut pid) == 0
                || GetGUIThreadInfo(0, &mut info) == 0
                || info.hwndFocus.is_null()
            {
                return None;
            }
            Some(Self {
                window: window as usize,
                focus: info.hwndFocus as usize,
                pid,
            })
        }
    }
    fn name(self) -> Option<String> {
        unsafe {
            let p = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, self.pid);
            if p.is_null() {
                return None;
            }
            let mut buf = [0u16; 2048];
            let mut n = buf.len() as u32;
            let ok = QueryFullProcessImageNameW(p, 0, buf.as_mut_ptr(), &mut n);
            CloseHandle(p);
            if ok == 0 {
                return None;
            }
            Some(
                String::from_utf16(&buf[..n as usize])
                    .ok()?
                    .rsplit('\\')
                    .next()?
                    .to_ascii_lowercase(),
            )
        }
    }
}
struct Automation {
    client: IUIAutomation,
    element: IUIAutomationElement,
    pattern: IUIAutomationTextPattern,
    browser: bool,
}
fn chromium(name: &str) -> bool {
    matches!(
        name,
        "chrome.exe" | "msedge.exe" | "brave.exe" | "vivaldi.exe" | "opera.exe"
    )
}
impl Automation {
    unsafe fn open(t: Target, name: &str) -> Option<Self> {
        let client: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
        let browser = chromium(name);
        // Chromium publishes the web accessibility tree asynchronously on first use.
        let mut element = client.GetFocusedElement().ok();
        if browser {
            for _ in 0..12 {
                if let Some(e) = &element {
                    if e.CurrentIsPassword().is_ok_and(|p| p.as_bool()) {
                        return None;
                    }
                    if e.CurrentControlType().is_ok_and(|kind| {
                        kind == UIA_EditControlTypeId || kind == UIA_GroupControlTypeId
                    }) {
                        break;
                    }
                }
                std::thread::sleep(Duration::from_millis(30));
                if Target::current() != Some(t) {
                    return None;
                }
                element = client.GetFocusedElement().ok();
            }
        }
        let element = element?;
        let kind = element.CurrentControlType().ok()?;
        if element.CurrentProcessId().ok()? as u32 != t.pid {
            return None;
        }
        let rune = name == "opencode-desktop.exe";
        if rune {
            if kind != UIA_ComboBoxControlTypeId
                || element.CurrentAutomationId().ok()? != "prompt"
                || element.CurrentFrameworkId().ok()? != "Rune"
                || element.CurrentIsOffscreen().ok()?.as_bool()
            {
                return None;
            }
        } else if browser && kind == UIA_GroupControlTypeId {
            if !element
                .CurrentAriaProperties()
                .ok()?
                .to_string()
                .split(';')
                .any(|a| a == "multiline=true")
            {
                return None;
            }
        } else if kind != UIA_EditControlTypeId && (browser || kind != UIA_DocumentControlTypeId) {
            return None;
        }
        match element.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId) {
            Ok(v) => {
                if v.CurrentIsReadOnly().ok()?.as_bool() {
                    return None;
                }
            }
            Err(_) if rune => return None,
            _ => {}
        }
        let pattern = element.GetCurrentPatternAs(UIA_TextPatternId).ok()?;
        Some(Self {
            client,
            element,
            pattern,
            browser,
        })
    }
    unsafe fn current(&self) -> Option<bool> {
        let e = self.client.GetFocusedElement().ok()?;
        Some(
            self.client
                .CompareElements(&self.element, &e)
                .ok()?
                .as_bool()
                && e.CurrentHasKeyboardFocus().ok()?.as_bool()
                && e.CurrentIsEnabled().ok()?.as_bool()
                && !e.CurrentIsPassword().ok()?.as_bool(),
        )
    }
    unsafe fn read(&self) -> Option<Snapshot> {
        if !self.current()? {
            return None;
        }
        let doc = self.pattern.DocumentRange().ok()?;
        if self.browser
            && bool::try_from(&doc.GetAttributeValue(UIA_IsReadOnlyAttributeId).ok()?).ok()?
        {
            return None;
        }
        let sels = self.pattern.GetSelection().ok()?;
        if sels.Length().ok()? != 1 {
            return None;
        }
        let sel = sels.GetElement(0).ok()?;
        let body = doc.GetText(60001).ok()?.as_wide().to_vec();
        if self.browser && !body.is_empty() {
            // Empty controls can expose their accessible label in TextPattern.
            // Require a second source for the empty value and a collapsed caret.
            let value = match self
                .element
                .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
            {
                Ok(v) => {
                    if v.CurrentIsReadOnly().ok()?.as_bool() {
                        return None;
                    }
                    v.CurrentValue().ok()?
                }
                Err(_) => self
                    .element
                    .GetCurrentPatternAs::<IUIAutomationLegacyIAccessiblePattern>(
                        UIA_LegacyIAccessiblePatternId,
                    )
                    .ok()?
                    .CurrentValue()
                    .ok()?,
            };
            let empty_line =
                body == [10] && self.element.CurrentControlType().ok()? == UIA_GroupControlTypeId;
            if value.is_empty()
                && (empty_line
                    || self
                        .element
                        .CurrentName()
                        .ok()?
                        .as_wide()
                        .starts_with(&body))
            {
                if sel
                    .CompareEndpoints(
                        TextPatternRangeEndpoint_Start,
                        &sel,
                        TextPatternRangeEndpoint_End,
                    )
                    .ok()?
                    != 0
                {
                    return None;
                }
                return Some((vec![], 0, 0));
            }
        }
        let selected = sel.GetText(60001).ok()?;
        doc.MoveEndpointByRange(
            TextPatternRangeEndpoint_End,
            &sel,
            TextPatternRangeEndpoint_Start,
        )
        .ok()?;
        let prefix = doc.GetText(60001).ok()?;
        let start = prefix.len();
        let end = start + selected.len();
        if !body.starts_with(prefix.as_wide()) || body.get(start..end)? != selected.as_wide() {
            return None;
        }
        Some((body, start, end))
    }
    unsafe fn select(&self, body: &[u16], start: usize, end: usize) -> Option<()> {
        let doc = self.pattern.DocumentRange().ok()?;
        if doc.GetText(60001).ok()?.as_wide() != body {
            return None;
        }
        doc.MoveEndpointByRange(
            TextPatternRangeEndpoint_End,
            &doc,
            TextPatternRangeEndpoint_Start,
        )
        .ok()?;
        for (endpoint, pos) in [
            (TextPatternRangeEndpoint_End, end),
            (TextPatternRangeEndpoint_Start, start),
        ] {
            let count = String::from_utf16(body.get(..pos)?).ok()?.chars().count() as i32;
            if count > 0
                && doc
                    .MoveEndpointByUnit(endpoint, TextUnit_Character, count)
                    .ok()?
                    != count
            {
                return None;
            }
        }
        if doc.GetText(60001).ok()?.as_wide() != body.get(start..end)? || !self.current()? {
            return None;
        }
        doc.Select().ok()
    }
}

type Snapshot = (Vec<u16>, usize, usize);

fn is_placeholder_newline(buf: &[u16]) -> bool {
    matches!(buf, [10] | [13] | [13, 10])
}

// UI Automation reads the document and selection in separate calls. A write
// can land between them, producing a transiently inconsistent snapshot.
// Retry observations only; never replay a selection or a keystroke.
fn confirm_any(
    candidates: &[&[u16]],
    positions: &[(usize, usize)],
    mut observe: impl FnMut() -> Option<Option<Snapshot>>,
    mut retry: impl FnMut() -> bool,
) -> Option<(usize, usize, usize)> {
    loop {
        // Outer None means we lost the target; inner None means the same
        // control has not published a coherent text/selection pair yet.
        if let Some((body, start, end)) = observe()? {
            if positions.contains(&(start, end)) {
                if let Some(idx) = candidates.iter().position(|c| *c == body.as_slice()) {
                    return Some((idx, start, end));
                }
            }
        }
        if !retry() {
            return None;
        }
    }
}

#[cfg(test)]
fn confirm(
    text: &[u16],
    positions: &[(usize, usize)],
    observe: impl FnMut() -> Option<Option<Snapshot>>,
    retry: impl FnMut() -> bool,
) -> Option<(usize, usize)> {
    confirm_any(&[text], positions, observe, retry).map(|(_, start, end)| (start, end))
}

pub struct Field {
    target: Target,
    automation: Option<Automation>,
    rich: bool,
    before: Vec<u16>,
    after: Vec<u16>,
    owned: String,
}
impl Field {
    pub fn bind(target: Target) -> Result<Self> {
        let err = "请点进可编辑的输入框，再开始口述";
        let name = target.name().ok_or(err)?;
        if matches!(name.as_str(), "windowsterminal.exe" | "conhost.exe") {
            return Err(err);
        }
        let mut buf = [0u16; 128];
        let len = unsafe { GetClassNameW(target.focus as HWND, buf.as_mut_ptr(), 128) };
        let class = String::from_utf16_lossy(&buf[..len as usize]).to_ascii_lowercase();
        let native = matches!(
            class.as_str(),
            "edit" | "richedit20w" | "richedit50w" | "richeditd2dpt" | "richeditd2d"
        ) && name != "opencode-desktop.exe";
        let automation = if native {
            None
        } else {
            Some(unsafe { Automation::open(target, &name) }.ok_or(err)?)
        };
        let mut f = Self {
            target,
            automation,
            rich: class.starts_with("richedit"),
            before: vec![],
            after: vec![],
            owned: String::new(),
        };
        let (body, i, j) = f.read().ok_or(err)?;
        if i != j || String::from_utf16(&body[..i]).is_err() {
            return Err("请先取消选区");
        }
        f.before = body[..i].to_vec();
        f.after = body[i..].to_vec();
        Ok(f)
    }
    pub fn current(&self) -> bool {
        if Target::current() != Some(self.target) {
            return false;
        }
        unsafe {
            if let Some(a) = &self.automation {
                return a.current() == Some(true);
            }
            let style = GetWindowLongW(self.target.focus as HWND, GWL_STYLE);
            style != 0 && style & (ES_PASSWORD | ES_READONLY | ES_NUMBER | WS_DISABLED as i32) == 0
        }
    }
    unsafe fn send(&self, msg: u32, w: usize, l: isize) -> Option<usize> {
        if !self.current() {
            return None;
        }
        let mut result = 0;
        (SendMessageTimeoutW(
            self.target.focus as HWND,
            msg,
            w,
            l,
            SMTO_ABORTIFHUNG,
            400,
            &mut result,
        ) != 0)
            .then_some(result)
    }
    fn read(&self) -> Option<Snapshot> {
        if Target::current() != Some(self.target) {
            return None;
        }
        let (body, i, j) = unsafe {
            if let Some(a) = &self.automation {
                a.read()?
            } else {
                let len = self.send(WM_GETTEXTLENGTH, 0, 0)?;
                if len > 60000 {
                    return None;
                }
                let mut buf = vec![0u16; len + 2];
                if self.send(WM_GETTEXT, buf.len(), buf.as_mut_ptr() as isize)? != len {
                    return None;
                }
                buf.truncate(len);
                if self.rich && buf.iter().any(|c| matches!(c, 10 | 13)) {
                    return None;
                }
                let sel = self.send(0xb0, 0, 0)?;
                (buf, sel & 65535, (sel >> 16) & 65535)
            }
        };
        if body.len() > 60000
            || body.contains(&0)
            || i > j
            || j > body.len()
            || String::from_utf16(&body).is_err()
        {
            return None;
        }
        Some((body, i, j))
    }
    fn wait_any(
        &self,
        candidates: &[&[u16]],
        positions: &[(usize, usize)],
        millis: u64,
    ) -> Option<(usize, usize, usize)> {
        let deadline = Instant::now() + Duration::from_millis(millis);
        confirm_any(
            candidates,
            positions,
            || {
                let snapshot = self.read();
                self.current().then_some(snapshot)
            },
            || {
                if Instant::now() >= deadline {
                    return false;
                }
                std::thread::sleep(Duration::from_millis(12));
                true
            },
        )
    }
    fn wait(
        &self,
        text: &[u16],
        positions: &[(usize, usize)],
        millis: u64,
    ) -> Option<(usize, usize)> {
        self.wait_any(&[text], positions, millis)
            .map(|(_, start, end)| (start, end))
    }
    fn select(&self, body: &[u16], i: usize, j: usize) -> Option<()> {
        unsafe {
            if let Some(a) = &self.automation {
                a.select(body, i, j)?
            } else {
                self.send(0xb1, i, j as isize)?;
            }
        }
        self.wait(body, &[(i, j)], 550)?;
        Some(())
    }
    fn sync(&mut self, next: &str) -> Result<()> {
        let old: Vec<_> = self.owned.encode_utf16().collect();
        let new: Vec<_> = next.encode_utf16().collect();
        let base = self.before.len();
        let expected = [&self.before[..], &old, &self.after].concat();
        let result = [&self.before[..], &new, &self.after].concat();
        if result.len() > 60000 {
            return Err("输入框文字过长，已停止");
        }
        if self.automation.is_none() && !self.rich && result.len() > expected.len() {
            let limit =
                unsafe { self.send(EM_GETLIMITTEXT, 0, 0) }.ok_or("无法确认输入框长度限制")?;
            if limit > 0 && result.len() > limit {
                return Err("本次写入会超过输入框字数上限，已停止");
            }
        }
        let caret = base + old.len();
        self.wait(&expected, &[(caret, caret)], 100)
            .ok_or("写入前无法确认正文或光标位置")?;
        let (left, right) = diff(&self.owned, next);
        let (i, j) = (base + left, caret - right);
        let replacement = &new[left..new.len() - right];
        if i != caret || j != caret {
            self.select(&expected, i, j).ok_or("无法选中待修改的文字")?
        }
        self.wait(&expected, &[(i, j)], 100)
            .ok_or("写入前无法确认选区")?;
        unsafe {
            if self.automation.is_none() {
                let mut data = replacement.to_vec();
                data.push(0);
                self.send(0xc2, 1, data.as_ptr() as isize)
                    .ok_or("输入框未确认写入，请核对最后一句")?;
            } else {
                if [16, 17, 18, 91, 92]
                    .iter()
                    .any(|&k| GetAsyncKeyState(k) < 0)
                {
                    return Err("检测到快捷键按下，已停止写入");
                }
                let mut events = Vec::new();
                let mut key = |vk, scan, flags| {
                    for up in [0, KEYEVENTF_KEYUP] {
                        events.push(INPUT {
                            r#type: INPUT_KEYBOARD,
                            Anonymous: INPUT_0 {
                                ki: KEYBDINPUT {
                                    wVk: vk,
                                    wScan: scan,
                                    dwFlags: flags | up,
                                    ..zeroed()
                                },
                            },
                        })
                    }
                };
                if replacement.is_empty() {
                    if i == j {
                        return Err("没有可安全删除的选区");
                    }
                    key(VK_BACK, 0, 0)
                } else {
                    for &c in replacement {
                        key(0, c, KEYEVENTF_UNICODE)
                    }
                }
                if !self.current()
                    || SendInput(
                        events.len() as u32,
                        events.as_ptr(),
                        size_of::<INPUT>() as i32,
                    ) != events.len() as u32
                {
                    return Err("键盘输入未完成，请核对最后一句");
                }
            }
        }
        let pos = i + replacement.len();
        let end = base + new.len();
        // Electron / Chromium / WebView2 contenteditable boxes often report a
        // single placeholder newline (`\n`) when empty and drop it on first input
        // (or re-insert it when cleared back to empty).
        let alt_empty_drop = self.automation.is_some()
            && self.before.is_empty()
            && self.owned.is_empty()
            && !new.is_empty()
            && is_placeholder_newline(&self.after);
        let alt_empty_restore = self.automation.is_some()
            && self.before.is_empty()
            && self.after.is_empty()
            && new.is_empty();
        let empty_newline: [u16; 1] = [10];
        let mut candidates: Vec<&[u16]> = vec![result.as_slice()];
        if alt_empty_drop {
            candidates.push(new.as_slice());
        } else if alt_empty_restore {
            candidates.push(&empty_newline);
        }
        // Some controls restore the end of the dictated span themselves
        // after a mid-sentence correction. Both positions require exact text.
        let Some((matched, actual, _)) = self.wait_any(&candidates, &[(pos, pos), (end, end)], 550)
        else {
            // Diagnose only. The host may have consumed part of SendInput;
            // repeating it could duplicate text or overwrite a user edit.
            if let Some((body, x, y)) = self.read() {
                log::event(
                    "win.field",
                    format!(
                        "confirm mismatch expected_len={} actual_len={} sel=({x},{y}) want_pos=({pos},{end}) same_body={} uia={}",
                        result.len(),
                        body.len(),
                        body == result,
                        self.automation.is_some()
                    ),
                );
                if body == result {
                    return Err("文字已写入，但未能确认光标位置，已停止");
                }
                if x == y
                    && (i + 1..pos).contains(&x)
                    && body.get(..x) == result.get(..x)
                    && body.get(x..) == result.get(pos..)
                {
                    return Err("输入框只接收了部分文字，请核对最后一句");
                }
            } else {
                log::event(
                    "win.field",
                    format!(
                        "confirm read=None current={} expected_len={} uia={}",
                        self.current(),
                        result.len(),
                        self.automation.is_some()
                    ),
                );
            }
            return Err("写入后未能确认正文和光标，请核对最后一句");
        };
        let confirmed_body: &[u16] = if matched == 1 && alt_empty_drop {
            self.after.clear();
            new.as_slice()
        } else if matched == 1 && alt_empty_restore {
            self.after = vec![10];
            &empty_newline
        } else {
            result.as_slice()
        };
        if actual != end {
            self.select(confirmed_body, end, end)
                .ok_or("已改写，但未能将光标移回口述末尾")?
        }
        self.owned = next.into();
        Ok(())
    }
    pub fn apply(&mut self, e: &Effect) -> Result<()> {
        match e {
            Effect::ReplaceOwned { text } => self.sync(text),
            _ => Err("输入框不支持此操作"),
        }
    }
}
fn diff(old: &str, new: &str) -> (usize, usize) {
    let left = old
        .chars()
        .zip(new.chars())
        .take_while(|(a, b)| a == b)
        .count();
    let right = old.chars().skip(left).collect::<String>();
    let suffix = right
        .chars()
        .rev()
        .zip(new.chars().rev().take(new.chars().count() - left))
        .take_while(|(a, b)| a == b)
        .map(|(c, _)| c.len_utf16())
        .sum();
    (old.chars().take(left).map(char::len_utf16).sum(), suffix)
}
#[test]
fn delayed_self_write() {
    let body: Vec<_> = "前🙂周五开会。后".encode_utf16().collect();
    let mut updates = [
        None,
        Some(("前🙂周".encode_utf16().collect(), 4, 4)),
        Some((body.clone(), 3, 5)),
        Some((body.clone(), 8, 8)),
    ]
    .into_iter();
    assert_eq!(
        confirm(&body, &[(5, 5), (8, 8)], || updates.next(), || true),
        Some((8, 8))
    );
    assert_eq!(
        confirm(
            &body,
            &[(5, 5), (8, 8)],
            || Some(Some((body.clone(), 5, 5))),
            || false
        ),
        Some((5, 5))
    );
}
#[test]
fn never_accept_unrelated_edits_or_lost_focus() {
    let body = vec![1, 2, 3, 4];
    for snapshot in [
        None,
        Some((vec![1, 2, 0, 4], 3, 3)),
        Some((body.clone(), 2, 2)),
        Some((body.clone(), 2, 3)),
    ] {
        assert_eq!(
            confirm(&body, &[(3, 3)], || Some(snapshot.clone()), || false),
            None
        );
    }
    assert_eq!(
        confirm(
            &body,
            &[(3, 3)],
            || None,
            || panic!("must stop on focus loss")
        ),
        None
    );
}
#[test]
fn placeholder_newline_dropped_on_first_write() {
    let typed: Vec<u16> = "在测试一下效果怎么样。".encode_utf16().collect();
    let with_nl = [&typed[..], &[10]].concat();
    let mut updates = [Some((typed.clone(), typed.len(), typed.len()))].into_iter();
    let matched = confirm_any(
        &[&with_nl, &typed],
        &[(typed.len(), typed.len())],
        || Some(updates.next().flatten()),
        || false,
    );
    assert_eq!(matched, Some((1, typed.len(), typed.len())));
}
#[test]
fn utf16_diff() {
    assert_eq!(diff("🙂悉尼。", "🙂堪培拉。"), (2, 1));
    assert_eq!(diff("三点", "三点开会"), (2, 0))
}
#[test]
#[ignore = "requires focused tests/browser.html in a dedicated Chrome or Edge window"]
fn browser_fixture() {
    unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok().unwrap() }
    let t = Target::current().unwrap();
    assert!(matches!(
        t.name().as_deref(),
        Some("chrome.exe" | "msedge.exe")
    ));
    let mut title = [0u16; 256];
    let len = unsafe { GetWindowTextW(t.window as HWND, title.as_mut_ptr(), 256) };
    assert!(String::from_utf16_lossy(&title[..len as usize]).contains("wooc browser fixture"));
    unsafe {
        let bound = Field::bind(t);
        let client: IUIAutomation =
            CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).unwrap();
        let e = client.GetFocusedElement().unwrap();
        let name = e.CurrentName().unwrap().to_string();
        if matches!(name.as_str(), "wooc-test-secret" | "wooc-test-locked") {
            assert!(bound.is_err());
        } else {
            assert!(matches!(
                name.as_str(),
                "wooc-test-plain" | "wooc-test-multi" | "wooc-test-rich" | "wooc-test-existing"
            ));
            let mut f = bound.unwrap();
            assert!(client
                .CompareElements(&e, &f.automation.as_ref().unwrap().element)
                .unwrap()
                .as_bool());
            if name == "wooc-test-existing" {
                assert_eq!(f.before, ['前' as u16]);
                assert_eq!(f.after, ['后' as u16]);
            } else {
                assert!(f.before.is_empty() && f.after.is_empty());
            }
            for text in ["周三开会。", "周五开会。", "周五开会。请准时。", ""] {
                f.sync(text).unwrap();
            }
        }
    }
    unsafe { CoUninitialize() }
}
#[test]
#[ignore = "writes and clears only an already focused empty OpenCode prompt"]
fn opencode() {
    unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok().unwrap() }
    let mut f = Field::bind(Target::current().unwrap()).unwrap();
    assert_eq!(f.target.name().as_deref(), Some("opencode-desktop.exe"));
    assert!(f.before.is_empty() && f.after.is_empty());
    for text in [
        "首都是悉尼。周三出发。",
        "首都是堪培拉。周三出发。",
        "首都是悉尼。周三出发。",
        "",
    ] {
        f.sync(text).unwrap()
    }
    drop(f);
    unsafe { CoUninitialize() }
}
