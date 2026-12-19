use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};
use tokio::{
    sync::mpsc,
    time::{interval, timeout},
};
use tokio_tungstenite::{
    connect_async,
    tungstenite::{client::IntoClientRequest, Message},
};
use voice_core::editor::{Action, Command, Effect, Mode, Session};

pub enum Control {
    Finish,
    Cancel,
}
pub enum Update {
    Ready,
    #[cfg(windows)]
    Stopped,
    Level(i32),
    Status(String),
    Closed(String),
}
pub trait Host {
    fn current(&self) -> bool;
    fn write(&mut self, e: &Effect) -> Result<()>;
    fn frame(&mut self) -> Result<Option<Vec<u8>>>;
    fn notify(&mut self, u: Update);
    fn start(&mut self) -> Result<()>;
    fn stop(&mut self);
}
fn command(name: &str, raw: &str) -> Result<Command> {
    use Action::*;
    let err = "编辑参数无效";
    let (action, n) = match name {
        "append_text" => (Append, 1),
        "correct_text" => (Correct, 2),
        "rewrite_text" => (Replace, 1),
        "answer_user" => (Answer, 1),
        "suggest_text" => (Suggest, 1),
        "adopt_suggestion" => (Adopt, 0),
        "undo_edit" => (Undo, 0),
        "ignore_turn" => (Skip, 0),
        _ => return Err(err),
    };
    let args: HashMap<String, String> = serde_json::from_str(raw).map_err(|_| err)?;
    if args.len() != n
        || n > 0 && !args.contains_key("text")
        || n == 2 && !args.contains_key("original")
    {
        return Err(err);
    }
    Ok(Command {
        action,
        text: args.get("text").cloned().unwrap_or_default(),
        original: args.get("original").cloned().unwrap_or_default(),
    })
}
fn apply(host: &mut impl Host, s: &mut Session, base: u64, cmd: Result<Command>) -> Result<String> {
    let mut write = Ok(());
    let outcome = cmd.and_then(|c| {
        s.apply(base, c, |e| {
            write = host.write(e);
            write.is_ok()
        })
    });
    write?;
    if let Err(e) = outcome {
        host.notify(Update::Status(e.into()));
        return Ok(format!("未执行：{e}"));
    }
    let st = s.state();
    host.notify(Update::Status(if st.suggestion.is_empty() {
        st.answer.clone()
    } else {
        format!("建议：{}", st.suggestion)
    }));
    Ok(json!({"本轮正文":st.text,"回答":st.answer,"建议":st.suggestion}).to_string())
}
fn decode_reply(v: &Value) -> Result<Vec<u8>> {
    let error = "语音数据无效，已切换到文字回复";
    let encoded = v["delta"]
        .as_str()
        .filter(|s| s.len() <= 256_000)
        .ok_or(error)?;
    let data = STANDARD.decode(encoded).map_err(|_| error)?;
    if !data.len().is_multiple_of(2) {
        return Err(error);
    }
    Ok(data)
}

// The microphone stream stays independent of the speaker queue during replies.
fn input_audio(pcm: &[u8]) -> Value {
    json!({"type":"session.input_audio.append","audio":STANDARD.encode(pcm)})
}

pub async fn session(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    rx: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    let budget = Duration::from_secs(cfg.limit_secs.clamp(30, 180) as u64);
    let hard = Instant::now() + budget;
    // Also bounds connection setup, stalled writes, and final sentence processing.
    let result = timeout(budget, stream(host, key, cfg, rx, hard)).await;
    host.stop();
    result.map_err(|_| "已达本轮时长上限，已强制断开")?
}

