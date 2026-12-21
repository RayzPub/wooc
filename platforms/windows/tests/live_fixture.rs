use super::*;
use std::time::Instant;
use tokio::time::timeout;
use voice_core::editor::Effect;

#[test]
#[ignore = "billable synthetic speech only"]
fn live_fixture() {
    // Validate every fixture before accessing credentials or opening a paid session.
    let root = std::path::PathBuf::from(
        std::env::var_os("DV_FIXTURES").expect("set DV_FIXTURES to the synthetic PCM directory"),
    );
    let clips = (0..4)
        .map(|i| std::fs::read(root.join(format!("auto{i}.pcm"))).expect("missing synthetic PCM"))
        .collect::<Vec<_>>();
    assert!(clips.iter().all(|clip| !clip.is_empty()));
    struct Fixture {
        clips: Vec<Vec<u8>>,
        stage: usize,
        text: String,
        audio: std::collections::VecDeque<u8>,
        next: Instant,
        tx: mpsc::UnboundedSender<Control>,
    }
    impl Fixture {
        fn advance(&mut self) {
            eprintln!("stage {}: {}", self.stage, self.text);
            if self.stage == 4 {
                self.tx.send(Control::Cancel).unwrap();
                return;
            }
            self.audio.extend(vec![0; 96000]);
            self.audio.extend(self.clips[self.stage].drain(..));
            self.stage += 1;
        }
    }
    impl Host for Fixture {
        fn current(&self) -> bool {
            true
        }
        fn start(&mut self) -> Result<()> {
            self.next = Instant::now();
            self.advance();
            Ok(())
        }
        fn stop(&mut self) {}
        fn write(&mut self, e: &Effect) -> Result<()> {
            let Effect::ReplaceOwned { text } = e else {
                panic!()
            };
            match self.stage {
                1 => {
                    assert!(
                        text.starts_with(&self.text) && !text.contains("堪培拉"),
                        "{text}"
                    );
                    if !text.contains("出发") {
                        eprintln!("partial: {text}");
                        self.text = text.clone();
                        return Ok(());
                    }
                    assert!(text.contains("悉尼") && text.contains("三"), "{text}");
                }
                3 => assert_eq!(*text, self.text.replace("悉尼", "堪培拉")),
                4 => assert!(text.starts_with(&self.text) && text.contains("护照")),
                _ => panic!("unexpected write"),
            }
            self.text = text.clone();
            self.advance();
            Ok(())
        }
        fn frame(&mut self) -> Result<Option<Vec<u8>>> {
            if Instant::now() < self.next {
                return Ok(None);
            }
            self.next += Duration::from_millis(40);
            Ok(Some(
                (0..1920)
                    .map(|_| self.audio.pop_front().unwrap_or(0))
                    .collect(),
            ))
        }
        fn notify(&mut self, u: Update) {
            if let Update::Status(s) = u {
                if self.stage == 2 && s.contains("堪培拉") {
                    self.advance()
                } else if !s.is_empty() {
                    eprintln!("status {s}")
                }
            }
        }
    }
    let (tx, rx) = mpsc::unbounded_channel();
    let mut h = Fixture {
        clips,
        stage: 0,
        text: String::new(),
        audio: Default::default(),
        next: Instant::now(),
        tx,
    };
    let key = store::key().unwrap();
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            timeout(
                Duration::from_secs(65),
                live::session(
                    &mut h,
                    key,
                    Config {
                        play_replies: false,
                        ..Config::default()
                    },
                    rx,
                ),
            )
            .await
            .unwrap()
            .unwrap();
        });
    assert!(h.text.contains("护照"));
}
