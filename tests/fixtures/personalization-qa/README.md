# Synthetic dictation personalization evaluation

This macOS-only evaluation pairs one offline Whisper decode without vocabulary (A0) with one using the fixed vocabulary (A1). The transform comparison reuses A0's first timed transcript: B0 passes it through the QuickJS host with no selected steps, and B1 selects the canonical-name rule. A separate probe checks the same transform on authored inputs. The probe does not measure recognition.

The two sets contain 28 fictional cases each: four cases in each of seven groups. The references predate the model runs. Meijia voices dev and Flo voices holdout. Both are installed zh-TW voices, rendered by macOS at 170 words per minute to 16 kHz mono 16-bit PCM without playing audio. The manifests seal each complete WAV and record the OS build. The voice asset versions were not available. Recreating the corpus on another OS can produce different hashes.

## Run on macOS

Use a preinstalled Rust toolchain compatible with the lockfile, cargo-nextest, Xcode with Metal, and prepared Cargo caches. Supply the already downloaded Whisper GGUF as an absolute path in QA_MODEL. The runner checks its SHA-256, architecture, variant, and prompt capability. It never looks for or downloads a model.

Prebuild the exact nextest targets outside the network sandbox with Cargo offline. macOS SwiftPM starts its own sandbox while compiling the native bridges, which cannot nest under the evaluation sandbox on this host. For the evaluation, keep the prebuilt targets and use the outer sandbox to deny network access, including loopback.

```sh
set -eu
umask 077
D="$(mktemp -d)"
mkdir "$D/home" "$D/tmp" "$D/config" "$D/data" "$D/support"
CARGO_CACHE="${CARGO_HOME:-$HOME/.cargo}"
RUSTUP_CACHE="${RUSTUP_HOME:-$HOME/.rustup}"
: "${QA_MODEL:?Set QA_MODEL to the absolute path of the approved local GGUF}"
: "${RUSTUP_TOOLCHAIN:?Set RUSTUP_TOOLCHAIN to an installed compatible Rust toolchain}"
qa_env() {
  /usr/bin/env -i HOME="$D/home" TMPDIR="$D/tmp" XDG_CONFIG_HOME="$D/config" \
    XDG_DATA_HOME="$D/data" HEX_APPLICATION_SUPPORT_DIR="$D/support" \
    PATH="$CARGO_CACHE/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    CARGO_HOME="$CARGO_CACHE" RUSTUP_HOME="$RUSTUP_CACHE" RUSTUP_TOOLCHAIN="$RUSTUP_TOOLCHAIN" \
    CARGO_NET_OFFLINE=true HEX_DISABLE_UPDATES=1 "$@"
}
offline() { qa_env /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "$@"; }

pkgid="$(qa_env cargo pkgid)"
qa_env cargo nextest run --locked --no-run -p "hex@${pkgid##*[#@]}" \
  -p scrawl-router -p scrawl-capture -p capture-core

offline python3 -B scripts/personalization-eval.py verify-fixtures
offline python3 -B scripts/test-personalization-eval.py
offline scripts/check personalization_eval_smoke
offline python3 -B scripts/personalization-eval.py probe --split dev --out "$D/qa-probe-dev"
dev_status=0
offline python3 -B scripts/personalization-eval.py run --split dev \
  --model "$QA_MODEL" --out "$D/qa-dev" || dev_status=$?
case "$dev_status" in
  0|1) ;;
  2)
    offline python3 -B - "$D/qa-dev/summary.json" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        summary = json.load(stream)
    verdict = summary["candidate_decision"]
    complete = (summary["split"] == "dev" and summary["tool_acceptance"] == "complete"
                and verdict["code"] == 2 and verdict["status"] == "insufficient")
except (OSError, ValueError, TypeError, KeyError):
    complete = False
if not complete:
    sys.exit("Dev did not produce a complete insufficient-evidence report; stopping before freeze.")
PY
    ;;
  *) exit "$dev_status" ;;
esac
offline python3 -B scripts/personalization-eval.py freeze --out "$D/qa-lock.json"
offline python3 -B scripts/personalization-eval.py run --split holdout --lock "$D/qa-lock.json" \
  --model "$QA_MODEL" --out "$D/qa-holdout"
```

The CLI checks that outbound and loopback socket connections are rejected by the OS before evaluating. Stop if Cargo needs a download or nextest needs to rebuild SwiftPM inside the sandbox. Confirm that the smoke run lists the intended tests as passing: a zero-match nextest run is only a warning in the shared check script.

The runner writes owner-only results outside the checkout. A full run exits 0 if the candidate meets the thresholds, 1 if it does not, and 2 if prerequisites fail or there is insufficient evidence. A standalone probe exits 0 or 1 on its probe checks and never supplies ASR evidence. A freeze records the corpus, candidate, tools, settings, and thresholds without evaluating holdout. A receipt next to the freeze file prevents a second holdout execution against that file, including after an incomplete attempt.

If the approved model is unavailable, omit the model requirement and run only the probe. A holdout probe still requires `freeze`, then `probe --split holdout --lock "$D/qa-lock.json"` with a new output directory; it consumes that freeze file's single holdout attempt.

Run the synth command only when authoring a new version, with the same sandbox and a new output directory. It writes new manifests and WAVs for manual comparison; verifier and evaluation commands never regenerate audio.

```sh
offline python3 -B scripts/personalization-eval.py synth --out "$D/qa-new-corpus"
```

## Read the results

Each arm warms up on one pass through the set, then measures seven passes. Only the first timed pass counts toward quality. Latency uses individual measurements, not averaged percentiles; decode and transform durations are reported separately. CER counts Unicode NFC code points, including punctuation and spaces. Exact name hits, false insertions, and protection checks are reported with their own denominators.

Read the paired scores and the case diffs together. In particular, an ASR error can already have lost a protected span before B0 or B1 sees it. If an entire protected category lacks a correct upstream example, the evaluation cannot establish its safety. Synthetic speech and 28 distinct holdout cases cannot establish accuracy on a person's voice, especially for spoken numbers and identifiers. The evaluation does not enable the example rule, train a model, or measure any remote transform.
