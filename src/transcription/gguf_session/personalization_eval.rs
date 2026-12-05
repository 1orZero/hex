use super::*;
use crate::dictation::vocabulary::{self, VocabularyBoost, VocabularyEntry};
use crate::transcription::artifacts::WHISPER_ARTIFACT;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs;
use std::io::{BufWriter, Cursor, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::PathBuf;
use transcribe_cpp::{Backend, DeviceType, Feature, Model, ModelOptions, RunOptions};

const TERMS: [&str; 4] = ["霧杉", "芽磚", "NuvLoom", "VemKite"];
const THREADS: i32 = 4;
const LANGUAGE: &str = "zh";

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
struct Decode {
    model: PathBuf,
    model_sha256: String,
    audio: Vec<Audio>,
    terms: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Audio {
    id: String,
    path: PathBuf,
    sha256: String,
}

#[derive(Serialize)]
struct Observation<'a> {
    id: &'a str,
    arm: &'a str,
    round: u8,
    input_sha256: &'a str,
    model_sha256: &'a str,
    backend: &'a str,
    language: &'a str,
    threads: i32,
    prompt: Option<&'a str>,
    stream_prompt: Option<&'a str>,
    elapsed_ns: u128,
    raw_pred: &'a str,
    final_pred: &'a str,
}

fn apply_terms(terms: &[String]) {
    let entries = terms
        .iter()
        .map(|term| VocabularyEntry {
            term: term.clone(),
            sounds_like: Vec::new(),
        })
        .collect::<Vec<_>>();
    vocabulary::apply(&entries, VocabularyBoost::Normal);
}

#[test]
fn personalization_eval_smoke_whisper_prompt_source() {
    let budget = vocabulary::prompt_chars("whisper").unwrap();
    apply_terms(&[]);
    assert_eq!(vocabulary::transcription_prompt(budget), None);
    apply_terms(&TERMS.map(str::to_owned));
    assert_eq!(
        vocabulary::transcription_prompt(budget),
        Some(TERMS.join(", "))
    );
    apply_terms(&[]);
}

fn samples(audio: &Audio) -> Vec<f32> {
    let bytes = fs::read(&audio.path).expect("cannot read QA WAV");
    let digest: String = Sha256::digest(&bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    assert_eq!(digest, audio.sha256);
    let mut wav = hound::WavReader::new(Cursor::new(bytes)).expect("invalid PCM");
    let spec = wav.spec();
    assert_eq!(
        (
            spec.channels,
            spec.sample_rate,
            spec.bits_per_sample,
            spec.sample_format
        ),
        (1, 16_000, 16, hound::SampleFormat::Int)
    );
    let pcm = wav
        .samples::<i16>()
        .map(|value| f32::from(value.unwrap()) / 32768.0)
        .collect::<Vec<_>>();
    assert!(pcm.iter().any(|&value| value != 0.0));
    pcm
}

#[test]
#[ignore = "manual offline evaluation driven by scripts/personalization-eval.py"]
fn decode_batch() {
    let path = std::env::var_os("HEX_PERSONALIZATION_QA_JOB").expect("missing QA job");
    let home = std::env::var_os("HOME").expect("missing isolated home");
    std::env::set_current_dir(home).expect("invalid isolated home");
    let job: Job = serde_json::from_slice(&fs::read(path).expect("cannot read QA job")).unwrap();
    assert!(matches!(job.split.as_str(), "dev" | "holdout"));
    let decode: Decode = serde_json::from_slice(&fs::read(job.input).unwrap()).unwrap();
    assert_eq!(decode.model_sha256, WHISPER_ARTIFACT.sha256);
    assert_eq!(
        crate::transcription::models::sha256_hex(&decode.model, None)
            .expect("cannot hash QA model"),
        decode.model_sha256
    );
    let prompt = match job.arm.as_str() {
        "A0" => {
            assert!(decode.terms.is_empty());
            None
        }
        "A1" => {
            assert_eq!(decode.terms, TERMS);
            Some(TERMS.join(", "))
        }
        _ => panic!("unexpected QA arm"),
    };
    let model = Model::load_with(
        &decode.model,
        &ModelOptions {
            backend: Backend::Metal,
            ..ModelOptions::default()
        },
    )
    .expect("QA Whisper model did not load on Metal");
    assert_eq!(model.arch(), WHISPER_ARTIFACT.architecture);
    assert_eq!(model.variant(), WHISPER_ARTIFACT.variant);
    assert!(model.supports(Feature::ContextPrompt));
    let device = model.device().unwrap();
    assert_eq!(device.kind, "metal");
    assert!(matches!(
        device.device_type,
        DeviceType::Gpu | DeviceType::Igpu
    ));
    let mut session = OfflineGgufSession::new(model).unwrap();
    session.set_threads_for_test(THREADS).unwrap();
    apply_terms(&decode.terms);
    let options = RunOptions {
        language: Some(LANGUAGE.to_owned()),
        ..RunOptions::default()
    };
    let applied = session.with_vocabulary(&options, false);
    assert_eq!(applied.prompt, prompt);
    assert_eq!(
        *applied,
        RunOptions {
            prompt: prompt.clone(),
            ..options.clone()
        }
    );
    let language = applied.language.as_deref().unwrap();
    let stream = session.with_vocabulary(&options, true);
    assert_eq!(*stream, options);

    assert_eq!(decode.audio.len(), 28);
    assert!(decode.audio.windows(2).all(|pair| pair[0].id < pair[1].id));
    assert!(
        decode
            .audio
            .iter()
            .all(|clip| clip.id.starts_with(&format!("qa-{}-", job.split)))
    );
    let inputs = decode
        .audio
        .iter()
        .map(|clip| (clip, samples(clip)))
        .collect::<Vec<_>>();
    let mut output = BufWriter::new(
        fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(job.output)
            .unwrap(),
    );
    for round in 0..=7 {
        for (clip, pcm) in &inputs {
            let started = Instant::now();
            let decoded = session.run(pcm, &options).expect("QA Whisper run failed");
            let elapsed_ns = started.elapsed().as_nanos();
            if round != 0 {
                serde_json::to_writer(
                    &mut output,
                    &Observation {
                        id: &clip.id,
                        arm: &job.arm,
                        round,
                        input_sha256: &clip.sha256,
                        model_sha256: &decode.model_sha256,
                        backend: "Metal",
                        language,
                        threads: session.options.n_threads,
                        prompt: prompt.as_deref(),
                        stream_prompt: stream.prompt.as_deref(),
                        elapsed_ns,
                        raw_pred: &decoded.text,
                        final_pred: &decoded.text,
                    },
                )
                .unwrap();
                writeln!(&mut output).unwrap();
            }
        }
    }
    output.flush().unwrap();
}
