# Synthetic numerals evaluation

Each split has 212 synthetic Traditional Chinese inputs: 84 positive, 97 negative, and 31 mixed. All inputs and references are fictional; they are not Qwen transcripts and use no audio, dictation history, or personal settings.

Each case records its input (`probe_raw`), expected output (`final_reference`), and expected edits (`spans`). Spans use half-open Unicode scalar offsets into the input: `keep` marks a protected slice, `t1`, `t2`, and `t3` mark the ASCII numeric core and any formatting the rule can remove, and `date` marks a Chinese month or day numeral. A complete date uses two separate `date` spans so the month and day markers and any spaces remain fixed text. Case IDs start with `qa-`. Related sentence templates share one `family_id` and never cross split boundaries.

## Run on macOS

You need installed Rust, cargo-nextest, Xcode, CMake, and prepared Cargo caches. If an installed tool is outside the default path, set `HEX_NUMERALS_TOOL_PATH` to the colon-separated directories containing the actual binaries instead of shims. The runner redirects home, temporary files, configuration, and application data to the private run directory. Preparation builds with Cargo offline outside the network sandbox so SwiftPM can compile. Later actions deny all network access, including loopback.

Commit the exact files you want to evaluate before running these commands. Close other evaluations on the device while timing.

```sh
set -eu
umask 077
D="$(mktemp -d)"
bash scripts/numerals-eval.sh prepare "$D"
bash scripts/numerals-eval.sh check "$D"
bash scripts/numerals-eval.sh dev "$D"
bash scripts/numerals-eval.sh freeze "$D"
bash scripts/numerals-eval.sh holdout "$D"
```

`check` validates both schemas and runs the numeral and parent smoke tests without evaluating holdout. `dev` runs the authored text through the real QuickJS host with no selected step (B0) and with the candidate (B1), taking 1,484 timed observations per arm after warmup. When Tier 3 is disabled, the scorer treats its spans as protected and excludes them from recall. The JSON reports record the counts, P99, checksums, case IDs, and synthetic case outputs.

Freeze requires a passing dev report for the clean commit. Keep the freeze lock and receipt with the reports. The holdout command records its first attempt before running. Do not rerun the same holdout after a failure or change the rule in response to its individual cases; use a new holdout with a revised plan.
