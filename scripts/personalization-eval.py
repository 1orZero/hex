#!/usr/bin/env python3
"""Run the synthetic macOS dictation evaluation, with no app or personal inputs."""

from __future__ import annotations

import argparse
from collections import Counter
import errno
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import unicodedata
import wave


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests/fixtures/personalization-qa"
VOICES = {"dev": "Meijia (Chinese (Taiwan))", "holdout": "Flo (Chinese (Taiwan))"}
GROUPS = ("zh-tw", "mixed", "name", "distractor", "number", "negation", "identifier")
PROTECTED = ("number", "negation", "identifier")
MODEL_SHA = "d5e65f2b0828802ae2c231673d31982cebe3a778c95d9494a9f3efee6bd17448"
CORPUS_SHA = {
    "dev": "bfcde6f16593158dcf7be20906f94cff9d8707afe19142ac2edf8d0386f31ff3",
    "holdout": "48c6fb4ac1878117c363cdfb0d477180121ccc43fbf1b9f6214f66432f2b7984",
    "lexicon": "7ba8c690b91839f0b6181deabbc631c88b612fa71cc108d6308f3bc3ce73e026",
}
ROUNDS = 7
THRESHOLDS = {"probe_hits": 7, "probe_gain": 1, "p95_ns": 25_000_000, "p95_delta_ns": 20_000_000}
DRIVERS = {
    "ASR": "transcription::gguf_session::personalization_eval::decode_batch",
    "B": "personal_commands::tests::personalization_eval::replay_batch",
}
SOURCES = (
    "scripts/personalization-eval.py",
    "scripts/test-personalization-eval.py",
    "scripts/check",
    ".config/nextest.toml",
    "Cargo.toml",
    "Cargo.lock",
    "src/personal_commands.rs",
    "src/personal_commands/tests/personalization_eval.rs",
    "src/dictation/vocabulary.rs",
    "src/transcription/gguf_session.rs",
    "src/transcription/gguf_session/personalization_eval.rs",
)


