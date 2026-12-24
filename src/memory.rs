use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_TERMS: usize = 300;
pub const MAX_SNIPPETS: usize = 200;
pub const MAX_TERM_CHARS: usize = 80;
pub const MAX_ALIASES: usize = 8;
pub const MAX_ALIAS_CHARS: usize = 40;
pub const MAX_NOTE_CHARS: usize = 80;
pub const MAX_CATEGORY_CHARS: usize = 24;
pub const MAX_LABEL_CHARS: usize = 60;
pub const MAX_VALUE_CHARS: usize = 500;
pub const MAX_PROMPT_CHARS: usize = 2400;
pub const HOT_TERMS_LIMIT: usize = 40;
pub const INLINE_SNIPPETS_THRESHOLD: usize = 8;
pub const INLINE_SNIPPETS_MAX_CHARS: usize = 600;
pub const MANAGER_INLINE_LIMIT: usize = 30;

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
pub struct TermEntry {
    pub term: String,
    #[serde(default)]
    pub aliases: Vec<String>,
    #[serde(default)]
    pub note: String,
    #[serde(default)]
    pub category: String,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub hits: u32,
    #[serde(default)]
    pub last_used: u64,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
pub struct SnippetEntry {
    pub label: String,
    pub value: String,
    #[serde(default)]
    pub category: String,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub hits: u32,
    #[serde(default)]
    pub last_used: u64,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
pub struct MemoryBook {
    #[serde(default)]
    pub terms: Vec<TermEntry>,
    #[serde(default)]
    pub snippets: Vec<SnippetEntry>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MemoryOutcome {
    pub ok: bool,
    pub changed: bool,
    pub status: String,
    pub output_json: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SnippetLookup {
    pub ok: bool,
    pub changed: bool,
    pub status: String,
    pub output_json: String,
}

pub fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Maps foreground application name / window title to preferred memory categories.
pub fn infer_categories(app_name: &str, window_title: &str) -> Vec<&'static str> {
    let hay = format!(
        "{} {}",
        app_name.to_lowercase(),
        window_title.to_lowercase()
    );
    let mut cats = Vec::new();
    let has_any = |needles: &[&str]| needles.iter().any(|n| hay.contains(n));

    if has_any(&[
        "code",
        "cursor",
        "windsurf",
        "xcode",
        "idea",
        "pycharm",
        "goland",
        "rustrover",
        "zed",
        "opencode",
        "t3code",
        "t3 code",
        "terminal",
        "powershell",
        "iterm",
        "warp",
        "alacritty",
        "wezterm",
        "github",
        "gitlab",
        "linear",
        "jira",
        "stackoverflow",
        "localhost",
    ]) {
        cats.extend_from_slice(&["开发", "技术", "项目", "代码", "dev"]);
    }
    if has_any(&[
        "weixin", "wechat", "feishu", "lark", "dingtalk", "slack", "teams", "discord", "telegram",
        "qq", "outlook", "mail", "gmail", "foxmail",
    ]) {
        cats.extend_from_slice(&["沟通", "工作", "生活", "联系人", "chat"]);
    }
    if has_any(&[
        "obsidian", "notion", "typora", "word", "winword", "pages", "wps", "notes", "bear",
        "craft", "docs", "flomo",
    ]) {
        cats.extend_from_slice(&["写作", "笔记", "文档", "工作", "项目"]);
    }
    cats
}

fn clean_line(raw: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut last_space = false;
    for ch in raw.chars() {
        if matches!(ch, '\n' | '\r' | '\t' | '\u{2028}' | '\u{2029}') {
            if !last_space && !out.is_empty() {
                out.push(' ');
                last_space = true;
            }
        } else if !ch.is_control() {
            if ch == ' ' {
                if !last_space && !out.is_empty() {
                    out.push(' ');
                    last_space = true;
                }
            } else {
                out.push(ch);
                last_space = false;
            }
        }
    }
    out.trim().chars().take(max_chars).collect()
}

fn clean_multiline(raw: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut last_nl = false;
    for ch in raw.chars() {
        if ch == '\r' {
            continue;
        }
        if matches!(ch, '\n' | '\u{2028}' | '\u{2029}') {
            if !last_nl && !out.is_empty() {
                out.push('\n');
                last_nl = true;
            }
        } else if ch == '\t' {
            out.push(' ');
            last_nl = false;
        } else if !ch.is_control() {
            out.push(ch);
            last_nl = false;
        }
    }
    out.trim().chars().take(max_chars).collect()
}

fn same_key(a: &str, b: &str) -> bool {
    a.trim().to_lowercase() == b.trim().to_lowercase()
}

fn category_matches(entry_cat: &str, preferred: &[&str]) -> bool {
    if entry_cat.is_empty() || preferred.is_empty() {
        return false;
    }
    let cat_low = entry_cat.to_lowercase();
    preferred.iter().any(|p| {
        let p_low = p.to_lowercase();
        cat_low == p_low || cat_low.contains(&p_low) || p_low.contains(&cat_low)
    })
}

fn looks_like_api_key(s: &str) -> bool {
    s.split_whitespace().any(|tok| {
        let trimmed =
            tok.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '-' && c != '_');
        trimmed.starts_with("sk-")
            && trimmed.len() >= 20
            && trimmed
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
    })
}

pub fn parse_aliases(raw: &str, term: &str) -> Vec<String> {
    let mut out = Vec::new();
    for part in raw.split([',', '，', '、', '/', ';', '；', '\n']) {
        let cleaned = clean_line(part, MAX_ALIAS_CHARS);
        if cleaned.is_empty() || same_key(&cleaned, term) {
            continue;
        }
        if out
            .iter()
            .any(|existing: &String| same_key(existing, &cleaned))
        {
            continue;
        }
        out.push(cleaned);
        if out.len() >= MAX_ALIASES {
            break;
        }
    }
    out
}

impl MemoryBook {
    pub fn is_empty(&self) -> bool {
        self.terms.is_empty() && self.snippets.is_empty()
    }

