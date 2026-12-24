use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet, VecDeque},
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
use voice_core::memory::{self, MemoryBook};

pub enum SessionMode {
    Dictation {
        memory: MemoryBook,
        categories: Vec<&'static str>,
    },
    MemoryManager(MemoryBook),
}

pub enum Control {
    Finish,
    Cancel,
}
pub enum Update {
    Ready,
    Stopped,
    Level(i32),
    Status(String),
    MemoryChanged(MemoryBook),
    Closed(String),
}
pub trait Host {
    fn current(&self) -> bool;
    fn write(&mut self, e: &Effect) -> Result<()>;
    fn frame(&mut self) -> Result<Option<Vec<u8>>>;
    fn notify(&mut self, u: Update);
    fn start(&mut self) -> Result<()>;
    fn stop(&mut self);
    fn clipboard(&mut self) -> Option<String> {
        None
    }
    fn save_memory(&mut self, _book: &MemoryBook) -> Result<()> {
        Ok(())
    }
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
fn tool_output(name: &str, ok: bool, err: Option<&str>, st: &voice_core::editor::State) -> String {
    let mut obj = serde_json::Map::new();
    obj.insert("ok".into(), json!(ok));
    if let Some(reason) = err {
        obj.insert("error".into(), json!(reason));
    }
    let include_snapshot = !ok
        || matches!(
            name,
            "correct_text" | "rewrite_text" | "adopt_suggestion" | "undo_edit"
        );
    if include_snapshot {
        obj.insert("text".into(), json!(st.text));
    }
    if !st.answer.is_empty() {
        obj.insert("answer".into(), json!(st.answer));
    }
    if !st.suggestion.is_empty() {
        obj.insert("suggestion".into(), json!(st.suggestion));
    }
    Value::Object(obj).to_string()
}

fn apply(
    host: &mut impl Host,
    s: &mut Session,
    base: u64,
    name: &str,
    cmd: Result<Command>,
    slog: &log::SessionLog,
) -> Result<String> {
    let mut write = Ok(());
    let outcome = cmd.and_then(|c| {
        s.apply(base, c, |e| {
            write = host.write(e);
            write.is_ok()
        })
    });
    if let Err(err) = write {
        slog.log(format!("apply host.write err=\"{err}\""));
        return Err(err);
    }
    if let Err(e) = outcome {
        slog.log(format!(
            "apply rejected err=\"{e}\" base={base} cur_rev={}",
            s.state().revision
        ));
        host.notify(Update::Status(e.into()));
        return Ok(tool_output(name, false, Some(e), s.state()));
    }
    let st = s.state();
    slog.log(format!(
        "apply ok rev={} text_len={} answer=\"{}\" suggestion=\"{}\"",
        st.revision,
        st.text.chars().count(),
        log::snippet(&st.answer, 40),
        log::snippet(&st.suggestion, 40)
    ));
    host.notify(Update::Status(if st.suggestion.is_empty() {
        st.answer.clone()
    } else {
        format!("建议：{}", st.suggestion)
    }));
    Ok(tool_output(name, true, None, st))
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

#[allow(dead_code)]
pub async fn session(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    rx: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    session_with_mode(
        host,
        key,
        cfg,
        SessionMode::Dictation {
            memory: MemoryBook::default(),
            categories: Vec::new(),
        },
        rx,
    )
    .await
}

pub async fn session_with_mode(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    mode: SessionMode,
    rx: mpsc::UnboundedReceiver<Control>,
) -> Result<&'static str> {
    log::set_enabled(cfg.debug_log);
    let budget = Duration::from_secs(cfg.limit_secs.clamp(30, 180) as u64);
    let hard = Instant::now() + budget;
    // Also bounds connection setup, stalled writes, and final sentence processing.
    let result = timeout(budget, stream(host, key, cfg, mode, rx, hard)).await;
    host.stop();
    result.map_err(|_| "已达本轮时长上限，已强制断开")?
}

// Keep up to ~15 s (375 x 40 ms frames @ 24 kHz) while WS + session.started
// completes so speech right after clicking the orb is never cut off on slow links.
const PREBUFFER_MAX_FRAMES: usize = 375;
const PREBUFFER_FLUSH_GROUP: usize = 10;

fn push_prebuffer(buf: &mut VecDeque<Vec<u8>>, frame: Vec<u8>) -> bool {
    let dropped = if buf.len() >= PREBUFFER_MAX_FRAMES {
        buf.pop_front();
        true
    } else {
        false
    };
    buf.push_back(frame);
    dropped
}

fn coalesce_prebuffer(buf: &mut VecDeque<Vec<u8>>, group_size: usize) -> Vec<Vec<u8>> {
    let step = group_size.max(1);
    let mut chunks = Vec::with_capacity(buf.len().div_ceil(step));
    while !buf.is_empty() {
        let take = buf.len().min(step);
        let mut combined = Vec::with_capacity(take * 1920);
        for _ in 0..take {
            if let Some(frame) = buf.pop_front() {
                combined.extend_from_slice(&frame);
            }
        }
        if !combined.is_empty() {
            chunks.push(combined);
        }
    }
    chunks
}

fn frame_level(data: &[u8]) -> i32 {
    let peak = data
        .as_chunks::<2>()
        .0
        .iter()
        .map(|v| i16::from_le_bytes(*v).unsigned_abs())
        .max()
        .unwrap_or(0);
    (peak as i32 / 80).min(100)
}

fn extract_json_string_field(raw: &str, key: &str) -> Option<String> {
    let needle = format!("\"{key}\"");
    let mut rest = raw;
    let after_key = loop {
        let pos = rest.find(&needle)?;
        let candidate = rest[pos + needle.len()..].trim_start();
        if let Some(after_colon) = candidate.strip_prefix(':') {
            break after_colon.trim_start();
        }
        rest = &rest[pos + needle.len()..];
    };
    let content = after_key.strip_prefix('"')?;
    let mut out = String::new();
    let mut chars = content.chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => return Some(out),
            '\\' => match chars.next() {
                Some('"') => out.push('"'),
                Some('\\') => out.push('\\'),
                Some('/') => out.push('/'),
                Some('b') => out.push('\u{0008}'),
                Some('f') => out.push('\u{000C}'),
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some('t') => out.push('\t'),
                Some('u') => {
                    let mut hex = String::with_capacity(4);
                    for _ in 0..4 {
                        let Some(h) = chars.next() else {
                            return Some(out);
                        };
                        hex.push(h);
                    }
                    if let Ok(code) = u32::from_str_radix(&hex, 16) {
                        if let Some(ch) = char::from_u32(code) {
                            out.push(ch);
                        }
                    }
                }
                None => return Some(out),
                Some(other) => out.push(other),
            },
            _ => out.push(c),
        }
    }
    Some(out)
}

