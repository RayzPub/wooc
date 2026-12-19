use std::time::{Duration, Instant};

// Only user activity can extend the listening window. A noisy device cannot
// extend it indefinitely, and no activity can move the session deadline.
pub(super) struct Ending {
    wait: u64,
    last_words: Instant,
    last_sound: Instant,
    tail: String,
    loud_frames: u8,
    floor: f64,
}

impl Ending {
    pub fn new(now: Instant, secs: u8) -> Self {
        Self {
            wait: secs.clamp(5, 60) as u64,
            last_words: now,
            last_sound: now,
            tail: String::new(),
            loud_frames: 0,
            floor: 0.0,
        }
    }

    pub fn transcript(&mut self, now: Instant, delta: &str) {
        if delta.trim().is_empty() {
            return;
        }
        if now.duration_since(self.last_words) >= Duration::from_secs(2)
            && delta.chars().any(char::is_alphanumeric)
        {
            self.tail.clear();
        }
        self.last_words = now;
        self.tail.push_str(delta);
        if let Some((start, _)) = self.tail.char_indices().rev().nth(31) {
            self.tail.drain(..start);
        }
    }

    pub fn audio(&mut self, now: Instant, pcm: &[u8]) {
        // Measure sustained energy independently of the peak meter. Track quiet
        // frames quickly and let persistent background sound raise the floor slowly.
        let samples = pcm.as_chunks::<2>().0;
        let energy: f64 = samples
            .iter()
            .map(|v| f64::from(i16::from_le_bytes(*v)).powi(2))
            .sum();
        let rms = (energy / samples.len().max(1) as f64).sqrt();
        let active = rms >= (self.floor * 2.2).max(100.0);
        let rate = if rms < self.floor { 0.15 } else { 0.015 };
        self.floor += rate * (rms - self.floor);
        self.loud_frames = if active {
            self.loud_frames.saturating_add(1)
        } else {
            0
        };
        if self.loud_frames >= 3 {
            self.last_sound = now;
        }
    }

    pub fn deadline(&self) -> Instant {
        let raw = self.tail.trim_end();
        let tail = raw.trim_end_matches(|c: char| c.is_whitespace() || "。！？.!?…".contains(c));
        let ends = |words: &[&str]| words.iter().any(|s| tail.ends_with(s));
        let wait = if ends(&[
            "等一下",
            "等等",
            "让我想想",
            "我想一下",
            "我想想",
            "先别结束",
            "还没说完",
            "没说完",
            "还没说完呢",
            "我说错了",
            "不对",
            "应该是",
            "改成",
            "换成",
            "改为",
            "我是说",
            "怎么说呢",
            "呃",
            "嗯",
        ]) || raw.ends_with('…')
            || raw.ends_with("...")
        {
            self.wait + self.wait.clamp(10, 20)
        } else if !raw.ends_with(['？', '?'])
            && [
                "就这些",
                "先这样",
                "说完了",
                "我说完了",
                "到此为止",
                "结束输入",
                "结束口述",
                "可以结束了",
            ]
            .iter()
            .any(|s| {
                tail.strip_suffix(s).is_some_and(|before| {
                    before.is_empty() || before.ends_with(['，', '。', '！', ',', '.', '!', ' '])
                })
            })
        {
            self.wait.min(5)
        } else if [
            "然后",
            "因为",
            "还有",
            "但是",
            "比如",
            "接下来",
            "第一点",
            "以及",
            "如果",
            "所以",
            "或者",
            "另外",
            "第二点",
            "第三点",
            "一方面",
            "包括",
            "，",
            "、",
            "：",
            ",",
            ":",
        ]
        .iter()
        .any(|s| tail.ends_with(s))
        {
            self.wait + self.wait.min(10)
        } else {
            self.wait
        };
        let base = self.last_words + Duration::from_secs(wait);
        // Give the recognizer time to catch up when speech resumes during the countdown.
        base.max(self.last_sound + Duration::from_secs(4))
            .min(base + Duration::from_secs(6))
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub(super) enum Check {
    Listen,
    Warn(u64, bool),
    Finish,
    Force,
}

pub(super) fn check(now: Instant, idle: Instant, hard: Instant) -> Check {
    if now >= hard {
        return Check::Force;
    }
    if now >= idle {
        return Check::Finish;
    }
    let left = idle.min(hard) - now;
    if left <= Duration::from_secs(3) {
        Check::Warn(left.as_millis().div_ceil(1000).max(1) as u64, hard <= idle)
    } else {
        Check::Listen
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn ending_cues_and_resuming_speech() {
        let start = Instant::now();
        let at = |n| start + Duration::from_secs(n);
        let mut e = Ending::new(start, 12);
        assert_eq!(e.deadline(), at(12));
        e.transcript(at(1), "我们先做这个，然");
        e.transcript(at(2), "后");
        assert_eq!(e.deadline(), at(24));
        e.transcript(at(4), "开会。就这些。");
        assert_eq!(check(at(6), e.deadline(), at(120)), Check::Warn(3, false));
        for _ in 0..3 {
            e.audio(at(8), &[1; 1920]);
        }
        assert_eq!(check(at(8), e.deadline(), at(120)), Check::Listen);
        e.transcript(at(9), "再补一句。");
        assert_eq!(check(at(10), e.deadline(), at(120)), Check::Listen);
        assert_eq!(check(at(21), e.deadline(), at(120)), Check::Finish);
    }
    #[test]
    fn thoughts_corrections_and_quoted_endings() {
        let start = Instant::now();
        for (words, seconds) in [
            ("时间改成……", 24),
            ("等一下。", 24),
            ("还没说完", 24),
            ("我说完了？", 12),
            ("他说完了。", 12),
            ("请写“结束输入”", 12),
            ("结束口述。", 5),
            ("如果", 22),
        ] {
            let mut e = Ending::new(start, 12);
            e.transcript(start, words);
            assert_eq!(
                e.deadline(),
                start + Duration::from_secs(seconds),
                "{words}"
            );
        }
        let mut e = Ending::new(start, 12);
        e.transcript(start, "会议改成");
        e.transcript(start + Duration::from_secs(4), "周五");
        assert_eq!(e.deadline(), start + Duration::from_secs(16));
    }
    #[test]
    fn steady_background_and_clicks_do_not_cancel_countdown() {
        let start = Instant::now();
        let mut e = Ending::new(start, 12);
        for i in 0..275 {
            e.audio(start + Duration::from_millis(i * 40), &[1; 1920]);
        }
        let now = start + Duration::from_secs(11);
        e.audio(now, &[50; 1920]);
        e.audio(now, &[1; 1920]);
        assert_eq!(e.deadline(), start + Duration::from_secs(12));
        for _ in 0..3 {
            e.audio(now, &[5; 1920]);
        }
        assert_eq!(e.deadline(), now + Duration::from_secs(4));
    }
    #[test]
    fn noise_and_activity_cannot_defeat_limits() {
        let start = Instant::now();
        let at = |n| start + Duration::from_secs(n);
        let mut e = Ending::new(start, 5);
        for t in 0..=11 {
            e.audio(at(t), &[10; 1920]);
            e.transcript(at(t), " ");
        }
        assert_eq!(check(at(11), e.deadline(), at(30)), Check::Finish);
        e.transcript(at(29), "还在说话");
        assert_eq!(check(at(29), e.deadline(), at(30)), Check::Warn(1, true));
        assert_eq!(check(at(30), e.deadline(), at(30)), Check::Force);
    }
}