    pub fn categories(&self) -> Vec<String> {
        let mut out = Vec::new();
        for c in self
            .terms
            .iter()
            .map(|t| t.category.as_str())
            .chain(self.snippets.iter().map(|s| s.category.as_str()))
        {
            let trimmed = c.trim();
            if !trimmed.is_empty()
                && !out
                    .iter()
                    .any(|existing: &String| same_key(existing, trimmed))
            {
                out.push(trimmed.to_string());
            }
        }
        out
    }

    pub fn normalized(&self) -> Self {
        let mut terms: Vec<TermEntry> = Vec::new();
        for entry in &self.terms {
            let term = clean_line(&entry.term, MAX_TERM_CHARS);
            if term.is_empty() {
                continue;
            }
            let joined = entry.aliases.join(",");
            let aliases = parse_aliases(&joined, &term);
            let note = clean_line(&entry.note, MAX_NOTE_CHARS);
            let category = clean_line(&entry.category, MAX_CATEGORY_CHARS);
            if let Some(existing) = terms.iter_mut().find(|e| same_key(&e.term, &term)) {
                existing.term = term;
                existing.aliases = aliases;
                existing.note = note;
                existing.category = category;
                existing.pinned |= entry.pinned;
                existing.hits = existing.hits.max(entry.hits);
                existing.last_used = existing.last_used.max(entry.last_used);
            } else if terms.len() < MAX_TERMS {
                terms.push(TermEntry {
                    term,
                    aliases,
                    note,
                    category,
                    pinned: entry.pinned,
                    hits: entry.hits,
                    last_used: entry.last_used,
                });
            }
        }

        let mut snippets: Vec<SnippetEntry> = Vec::new();
        for entry in &self.snippets {
            let label = clean_line(&entry.label, MAX_LABEL_CHARS);
            let value = clean_multiline(&entry.value, MAX_VALUE_CHARS);
            let category = clean_line(&entry.category, MAX_CATEGORY_CHARS);
            if label.is_empty() || value.is_empty() || looks_like_api_key(&value) {
                continue;
            }
            if let Some(existing) = snippets.iter_mut().find(|e| same_key(&e.label, &label)) {
                existing.label = label;
                existing.value = value;
                existing.category = category;
                existing.pinned |= entry.pinned;
                existing.hits = existing.hits.max(entry.hits);
                existing.last_used = existing.last_used.max(entry.last_used);
            } else if snippets.len() < MAX_SNIPPETS {
                snippets.push(SnippetEntry {
                    label,
                    value,
                    category,
                    pinned: entry.pinned,
                    hits: entry.hits,
                    last_used: entry.last_used,
                });
            }
        }

        Self { terms, snippets }
    }

