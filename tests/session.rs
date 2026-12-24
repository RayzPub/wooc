use voice_core::editor::{Action, Action::*, Command, Effect, Mode, Session};
use voice_core::provider::Config;
#[test]
fn empty_composition_is_still_closed() {
    let mut s = Session::new(Mode::Composition);
    s.apply(0, cmd(Append, "字"), |_| true).unwrap();
    s.apply(1, cmd(Undo, ""), |_| true).unwrap();
    assert!(s.state().text.is_empty());
    let mut committed = false;
    assert!(s.finish(|e| {
        committed = *e == Effect::Commit;
        committed
    }));
    assert!(committed);
}
fn cmd(action: Action, text: &str) -> Command {
    Command {
        action,
        text: text.into(),
        original: String::new(),
    }
}

#[test]
fn discussion_can_correct_an_earlier_fact_without_rewriting_other_sentences() {
    let mut s = Session::new(Mode::Verified);
    let original = "首都是悉尼。周三出发，周三报到。";
    s.apply(0, cmd(Append, original), |_| true).unwrap();
    s.apply(1, cmd(Answer, "首都是堪培拉。"), |_| panic!())
        .unwrap();
    assert_eq!(s.state().answer, "首都是堪培拉。");
    for old in ["", "周三", "墨尔本"] {
        assert!(s
            .apply(
                2,
                Command {
                    original: old.into(),
                    ..cmd(Correct, "周五")
                },
                |_| panic!()
            )
            .is_err());
    }
    s.apply(
        2,
        Command {
            original: "悉尼".into(),
            ..cmd(Correct, "堪培拉")
        },
        |_| true,
    )
    .unwrap();
    assert_eq!(s.state().text, "首都是堪培拉。周三出发，周三报到。");
    assert!(s.state().answer.contains("堪培拉"));
    s.apply(3, cmd(Undo, ""), |_| true).unwrap();
    assert_eq!(s.state().text, original);
    s.apply(4, cmd(Append, "再见。"), |_| true).unwrap();
    assert_eq!(s.state().text, format!("{original}再见。"));
}

