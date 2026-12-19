#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Composition,
    Verified,
    InsertOnly,
    Blocked,
}

pub enum Action {
    Append,
    Replace,
    Correct,
    Undo,
    Suggest,
    Adopt,
    Answer,
    Skip,
}

pub struct Command {
    pub action: Action,
    pub text: String,
    pub original: String,
}

#[derive(Clone, Default)]
pub struct State {
    pub text: String,
    pub history: Vec<String>,
    pub suggestion: String,
    pub answer: String,
    pub revision: u64,
}

#[derive(PartialEq, Debug)]
pub enum Effect {
    None,
    Mark { text: String },
    ReplaceOwned { text: String },
    Insert { text: String },
    Commit,
}

struct Plan {
    pub state: State,
    pub effect: Effect,
}

fn valid(s: &str) -> bool {
    s.len() <= 40000
        && !s
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
}

impl State {
    // The caller installs this candidate only after the host confirms the edit.
    fn plan(&self, mode: Mode, base: u64, cmd: Command) -> Result<Plan, &'static str> {
        use Action::*;
        if mode == Mode::Blocked {
            return Err("目标不允许输入");
        }
        if base != self.revision {
            return Err("过期的编辑");
        }
        if !valid(&cmd.text) {
            return Err("只支持单行文字，最多 40000 字节");
        }
        let mut next = self.clone();
        next.revision = base.checked_add(1).ok_or("请重新开始")?;
        let mut effect = Effect::None;
        match cmd.action {
            Skip => {}
            Answer | Suggest => {
                let text = cmd.text.trim();
                if text.is_empty() || text.chars().count() > 80 {
                    return Err("请使用 80 字以内的简答或建议");
                }
                next.answer.clear();
                next.suggestion.clear();
                if matches!(cmd.action, Answer) {
                    next.answer = text.into();
                } else {
                    next.suggestion = text.into();
                }
            }
            action => {
                if mode == Mode::InsertOnly && !matches!(action, Append) {
                    return Err("此输入框只支持追加，无法改写");
                }
                let text = match action {
                    Append if !cmd.text.is_empty() => format!("{}{}", self.text, cmd.text),
                    Replace if !cmd.text.is_empty() => cmd.text.clone(),
                    Correct => {
                        let old = &cmd.original;
                        if old.trim().is_empty()
                            || cmd.text.trim().is_empty()
                            || !valid(old)
                            || !self.text.contains(old)
                            || self.text.find(old) != self.text.rfind(old)
                        {
                            return Err("没能唯一定位原文，请说完整一点");
                        }
                        self.text.replacen(old, &cmd.text, 1)
                    }
                    Undo => next.history.pop().ok_or("没有可撤销的修改")?,
                    Adopt if !self.suggestion.is_empty() => self.suggestion.clone(),
                    _ => return Err("没有可用的正文或建议"),
                };
                if !valid(&text) {
                    return Err("本轮文字过长");
                }
                next.suggestion.clear();
                next.answer.clear();
                if text != self.text {
                    if !matches!(action, Undo) && mode != Mode::InsertOnly {
                        if next.history.len() >= 16 {
                            next.history.remove(0);
                        }
                        next.history.push(self.text.clone());
                    }
                    effect = match mode {
                        Mode::Composition => Effect::Mark { text: text.clone() },
                        Mode::Verified => Effect::ReplaceOwned { text: text.clone() },
                        Mode::InsertOnly => Effect::Insert {
                            text: text[self.text.len()..].into(),
                        },
                        Mode::Blocked => unreachable!(),
                    };
                    next.text = text;
                    if matches!(action, Correct) {
                        next.answer = format!(
                            "已改为「{}」",
                            cmd.text.chars().take(50).collect::<String>()
                        );
                    }
                }
            }
        }
        Ok(Plan {
            state: next,
            effect,
        })
    }
}

// Owned by one focused input connection. Drop on external termination.
pub struct Session {
    mode: Mode,
    state: State,
    closed: bool,
    marked: bool,
}
impl Session {
    pub fn new(mode: Mode) -> Self {
        Self {
            mode,
            state: State::default(),
            closed: false,
            marked: false,
        }
    }
    pub fn state(&self) -> &State {
        &self.state
    }
    pub fn apply(
        &mut self,
        base: u64,
        cmd: Command,
        host: impl FnOnce(&Effect) -> bool,
    ) -> Result<(), &'static str> {
        if self.closed {
            return Err("会话已关闭");
        }
        let plan = self.state.plan(self.mode, base, cmd)?;
        if plan.effect != Effect::None && !host(&plan.effect) {
            self.closed = true;
            return Err("输入位置已变化");
        }
        self.marked |= matches!(plan.effect, Effect::Mark { .. });
        self.state = plan.state;
        Ok(())
    }
    pub fn finish(&mut self, host: impl FnOnce(&Effect) -> bool) -> bool {
        if self.closed {
            return false;
        }
        self.closed = true;
        !self.marked || host(&Effect::Commit)
    }
}