    pub fn sorted_for_display(&self) -> Self {
        let mut book = self.normalized();
        book.terms.sort_by(|a, b| {
            b.pinned
                .cmp(&a.pinned)
                .then(b.hits.cmp(&a.hits))
                .then(b.last_used.cmp(&a.last_used))
        });
        book.snippets.sort_by(|a, b| {
            b.pinned
                .cmp(&a.pinned)
                .then(b.hits.cmp(&a.hits))
                .then(b.last_used.cmp(&a.last_used))
        });
        book
    }

    pub fn upsert_term(
        &mut self,
        raw_term: &str,
        raw_aliases: &str,
        raw_note: &str,
        raw_category: &str,
    ) -> Result<String, &'static str> {
        let term = clean_line(raw_term, MAX_TERM_CHARS);
        if term.is_empty() {
            return Err("词条名称不能为空");
        }
        let aliases = parse_aliases(raw_aliases, &term);
        let note = clean_line(raw_note, MAX_NOTE_CHARS);
        let category = clean_line(raw_category, MAX_CATEGORY_CHARS);
        let ts = now_unix();
        if let Some(existing) = self.terms.iter_mut().find(|e| same_key(&e.term, &term)) {
            existing.term = term.clone();
            existing.aliases = aliases.clone();
            existing.note = note.clone();
            if !category.is_empty() {
                existing.category = category;
            }
            existing.last_used = ts;
        } else {
            if self.terms.len() >= MAX_TERMS {
                return Err("专名词库已达上限，请先删除不需要的词条");
            }
            self.terms.push(TermEntry {
                term: term.clone(),
                aliases: aliases.clone(),
                note: note.clone(),
                category,
                pinned: false,
                hits: 0,
                last_used: ts,
            });
        }
        Ok(format_term_confirm(&term, &aliases))
    }

    pub fn upsert_snippet(
        &mut self,
        raw_label: &str,
        raw_value: &str,
        raw_category: &str,
    ) -> Result<String, &'static str> {
        let label = clean_line(raw_label, MAX_LABEL_CHARS);
        let value = clean_multiline(raw_value, MAX_VALUE_CHARS);
        let category = clean_line(raw_category, MAX_CATEGORY_CHARS);
        if label.is_empty() || value.is_empty() {
            return Err("常用信息的名称和内容不能为空");
        }
        if looks_like_api_key(&value) {
            return Err("为了安全，请勿在常用信息中保存 API Key");
        }
        let ts = now_unix();
        if let Some(existing) = self
            .snippets
            .iter_mut()
            .find(|e| same_key(&e.label, &label))
        {
            existing.label = label.clone();
            existing.value = value;
            if !category.is_empty() {
                existing.category = category;
            }
            existing.last_used = ts;
        } else {
            if self.snippets.len() >= MAX_SNIPPETS {
                return Err("常用信息已达上限，请先删除不需要的条目");
            }
            self.snippets.push(SnippetEntry {
                label: label.clone(),
                value,
                category,
                pinned: false,
                hits: 0,
                last_used: ts,
            });
        }
        Ok(format!("已记住常用信息：{label}"))
    }

    pub fn pin_item(
        &mut self,
        raw_kind: &str,
        raw_name: &str,
        pinned: bool,
    ) -> Result<String, &'static str> {
        let kind = raw_kind.trim().to_lowercase();
        let name = clean_line(raw_name, MAX_TERM_CHARS);
        if name.is_empty() {
            return Err("请指出要置顶或取消置顶的名称");
        }
        let try_term = kind.is_empty() || kind == "term" || kind == "any";
        let try_snippet = kind.is_empty() || kind == "snippet" || kind == "any";