#[test]
fn composition_and_questions() {
    let mut s = Session::new(Mode::Composition);
    let mut writes = Vec::new();
    let mut host = |e: &Effect| {
        writes.push(format!("{e:?}"));
        true
    };
    s.apply(0, cmd(Append, "三点"), &mut host).unwrap();
    s.apply(1, cmd(Replace, "五点"), &mut host).unwrap();
    s.apply(2, cmd(Answer, "五点。"), &mut host).unwrap();
    s.apply(3, cmd(Suggest, "请五点参会。"), &mut host).unwrap();
    assert_eq!(s.state().text, "五点");
    s.apply(4, cmd(Adopt, ""), &mut host).unwrap();
    s.apply(5, cmd(Undo, ""), &mut host).unwrap();
    assert_eq!(s.state().text, "五点");
    assert!(s.finish(&mut host));
    assert!(!s.finish(&mut host));
    assert_eq!(writes.len(), 5);
    assert_eq!(writes.last().unwrap(), "Commit");
}
#[test]
fn partial_hosts_never_delete() {
    let mut s = Session::new(Mode::InsertOnly);
    for (i, word) in ["测试", "👩‍💻"].iter().enumerate() {
        s.apply(i as u64, cmd(Append, word), |e| {
            *e == Effect::Insert {
                text: word.to_string(),
            }
        })
        .unwrap();
    }
    for action in [Replace, Undo, Adopt] {
        assert!(s.apply(2, cmd(action, "五点"), |_| panic!()).is_err());
    }
    assert!(Session::new(Mode::Blocked)
        .apply(0, cmd(Append, "a"), |_| panic!())
        .is_err());
}
#[test]
fn stale_or_failed_write() {
    let mut s = Session::new(Mode::Verified);
    s.apply(0, cmd(Append, "原文"), |_| true).unwrap();
    assert!(s.apply(0, cmd(Replace, "旧"), |_| panic!()).is_err());
    assert!(s.apply(1, cmd(Append, "回车\n"), |_| panic!()).is_err());
    assert!(s.apply(1, cmd(Replace, "新"), |_| false).is_err());
    assert_eq!(s.state().text, "原文");
    assert!(s.apply(1, cmd(Append, "迟到"), |_| panic!()).is_err());
}
#[test]
fn eagerness_defaults_to_dictation_and_round_trips() {
    let mut cfg: Config =
        serde_json::from_str(r#"{"model":"gpt-live-1.2","editor":"gpt-6-luna"}"#).unwrap();
    assert_eq!(
        (
            cfg.reply_percent,
            cfg.idle_secs,
            cfg.limit_secs,
            cfg.debug_log
        ),
        (0, 12, 120, false)
    );
    let old: Config = serde_json::from_str(
        r#"{"model":"gpt-live-1.2","editor":"gpt-6-luna","speech_eagerness":"medium"}"#,
    )
    .unwrap();
    assert_eq!(old.reply_percent, 50);
    for (level, name, delay, rule) in [
        (0, "low", 800, "听写优先"),
        (33, "low", 536, "听写优先"),
        (34, "medium", 528, "直接追问"),
        (66, "medium", 272, "直接追问"),
        (67, "high", 264, "及时简答"),
        (100, "high", 0, "及时简答"),
    ] {
        cfg.reply_percent = level;
        for play in [true, false] {
            cfg.play_replies = play;
            let saved: Config =
                serde_json::from_value(serde_json::to_value(&cfg).unwrap()).unwrap();
            let request = saved.start().unwrap();
            let session = &request["session"];
            assert_eq!(session["speech_eagerness"], name);
            assert_eq!(session["delegation"]["acknowledgement_delay_ms"], delay);
            for stage in [session, &session["delegation"]["responses"]] {
                assert!(stage["instructions"].as_str().unwrap().contains(rule));
            }
            assert_eq!(saved.play_replies, play);
        }
    }
}

#[test]
fn live_delegates_to_editor() {
    let mut c = Config {
        model: "gpt-live-1.2".into(),
        editor: "gpt-6-luna".into(),
        play_replies: true,
        ..Config::default()
    };
    let live = c.start().unwrap();
    let session = &live["session"];
    for stage in [session, &session["delegation"]["responses"]] {
        let rules = stage["instructions"].as_str().unwrap();
        assert!(rules.contains("口水词"));
        assert!(rules.contains("逐字记录"));
        assert!(rules.contains("只写最终版本"));
        assert!(rules.contains("立即委托编辑后端"));
        assert!(rules.contains("中英混说"));
    }
    assert_eq!(
        live["session"]["delegation"]["responses"]["tools"][0]["name"],
        "append_text"
    );
    assert_eq!(live["type"], "session.start");
    let editor = session["delegation"]["responses"]["instructions"]
        .as_str()
        .unwrap();
    assert!(editor.contains("第二个周三"));
    assert!(editor.contains("请指出要改的原句"));
    assert_eq!(
        live["session"]["delegation"]["responses"]["tools"]
            .as_array()
            .unwrap()
            .len(),
        8
    );
    assert_eq!(
        live["session"]["delegation"]["responses"]["reasoning"]["effort"],
        "low"
    );
    assert_eq!(live["session"]["audio"]["format"]["rate"], 24000);
    for (editor, expected) in [
        ("gpt-6-luna", Some("low")),
        ("gpt-5.4-nano", Some("low")),
        ("gpt-5-mini", Some("low")),
        ("gpt-6-astra", Some("low")),
        ("gpt-4.1-mini", None),
    ] {
        let cfg = Config {
            editor: editor.into(),
            ..Config::default()
        };
        let req = cfg.start().unwrap();
        assert_eq!(
            req["session"]["delegation"]["responses"]["reasoning"]["effort"].as_str(),
            expected,
            "{editor}"
        );
    }
    c.editor.clear();
    assert!(c.start().is_err());
    c.editor = "gpt-6-luna".into();
    c.model = "bad&param".into();
    assert!(c.start().is_err());
}

#[test]
fn memory_book_tools_and_prompt_injection() {
    use voice_core::memory::{apply_tool, infer_categories, MemoryBook};

    let mut book = MemoryBook::default();
    assert!(book.dictation_context().is_empty());

    let out = apply_tool(
        &mut book,
        "upsert_term",
        r#"{"term":"设置","aliases":"色纸，设制,设置","note":"常见同音纠偏","category":"生活"}"#,
        || None,
    );
    assert!(out.ok && out.changed);
    assert_eq!(book.terms.len(), 1);
    assert_eq!(book.terms[0].term, "设置");
    assert_eq!(book.terms[0].aliases, vec!["色纸", "设制"]);
    assert_eq!(book.terms[0].category, "生活");

    let dev = apply_tool(
        &mut book,
        "upsert_term",
        r#"{"term":"Tailscale","aliases":"","note":"组网工具","category":"开发"}"#,
        || None,
    );
    assert!(dev.ok && dev.changed);

    let pin = apply_tool(
        &mut book,
        "pin_item",
        r#"{"kind":"term","name":"Tailscale","pinned":"true"}"#,
        || None,
    );
    assert!(pin.ok && pin.changed);
    assert!(book.terms[1].pinned);

    let out2 = apply_tool(
        &mut book,
        "save_clipboard",
        r#"{"label":"个人邮箱","kind":"snippet","category":"生活"}"#,
        || Some("me@example.com".into()),
    );
    assert!(out2.ok && out2.changed);
    assert_eq!(book.snippets.len(), 1);
    assert_eq!(book.snippets[0].label, "个人邮箱");
    assert_eq!(book.snippets[0].value, "me@example.com");

    // Rejects API keys in snippets.
    let secret = apply_tool(
        &mut book,
        "upsert_snippet",
        r#"{"label":"密钥","value":"sk-1234567890abcdefghij","category":""}"#,
        || None,
    );
    assert!(!secret.ok && !secret.changed);
    assert_eq!(book.snippets.len(), 1);

    // Dictation prompt injects hot terms, snippets, and adds lookup_snippet tool.
    let cfg = Config::default();
    let cats = infer_categories("Code.exe", "wooc - Visual Studio Code");
    assert!(cats.contains(&"开发"));
    let dictation = cfg.start_with_memory_context(&book, &cats).unwrap();
    let edit_tools = dictation["session"]["delegation"]["responses"]["tools"]
        .as_array()
        .unwrap();
    assert_eq!(edit_tools.len(), 9);
    assert_eq!(edit_tools[8]["name"], "lookup_snippet");
    for stage in [
        &dictation["session"],
        &dictation["session"]["delegation"]["responses"],
    ] {
        let instr = stage["instructions"].as_str().unwrap();
        assert!(instr.contains("【个人词库与常用信息】"));
        assert!(instr.contains("Tailscale"));
        assert!(instr.contains("个人邮箱：me@example.com"));
        // Pinned + dev-matched Tailscale appears before unpinned 设置.
        assert!(instr.find("Tailscale").unwrap() < instr.find("设置").unwrap());
    }

    // Usage tracking increments hits and lookup_snippet fetches value.
    assert!(book.record_usage_from_text("今天配置了 tailscale 网络", 12345));
    assert_eq!(book.terms[1].hits, 1);
    let lookup = book.lookup_snippet("个人邮箱", 12346);
    assert!(lookup.ok && lookup.changed);
    assert!(lookup.output_json.contains("me@example.com"));

    // Large snippet count switches to directory mode instead of inlining all values.
    for i in 0..9 {
        let _ = book.upsert_snippet(&format!("条目{i}"), &format!("内容值{i}"), "工作");
    }
    assert!(!book.should_inline_snippets());
    let dir_ctx = book.dictation_context();
    assert!(dir_ctx.contains("常用信息目录"));
    assert!(dir_ctx.contains("lookup_snippet"));
    assert!(!dir_ctx.contains("内容值8"));

    // Search & manager start event use 8 tools.
    let searched = apply_tool(
        &mut book,
        "search_memory",
        r#"{"query":"","category":"开发"}"#,
        || None,
    );
    assert!(searched.ok && !searched.changed);
    assert!(searched.output_json.contains("Tailscale"));

    let mgr = cfg.start_memory_manager(&book).unwrap();
    assert_eq!(mgr["session"]["speech_eagerness"], "high");
    assert_eq!(mgr["session"]["delegation"]["acknowledgement_delay_ms"], 0);
    let tools = mgr["session"]["delegation"]["responses"]["tools"]
        .as_array()
        .unwrap();
    assert_eq!(tools.len(), 8);
    assert_eq!(tools[0]["name"], "upsert_term");
    assert_eq!(tools[3]["name"], "pin_item");
    assert_eq!(tools[4]["name"], "search_memory");

    // Deletion works case-insensitively / by alias.
    let del = apply_tool(
        &mut book,
        "delete_item",
        r#"{"kind":"any","name":"色纸"}"#,
        || None,
    );
    assert!(del.ok && del.changed);
    assert_eq!(book.terms.len(), 1);
}