class Invalid(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise Invalid(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def json_bytes(data):
    return (json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False) + "\n").encode()


def emit(path, data, *, read_only=False):
    with path.open("xb") as stream:
        stream.write(data)
    if read_only:
        path.chmod(0o400)


def fixture(root, relative):
    path = root / relative
    require(path.resolve(strict=True) == path and path.is_file() and root in path.parents,
            "fixture path escapes the corpus or is not a regular file")
    return path


def output_path(path):
    path = path.absolute()
    if Path("/var") in path.parents or Path("/tmp") in path.parents:
        path = Path("/private") / path.relative_to("/")
    parent = path.parent.resolve(strict=True)
    require(parent == path.parent and not path.is_symlink() and ROOT != path and ROOT not in path.parents,
            "output must be outside the checkout and not a symlink")
    require(parent.stat().st_dev in {ROOT.stat().st_dev, Path(tempfile.gettempdir()).stat().st_dev},
            "output must be on a local working volume")
    return path


def output_dir(path):
    path = output_path(path)
    if path.exists():
        require(path.is_dir() and not any(path.iterdir()), "output directory must be empty")
        path.chmod(0o700)
    else:
        path.mkdir(mode=0o700)
    return path


def read_records(path, digest=None):
    data = path.read_bytes()
    if digest is not None:
        require(sha(data) == digest, "JSONL digest mismatch")
    return [json.loads(line) for line in data.splitlines()]


def write_records(path, rows, *, read_only=False):
    data = "".join(json.dumps(row, ensure_ascii=False, allow_nan=False) + "\n" for row in rows).encode()
    emit(path, data, read_only=read_only)
    return sha(data)


def lexicon(root=FIXTURES):
    data = fixture(root, "lexicon.json").read_bytes()
    require(sha(data) == CORPUS_SHA["lexicon"], "lexicon digest mismatch")
    data = json.loads(data)
    require(data == [
        {"term": "霧杉", "alias": "霧衫"},
        {"term": "芽磚", "alias": "芽專"},
        {"term": "NuvLoom", "alias": "nuv loom"},
        {"term": "VemKite", "alias": "vem kite"},
    ], "lexicon differs from the fixed ordered list")
    return data


def candidate():
    template = fixture(FIXTURES, "candidate.ts").read_text(encoding="utf-8")
    require(template.count("__QA_LEXICON__") == 1, "candidate needs exactly one lexicon marker")
    return template.replace("__QA_LEXICON__", json.dumps(lexicon(), ensure_ascii=False))


def count_literal(text, term, kind=None):
    pattern = re.escape(term)
    if kind == "number":
        pattern = r"(?<![0-9+\-])(?<![0-9]\.)" + pattern + r"(?![0-9]|\.[0-9])"
    elif term.isascii():
        pattern = rf"(?<![A-Za-z0-9_]){pattern}(?![A-Za-z0-9_])"
    return len(re.findall(pattern, text))


def pcm_digest(path):
    data = path.read_bytes()
    with wave.open(io.BytesIO(data), "rb") as wav:
        require((wav.getnchannels(), wav.getframerate(), wav.getsampwidth(), wav.getcomptype())
                == (1, 16000, 2, "NONE"), "expected 16 kHz mono 16-bit PCM")
        frames = wav.readframes(wav.getnframes())
        require(len(frames) == wav.getnframes() * 2 and any(frames),
                "WAV is truncated, empty, or silent")
    return sha(data)


def load_split(split, root=FIXTURES, sealed=True):
    manifest = fixture(root, f"{split}.json").read_bytes()
    if sealed:
        require(CORPUS_SHA.get(split) == sha(manifest), f"{split} manifest digest mismatch")
    document = json.loads(manifest)
    require(set(document) == {"schema_version", "split", "voice", "rate_wpm", "os_build",
                              "voice_version", "cases"}, "unexpected split schema")
    require((document["schema_version"], document["split"], document["voice"], document["rate_wpm"])
            == (1, split, VOICES[split], 170), f"wrong {split} corpus metadata")
    require(all(isinstance(document[k], str) and document[k].strip()
                for k in ("os_build", "voice_version")), "missing build or voice provenance")
    aliases = {entry["term"]: entry["alias"] for entry in lexicon(root)}
    terms = set(aliases)
    cases = document["cases"]
    ids = {f"qa-{split}-{group}-{n:02}" for group in GROUPS for n in range(1, 5)}
    require(len(cases) == len(ids) and {row["id"] for row in cases} == ids,
            "expected 28 distinct IDs in the seven fixture groups")
    for row in cases:
        case_id, group = row["id"], row["group"]
        require(set(row) == {"id", "source", "locale", "group", "family_id", "speech_text",
                             "raw_reference", "final_reference", "probe_raw", "expected_terms",
                             "forbidden_terms", "protected_spans", "audio", "audio_sha256"},
                f"{case_id}: unexpected case schema")
        require(group in GROUPS and case_id.rsplit("-", 1)[0] == f"qa-{split}-{group}"
                and row["source"] == "synthetic" and row["locale"] == "zh-TW"
                and re.fullmatch(r"qa-[a-z0-9-]+", row["family_id"]), f"{case_id}: bad case metadata")
        for key in ("speech_text", "raw_reference", "final_reference", "probe_raw"):
            require(isinstance(row[key], str) and row[key].strip(), f"{case_id}: empty {key}")
        raw, final, probe = (row[key] for key in ("raw_reference", "final_reference", "probe_raw"))
        expected = row["expected_terms"]
        forbidden = row["forbidden_terms"]
        positive = group in ("mixed", "name")
        require(set(expected) == {"raw", "final"} and isinstance(forbidden, list)
                and set(forbidden) <= terms and len(set(forbidden)) == len(forbidden)
                and (group != "distractor" or forbidden), f"{case_id}: bad term annotations")
        for layer, text in (("raw", raw), ("final", final)):
            require(isinstance(expected[layer], list) and len(expected[layer]) == int(positive)
                    and set(expected[layer]) <= terms and not set(expected[layer]) & set(forbidden)
                    and all(count_literal(text, term) == expected[layer].count(term) for term in terms),
                    f"{case_id}: missing or extra term in {layer} reference")
        spans = row["protected_spans"]
        require(isinstance(spans, list) and len(spans) == int(group in PROTECTED),
                f"{case_id}: wrong number of protected spans")
        for span in spans:
            require(set(span) == {"kind", "start", "end", "text"}, f"{case_id}: bad span schema")
            lo, hi, text = span["start"], span["end"], span["text"]
            require(span["kind"] == group and type(lo) is int and type(hi) is int
                    and 0 <= lo < hi <= len(raw) and raw[lo:hi] == text
                    and count_literal(raw, text, group) == count_literal(final, text, group) == 1
                    and probe == raw == final, f"{case_id}: malformed protected span")
        if positive:
            term = expected["raw"][0]
            alias = aliases[term]
            spell = "".join(f"[{c}{c.upper()}]" if c.isascii() and c.islower() else re.escape(c)
                            for c in alias)
            hit = re.search(r"(?:模組代號|套件名稱) *(?:" + spell + "|" + re.escape(term)
                            + r")(?=$|[\s，。！？、,.!?])", probe)
            require(hit is not None, f"{case_id}: probe misses the trigger or boundary")
            require(probe == raw or re.sub(spell, lambda _: term, probe, count=1) == raw,
                    f"{case_id}: probe differs by more than the alias")
        else:
            require(probe == raw, f"{case_id}: negative probe must be correct")
        require(row["audio"] == f"audio/{split}/{case_id}.wav", f"{case_id}: unexpected WAV path")
        if sealed:
            expected_sha = row["audio_sha256"]
            require(re.fullmatch(r"[0-9a-f]{64}", expected_sha or "")
                    and pcm_digest(fixture(root, row["audio"])) == expected_sha,
                    f"{case_id}: WAV digest mismatch")
    require(sum(row["probe_raw"] != row["raw_reference"] for row in cases) == 6,
            f"{split}: expected 6 alias probes and 2 already-correct positive probes")
    return document


def verify_fixtures(root=FIXTURES, sealed=True):
    documents = [load_split(split, root, sealed=sealed) for split in VOICES]
    left, right = (document["cases"] for document in documents)
    require(not ({c["family_id"] for c in left} & {c["family_id"] for c in right}),
            "family crosses the split boundary")
    for key in ("id", "speech_text", "raw_reference", "final_reference", "probe_raw", "audio_sha256"):
        if sealed or key != "audio_sha256":
            require(len({c[key] for c in left + right}) == 56, f"duplicate {key} across corpus")
    return documents


def must_be_offline():
    require(sys.platform == "darwin", "this evaluation requires macOS")
    for label, address in (("external", ("192.0.2.1", 443)), ("loopback", ("127.0.0.1", 9))):
        with socket.socket() as endpoint:
            endpoint.settimeout(0.5)
            try:
                endpoint.connect(address)
            except OSError as error:
                require(error.errno in (errno.EPERM, errno.EACCES), f"{label} socket is not OS-denied")
            else:
                raise Invalid(f"{label} socket is not OS-denied")


def synth(path):
    must_be_offline()
    documents = verify_fixtures(sealed=False)
    out = output_dir(path)
    with tempfile.TemporaryDirectory(dir=out) as temporary:
        scratch = Path(temporary)
        build = subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip()
        installed = subprocess.check_output(["/usr/bin/say", "-v", "?"], text=True).splitlines()
        for doc in documents:
            doc["os_build"] = build
            doc["voice_version"] = "unavailable"
            voice = doc["voice"]
            require(any(line.startswith(voice) and "zh_TW" in line for line in installed),
                    "required zh_TW voice is not installed")
            (out / "audio" / doc["split"]).mkdir(parents=True)
            for case in doc["cases"]:
                aiff = scratch / (case["id"] + ".aiff")
                wav = out / case["audio"]
                subprocess.run(["/usr/bin/say", "-v", voice, "-r", "170", "-o", aiff, case["speech_text"]],
                               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav],
                               check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                case["audio_sha256"] = pcm_digest(wav)
                aiff.unlink()
            emit(out / (doc["split"] + ".json"), json_bytes(doc))
    emit(out / "lexicon.json", fixture(FIXTURES, "lexicon.json").read_bytes())


def tools():
    home = Path.home()
    cargo = Path(os.environ.get("CARGO_HOME", home / ".cargo")).resolve(strict=True)
    rustup = Path(os.environ.get("RUSTUP_HOME", home / ".rustup")).resolve(strict=True)
    path = os.pathsep.join(map(str, (cargo / "bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin")))
    require(all(shutil.which(name, path=path) for name in ("cargo", "cargo-nextest", "rustc", "python3")),
            "required offline toolchain or nextest is missing")
    env = {"PATH": path, "CARGO_HOME": str(cargo), "RUSTUP_HOME": str(rustup),
           "HEX_DISABLE_UPDATES": "1", "CARGO_NET_OFFLINE": "true"}
    if "RUSTUP_TOOLCHAIN" in os.environ:
        env["RUSTUP_TOOLCHAIN"] = os.environ["RUSTUP_TOOLCHAIN"]
    return env


def isolated_env(work):
    env = tools()
    for key, name in (("HOME", "home"), ("TMPDIR", "tmp"), ("XDG_CONFIG_HOME", "config"),
                      ("XDG_DATA_HOME", "data"), ("HEX_APPLICATION_SUPPORT_DIR", "support")):
        folder = work / name
        folder.mkdir(mode=0o700)
        env[key] = str(folder)
    return env


def checked(command, env):
    result = subprocess.run(command, env=env, cwd=env["HOME"], stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        reasons = [line.strip() for line in result.stdout.splitlines()
                   if "sandbox_apply" in line or line.strip().startswith(("error:", "FAIL", "TIMEOUT"))]
        print("\n".join(reasons[:8]) or "no build or test error line", file=sys.stderr)
        raise Invalid(f"offline tool or test exited with {result.returncode}")
    return result.stdout.strip()


def fingerprints(env):
    manifest_hashes = {f"{name}.json": digest for name, digest in CORPUS_SHA.items()}
    return {
        "schema_version": 1,
        "corpus_sha256": manifest_hashes,
        "source_sha256": {path: file_sha(ROOT / path) for path in SOURCES},
        "candidate_sha256": sha(candidate().encode()),
        "candidate_template_sha256": file_sha(fixture(FIXTURES, "candidate.ts")),
        "thresholds": THRESHOLDS,
        "parameters": {"rounds": ROUNDS, "warmup_rounds": 1, "quality_round": 1,
                       "model_sha256": MODEL_SHA, "backend": "Metal", "language": "zh", "threads": 4,
                       "vocabulary_boost": "Normal", "context": "default", "source": "dictation"},
        "tools": {"cargo": checked(["cargo", "--version"], env),
                  "nextest": checked(["cargo", "nextest", "--version"], env).splitlines()[0],
                  "rustc": checked(["rustc", "--version"], env), "python": sys.version.split()[0],
                  "macos_build": checked(["/usr/bin/sw_vers", "-buildVersion"], env)},
    }


def driver(split, arm, request, output, work, env):
    driver_name = DRIVERS["B" if arm == "B" else "ASR"]
    job_input = work / (output.stem + "-input.json")
    job = work / (output.stem + "-job.json")
    emit(job_input, json_bytes(request))
    emit(job, json_bytes({"split": split, "arm": arm, "input": str(job_input), "output": str(output)}))
    checked([ROOT / "scripts/check", "--run-ignored", "only", "-E", f"test(={driver_name})"],
            dict(env, HEX_PERSONALIZATION_QA_JOB=str(job)))
    require(output.is_file() and not output.is_symlink(), f"{arm} driver did not write its JSONL")
    return read_records(output)


def quality_rows(rows, arms, ids, input_digests):
    expected = {(arm, case_id, n) for arm in arms for case_id in ids for n in range(1, ROUNDS + 1)}
    received = {}
    for row in rows:
        key = (row["arm"], row["id"], row["round"])
        require(type(row["round"]) is int and key in expected and key not in received,
                "unexpected ID/arm/round or duplicate observation")
        require(type(row["elapsed_ns"]) is int and row["elapsed_ns"] >= 0, "invalid elapsed time")
        require(row["input_sha256"] == input_digests[row["id"]], "input digest mismatch")
        require(isinstance(row["raw_pred"], str) and isinstance(row["final_pred"], str),
                "invalid transcription or transform result")
        received[key] = row
    require(set(received) == expected, "incomplete observations")
    return {arm: {case_id: [received[(arm, case_id, n)] for n in range(1, ROUNDS + 1)]
                  for case_id in ids} for arm in arms}


def replay(split, cases, data, source, out, work, env):
    snapshot = out / f"{source}-raw.jsonl"
    digest = write_records(snapshot, [{"id": case_id, "raw_pred": text} for case_id, text in data.items()],
                           read_only=True)
    config = work / "candidate.ts"
    if not config.exists():
        emit(config, candidate().encode(), read_only=True)
    rows = driver(split, "B", {"snapshot": str(snapshot), "snapshot_sha256": digest, "config": str(config),
                               "config_sha256": file_sha(config)},
                  out / f"{source}-replay.jsonl", work, env)
    batch = quality_rows(rows, ("B0", "B1"), data, dict.fromkeys(data, digest))
    require(file_sha(snapshot) == digest, "replay modified the raw snapshot")
    for arm, by_id in batch.items():
        for case_id, trials in by_id.items():
            require(all(row["raw_pred"] == data[case_id]
                        and row["permissions_none"] is True
                        and (row["final_pred"] == data[case_id] if arm == "B0"
                             else bool(row["final_pred"].strip())) for row in trials),
                    "B arms did not replay the same raw bytes or candidate returned empty text")
    return {"source": source, "pair": ["B0", "B1"], "input_sha256": digest,
            **score_pair(cases, batch, ("B0", "B1"), add_protection=True)}


def decode(split, cases, model, out, work, env):
    audio = {case["id"]: case["audio_sha256"] for case in cases}
    records = [{"id": case["id"], "path": str(fixture(FIXTURES, case["audio"])),
                "sha256": case["audio_sha256"]} for case in cases]
    terms = [entry["term"] for entry in lexicon()]
    rows = []
    for arm, entries in (("A0", []), ("A1", terms)):
        rows.extend(driver(split, arm, {"model": str(model), "model_sha256": MODEL_SHA,
                                         "audio": records, "terms": entries},
                           out / (arm + ".jsonl"), work, env))
    batch = quality_rows(rows, ("A0", "A1"), audio, audio)
    for arm, by_id in batch.items():
        prompt = ", ".join(terms) if arm == "A1" else None
        for trials in by_id.values():
            require(all((row.get("model_sha256"), row.get("backend"), row.get("language"), row.get("threads"),
                         row.get("prompt"), row.get("stream_prompt"), row["raw_pred"])
                        == (MODEL_SHA, "Metal", "zh", 4, prompt, None, row["final_pred"]) for row in trials),
                    "unexpected ASR model, options, or non-identity final")
    return ({"source": "whisper", "pair": ["A0", "A1"], "final": "identity",
             **score_pair(cases, batch, ("A0", "A1"))},
            {case_id: trials[0]["raw_pred"] for case_id, trials in batch["A0"].items()})


def distance(left, right):
    left, right = (unicodedata.normalize("NFC", text) for text in (left, right))
    previous = list(range(len(right) + 1))
    for i, a in enumerate(left, 1):
        current = [i]
        for j, b in enumerate(right, 1):
            current.append(min(previous[j] + 1, current[-1] + 1, previous[j - 1] + (a != b)))
        previous = current
    return previous[-1]


def p95(values):
    return sorted(values)[math.ceil(0.95 * len(values)) - 1] if values else None


def fraction(n, d):
    return {"numerator": n, "denominator": d, "rate": n / d if d else None}


def case_metrics(case, text, layer, terms):
    reference = case[layer + "_reference"]
    require(bool(reference), "empty reference")
    expected = Counter(case["expected_terms"][layer])
    actual = {term: count_literal(text, term) for term in terms}
    positive = bool(expected)
    insertions = sum(max(0, n - expected[term]) for term, n in actual.items())
    return {
        "cer": (distance(text, reference), len(unicodedata.normalize("NFC", reference))),
        "hits": (sum(min(actual[term], n) for term, n in expected.items()), sum(expected.values())),
        "false_insertions": (int(not positive and bool(insertions)), int(not positive)),
        "extra_positive_terms": (insertions if positive else 0, int(positive)),
        "unique_protected": (sum(count_literal(text, span["text"], span["kind"]) == 1
                                 for span in case["protected_spans"]), len(case["protected_spans"])),
    }


def new_insertions(case, baseline, candidate_text, terms):
    return not case["expected_terms"]["final"] and any(
        count_literal(candidate_text, term) > count_literal(baseline, term) for term in terms
    )


def compare(rows, key, arm_names):
    left, right = arm_names
    base = fraction(*(sum(row[left][key][i] for row in rows) for i in (0, 1)))
    candidate_value = fraction(*(sum(row[right][key][i] for row in rows) for i in (0, 1)))
    delta = (None if base["rate"] is None or candidate_value["rate"] is None
             else (candidate_value["rate"] - base["rate"]) * 100)
    direction = -1 if key in {"cer", "false_insertions", "extra_positive_terms"} else 1
    return {left: base, right: candidate_value, "delta_pp": delta,
            "improved_ids": [row["id"] for row in rows if direction * (row[right][key][0] - row[left][key][0]) > 0],
            "regressed_ids": [row["id"] for row in rows if direction * (row[right][key][0] - row[left][key][0]) < 0]}


def score_pair(cases, batch, arms, add_protection=False):
    terms = {entry["term"] for entry in lexicon()} | {term for c in cases for term in c["forbidden_terms"]}
    left, right = arms
    rows = []
    for case in cases:
        case_id = case["id"]
        row = {"id": case_id, "group": case["group"], "references": {layer: case[layer + "_reference"]
                                                                    for layer in ("raw", "final")}}
        for layer in ("raw", "final"):
            row[layer] = {
                "id": case_id,
                **{arm: {"text": batch[arm][case_id][0][layer + "_pred"],
                         **case_metrics(case, batch[arm][case_id][0][layer + "_pred"], layer, terms)}
                   for arm in arms},
            }
        rows.append(row)
    metrics = {}
    for group in ("all", *GROUPS):
        members = [row for row in rows if group == "all" or row["group"] == group]
        metrics[group] = {
            layer: {key: compare([row[layer] for row in members], key, arms)
                    for key in ("cer", "hits", "false_insertions", "extra_positive_terms", "unique_protected")}
            for layer in ("raw", "final")
        }
        elapsed = {arm: [trial["elapsed_ns"] for row in members for trial in batch[arm][row["id"]]] for arm in arms}
        metrics[group]["latency"] = {arm: {"p95_ns": p95(values), "samples": len(values)}
                                     for arm, values in elapsed.items()}
        metrics[group]["latency"]["delta_ns"] = p95(elapsed[right]) - p95(elapsed[left])
    drift = {arm: [case_id for case_id, trials in batch[arm].items()
                   if any((row["raw_pred"], row["final_pred"])
                          != (trials[0]["raw_pred"], trials[0]["final_pred"]) for row in trials[1:])]
             for arm in arms}
    value = {"metrics": metrics, "repeat_drift_ids": drift, "cases": rows}
    if add_protection:
        value["protection"] = {
            group: {
                "checked_ids": [row["id"] for row in rows if row["group"] == group
                                and row["raw"][left]["unique_protected"][0] == 1],
                "upstream_missing_ids": [row["id"] for row in rows if row["group"] == group
                                         and row["raw"][left]["unique_protected"][0] == 0],
                "changed_sentence_ids": [row["id"] for row in rows if row["group"] == group
                                         and row["final"][left]["text"] != row["final"][right]["text"]],
            } for group in PROTECTED
        }
        value["insertions"] = {"existing_ids": [row["id"] for row in rows
                                                if row["raw"][left]["false_insertions"][0]],
                               "new_ids": [row["id"] for row, case in zip(rows, cases)
                                           if new_insertions(case, row["final"][left]["text"],
                                                             row["final"][right]["text"], terms)]}
    return value


def decision(probe, asr):
    failures, missing = [], []
    for data in [probe] + ([asr] if asr is not None else []):
        source = data["source"]
        suite, protection = data["metrics"], data["protection"]
        all_final = suite["all"]["final"]
        for group in ("all", "zh-tw", "distractor"):
            if suite[group]["final"]["cer"]["delta_pp"] > 0:
                failures.append(f"{source}: final CER regressed in {group}")
        if data["insertions"]["new_ids"]:
            failures.append(f"{source}: new false insertions")
        extra_ids = all_final["extra_positive_terms"]["regressed_ids"]
        if extra_ids:
            failures.append(f"{source}: extra terms in positive cases: {', '.join(extra_ids)}")
        hits = all_final["hits"]
        if any(info["changed_sentence_ids"] for info in protection.values()):
            failures.append(f"{source}: protected sentence changed")
        limit = suite["all"]["latency"]
        if limit["B1"]["p95_ns"] > THRESHOLDS["p95_ns"] or limit["delta_ns"] > THRESHOLDS["p95_delta_ns"]:
            failures.append(f"{source}: B1 exceeded p95 ceiling or overhead")
        n, baseline = hits["B1"]["numerator"], hits["B0"]["numerator"]
        if source == "probe":
            if n < THRESHOLDS["probe_hits"] or n - baseline < THRESHOLDS["probe_gain"]:
                failures.append("probe: insufficient exact term hits or gain")
            if all_final["false_insertions"]["B1"]["numerator"]:
                failures.append("probe: absolute false insertions")
            if sum(len(info["checked_ids"]) for info in protection.values()) != 12:
                failures.append("probe: expected 12/12 checked protected sentences")
        else:
            if n < baseline:
                failures.append("ASR replay: exact term hits regressed")
            if not (n > baseline or all_final["cer"]["delta_pp"] < 0):
                failures.append("ASR replay: no improvement observed")
            for group, info in protection.items():
                if not info["checked_ids"]:
                    missing.append(f"ASR replay: no originally correct {group} span")
    if asr is None:
        missing.append("A and ASR replay were not run; probe is a separate source")
    status = 2 if missing else 1 if failures else 0
    return {"code": status, "status": ("met", "not_met", "insufficient")[status],
            "failures": failures, "missing_evidence": missing}


def write_report(out, summary):
    emit(out / "summary.json", json_bytes(summary))
    verdict = summary["candidate_decision"]
    lines = [f"# Personalization evaluation: {summary['split']}", "",
             f"Candidate: {verdict['status']}.", "",
             *[f"- {reason}" for reason in verdict["failures"] + verdict["missing_evidence"]]]
    for table in summary["tables"]:
        left, right = table["pair"]
        lines.extend(("", f"## {table['source']} ({left} ↔ {right})", "",
                      "| Group / layer / metric | " + left + " | " + right + " | Delta (pp) | Improved | Regressed |",
                      "| --- | ---: | ---: | ---: | --- | --- |"))
        for group, layers in table["metrics"].items():
            for layer in ("raw", "final"):
                for metric, values in layers[layer].items():
                    sizes = [f"{m['numerator']}/{m['denominator']}" if m["rate"] is not None else "N/A"
                             for m in (values[left], values[right])]
                    delta = values["delta_pp"]
                    diff = f"{delta:+.2f}" if delta is not None else "N/A"
                    lines.append(f"| {group} / {layer} / {metric} | {' | '.join(sizes)} | {diff} | "
                                 f"{', '.join(values['improved_ids'])} | {', '.join(values['regressed_ids'])} |")
        lines.extend(("", "### Latency and repeat drift", ""))
        for group, layers in table["metrics"].items():
            latency = layers["latency"]
            samples = ", ".join(f"{arm} {latency[arm]['p95_ns'] / 1e6:.3f} ms ({latency[arm]['samples']} samples)"
                                 for arm in (left, right))
            lines.append(f"- {group}: {samples}, delta {latency['delta_ns'] / 1e6:+.3f} ms.")
        for arm, ids in table["repeat_drift_ids"].items():
            lines.append(f"- {arm} repeated rounds disagree on {len(ids)} case(s): {', '.join(ids) or 'none'}.")
        for group, protected in table.get("protection", {}).items():
            lines.append(f"- {group} upstream missing: {', '.join(protected['upstream_missing_ids']) or 'none'}; "
                         f"changed protected sentences: {', '.join(protected['changed_sentence_ids']) or 'none'}.")
        if "insertions" in table:
            for kind, ids in table["insertions"].items():
                lines.append(f"- False insertions ({kind}): {', '.join(ids) or 'none'}.")
        lines.extend(("", "### Cases"))
        for row in table["cases"]:
            lines.extend(("", f"#### {row['id']}", ""))
            for layer in ("raw", "final"):
                left_text = row[layer][left]["text"]
                right_text = row[layer][right]["text"]
                change = "unchanged" if left_text == right_text else "changed"
                lines.append(f"- {layer} reference: {json.dumps(row['references'][layer], ensure_ascii=False)}")
                lines.append(f"- {layer} ({change}): {left} {json.dumps(left_text, ensure_ascii=False)} → "
                             f"{right} {json.dumps(right_text, ensure_ascii=False)}")
    emit(out / "diff.md", ("\n".join(lines) + "\n").encode())


def verify_lock(path, fingerprints_now):
    require(path is not None and path.is_file() and not path.is_symlink(), "holdout requires a freeze file")
    require(json.loads(path.read_bytes()) == fingerprints_now, "freeze fingerprints differ")


def evaluate(args, work, env):
    cases = sorted(load_split(args.split)["cases"], key=lambda row: row["id"])
    fingerprints_now = fingerprints(env)
    if args.split == "holdout":
        verify_lock(args.lock, fingerprints_now)
    else:
        require(not args.lock, "freeze files apply only to holdout")
    model = None
    if args.command == "run":
        require(args.model is not None and args.model.is_absolute(), "run requires an absolute local model path")
        model = args.model.resolve(strict=True)
        require(model == args.model and model.is_file() and ROOT not in model.parents,
                "model must be a local regular file outside the checkout, without symlinks")
        require(file_sha(model) == MODEL_SHA, "model digest mismatch")
    out = output_dir(args.out)
    if args.split == "holdout":
        emit(output_path(args.lock.with_name(args.lock.name + ".holdout-used")),
             (sha(json_bytes(fingerprints_now)) + "\n").encode(), read_only=True)
    tables = []
    if model is not None:
        asr_table, raw = decode(args.split, cases, model, out, work, env)
        tables.append(asr_table)
        asr = replay(args.split, cases, raw, "asr-replay", out, work, env)
        tables.append(asr)
    else:
        asr = None
    probe = replay(args.split, cases, {row["id"]: row["probe_raw"] for row in cases}, "probe", out, work, env)
    tables.append(probe)
    verdict = decision(probe, asr)
    write_report(out, {"schema_version": 1, "split": args.split, "tables": tables,
                       "fingerprints": fingerprints_now, "tool_acceptance": "complete" if asr else "probe_only",
                       "candidate_decision": verdict})
    return verdict["code"] if args.command == "run" else int(bool(verdict["failures"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("verify-fixtures")
    for command in ("synth", "freeze", "probe", "run"):
        sub = commands.add_parser(command)
        sub.add_argument("--out", type=Path, required=True)
        if command in ("probe", "run"):
            sub.add_argument("--split", choices=VOICES, required=True)
            sub.add_argument("--lock", type=Path)
        if command == "run":
            sub.add_argument("--model", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    if args.command == "verify-fixtures":
        verify_fixtures()
        print("Verified 56 sealed synthetic cases and WAVs")
        return 0
    if args.command == "synth":
        synth(args.out)
        return 0
    must_be_offline()
    with tempfile.TemporaryDirectory(prefix="qa-personalization-") as directory:
        work = Path(directory)
        env = isolated_env(work)
        if args.command == "freeze":
            verify_fixtures()
            emit(output_path(args.out), json_bytes(fingerprints(env)), read_only=True)
            return 0
        return evaluate(args, work, env)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, RuntimeError, OSError, KeyError, TypeError, wave.Error, subprocess.SubprocessError) as error:
        print("personalization eval: " + (str(error) if isinstance(error, Invalid)
                                         else type(error).__name__), file=sys.stderr)
        sys.exit(2)