        if try_term {
            if let Some(entry) = self
                .terms
                .iter_mut()
                .find(|e| same_key(&e.term, &name) || e.aliases.iter().any(|a| same_key(a, &name)))
            {
                entry.pinned = pinned;
                return Ok(format!(
                    "{}词条：{}",
                    if pinned {
                        "已置顶"
                    } else {
                        "已取消置顶"
                    },
                    entry.term
                ));
            }
        }
        if try_snippet {
            if let Some(entry) = self.snippets.iter_mut().find(|e| same_key(&e.label, &name)) {
                entry.pinned = pinned;
                return Ok(format!(
                    "{}常用信息：{}",
                    if pinned {
                        "已置顶"
                    } else {
                        "已取消置顶"
                    },
                    entry.label
                ));
            }
        }
        Err("未找到对应条目，请确认名称")
    }

    pub fn delete_item(&mut self, raw_kind: &str, raw_name: &str) -> Result<String, &'static str> {
        let kind = raw_kind.trim().to_lowercase();
        let name = clean_line(raw_name, MAX_TERM_CHARS);
        if name.is_empty() {
            return Err("请指出要删除的名称");
        }
        let try_term = kind.is_empty() || kind == "term" || kind == "any";
        let try_snippet = kind.is_empty() || kind == "snippet" || kind == "any";

        if try_term {
            if let Some(idx) = self.terms.iter().position(|e| {
                same_key(&e.term, &name) || e.aliases.iter().any(|a| same_key(a, &name))
            }) {
                let removed = self.terms.remove(idx);
                return Ok(format!("已删除词条：{}", removed.term));
            }
        }
        if try_snippet {
            if let Some(idx) = self.snippets.iter().position(|e| same_key(&e.label, &name)) {
                let removed = self.snippets.remove(idx);
                return Ok(format!("已删除常用信息：{}", removed.label));
            }
        }
        Err("未找到对应条目，请确认名称")
    }

    /// Searches terms & snippets for the voice memory manager.
    pub fn search(&self, raw_query: &str, raw_category: &str) -> String {
        let q = clean_line(raw_query, 60).to_lowercase();
        let cat = clean_line(raw_category, MAX_CATEGORY_CHARS).to_lowercase();
        let unused_only = q == "unused" || q == "未使用" || q == "没用过";
        let book = self.sorted_for_display();

        let match_term = |t: &TermEntry| {
            if !cat.is_empty() && !t.category.to_lowercase().contains(&cat) {
                return false;
            }
            if unused_only {
                return t.hits == 0 && !t.pinned;
            }
            if q.is_empty() {
                return true;
            }
            t.term.to_lowercase().contains(&q)
                || t.note.to_lowercase().contains(&q)
                || t.category.to_lowercase().contains(&q)
                || t.aliases.iter().any(|a| a.to_lowercase().contains(&q))
        };
        let match_snippet = |s: &SnippetEntry| {
            if !cat.is_empty() && !s.category.to_lowercase().contains(&cat) {
                return false;
            }
            if unused_only {
                return s.hits == 0 && !s.pinned;
            }
            if q.is_empty() {
                return true;
            }
            s.label.to_lowercase().contains(&q)
                || s.value.to_lowercase().contains(&q)
                || s.category.to_lowercase().contains(&q)
        };

        let mut lines = Vec::new();
        for t in book.terms.iter().filter(|t| match_term(t)).take(20) {
            lines.push(format_term_line(t));
        }
        for s in book.snippets.iter().filter(|s| match_snippet(s)).take(15) {
            let compact_val = s.value.replace('\n', " / ");
            lines.push(format!("- [信息] {}：{}", s.label, compact_val));
        }
        if lines.is_empty() {
            "没有找到匹配的词条或常用信息。".into()
        } else {
            lines.join("\n")
        }
    }

    /// Updates term hit counts based on final committed dictation text.
    pub fn record_usage_from_text(&mut self, text: &str, ts: u64) -> bool {
        if text.trim().is_empty() || self.terms.is_empty() {
            return false;
        }
        let lower = text.to_lowercase();
        let mut changed = false;
        for entry in &mut self.terms {
            let needle = entry.term.trim().to_lowercase();
            if needle.is_empty() {
                continue;
            }
            if lower.contains(&needle) {
                entry.hits = entry.hits.saturating_add(1);
                entry.last_used = ts;
                changed = true;
            }
        }
        changed
    }

    /// On-demand snippet lookup during dictation (`lookup_snippet` tool).
    pub fn lookup_snippet(&mut self, raw_label: &str, ts: u64) -> SnippetLookup {
        let query = clean_line(raw_label, MAX_LABEL_CHARS);
        if query.is_empty() {
            return SnippetLookup {
                ok: false,
                changed: false,
                status: String::new(),
                output_json: json!({"ok": false, "error": "请指定要查询的常用信息名称"})
                    .to_string(),
            };
        }
        let q_low = query.to_lowercase();
        let exact = self
            .snippets
            .iter()
            .position(|s| same_key(&s.label, &query));
        let idx = exact.or_else(|| {
            let matches: Vec<usize> = self
                .snippets
                .iter()
                .enumerate()
                .filter(|(_, s)| {
                    let l = s.label.to_lowercase();
                    l.contains(&q_low) || q_low.contains(&l)
                })
                .map(|(i, _)| i)
                .collect();
            if matches.len() == 1 {
                Some(matches[0])
            } else {
                None
            }
        });

        if let Some(i) = idx {
            let entry = &mut self.snippets[i];
            entry.hits = entry.hits.saturating_add(1);
            entry.last_used = ts;
            let label = entry.label.clone();
            let value = entry.value.clone();
            return SnippetLookup {
                ok: true,
                changed: true,
                status: format!("已读取常用信息：{label}"),
                output_json: json!({"ok": true, "label": label, "value": value}).to_string(),
            };
        }

        let available: Vec<&str> = self
            .snippets
            .iter()
            .take(30)
            .map(|s| s.label.as_str())
            .collect();
        SnippetLookup {
            ok: false,
            changed: false,
            status: String::new(),
            output_json: json!({
                "ok": false,
                "error": "未找到匹配的常用信息",
                "available": available
            })
            .to_string(),
        }
    }

    pub fn should_inline_snippets(&self) -> bool {
        if self.snippets.len() > INLINE_SNIPPETS_THRESHOLD {
            return false;
        }
        let total_chars: usize = self
            .snippets
            .iter()
            .map(|s| s.label.chars().count() + s.value.chars().count())
            .sum();
        total_chars <= INLINE_SNIPPETS_MAX_CHARS
    }

    /// Formats a bounded prompt suffix for normal dictation sessions.
    pub fn dictation_context(&self) -> String {
        self.dictation_context_for(&[])
    }

    /// Tiered dynamic context: pinned + foreground-app matched + high-frequency/recent hot terms,
    /// plus inline snippets (when small) or compact directory for on-demand `lookup_snippet`.
    pub fn dictation_context_for(&self, preferred_categories: &[&str]) -> String {
        let book = self.normalized();
        if book.is_empty() {
            return String::new();
        }
        let mut ranked_terms: Vec<&TermEntry> = book.terms.iter().collect();
        ranked_terms.sort_by(|a, b| {
            let a_ctx = category_matches(&a.category, preferred_categories);
            let b_ctx = category_matches(&b.category, preferred_categories);
            b.pinned
                .cmp(&a.pinned)
                .then(b_ctx.cmp(&a_ctx))
                .then(b.hits.cmp(&a.hits))
                .then(b.last_used.cmp(&a.last_used))
        });

        let mut out = String::from("\n【个人词库与常用信息】");
        if !ranked_terms.is_empty() {
            out.push_str("\n专名与易错纠偏（遇到同音、近音或英文的中文谐音误听，即使未列出全部别名，凡符合语境一律优先按下列标准拼写与大小写输出）：");
            for entry in ranked_terms.into_iter().take(HOT_TERMS_LIMIT) {
                let line = format_term_line(entry);
                if out.chars().count() + line.chars().count() + 1 > MAX_PROMPT_CHARS {
                    break;
                }
                out.push('\n');
                out.push_str(&line);
            }
        }

        if !book.snippets.is_empty() {
            let mut ranked_snippets: Vec<&SnippetEntry> = book.snippets.iter().collect();
            ranked_snippets.sort_by(|a, b| {
                let a_ctx = category_matches(&a.category, preferred_categories);
                let b_ctx = category_matches(&b.category, preferred_categories);
                b.pinned
                    .cmp(&a.pinned)
                    .then(b_ctx.cmp(&a_ctx))
                    .then(b.hits.cmp(&a.hits))
                    .then(b.last_used.cmp(&a.last_used))
            });

            if book.should_inline_snippets() {
                let header = "\n常用信息（仅当用户明确要求插入、填写或询问时才使用，严禁主动编造、擅自插入或泄露）：";
                if out.chars().count() + header.chars().count() < MAX_PROMPT_CHARS {
                    out.push_str(header);
                    for entry in ranked_snippets {
                        let compact_val = entry.value.replace('\n', " / ");
                        let line = format!("- {}：{}", entry.label, compact_val);
                        if out.chars().count() + line.chars().count() + 1 > MAX_PROMPT_CHARS {
                            break;
                        }
                        out.push('\n');
                        out.push_str(&line);
                    }
                }
            } else {
                let header = "\n常用信息目录（仅当用户明确要求插入、填写或询问某项时，先调用 lookup_snippet(label) 查询准确内容再写入，严禁编造或擅自泄露）：\n";
                if out.chars().count() + header.chars().count() < MAX_PROMPT_CHARS {
                    out.push_str(header);
                    let mut first = true;
                    for entry in ranked_snippets {
                        let piece = if first {
                            entry.label.clone()
                        } else {
                            format!("、{}", entry.label)
                        };
                        if out.chars().count() + piece.chars().count() > MAX_PROMPT_CHARS {
                            break;
                        }
                        out.push_str(&piece);
                        first = false;
                    }
                }
            }
        }
        out
    }

    /// Compact snapshot shown to the voice memory manager model.
    /// When the book grows beyond `MANAGER_INLINE_LIMIT`, provides a category summary +
    /// top recent/pinned items and relies on `search_memory`.
    pub fn manager_snapshot(&self) -> String {
        let book = self.sorted_for_display();
        if book.is_empty() {
            return "（当前为空）".into();
        }
        let total = book.terms.len() + book.snippets.len();
        let mut lines = Vec::new();
        if total > MANAGER_INLINE_LIMIT {
            let cats = book.categories();
            let cat_str = if cats.is_empty() {
                "未分类".to_string()
            } else {
                cats.join("、")
            };
            lines.push(format!(
                "总计 {} 条专名、{} 条常用信息（分类：{}）。以下仅列出置顶及高频前 20 条，查找其余条目请调用 search_memory：",
                book.terms.len(),
                book.snippets.len(),
                cat_str
            ));
        }
        let term_limit = if total > MANAGER_INLINE_LIMIT {
            14
        } else {
            book.terms.len()
        };
        let snippet_limit = if total > MANAGER_INLINE_LIMIT {
            8
        } else {
            book.snippets.len()
        };
        if !book.terms.is_empty() {
            lines.push("专名与易错纠偏：".to_string());
            for entry in book.terms.iter().take(term_limit) {
                lines.push(format_term_line(entry));
            }
        }
        if !book.snippets.is_empty() {
            lines.push("常用信息：".to_string());
            for entry in book.snippets.iter().take(snippet_limit) {
                let compact_val = entry.value.replace('\n', " / ");
                let mut prefix = String::new();
                if entry.pinned {
                    prefix.push_str("★ ");
                }
                if !entry.category.is_empty() {
                    prefix.push_str(&format!("[{}] ", entry.category));
                }
                lines.push(format!("- {}{}：{}", prefix, entry.label, compact_val));
            }
        }
        let joined = lines.join("\n");
        if joined.chars().count() > MAX_PROMPT_CHARS {
            let truncated: String = joined.chars().take(MAX_PROMPT_CHARS).collect();
            format!("{truncated}\n…（更多条目请调用 search_memory）")
        } else {
            joined
        }
    }

    /// Human-friendly display text for desktop read-only memory panels.
    pub fn display_text(&self) -> String {
        self.display_text_filtered("all")
    }

    pub fn display_text_filtered(&self, filter: &str) -> String {
        let book = self.sorted_for_display();
        if book.is_empty() {
            return concat!(
                "还没有保存任何词条或常用信息。\n\n",
                "点击下方按钮开始语音管理，可以直接说：\n",
                "• 「记住 Tailscale 和 Wooc，归到开发类」\n",
                "• 「我经常把‘设置’听成‘色纸’，记一条纠偏」\n",
                "• 「把 Wooc 置顶」\n",
                "• 「把剪贴板存成我的个人邮箱」\n",
                "• 「删掉个人邮箱」"
            )
            .into();
        }
        let show_terms = filter == "all" || filter == "terms";
        let show_snippets = filter == "all" || filter == "snippets";
        let mut sections = Vec::new();
        if show_terms && !book.terms.is_empty() {
            let mut s = format!("【专名与易错纠偏】（{}）", book.terms.len());
            for entry in &book.terms {
                let mut badge = String::new();
                if entry.pinned {
                    badge.push_str("★ ");
                }
                if !entry.category.is_empty() {
                    badge.push_str(&format!("[{}] ", entry.category));
                }
                let hits_str = if entry.hits > 0 {
                    format!(" · 用过 {} 次", entry.hits)
                } else {
                    String::new()
                };
                let mut extras = Vec::new();
                if !entry.aliases.is_empty() {
                    extras.push(format!("易错：{}", entry.aliases.join("、")));
                }
                if !entry.note.is_empty() {
                    extras.push(entry.note.clone());
                }
                let tail = if extras.is_empty() {
                    String::new()
                } else {
                    format!("（{}）", extras.join("；"))
                };
                s.push_str(&format!("\n- {}{}{}{}", badge, entry.term, tail, hits_str));
            }
            sections.push(s);
        }
        if show_snippets && !book.snippets.is_empty() {
            let mut s = format!("【常用信息】（{}）", book.snippets.len());
            for entry in &book.snippets {
                let mut badge = String::new();
                if entry.pinned {
                    badge.push_str("★ ");
                }
                if !entry.category.is_empty() {
                    badge.push_str(&format!("[{}] ", entry.category));
                }
                let hits_str = if entry.hits > 0 {
                    format!(" · 用过 {} 次", entry.hits)
                } else {
                    String::new()
                };
                let value = entry.value.replace('\n', "\n   ");
                s.push_str(&format!(
                    "\n• {}{}{}\n   {}",
                    badge, entry.label, hits_str, value
                ));
            }
            sections.push(s);
        }
        if sections.is_empty() {
            "当前筛选下暂无条目。".into()
        } else {
            sections.join("\n\n")
        }
    }

    pub fn count_summary(&self) -> String {
        let book = self.normalized();
        if book.is_empty() {
            "暂无条目".into()
        } else {
            format!("{} 词条 · {} 信息", book.terms.len(), book.snippets.len())
        }
    }
}

