mod score;

use super::{EMPTY, Harness, host, transform};
use crate::personal_commands::{Capabilities, HostState};
use score::{Case, Kind, Metrics};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeSet, HashSet};
use std::env;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::time::Instant;

const ID: &str = "zh-tw-numerals";
const RULE: &str = include_str!("../../../../fork/transforms/zh-tw-numerals.ts");
const DEV: &str = include_str!("../../../../tests/fixtures/numerals-qa/dev.json");
const HOLDOUT: &str = include_str!("../../../../tests/fixtures/numerals-qa/holdout.json");
const CASES: usize = 215;
const ROUNDS: usize = 7;
const THRESHOLDS: Thresholds = Thresholds {
    keep_percent: 100,
    non_numeric_percent: 100,
    tier1_percent: 95,
    overall_percent: 70,
    p99_limit_ns: 2_000_000,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    schema_version: u32,
    split: String,
    cases: Vec<Case>,
}

fn fixture(raw: &str, split: &str) -> Fixture {
    let fixture: Fixture = serde_json::from_str(raw).expect("invalid numerals fixture");
    assert_eq!(fixture.schema_version, 1);
    assert_eq!(fixture.split, split);
    assert_eq!(fixture.cases.len(), CASES);
    let mut ids = HashSet::new();
    let mut inputs = HashSet::new();
    let mut groups = [0; 3];
    let mut kinds = [0; 6];
    for case in &fixture.cases {
        assert_eq!(case.source, "synthetic", "{}", case.id);
        assert_eq!(case.locale, "zh-TW", "{}", case.id);
        assert!(case.family_id.starts_with("qa-"), "{}", case.id);
        assert!(case.id.starts_with(&format!("qa-{split}-")), "{}", case.id);
        assert!(ids.insert(&case.id), "duplicate ID: {}", case.id);
        assert!(
            inputs.insert(&case.probe_raw),
            "duplicate input: {}",
            case.id
        );
        case.validate()
            .unwrap_or_else(|err| panic!("{}: {err}", case.id));
        groups[match case.group.as_str() {
            "positive" => 0,
            "negative" => 1,
            "mixed" => 2,
            _ => unreachable!("validated group"),
        }] += 1;
        for span in &case.spans {
            kinds[match span.kind {
                Kind::Keep => 0,
                Kind::T1 => 1,
                Kind::T2 => 2,
                Kind::T3 => 3,
                Kind::Date => 4,
                Kind::Year => 5,
            }] += 1;
        }
    }
    assert_eq!(groups, [85, 99, 31]);
    assert!(kinds.into_iter().all(|n| n != 0));
    fixture
}

fn candidate(tier3: bool) -> Harness {
    let mut harness = host(EMPTY, &[]);
    fs::write(harness.worker.workspace.join("zh-tw-numerals.ts"), RULE).unwrap();
    harness.write(&format!(
        r#"
import {{ defineHexConfig }} from "@hex/commands"
import {{ createNumeralTransform }} from "./zh-tw-numerals.ts"
export default defineHexConfig({{
    transformations: {{ "{ID}": createNumeralTransform({{ tier3: {tier3} }}) }}
}})
"#
    ));
    let status = &harness.worker.status;
    assert_eq!(status.host_state, HostState::Active);
    assert!(status.last_reload_error.is_none(), "{}", harness.error());
    assert!(status.permissions.is_none());
    assert_eq!(
        status
            .transformations
            .iter()
            .map(|item| item.id.as_str())
            .collect::<Vec<_>>(),
        [ID]
    );
    let script = &harness
        .worker
        .loaded
        .as_ref()
        .expect("active config")
        .script;
    assert_eq!(harness.worker.allowed(script), Capabilities::NONE);
    harness
}

#[test]
fn numerals_smoke_fixture_schema_and_split_isolation() {
    let dev = fixture(DEV, "dev");
    let holdout = fixture(HOLDOUT, "holdout");
    let families: HashSet<_> = dev.cases.iter().map(|case| &case.family_id).collect();
    let ids: HashSet<_> = dev.cases.iter().map(|case| &case.id).collect();
    let inputs: HashSet<_> = dev.cases.iter().map(|case| &case.probe_raw).collect();
    for case in &holdout.cases {
        assert!(!families.contains(&case.family_id), "{}", case.family_id);
        assert!(!ids.contains(&case.id), "{}", case.id);
        assert!(
            !inputs.contains(&case.probe_raw),
            "duplicate input: {}",
            case.id
        );
    }
}