fn tail_chars(s: &str, max: usize) -> String {
    let chars: Vec<char> = s.chars().filter(|c| !c.is_control()).collect();
    let start = chars.len().saturating_sub(max);
    chars[start..].iter().collect()
}

async fn stream(
    host: &mut impl Host,
    key: String,
    cfg: Config,
    mode: SessionMode,
    mut rx: mpsc::UnboundedReceiver<Control>,
    hard: Instant,
) -> Result<&'static str> {
    use ending::Check;
    let slog = log::SessionLog::new();
    let net = "Live 连接失败，请检查网络、密钥及权限";
    let (is_memory, start_event, mut memory_book) = match mode {
        SessionMode::Dictation { memory, categories } => {
            let book = memory.normalized();
            let ev = cfg.start_with_memory_context(&book, &categories)?;
            (false, ev, book)
        }
        SessionMode::MemoryManager(book) => {
            let book = book.normalized();
            let ev = cfg.start_memory_manager(&book)?;
            (true, ev, book)
        }
    };
    let mut memory_dirty = false;
    let reasoning_effort = start_event["session"]["delegation"]["responses"]["reasoning"]["effort"]
        .as_str()
        .unwrap_or("omitted");
    slog.log(format!(
        "session.init mode={} model={} editor={} reasoning={} play_replies={} reply_pct={} idle={}s limit={}s terms={} snippets={}",
        if is_memory { "memory" } else { "dictation" },
        cfg.model,
        cfg.editor,
        reasoning_effort,
        cfg.play_replies,
        cfg.reply_percent,
        cfg.idle_secs,
        cfg.limit_secs,
        memory_book.terms.len(),
        memory_book.snippets.len()
    ));
    let mut req = "wss://api.openai.com/v1/live/sessions"
        .into_client_request()
        .map_err(|_| net)?;
    req.headers_mut().insert(
        "Authorization",
        format!("Bearer {key}").parse().map_err(|_| net)?,
    );
    if !host.current() {
        slog.log("abort: host.current() false before start");
        return Err("输入位置已变化");
    }
    // Start microphone capture immediately in parallel with WS handshake so the
    // user can speak without waiting for network setup or losing leading words.
    if let Err(e) = host.start() {
        slog.log(format!("mic.start err=\"{e}\""));
        return Err(e);
    }
    host.notify(Update::Status("连接中，可直接说话（已缓冲录音）".into()));
    slog.log("mic.start ok; ws.connect begin");
    let mut tick = interval(Duration::from_millis(20));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut prebuffer = VecDeque::with_capacity(PREBUFFER_MAX_FRAMES);
    let mut prebuf_dropped = 0usize;
    let mut finish_after_start = false;
    let mut ws = {
        let connect = timeout(Duration::from_secs(12), connect_async(req));
        tokio::pin!(connect);
        loop {
            tokio::select! {
                biased;
                ctl = rx.recv() => match ctl {
                    Some(Control::Finish) => {
                        slog.log("ctl Finish during ws.connect: deferring until session.started");
                        finish_after_start = true;
                        host.stop();
                    }
                    _ => {
                        slog.log("ctl Cancel/Closed during ws.connect");
                        return Ok("");
                    }
                },
                r = &mut connect => {
                    let (ws, resp) = match r {
                        Ok(Ok(pair)) => pair,
                        Ok(Err(e)) => {
                            slog.log(format!("ws.connect err={e}"));
                            return Err(net);
                        }
                        Err(_) => {
                            slog.log("ws.connect timeout(12s)");
                            return Err(net);
                        }
                    };
                    slog.log(format!(
                        "ws.connect ok status={} prebuf_frames={} prebuf_dropped={}",
                        resp.status(),
                        prebuffer.len(),
                        prebuf_dropped
                    ));
                    break ws;
                }
                _ = tick.tick() => {
                    if !host.current() {
                        slog.log("focus lost during ws.connect");
                        return Err("焦点已变化，已停止");
                    }
                    if !finish_after_start {
                        while let Some(data) = host.frame()? {
                            host.notify(Update::Level(frame_level(&data)));
                            if push_prebuffer(&mut prebuffer, data) {
                                prebuf_dropped += 1;
                            }
                        }
                    }
                }
            }
        }
    };
    macro_rules! send {
        ($v:expr) => {
            timeout(
                Duration::from_secs(4),
                ws.send(Message::Text($v.to_string().into())),
            )
            .await
            .map_err(|_| {
                slog.log("ws.send timeout(4s)");
                net
            })?
            .map_err(|e| {
                slog.log(format!("ws.send err={e}"));
                net
            })?
        };
    }
    send!(start_event);
    slog.log("ws.send session.start ok");
    let mut playback = cfg.play_replies;
    let mut speaker: Option<platform::Speaker> = None;
    let mut s = Session::new(Mode::Verified);
    let mut started = false;
    let mut finish = None;
    let mut done_during_finish: Option<Instant> = None;
    let connect_until = Instant::now() + Duration::from_secs(15);
    let mut ending = ending::Ending::new(Instant::now(), cfg.idle_secs);
    let mut previous = Check::Listen;
    let mut auto = false;
    let mut last = Instant::now();
    let mut silence = Instant::now();
    let mut direct = String::new();
    let mut ghost = String::new();
    let mut last_output_ms = 0;
    let mut delegated = false;
    let mut bases = HashMap::new();
    let mut seen = HashSet::new();
    let mut handled = HashSet::new();
    let mut pending = HashSet::new();
    let mut streaming: HashMap<String, (String, String)> = HashMap::new();
    loop {
        tokio::select! {
            biased;
            ctl=rx.recv()=>match ctl{
                Some(Control::Finish) if started=>{
                    slog.log(format!("ctl Finish started=true bases={} pending={}", bases.len(), pending.len()));
                    playback=false;
                    speaker=None;
                    done_during_finish=None;
                    host.stop();finish=Some(Instant::now());
                }
                Some(Control::Finish)=>{
                    slog.log("ctl Finish before session.started: deferring until session.started");
                    finish_after_start=true;
                    playback=false;
                    speaker=None;
                    host.stop();
                }
                other=>{
                    slog.log(format!(
                        "ctl exit: {} started={started} bases={}",
                        match other {
                            Some(Control::Finish) => "Finish",
                            Some(Control::Cancel) => "Cancel",
                            None => "ChannelClosed",
                        },
                        bases.len()
                    ));
                    return Ok("")
                }
            },
            _=tick.tick()=>{
                if !host.current(){
                    slog.log("focus lost during session");
                    return Err("焦点已变化，已停止")
                }
                if !started{
                    if Instant::now() >= connect_until {
                        slog.log("timeout waiting for session.started");
                        return Err("连接超时");
                    }
                    if !finish_after_start {
                        while let Some(data) = host.frame()? {
                            host.notify(Update::Level(frame_level(&data)));
                            if push_prebuffer(&mut prebuffer, data) {
                                prebuf_dropped += 1;
                            }
                        }
                    }
                    continue
                }
                let frame = if finish.is_none() { host.frame()? } else { None };
                if let Some(data) = &frame {
                    let level = frame_level(data);
                    ending.audio(Instant::now(),data);
                    host.notify(Update::Level(level));
                }
                let now = Instant::now();
                let idle = if finish.is_some() { hard } else { ending.deadline() };
                let next = ending::check(now,idle,hard);
                if next != previous {
                    match next {
                        Check::Force => {
                            slog.log("ending -> Check::Force");
                            return Err("已达本轮时长上限，已强制断开")
                        }
                        Check::Finish => {
                            slog.log(format!("ending -> Check::Finish bases={} last_ms={}", bases.len(), last.elapsed().as_millis()));
                            host.stop();
                            speaker=None;
                            playback=false;
                            auto=true;
                            done_during_finish=None;
                            if bases.is_empty() && last.elapsed() >= Duration::from_millis(2500) {
                                slog.log("auto finish immediate break (idle >= 2.5s)");
                                break
                            }
                            finish=Some(now);
                        }
                        Check::Warn(n,true)=>host.notify(Update::Status(format!("本轮还剩 {n} 秒，到时强制断开"))),
                        Check::Warn(n,false)=>host.notify(Update::Status(format!("{n} 秒后结束，继续说话可取消"))),
                        Check::Listen=>host.notify(Update::Status(String::new())),
                    }
                    previous=next;
                }
                let pcm=if let Some(t)=finish{
                    if t.elapsed()>Duration::from_secs(10){
                        slog.log(format!("finish timeout(10s) bases={} pending={}", bases.len(), pending.len()));
                        return Err("已结束，请核对最后一句")
                    }
                    let done_after_delegation = bases.is_empty()
                        && done_during_finish.is_some_and(|d| d.elapsed() >= Duration::from_millis(250));
                    let idle_settled = bases.is_empty()
                        && t.elapsed() >= Duration::from_millis(if auto { 1200 } else { 2200 })
                        && last.elapsed() >= Duration::from_millis(if auto { 2000 } else { 2500 });
                    if done_after_delegation || idle_settled {
                        slog.log(format!(
                            "finish break done_after_delegation={done_after_delegation} idle_settled={idle_settled} elapsed_ms={} last_ms={}",
                            t.elapsed().as_millis(),
                            last.elapsed().as_millis()
                        ));
                        break
                    }
                    if silence.elapsed()<Duration::from_millis(39){continue}
                    silence=Instant::now();vec![0;1920]
                }else{
                    let Some(data)=frame else{continue};
                    data
                };
                send!(input_audio(&pcm));
            }
            msg=ws.next()=>{
                let msg = match msg {
                    Some(Ok(m)) => m,
                    Some(Err(e)) => {
                        slog.log(format!("ws.recv err={e}"));
                        return Err(net);
                    }
                    None => {
                        slog.log("ws.recv stream EOF");
                        return Err(net);
                    }
                };
                let Message::Text(raw)=msg else{
                    if let Message::Close(frame) = &msg {
                        slog.log(format!("ws.recv Close frame={frame:?}"));
                        return Err(net)
                    }
                    continue
                };
                let v:Value=serde_json::from_str(&raw).map_err(|e|{
                    slog.log(format!("ws.recv invalid json err={e} raw={}", log::snippet(&raw, 200)));
                    net
                })?;
                let top_type = v["type"].as_str().unwrap_or_default();
                match top_type{
                    "session.started" if !started=>{
                        if !host.current(){
                            slog.log("focus lost on session.started");
                            return Err("输入位置已变化")
                        }
                        started=true;
                        let now = Instant::now();
                        ending=ending::Ending::new(now,cfg.idle_secs);
                        last = now;
                        if !finish_after_start {
                            while let Some(data) = host.frame()? {
                                if push_prebuffer(&mut prebuffer, data) {
                                    prebuf_dropped += 1;
                                }
                            }
                        }
                        let flushed = prebuffer.len();
                        for frame in &prebuffer {
                            ending.audio(now, frame);
                        }
                        let chunks = coalesce_prebuffer(&mut prebuffer, PREBUFFER_FLUSH_GROUP);
                        let chunk_count = chunks.len();
                        for chunk in chunks {
                            send!(input_audio(&chunk));
                        }
                        slog.log(format!(
                            "ws.recv session.started flushed_prebuf={flushed} chunks={chunk_count} dropped={prebuf_dropped} deferred_finish={finish_after_start}"
                        ));
                        if finish_after_start {
                            finish = Some(now);
                        } else {
                            host.notify(Update::Status(String::new()));
                        }
                    }
                    "session.output_audio.delta" if started && playback=>{
                        let result = decode_reply(&v).and_then(|pcm| {
                            if pcm.is_empty() || (speaker.is_none() && pcm.iter().all(|b| *b == 0)) {
                                return Ok(());
                            }
                            let device = match speaker.as_mut() {
                                Some(device) => device,
                                None => speaker.insert(platform::Speaker::open()?),
                            };
                            device.play(pcm)
                        });
                        if let Err(reason) = result {
                            slog.log(format!("speaker err=\"{reason}\""));
                            playback=false;
                            speaker=None;
                            host.notify(Update::Status(reason.into()));
                        }
                    }
                    "session.output_audio.delta"=>{}
                    "session.input_transcript.delta"=>{
                        let delta = v["delta"].as_str().unwrap_or_default();
                        last=Instant::now();
                        ending.transcript(last,delta);
                        if v["end_ms"].as_u64().unwrap_or(u64::MAX)>last_output_ms{
                            direct.clear();delegated=false;
                        }
                        if !delta.is_empty() {
                            slog.log(format!("in.transcript delta=\"{}\" end_ms={:?}", log::snippet(delta, 60), v["end_ms"].as_u64()));
                        }
                        if finish.is_none() && !delta.is_empty() {
                            ghost.push_str(delta);
                            if ghost.chars().count() > 120 {
                                ghost = tail_chars(&ghost, 120);
                            }
                            if previous == Check::Listen {
                                let preview = tail_chars(ghost.trim(), 36);
                                if !preview.is_empty() {
                                    host.notify(Update::Status(format!("听到 · {preview}")));
                                }
                            }
                        }
                    }
                    "session.output_transcript.delta" if !delegated=>{
                        let delta = v["delta"].as_str().unwrap_or("");
                        last=Instant::now();
                        last_output_ms=last_output_ms.max(v["end_ms"].as_u64().unwrap_or(0));
                        if !delta.is_empty() {
                            slog.log(format!("out.transcript delta=\"{}\"", log::snippet(delta, 60)));
                        }
                        if direct.len()<600{direct.push_str(delta)}
                        host.notify(Update::Status(direct.chars().filter(|c|!c.is_control()).take(100).collect()));
                    }
                    "session.output_transcript.delta"=>{}
                    "session.delegation.created"=>{
                        delegated=true;last=Instant::now();
                        last_output_ms=last_output_ms.max(v["offset_ms"].as_u64().unwrap_or(0));
                        let id=v["delegation"]["id"].as_str().ok_or(net)?;
                        let base = *bases.entry(id.to_owned()).or_insert(s.state().revision);
                        slog.log(format!(
                            "delegation.created id={id} base_rev={base} offset_ms={:?} target={:?}",
                            v["offset_ms"].as_u64(),
                            v["delegation"]["target"].as_str()
                        ));
                    }
                    "response.event"=>{
                        let id=v["delegation_id"].as_str().ok_or(net)?;
                        let e=&v["event"];
                        let item=&e["item"];
                        let etype = e["type"].as_str().unwrap_or_default();
                        match etype{
                            "response.output_item.added"=>{
                                slog.log(format!(
                                    "resp.item.added del={id} item_type={:?} name={:?} item_id={:?}",
                                    item["type"].as_str(),
                                    item["name"].as_str(),
                                    item["id"].as_str()
                                ));
                                if item["type"]=="function_call" {
                                    if let (Some(item_id), Some(name)) = (item["id"].as_str(), item["name"].as_str()) {
                                        streaming.insert(item_id.to_owned(), (name.to_owned(), String::new()));
                                    }
                                }
                            }
                            "response.function_call_arguments.delta"=>{
                                if let (Some(item_id), Some(delta)) = (e["item_id"].as_str(), e["delta"].as_str()) {
                                    if let Some((name, buf)) = streaming.get_mut(item_id) {
                                        buf.push_str(delta);
                                        if previous == Check::Listen {
                                            if !is_memory && name == "append_text" {
                                                if let Some(partial) = extract_json_string_field(buf, "text") {
                                                    let preview = tail_chars(partial.trim(), 36);
                                                    if !preview.is_empty() {
                                                        host.notify(Update::Status(format!("整理 · {preview}")));
                                                    }
                                                }
                                            } else if is_memory && matches!(name.as_str(), "upsert_term" | "upsert_snippet") {
                                                let key = if name == "upsert_term" { "term" } else { "label" };
                                                if let Some(partial) = extract_json_string_field(buf, key) {
                                                    let preview = tail_chars(partial.trim(), 32);
                                                    if !preview.is_empty() {
                                                        host.notify(Update::Status(format!("记录 · {preview}")));
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            "response.output_item.done" if item["type"]=="function_call"=>{
                                if let Some(item_id) = item["id"].as_str() {
                                    streaming.remove(item_id);
                                }
                                let call=item["call_id"].as_str().filter(|c|!c.is_empty()).ok_or(net)?;
                                let name = item["name"].as_str().unwrap_or("");
                                let raw_args = item["arguments"].as_str().unwrap_or("");
                                slog.log(format!(
                                    "resp.fn_call.done del={id} call={call} name={name} args={} finish={}",
                                    log::snippet(raw_args, 200),
                                    finish.is_some()
                                ));
                                if !seen.insert(call.to_owned()){
                                    slog.log(format!("resp.fn_call duplicate call={call} ignored"));
                                    continue
                                }
                                if seen.len()>20{
                                    slog.log("limit: >20 calls");
                                    return Err("已达本次 20 次调用上限")
                                }
                                let (output, is_lookup_call) = if is_memory {
                                    let outcome = memory::apply_tool(
                                        &mut memory_book,
                                        name,
                                        raw_args,
                                        || host.clipboard(),
                                    );
                                    if outcome.changed {
                                        if let Err(err) = host.save_memory(&memory_book) {
                                            slog.log(format!("memory.save err=\"{err}\""));
                                            return Err(err);
                                        }
                                        host.notify(Update::MemoryChanged(memory_book.clone()));
                                    }
                                    if !outcome.status.is_empty() {
                                        host.notify(Update::Status(outcome.status.clone()));
                                    }
                                    slog.log(format!(
                                        "memory.apply ok={} changed={} terms={} snippets={} status=\"{}\"",
                                        outcome.ok,
                                        outcome.changed,
                                        memory_book.terms.len(),
                                        memory_book.snippets.len(),
                                        log::snippet(&outcome.status, 60)
                                    ));
                                    (outcome.output_json, false)
                                } else if name == "lookup_snippet" {
                                    let label = serde_json::from_str::<HashMap<String, String>>(raw_args)
                                        .ok()
                                        .and_then(|m| m.get("label").cloned())
                                        .unwrap_or_default();
                                    let lookup = memory_book.lookup_snippet(&label, memory::now_unix());
                                    if lookup.changed {
                                        memory_dirty = true;
                                    }
                                    if !lookup.status.is_empty() {
                                        host.notify(Update::Status(lookup.status));
                                    }
                                    slog.log(format!(
                                        "dictation.lookup_snippet label=\"{}\" ok={}",
                                        log::snippet(&label, 40),
                                        lookup.ok
                                    ));
                                    (lookup.output_json, true)
                                } else {
                                    if !handled.insert(id.to_owned()){
                                        slog.log(format!("ignored extra tool call on handled del={id} call={call} name={name}"));
                                        if finish.is_none() {
                                            let note = json!({"ok":true,"note":"本段已处理，请直接停止"}).to_string();
                                            send!(json!({"type":"response.item.create","item":{"type":"function_call_output","call_id":call,"output":note}}));
                                            pending.insert(id.to_owned());
                                        }
                                        continue
                                    }
                                    let base=*bases.get(id).ok_or_else(|| {
                                        slog.log(format!("missing base for del={id}"));
                                        "无法确认编辑版本"
                                    })?;
                                    let cmd=command(name,raw_args);
                                    (apply(host,&mut s,base,name,cmd,&slog)?, false)
                                };
                                ghost.clear();
                                last=Instant::now();
                                if finish.is_some() && !is_lookup_call {
                                    // Session is wrapping up: skip the follow-up response.create
                                    // round-trip since the final edit is already applied.
                                    if !is_memory {
                                        bases.remove(id);
                                        slog.log(format!("finish mode: skipped item.create/response.create del={id} bases_left={}", bases.len()));
                                        if bases.is_empty() {
                                            done_during_finish = Some(last);
                                        }
                                    } else {
                                        slog.log(format!("finish mode(memory): applied tool del={id} bases_left={}", bases.len()));
                                    }
                                } else {
                                    send!(json!({"type":"response.item.create","item":{"type":"function_call_output","call_id":call,"output":output}}));
                                    slog.log(format!("ws.send response.item.create del={id} call={call} output_len={}", output.len()));
                                    pending.insert(id.to_owned());
                                }
                            }
                            "response.output_item.done"=>{
                                slog.log(format!(
                                    "resp.NON_TOOL_ITEM.done del={id} item_type={:?} item={}",
                                    item["type"].as_str(),
                                    log::snippet(&item.to_string(), 300)
                                ));
                            }
                            "response.completed"=>{
                                let had_pending = pending.remove(id);
                                let allow_finish_lookup = finish.is_some() && !is_memory && had_pending && !handled.contains(id);
                                let send_create = (finish.is_none() || allow_finish_lookup) && had_pending;
                                if send_create {
                                    send!(json!({"type":"response.create"}));
                                } else {
                                    bases.remove(id);
                                }
                                streaming.clear();
                                slog.log(format!(
                                    "resp.completed del={id} status={:?} had_pending={had_pending} sent_response_create={send_create} bases_left={} finish={}",
                                    e["response"]["status"].as_str(),
                                    bases.len(),
                                    finish.is_some()
                                ));
                                last=Instant::now();
                                if finish.is_some() && bases.is_empty() {
                                    done_during_finish = Some(last);
                                }
                            }
                            "response.cancelled"=>{
                                bases.remove(id);pending.remove(id);
                                streaming.clear();
                                slog.log(format!("resp.cancelled del={id} bases_left={}", bases.len()));
                                last=Instant::now();
                                if finish.is_some() && bases.is_empty() {
                                    done_during_finish = Some(last);
                                }
                            }
                            "response.failed"|"error"=>{
                                slog.log(format!("resp.ERROR del={id} event={}", log::snippet(&e.to_string(), 500)));
                                return Err("编辑模型请求失败")
                            }
                            "response.created"|"response.done"|"response.incomplete"=>{
                                slog.log(format!("resp.{etype} del={id} detail={}", log::snippet(&e.to_string(), 300)));
                            }
                            _=>{}
                        }
                    }
                    "session.closed"|"error"=>{
                        slog.log(format!("ws.recv {top_type} raw={}", log::snippet(&raw, 500)));
                        return Err(net)
                    }
                    _=>{
                        slog.log(format!("ws.recv other type={top_type} raw={}", log::snippet(&raw, 240)));
                    }
                }
            }
        }
    }
    if !is_memory {
        if memory_book.record_usage_from_text(&s.state().text, memory::now_unix()) {
            memory_dirty = true;
        }
        if memory_dirty {
            let _ = host.save_memory(&memory_book);
        }
    }
    slog.log(format!("ws.send session.close auto={auto}"));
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
#[test]
fn prebuffer_keeps_newest_frames() {
    let mut buf = VecDeque::new();
    let mut dropped = 0;
    for i in 0..(PREBUFFER_MAX_FRAMES + 10) {
        if push_prebuffer(&mut buf, vec![(i % 256) as u8]) {
            dropped += 1;
        }
    }
    assert_eq!(dropped, 10);
    assert_eq!(buf.len(), PREBUFFER_MAX_FRAMES);
    assert_eq!(buf.front().unwrap(), &[10]);
    let chunks = coalesce_prebuffer(&mut buf, 10);
    assert!(buf.is_empty());
    assert_eq!(chunks.len(), PREBUFFER_MAX_FRAMES.div_ceil(10));
    assert_eq!(
        chunks.iter().map(Vec::len).sum::<usize>(),
        PREBUFFER_MAX_FRAMES
    );
}
#[test]
fn partial_json_string_streaming() {
    assert_eq!(
        extract_json_string_field(r#"{"text":"明天"#, "text").as_deref(),
        Some("明天")
    );
    assert_eq!(
        extract_json_string_field(r#"{"text":"明天下午\"五点\"开会。"}"#, "text").as_deref(),
        Some("明天下午\"五点\"开会。")
    );
    assert_eq!(
        extract_json_string_field(r#"{"text":"截断\"#, "text").as_deref(),
        Some("截断")
    );
    assert_eq!(
        extract_json_string_field(r#"{"text":"你好\u4e16\u754c"#, "text").as_deref(),
        Some("你好世界")
    );
    assert_eq!(
        extract_json_string_field(r#"{"text":"半个\u4e"#, "text").as_deref(),
        Some("半个")
    );
    assert_eq!(
        extract_json_string_field(r#"{"other":"x","text":"正文"}"#, "text").as_deref(),
        Some("正文")
    );
    assert_eq!(extract_json_string_field(r#"{"te"#, "text"), None);
}
#[test]
fn slim_tool_output_omits_snapshot_for_append() {
    let st = voice_core::editor::State {
        text: "明天五点开会。".into(),
        ..Default::default()
    };
    let append_out: Value =
        serde_json::from_str(&tool_output("append_text", true, None, &st)).unwrap();
    assert_eq!(append_out, json!({"ok": true}));

    let correct_out: Value =
        serde_json::from_str(&tool_output("correct_text", true, None, &st)).unwrap();
    assert_eq!(correct_out["ok"], true);
    assert_eq!(correct_out["text"], "明天五点开会。");

    let err_out: Value =
        serde_json::from_str(&tool_output("correct_text", false, Some("没找到"), &st)).unwrap();
    assert_eq!(err_out["ok"], false);
    assert_eq!(err_out["error"], "没找到");
    assert_eq!(err_out["text"], "明天五点开会。");
}