async fn stream(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    mut rx: mpsc::UnboundedReceiver<Control>,
    hard: Instant,
) -> Result<&'static str> {
    use ending::Check;
    let net = "Live 连接失败，请检查网络、密钥及权限";
    let mut req = "wss://api.openai.com/v1/live/sessions"
        .into_client_request()
        .map_err(|_| net)?;
    req.headers_mut().insert(
        "Authorization",
        format!("Bearer {key}").parse().map_err(|_| net)?,
    );
    let (mut ws, _) = tokio::select! {
        _=rx.recv()=>return Ok(""),
        r=timeout(Duration::from_secs(12),connect_async(req))=>r.map_err(|_|net)?.map_err(|_|net)?
    };
    macro_rules! send {
        ($v:expr) => {
            timeout(
                Duration::from_secs(4),
                ws.send(Message::Text($v.to_string().into())),
            )
            .await
            .map_err(|_| net)?
            .map_err(|_| net)?
        };
    }
    send!(cfg.start()?);
    let mut playback = cfg.play_replies;
    let mut speaker: Option<audio::Speaker> = None;
    let mut s = Session::new(Mode::Verified);
    let mut tick = interval(Duration::from_millis(20));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut started = false;
    let mut finish = None;
    let connect_until = Instant::now() + Duration::from_secs(15);
    let mut ending = ending::Ending::new(Instant::now(), cfg.idle_secs);
    let mut previous = Check::Listen;
    let mut auto = false;
    let mut last = Instant::now();
    let mut silence = Instant::now();
    let mut direct = String::new();
    let mut last_output_ms = 0;
    let mut delegated = false;
    let mut bases = HashMap::new();
    let mut seen = HashSet::new();
    let mut handled = HashSet::new();
    let mut pending = HashSet::new();
    loop {
        tokio::select! {
            biased;
            ctl=rx.recv()=>match ctl{
                Some(Control::Finish) if started=>{
                    playback=false;
                    speaker=None;
                    host.stop();finish=Some(Instant::now());last=Instant::now();
                }
                _=>return Ok("")
            },
            _=tick.tick()=>{
                if !host.current(){return Err("焦点已变化，已停止")}
                if !started{
                    if Instant::now() >= connect_until { return Err("连接超时"); }
                    continue
                }
                let frame = if finish.is_none() { host.frame()? } else { None };
                if let Some(data) = &frame {
                    let peak=data.as_chunks::<2>().0.iter().map(|v|i16::from_le_bytes(*v).unsigned_abs()).max().unwrap_or(0);
                    let level=(peak as i32/80).min(100);
                    ending.audio(Instant::now(),data);
                    host.notify(Update::Level(level));
                }
                let now = Instant::now();
                let idle = if finish.is_some() { hard } else { ending.deadline() };
                let next = ending::check(now,idle,hard);
                if next != previous {
                    match next {
                        Check::Force => return Err("已达本轮时长上限，已强制断开"),
                        Check::Finish => {
                            host.stop();
                            speaker=None;
                            playback=false;
                            auto=true;
                            if bases.is_empty() && last.elapsed() >= Duration::from_secs(3) { break }
                            finish=Some(now);
                        }
                        Check::Warn(n,true)=>host.notify(Update::Status(format!("本轮还剩 {n} 秒，到时强制断开"))),
                        Check::Warn(n,false)=>host.notify(Update::Status(format!("{n} 秒后结束，继续说话可取消"))),
                        Check::Listen=>host.notify(Update::Status(String::new())),
                    }
                    previous=next;
                }
                let pcm=if let Some(t)=finish{
                    if t.elapsed()>Duration::from_secs(10){return Err("已结束，请核对最后一句")}
                    if last.elapsed()>Duration::from_secs(3)&&bases.is_empty(){break}
                    if silence.elapsed()<Duration::from_millis(39){continue}
                    silence=Instant::now();vec![0;1920]
                }else{
                    let Some(data)=frame else{continue};
                    data
                };
                send!(input_audio(&pcm));
            }
            msg=ws.next()=>{
                let msg=msg.ok_or(net)?.map_err(|_|net)?;
                let Message::Text(raw)=msg else{if msg.is_close(){return Err(net)}continue};
                let v:Value=serde_json::from_str(&raw).map_err(|_|net)?;
                match v["type"].as_str().unwrap_or_default(){
                    "session.started" if !started=>{
                        if !host.current(){return Err("输入位置已变化")}
                        host.start()?;started=true;ending=ending::Ending::new(Instant::now(),cfg.idle_secs);
                    }
                    "session.output_audio.delta" if started && playback=>{
                        let result = decode_reply(&v).and_then(|pcm| {
                            if pcm.is_empty() || (speaker.is_none() && pcm.iter().all(|b| *b == 0)) {
                                return Ok(());
                            }
                            let device = match speaker.as_mut() {
                                Some(device) => device,
                                None => speaker.insert(audio::Speaker::open()?),
                            };
                            device.play(pcm)
                        });
                        if let Err(reason) = result {
                            playback=false;
                            speaker=None;
                            host.notify(Update::Status(reason.into()));
                        }
                    }
                    "session.input_transcript.delta"=>{
                        last=Instant::now();
                        ending.transcript(last,v["delta"].as_str().unwrap_or_default());
                        if v["end_ms"].as_u64().unwrap_or(u64::MAX)>last_output_ms{
                            direct.clear();delegated=false;
                        }
                    }
                    "session.output_transcript.delta" if !delegated=>{
                        last=Instant::now();
                        last_output_ms=last_output_ms.max(v["end_ms"].as_u64().unwrap_or(0));
                        if direct.len()<600{direct.push_str(v["delta"].as_str().unwrap_or(""))}
                        host.notify(Update::Status(direct.chars().filter(|c|!c.is_control()).take(100).collect()));
                    }
                    "session.delegation.created"=>{
                        delegated=true;last=Instant::now();
                        last_output_ms=last_output_ms.max(v["offset_ms"].as_u64().unwrap_or(0));
                        let id=v["delegation"]["id"].as_str().ok_or(net)?;
                        bases.entry(id.to_owned()).or_insert(s.state().revision);
                    }
                    "response.event"=>{
                        let id=v["delegation_id"].as_str().ok_or(net)?;
                        let e=&v["event"];
                        let item=&e["item"];
                        match e["type"].as_str().unwrap_or_default(){
                            "response.output_item.done" if item["type"]=="function_call"=>{
                                let call=item["call_id"].as_str().filter(|c|!c.is_empty()).ok_or(net)?;
                                if !seen.insert(call.to_owned()){continue}
                                if seen.len()>20{return Err("已达本次 20 次调用上限")}
                                if !handled.insert(id.to_owned()){return Err("已拦截重复操作")}
                                let base=*bases.get(id).ok_or("无法确认编辑版本")?;
                                let cmd=command(item["name"].as_str().unwrap_or(""),item["arguments"].as_str().unwrap_or(""));
                                let output=apply(host,&mut s,base,cmd)?;
                                send!(json!({"type":"response.item.create","item":{"type":"function_call_output","call_id":call,"output":output}}));
                                pending.insert(id.to_owned());last=Instant::now();
                            }
                            "response.completed"=>{
                                bases.remove(id);
                                if pending.remove(id){send!(json!({"type":"response.create"}))}
                            }
                            "response.cancelled"=>{bases.remove(id);pending.remove(id);}
                            "response.failed"|"error"=>return Err("编辑模型请求失败"),
                            _=>{}
                        }
                    }
                    "session.closed"|"error"=>return Err(net),
                    _=>{}
                }
            }
        }
    }
    send!(json!({"type":"session.close"}));
    Ok(if auto {
        "已自动结束本轮口述"
    } else {
        ""
    })
}
#[test]
fn overlapping_audio_keeps_input_samples() {
    let mic = [210, 4, 0, 128].repeat(480);
    let reply = [0, 64, 0, 32].repeat(480);
    let incoming = json!({"type":"session.output_audio.delta","delta":STANDARD.encode(&reply)});
    assert_eq!(decode_reply(&incoming).unwrap(), reply);
    let outgoing = input_audio(&mic);
    assert_eq!(outgoing["type"], "session.input_audio.append");
    assert_eq!(
        STANDARD
            .decode(outgoing["audio"].as_str().unwrap())
            .unwrap(),
        mic
    );
}
#[test]
fn reply_pcm() {
    let bytes = [0, 128, 255, 127];
    assert_eq!(
        decode_reply(&json!({"delta":STANDARD.encode(bytes)})).unwrap(),
        bytes
    );
    for v in [json!({}), json!({"delta":"!"}), json!({"delta":"AA=="})] {
        assert!(decode_reply(&v).is_err());
    }
}
#[test]
fn strict_tools() {
    assert!(command("send", "{}").is_err());
    assert!(command("undo_edit", r#"{"text":"x"}"#).is_err());
    assert!(command("correct_text", r#"{"text":"x"}"#).is_err());
    assert!(command("append_text", r#"{"text":"x"}"#).is_ok());
}

#[cfg(windows)]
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
                session(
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
