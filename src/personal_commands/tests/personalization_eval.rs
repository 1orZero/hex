use super::*;
use sha2::{Digest, Sha256};
use std::io::{BufWriter, Write};
use std::os::unix::fs::OpenOptionsExt;

mod numerals;

const ID: &str = "qa-canonical-name";
const TEMPLATE: &str = include_str!("../../../tests/fixtures/personalization-qa/candidate.ts");
const LEXICON: &str = include_str!("../../../tests/fixtures/personalization-qa/lexicon.json");
const DEV: &str = include_str!("../../../tests/fixtures/personalization-qa/dev.json");
const EMPTY: &str = "export default { transformations: {} }";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Job {
    split: String,
    arm: String,
    input: PathBuf,
    output: PathBuf,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Replay {
    snapshot: PathBuf,
    snapshot_sha256: String,
    config: PathBuf,
    config_sha256: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Raw {
    id: String,
    raw_pred: String,
}

#[derive(Serialize)]
struct Observation<'a> {
    id: &'a str,
    arm: &'a str,
    round: usize,
    input_sha256: &'a str,
    elapsed_ns: u128,
    raw_pred: &'a str,
    final_pred: &'a str,
    permissions_none: bool,
}

fn host(config: &str, ids: &[&str]) -> Harness {
    let mut harness = Harness::new(config);
    harness.worker.trust_file = None;
    assert_eq!(harness.worker.status.host_state, HostState::Active);
    assert!(harness.worker.status.last_reload_error.is_none());
    assert_eq!(
        harness
            .worker
            .status
            .transformations
            .iter()
            .map(|item| item.id.as_str())
            .collect::<Vec<_>>(),
        ids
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

fn transform(harness: &Harness, ids: &[&str], text: &str) -> String {
    harness
        .transform_with(crate::dictation::processor::Source::Dictation, ids, text)
        .expect("QA transform failed")
}

#[test]
fn personalization_eval_smoke_identity_and_candidate_boundaries() {
    #[derive(Deserialize)]
    struct Dev {
        cases: Vec<Probe>,
    }

    #[derive(Deserialize)]
    struct Probe {
        id: String,
        probe_raw: String,
        final_reference: String,
    }

    let baseline = host(EMPTY, &[]);
    let candidate = host(&TEMPLATE.replace("__QA_LEXICON__", LEXICON), &[ID]);
    let dev: Dev = serde_json::from_str(DEV).unwrap();
    for probe in dev.cases {
        assert_eq!(
            transform(&baseline, &[], &probe.probe_raw),
            probe.probe_raw,
            "{}",
            probe.id
        );
        assert_eq!(
            transform(&candidate, &[ID], &probe.probe_raw),
            probe.final_reference,
            "{}",
            probe.id
        );
    }
    let input = "套件名稱　nuv loom；模組代號vem  kite。套件名稱  NUV LOOM，模組代號芽專";
    assert_eq!(
        transform(&candidate, &[ID], input),
        "套件名稱　nuv loom；模組代號vem  kite。套件名稱  NuvLoom，模組代號芽磚"
    );
}

#[test]
fn personalization_eval_smoke_denies_host_io() {
    let config = r#"import { execFile } from "node:child_process"
export default { transformations: {
  external: { name: "External", transform: () => fetch("http://192.0.2.1:9/") },
  loopback: { name: "Loopback", transform: () => fetch("http://127.0.0.1:9/") },
  program: { name: "Program", transform: () => new Promise((resolve, reject) => {
    execFile("/qa-personalization-must-not-exist", [], (error) => {
      if (error) reject(error)
      else resolve("unexpected program result")
    })
  }) },
} }"#;
    let harness = host(config, &["external", "loopback", "program"]);
    for (id, action) in [
        ("external", "has not allowed this config"),
        ("loopback", "has not allowed this config"),
        ("program", "has not allowed this config to run programs"),
    ] {
        let error = harness
            .transform_with(crate::dictation::processor::Source::Dictation, &[id], "qa")
            .unwrap_err();
        assert!(
            error.contains(action),
            "{id} did not reach the trust gate: {error}"
        );
    }
}

#[test]
#[ignore = "manual offline evaluation driven by scripts/personalization-eval.py"]
fn replay_batch() {
    let path = std::env::var_os("HEX_PERSONALIZATION_QA_JOB").expect("missing QA job");
    let path = PathBuf::from(path);
    let home = std::env::var_os("HOME").expect("missing isolated home");
    std::env::set_current_dir(home).expect("invalid isolated home");
    let job: Job = serde_json::from_slice(&fs::read(path).expect("cannot read QA job")).unwrap();
    assert!(matches!(job.split.as_str(), "dev" | "holdout"));
    assert_eq!(job.arm, "B");
    let replay: Replay = serde_json::from_slice(&fs::read(job.input).unwrap()).unwrap();
    let digest = |bytes: &[u8]| -> String {
        Sha256::digest(bytes)
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect()
    };
    let raw = fs::read(replay.snapshot).expect("cannot read QA snapshot");
    assert_eq!(digest(&raw), replay.snapshot_sha256);
    let config = fs::read_to_string(replay.config).expect("cannot read QA config");
    assert_eq!(digest(config.as_bytes()), replay.config_sha256);
    let raw = std::str::from_utf8(&raw)
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str::<Raw>(line).unwrap())
        .collect::<Vec<_>>();
    assert_eq!(raw.len(), 28);
    assert!(raw.windows(2).all(|pair| pair[0].id < pair[1].id));
    assert!(
        raw.iter()
            .all(|row| row.id.starts_with(&format!("qa-{}-", job.split)))
    );
    let baseline = host(EMPTY, &[]);
    let candidate = host(&config, &[ID]);
    assert!(candidate.worker.status.permissions.is_none());
    let mut output = BufWriter::new(
        fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(job.output)
            .unwrap(),
    );
    for round in 0..=7 {
        for (i, row) in raw.iter().enumerate() {
            let arms = [("B0", &baseline, &[][..]), ("B1", &candidate, &[ID][..])];
            for (arm, harness, ids) in if (round + i).is_multiple_of(2) {
                arms
            } else {
                [arms[1], arms[0]]
            } {
                let start = Instant::now();
                let text = transform(harness, ids, &row.raw_pred);
                let elapsed_ns = start.elapsed().as_nanos();
                if arm == "B0" {
                    assert_eq!(text, row.raw_pred, "B0 must preserve the input bytes");
                } else {
                    assert!(!text.trim().is_empty(), "B1 returned empty text");
                }
                if round != 0 {
                    serde_json::to_writer(
                        &mut output,
                        &Observation {
                            id: &row.id,
                            arm,
                            round,
                            input_sha256: &replay.snapshot_sha256,
                            elapsed_ns,
                            raw_pred: &row.raw_pred,
                            final_pred: &text,
                            permissions_none: true,
                        },
                    )
                    .unwrap();
                    writeln!(&mut output).unwrap();
                }
            }
        }
    }
    output.flush().unwrap();
}