#[test]
fn numerals_smoke_regressions_and_idempotence() {
    let enabled = candidate(true);
    let disabled = candidate(false);
    for (input, on, off) in [
        ("第2次花了2個月", "第二次花了兩個月", "第二次花了2個月"),
        ("3心2意", "三心二意", "三心二意"),
        ("一舉2得", "一舉兩得", "一舉兩得"),
        ("1五1十之8九", "一五一十之八九", "一五一十之八九"),
        ("1五一10之8九", "一五一十之八九", "一五一十之八九"),
        ("萬1舉2得", "萬一舉兩得", "萬一舉兩得"),
        ("一五1十2遍", "一五一十兩遍", "一五一十2遍"),
        ("2、3個", "兩三個", "兩三個"),
        ("3 5天", "三五天", "三五天"),
        ("第2個月", "第二個月", "第二個月"),
        ("星期2", "星期二", "星期二"),
        (
            "十二月三號（星期一）",
            "12月3號（星期一）",
            "12月3號（星期一）",
        ),
        (
            "西元2026年十二月三日",
            "西元2026年12月3日",
            "西元2026年12月3日",
        ),
        ("二〇二六年十月十日", "2026年10月10日", "2026年10月10日"),
        ("2次", "兩次", "2次"),
        ("跑了3次 build", "跑了三次 build", "跑了3次 build"),
        ("看 1 下", "看一下", "看一下"),
        ("第 2 次", "第二次", "第二次"),
        ("2 個 PR", "兩個 PR", "2 個 PR"),
        ("v2，2 個 PR", "v2，兩個 PR", "v2，2 個 PR"),
        ("有1點，1點點", "有一點，一點點", "有一點，一點點"),
        (
            "  🧪\n先\t2個，　2個  ",
            "  🧪\n先\t兩個，　兩個  ",
            "  🧪\n先\t2個，　2個  ",
        ),
    ] {
        for (harness, expected) in [(&enabled, on), (&disabled, off)] {
            let result = transform(harness, &[ID], input);
            assert_eq!(result, expected, "{input:?}");
            assert_eq!(transform(harness, &[ID], &result), result);
        }
    }
    for input in [
        "v2.4.1",
        "HTTP2",
        "item1",
        "#2個",
        "3.5 秒",
        "1,200",
        "2~3天",
        "2～3天",
        "2 – 3天",
        "2 — 3天",
        "2 至 3天",
        "10月5號",
        "上午 1 點 30 分",
        "3點半",
        "上午1點",
        "1點",
        "NT$ 2",
        "350 元",
        "0912-345-678",
        "API2個",
        "23個",
        "1、2、3個",
        "1，2，3個",
        "星期一月三號",
        "三號選手",
        "二〇二六年",
        "第11",
        "週7",
        "週7天",
        "11個月",
        "第2、3個",
        "2、4個",
        "v2個",
        "0.1下",
        "2 GB",
        "HTTP 2次",
        "__QA_1下__",
    ] {
        for harness in [&enabled, &disabled] {
            assert_eq!(transform(harness, &[ID], input), input);
        }
    }
}

#[derive(Serialize)]
struct Thresholds {
    keep_percent: usize,
    non_numeric_percent: usize,
    tier1_percent: usize,
    overall_percent: usize,
    p99_limit_ns: u128,
}

#[derive(Serialize)]
struct Comparison {
    b0: Metrics,
    b1: Metrics,
    format_gain: i64,
    passed: bool,
}

impl Comparison {
    fn new(b0: Metrics, b1: Metrics) -> Self {
        let format_gain = b1.format.correct as i64 - b0.format.correct as i64;
        let passed = [&b0, &b1].into_iter().all(|metrics| {
            metrics.keep.meets(THRESHOLDS.keep_percent)
                && metrics.non_numeric.meets(THRESHOLDS.non_numeric_percent)
                && metrics.pure_negative.meets(100)
        }) && b1.tier1.meets(THRESHOLDS.tier1_percent)
            && b1.recall.meets(THRESHOLDS.overall_percent)
            && format_gain > 0;
        Self {
            b0,
            b1,
            format_gain,
            passed,
        }
    }
}

#[derive(Serialize)]
struct Observation<'a> {
    id: &'a str,
    input: &'a str,
    expected: &'a str,
    expected_tier3_off: String,
    b0: &'a str,
    b1: &'a str,
    b1_tier3_off: String,
}

#[derive(Serialize)]
struct Timing {
    samples: usize,
    p99_ns: u128,
}

fn latency(samples: &mut [u128]) -> Timing {
    assert_eq!(samples.len(), CASES * ROUNDS);
    samples.sort_unstable();
    Timing {
        samples: samples.len(),
        p99_ns: samples[(samples.len() * 99).div_ceil(100) - 1],
    }
}

