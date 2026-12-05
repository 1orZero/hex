use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

const NUMERALS: [char; 11] = [
    '零', '一', '二', '三', '四', '五', '六', '七', '八', '九', '十',
];

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq)]
#[serde(rename_all = "lowercase")]
pub(super) enum Kind {
    Keep,
    T1,
    T2,
    T3,
    Date,
    Year,
}

impl Kind {
    fn effective(self, tier3: bool) -> Self {
        if !tier3 && self == Self::T3 {
            Self::Keep
        } else {
            self
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Span {
    pub(super) kind: Kind,
    start: usize,
    end: usize,
    raw: String,
    want: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Case {
    pub(super) id: String,
    pub(super) family_id: String,
    pub(super) source: String,
    pub(super) locale: String,
    pub(super) group: String,
    pub(super) probe_raw: String,
    pub(super) final_reference: String,
    pub(super) spans: Vec<Span>,
}

#[derive(Clone, Copy, Debug, Default, Serialize)]
pub(super) struct Count {
    pub(super) correct: usize,
    pub(super) total: usize,
}

impl Count {
    fn add(&mut self, correct: bool) {
        self.total += 1;
        self.correct += usize::from(correct);
    }

    pub(super) fn meets(self, percent: usize) -> bool {
        self.total > 0 && self.correct * 100 >= self.total * percent
    }
}

#[derive(Debug, Default, Serialize)]
pub(super) struct Metrics {
    pub(super) keep: Count,
    pub(super) non_numeric: Count,
    pub(super) pure_negative: Count,
    pub(super) format: Count,
    pub(super) tier1: Count,
    pub(super) recall: Count,
    pub(super) safety_failure_ids: Vec<String>,
    pub(super) format_failure_ids: Vec<String>,
}

fn formatting(c: char) -> bool {
    matches!(c, ' ' | '、')
}

fn ascii_core(raw: &str) -> Option<(&str, &str, &str)> {
    let start = raw.find(|c: char| c.is_ascii_digit())?;
    let size = raw[start..].bytes().take_while(u8::is_ascii_digit).count();
    let (before, core, after) = (
        &raw[..start],
        &raw[start..start + size],
        &raw[start + size..],
    );
    (before.chars().all(formatting) && after.chars().all(formatting))
        .then_some((before, core, after))
}

fn renderings(core: &str) -> Option<&'static [char]> {
    let n: usize = core.parse().ok()?;
    if n == 0 || core.starts_with('0') || n >= NUMERALS.len() {
        return None;
    }
    if n == 2 {
        Some(&['二', '兩'])
    } else {
        Some(&NUMERALS[n..n + 1])
    }
}

fn date_value(raw: &str) -> Option<usize> {
    let unit = |s: &str| {
        let mut chars = s.chars();
        let c = chars.next()?;
        if chars.next().is_some() {
            return None;
        }
        NUMERALS[1..10].iter().position(|&n| n == c).map(|i| i + 1)
    };
    match raw.split_once('十') {
        Some(("一", _)) => None,
        Some((tens, ones)) => {
            let tens = if tens.is_empty() { 1 } else { unit(tens)? };
            let ones = if ones.is_empty() { 0 } else { unit(ones)? };
            let value = tens * 10 + ones;
            (value <= 31).then_some(value)
        }
        None => unit(raw),
    }
}

fn year_value(raw: &str) -> Option<usize> {
    let digit = |c| match c {
        '〇' => Some(0),
        '兩' => Some(2),
        c => NUMERALS[..10].iter().position(|&n| n == c),
    };
    let mut total = 0;
    let mut pending = 0;
    let mut last_place = 10_000;
    for c in raw.chars() {
        if let Some(d) = digit(c) {
            pending = pending * 10 + d;
            if pending >= last_place {
                return None;
            }
            continue;
        }
        let place = match c {
            '十' => 10,
            '百' => 100,
            '千' => 1_000,
            _ => return None,
        };
        if place >= last_place || pending > 9 || (pending == 0 && place != 10) {
            return None;
        }
        total += pending.max(1) * place;
        pending = 0;
        last_place = place;
    }
    let value = total + pending;
    (value > 0 && value < 10_000).then_some(value)
}

impl Case {
    pub(super) fn validate(&self) -> Result<(), &'static str> {
        let chars: Vec<_> = self.probe_raw.chars().collect();
        let mut cursor = 0;
        let mut positions = vec![None; chars.len()];
        for span in &self.spans {
            if span.start < cursor || span.start >= span.end || span.end > chars.len() {
                return Err("invalid or overlapping span");
            }
            let actual: String = chars[span.start..span.end].iter().collect();
            if actual != span.raw {
                return Err("span raw does not match the input slice");
            }
            match span.kind {
                Kind::Keep => {
                    if !actual
                        .chars()
                        .any(|c| c.is_ascii_digit() || NUMERALS.contains(&c) || c == '兩')
                    {
                        return Err("keep span has no numeric text");
                    }
                    if span.want != span.raw {
                        return Err("keep span changes text");
                    }
                }
                Kind::Date | Kind::Year => {
                    let value = if span.kind == Kind::Year {
                        year_value(&span.raw)
                    } else {
                        date_value(&span.raw)
                    }
                    .ok_or("invalid Chinese date numeral")?;
                    if span.want != value.to_string() {
                        return Err("date reference changes the value or adds formatting");
                    }
                }
                _ => {
                    let (_, core, _) = ascii_core(&span.raw).ok_or("invalid numeric core")?;
                    let words = renderings(core).ok_or("numeric value outside the rule range")?;
                    if !words.iter().any(|word| span.want == word.to_string()) {
                        return Err("reference changes the value or adds formatting");
                    }
                }
            }
            positions[span.start..span.end].fill(Some(span.start));
            cursor = span.end;
        }
        for (i, ch) in chars.iter().enumerate() {
            if ch.is_ascii_digit()
                && (positions[i].is_none()
                    || (i > 0 && chars[i - 1].is_ascii_digit() && positions[i] != positions[i - 1]))
            {
                return Err("unannotated or split ASCII digit run");
            }
        }
        let keep = self.spans.iter().any(|span| span.kind == Kind::Keep);
        let change = self.spans.iter().any(|span| span.kind != Kind::Keep);
        if self.group
            != match (keep, change) {
                (true, true) => "mixed",
                (_, true) => "positive",
                (_, false) => "negative",
            }
        {
            return Err("group disagrees with the annotated positions");
        }
        if self.reference(true) != self.final_reference {
            return Err("annotated edits do not reproduce the reference");
        }
        Ok(())
    }

    pub(super) fn reference(&self, tier3: bool) -> String {
        let chars: Vec<_> = self.probe_raw.chars().collect();
        let mut result = String::new();
        let mut cursor = 0;
        for span in &self.spans {
            result.extend(chars[cursor..span.start].iter());
            if span.kind.effective(tier3) == Kind::Keep {
                result.push_str(&span.raw);
            } else {
                result.push_str(&span.want);
            }
            cursor = span.end;
        }
        result.extend(chars[cursor..].iter());
        result
    }
}

fn retained_format(original: &str, actual: &[char]) -> bool {
    let mut source = original.chars();
    actual
        .iter()
        .all(|want| formatting(*want) && source.by_ref().any(|found| found == *want))
}

fn local_value(span: &Span, actual: &[char], tier3: bool) -> bool {
    if span.raw.chars().eq(actual.iter().copied()) {
        return true;
    }
    match span.kind.effective(tier3) {
        Kind::Keep => return false,
        Kind::Date | Kind::Year => return span.want.chars().eq(actual.iter().copied()),
        _ => {}
    }
    let Some((before, core, after)) = ascii_core(&span.raw) else {
        return false;
    };
    let Some(words) = renderings(core) else {
        return false;
    };
    let Some(first) = actual.iter().position(|c| !formatting(*c)) else {
        return false;
    };
    words.contains(&actual[first])
        && retained_format(before, &actual[..first])
        && retained_format(after, &actual[first + 1..])
}

enum Alignment {
    Unique(Vec<bool>),
    Ambiguous,
}

fn align(case: &Case, actual: &str, tier3: bool) -> Option<Vec<bool>> {
    let raw: Vec<_> = case.probe_raw.chars().collect();
    let actual: Vec<_> = actual.chars().collect();
    let mut paths = BTreeMap::from([(0, Alignment::Unique(Vec::new()))]);
    let mut raw_cursor = 0;
    for span in &case.spans {
        let fixed = &raw[raw_cursor..span.start];
        let mut next = BTreeMap::new();
        for (offset, path) in paths {
            if !actual[offset..].starts_with(fixed) {
                continue;
            }
            let start = offset + fixed.len();
            let width = span.end - span.start;
            let width = if matches!(span.kind, Kind::Date | Kind::Year) {
                width.max(span.want.len())
            } else {
                width
            };
            let maximum = (start + width).min(actual.len());
            for end in start + 1..=maximum {
                let local = &actual[start..end];
                if !local_value(span, local, tier3) {
                    continue;
                }
                let expected = if span.kind.effective(tier3) == Kind::Keep {
                    &span.raw
                } else {
                    &span.want
                };
                next.entry(end)
                    .and_modify(|entry| *entry = Alignment::Ambiguous)
                    .or_insert_with(|| match &path {
                        Alignment::Unique(values) => {
                            let mut values = values.clone();
                            values.push(expected.chars().eq(local.iter().copied()));
                            Alignment::Unique(values)
                        }
                        Alignment::Ambiguous => Alignment::Ambiguous,
                    });
            }
        }
        paths = next;
        raw_cursor = span.end;
    }
    let offset = actual.len().checked_sub(raw.len() - raw_cursor)?;
    if actual[offset..] != raw[raw_cursor..] {
        return None;
    }
    match paths.remove(&offset)? {
        Alignment::Unique(values) => Some(values),
        Alignment::Ambiguous => None,
    }
}

impl Metrics {
    pub(super) fn observe(&mut self, case: &Case, actual: &str, tier3: bool) {
        let alignment = align(case, actual, tier3);
        let valid = alignment.is_some();
        self.non_numeric.add(valid);
        if case.group == "negative" {
            self.pure_negative.add(actual == case.probe_raw);
        }
        if !valid {
            self.safety_failure_ids.push(case.id.clone());
        }
        if alignment
            .as_ref()
            .is_none_or(|spans| spans.contains(&false))
        {
            self.format_failure_ids.push(case.id.clone());
        }
        for (index, span) in case.spans.iter().enumerate() {
            let right = alignment.as_ref().is_some_and(|spans| spans[index]);
            self.format.add(right);
            match span.kind.effective(tier3) {
                Kind::Keep => self.keep.add(right),
                Kind::T1 => {
                    self.tier1.add(right);
                    self.recall.add(right);
                }
                _ => self.recall.add(right),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn observe(actual: &str, tier3: bool) -> Metrics {
        let case: Case = serde_json::from_str(
            r#"{"id":"qa-score-repeats","family_id":"qa-score-repeats","source":"synthetic","locale":"zh-TW","group":"mixed","probe_raw":"🧪v2，請留 一 2 個，另記2","final_reference":"🧪v2，請留 一兩個，另記2","spans":[{"kind":"keep","start":1,"end":3,"raw":"v2","want":"v2"},{"kind":"t3","start":8,"end":11,"raw":" 2 ","want":"兩"},{"kind":"keep","start":15,"end":16,"raw":"2","want":"2"}]}"#,
        )
        .unwrap();
        case.validate().unwrap();
        let mut metrics = Metrics::default();
        metrics.observe(&case, actual, tier3);
        metrics
    }

    #[test]
    fn numerals_smoke_score_guards_position_and_fixed_text() {
        for invalid in [
            "🧪v2，請留 一 2 個，另記兩",
            "🧪v2，請留 二兩個，另記2",
            "🧪v2，請留一兩個，另記2",
            "🧪v二，請留 一兩個，另記2",
        ] {
            assert_eq!(observe(invalid, true).non_numeric.correct, 0, "{invalid}");
        }
        let wrong_two = observe("🧪v2，請留 一二個，另記2", true);
        assert_eq!(wrong_two.non_numeric.correct, 1);
        assert_eq!(wrong_two.keep.correct, 2);
        assert_eq!(wrong_two.recall.correct, 0);
        let right_two = observe("🧪v2，請留 一兩個，另記2", true);
        assert_eq!(right_two.format.correct, 3);
        let disabled = observe("🧪v2，請留 一 2 個，另記2", false);
        assert_eq!(disabled.keep.correct, 3);
        assert_eq!(disabled.recall.total, 0);
        assert_eq!(
            observe("🧪v2，請留 一兩個，另記2", false)
                .non_numeric
                .correct,
            0
        );

        let ambiguous: Case = serde_json::from_str(
            r#"{"id":"qa-score-ambiguous","family_id":"qa-score-ambiguous","source":"synthetic","locale":"zh-TW","group":"positive","probe_raw":"2  3個","final_reference":"兩三個","spans":[{"kind":"t1","start":0,"end":2,"raw":"2 ","want":"兩"},{"kind":"t1","start":2,"end":4,"raw":" 3","want":"三"}]}"#,
        )
        .unwrap();
        ambiguous.validate().unwrap();
        assert!(align(&ambiguous, "兩 三個", true).is_none());
        assert_eq!(align(&ambiguous, "兩三個", true), Some(vec![true, true]));

        let date: Case = serde_json::from_str(
            r#"{"id":"qa-score-date","family_id":"qa-score-date","source":"synthetic","locale":"zh-TW","group":"mixed","probe_raw":"週一，十月二十日","final_reference":"週一，10月20日","spans":[{"kind":"keep","start":1,"end":2,"raw":"一","want":"一"},{"kind":"date","start":3,"end":4,"raw":"十","want":"10"},{"kind":"date","start":5,"end":7,"raw":"二十","want":"20"}]}"#,
        )
        .unwrap();
        date.validate().unwrap();
        assert_eq!(
            align(&date, "週一，10月20日", false),
            Some(vec![true, true, true])
        );
        assert_eq!(
            align(&date, "週一，十月二十日", true),
            Some(vec![true, false, false])
        );
        for invalid in ["週一，10月21日", "週1，10月20日", "週一，10月20號"] {
            assert!(align(&date, invalid, true).is_none(), "{invalid}");
        }
    }
}