fn format_term_confirm(term: &str, aliases: &[String]) -> String {
    if aliases.is_empty() {
        format!("已记住词条：{term}")
    } else {
        format!("已记住：{term}（易错：{}）", aliases.join("、"))
    }
}

fn format_term_line(entry: &TermEntry) -> String {
    let mut extras = Vec::new();
    if !entry.aliases.is_empty() {
        extras.push(format!("易错：{}", entry.aliases.join("、")));
    }
    if !entry.note.is_empty() {
        extras.push(entry.note.clone());
    }
    let mut prefix = String::new();
    if entry.pinned {
        prefix.push_str("★ ");
    }
    if !entry.category.is_empty() {
        prefix.push_str(&format!("[{}] ", entry.category));
    }
    if extras.is_empty() {
        format!("- {}{}", prefix, entry.term)
    } else {
        format!("- {}{}（{}）", prefix, entry.term, extras.join("；"))
    }
}

pub fn apply_tool(
    book: &mut MemoryBook,
    name: &str,
    raw_args: &str,
    clipboard: impl FnOnce() -> Option<String>,
) -> MemoryOutcome {
    let args: HashMap<String, String> = match serde_json::from_str(raw_args) {
        Ok(map) => map,
        Err(_) => {
            return make_outcome(
                book,
                false,
                false,
                "工具参数无效".into(),
                Some("参数格式无效"),
                None,
            )
        }
    };

    match name {
        "upsert_term" => {
            let term = args.get("term").map(String::as_str).unwrap_or("");
            let aliases = args.get("aliases").map(String::as_str).unwrap_or("");
            let note = args.get("note").map(String::as_str).unwrap_or("");
            let category = args.get("category").map(String::as_str).unwrap_or("");
            match book.upsert_term(term, aliases, note, category) {
                Ok(msg) => make_outcome(book, true, true, msg, None, None),
                Err(err) => make_outcome(book, false, false, err.into(), Some(err), None),
            }
        }
        "upsert_snippet" => {
            let label = args.get("label").map(String::as_str).unwrap_or("");
            let value = args.get("value").map(String::as_str).unwrap_or("");
            let category = args.get("category").map(String::as_str).unwrap_or("");
            match book.upsert_snippet(label, value, category) {
                Ok(msg) => make_outcome(book, true, true, msg, None, None),
                Err(err) => make_outcome(book, false, false, err.into(), Some(err), None),
            }
        }
        "save_clipboard" => {
            let label = args.get("label").map(String::as_str).unwrap_or("");
            let kind = args
                .get("kind")
                .map(String::as_str)
                .unwrap_or("snippet")
                .trim()
                .to_lowercase();
            let category = args.get("category").map(String::as_str).unwrap_or("");
            let Some(clip) = clipboard().filter(|s| !s.trim().is_empty()) else {
                let err = "剪贴板里没有可用文字";
                return make_outcome(book, false, false, err.into(), Some(err), None);
            };
            let res = if kind == "term" {
                book.upsert_term(&clip, "", label, category)
            } else {
                book.upsert_snippet(label, &clip, category)
            };
            match res {
                Ok(msg) => make_outcome(book, true, true, msg, None, None),
                Err(err) => make_outcome(book, false, false, err.into(), Some(err), None),
            }
        }
        "pin_item" => {
            let kind = args.get("kind").map(String::as_str).unwrap_or("any");
            let target = args.get("name").map(String::as_str).unwrap_or("");
            let pinned = !matches!(
                args.get("pinned")
                    .map(String::as_str)
                    .unwrap_or("true")
                    .trim()
                    .to_lowercase()
                    .as_str(),
                "false" | "0" | "no" | "off"
            );
            match book.pin_item(kind, target, pinned) {
                Ok(msg) => make_outcome(book, true, true, msg, None, None),
                Err(err) => make_outcome(book, false, false, err.into(), Some(err), None),
            }
        }
        "search_memory" => {
            let query = args.get("query").map(String::as_str).unwrap_or("");
            let category = args.get("category").map(String::as_str).unwrap_or("");
            let results = book.search(query, category);
            make_outcome(book, true, false, "已查询词库".into(), None, Some(results))
        }
        "delete_item" => {
            let kind = args.get("kind").map(String::as_str).unwrap_or("");
            let target = args.get("name").map(String::as_str).unwrap_or("");
            match book.delete_item(kind, target) {
                Ok(msg) => make_outcome(book, true, true, msg, None, None),
                Err(err) => make_outcome(book, false, false, err.into(), Some(err), None),
            }
        }
        "answer_user" => {
            let text = clean_line(args.get("text").map(String::as_str).unwrap_or(""), 80);
            if text.is_empty() {
                let err = "回答不能为空";
                return make_outcome(book, false, false, err.into(), Some(err), None);
            }
            make_outcome(book, true, false, text, None, None)
        }
        "ignore_turn" => make_outcome(book, true, false, String::new(), None, None),
        _ => make_outcome(
            book,
            false,
            false,
            "不支持的操作".into(),
            Some("未知工具"),
            None,
        ),
    }
}

fn make_outcome(
    book: &MemoryBook,
    ok: bool,
    changed: bool,
    status: String,
    err: Option<&str>,
    results: Option<String>,
) -> MemoryOutcome {
    let mut payload = serde_json::Map::new();
    payload.insert("ok".into(), json!(ok));
    if let Some(reason) = err {
        payload.insert("error".into(), json!(reason));
    }
    if !status.is_empty() {
        payload.insert("summary".into(), json!(status));
    }
    if let Some(found) = results {
        payload.insert("results".into(), json!(found));
    }
    if changed || !ok {
        payload.insert("memory".into(), json!(book.manager_snapshot()));
    }
    MemoryOutcome {
        ok,
        changed,
        status,
        output_json: Value::Object(payload).to_string(),
    }
}