fn sha256(text: &str) -> String {
    Sha256::digest(text)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

#[derive(Serialize)]
struct Report<'a> {
    schema_version: u32,
    split: &'a str,
    commit: String,
    fixture_sha256: String,
    rule_sha256: String,
    environment: String,
    cases: usize,
    thresholds: Thresholds,
    timing_b0: Timing,
    timing_b1: Timing,
    default: Comparison,
    tier3_off: Comparison,
    identity_failure_ids: BTreeSet<&'a str>,
    drift_failure_ids: BTreeSet<&'a str>,
    idempotence_failure_ids: BTreeSet<&'a str>,
    passed: bool,
    observations: Vec<Observation<'a>>,
}

#[test]
#[ignore = "run through scripts/numerals-eval.sh"]
fn evaluate() {
    let split = env::var("HEX_NUMERALS_QA_SPLIT").expect("missing split");
    let corpus = match split.as_str() {
        "dev" => DEV,
        "holdout" => HOLDOUT,
        _ => panic!("invalid split"),
    };
    let fixture = fixture(corpus, &split);
    let baseline = host(EMPTY, &[]);
    let enabled = candidate(true);
    let disabled = candidate(false);
    let arms = [(&baseline, &[][..]), (&enabled, &[ID][..])];
    let mut samples = [Vec::new(), Vec::new()];
    let mut outputs = [vec![String::new(); CASES], vec![String::new(); CASES]];
    let mut drift_failure_ids = BTreeSet::new();
    for round in 0..=ROUNDS {
        for (index, case) in fixture.cases.iter().enumerate() {
            let first = (index + round) % 2;
            for arm in [first, 1 - first] {
                let (host, ids) = arms[arm];
                if round == 0 {
                    transform(host, ids, &case.probe_raw);
                    continue;
                }
                let start = Instant::now();
                let actual = transform(host, ids, &case.probe_raw);
                let elapsed = start.elapsed().as_nanos();
                samples[arm].push(elapsed);
                if round == 1 {
                    outputs[arm][index] = actual;
                } else if outputs[arm][index] != actual {
                    drift_failure_ids.insert(case.id.as_str());
                }
            }
        }
    }
    let [mut b0, mut b1, mut off_b0, mut off_b1] = std::array::from_fn(|_| Metrics::default());
    let mut observations = Vec::with_capacity(CASES);
    let mut identity_failure_ids = BTreeSet::new();
    let mut idempotence_failure_ids = BTreeSet::new();
    for (index, case) in fixture.cases.iter().enumerate() {
        let raw = &case.probe_raw;
        let base = &outputs[0][index];
        let result = &outputs[1][index];
        let off = transform(&disabled, &[ID], raw);
        if base != raw {
            identity_failure_ids.insert(case.id.as_str());
        }
        if transform(&enabled, &[ID], result) != *result || transform(&disabled, &[ID], &off) != off
        {
            idempotence_failure_ids.insert(case.id.as_str());
        }
        b0.observe(case, base, true);
        b1.observe(case, result, true);
        off_b0.observe(case, base, false);
        off_b1.observe(case, &off, false);
        observations.push(Observation {
            id: &case.id,
            input: raw,
            expected: &case.final_reference,
            expected_tier3_off: case.reference(false),
            b0: base,
            b1: result,
            b1_tier3_off: off,
        });
    }
    let default = Comparison::new(b0, b1);
    let tier3_off = Comparison::new(off_b0, off_b1);
    let [b0_samples, b1_samples] = &mut samples;
    let timing_b0 = latency(b0_samples);
    let timing_b1 = latency(b1_samples);
    let passed = default.passed
        && tier3_off.passed
        && timing_b1.p99_ns < THRESHOLDS.p99_limit_ns
        && drift_failure_ids.is_empty()
        && identity_failure_ids.is_empty()
        && idempotence_failure_ids.is_empty();
    let report = Report {
        schema_version: 1,
        split: &split,
        commit: env::var("HEX_NUMERALS_QA_COMMIT").expect("missing commit"),
        fixture_sha256: sha256(corpus),
        rule_sha256: sha256(RULE),
        environment: env::var("HEX_NUMERALS_QA_ENV").expect("missing evaluation environment"),
        cases: CASES,
        thresholds: THRESHOLDS,
        timing_b0,
        timing_b1,
        default,
        tier3_off,
        identity_failure_ids,
        drift_failure_ids,
        idempotence_failure_ids,
        passed,
        observations,
    };
    let path = env::var("HEX_NUMERALS_QA_OUT").expect("missing output path");
    let mut output = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .unwrap();
    serde_json::to_writer_pretty(&mut output, &report).unwrap();
    writeln!(output).unwrap();
    output.sync_all().unwrap();
    assert!(
        report.passed,
        "numerals {split} failed acceptance; see {path}"
    );
}
