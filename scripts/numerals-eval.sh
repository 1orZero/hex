#!/usr/bin/env bash
set -euo pipefail
umask 077

die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# == 2 ]] || die "Usage: $0 {prepare|check|dev|freeze|holdout} EXISTING_EMPTY_OR_PREPARED_DIRECTORY"
[[ "$(uname -s)" == Darwin ]] || die "This evaluation requires macOS."
action=$1
[[ -d "$2" ]] || die "Create a new private run directory first."
D="$(cd "$2" && pwd -P)"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
case "$D/" in "$(pwd -P)/"*) die "Run directory must be outside the checkout." ;; esac

cargo_cache="${CARGO_HOME:-$HOME/.cargo}"
rustup_cache="${RUSTUP_HOME:-$HOME/.rustup}"
toolchain="${RUSTUP_TOOLCHAIN:-$(rustup show active-toolchain | awk 'NR == 1 { print $1 }')}"
tool_path="$cargo_cache/bin${HEX_NUMERALS_TOOL_PATH:+:$HEX_NUMERALS_TOOL_PATH}:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

qa_env() {
    /usr/bin/env -i HOME="$D/home" TMPDIR="$D/tmp" XDG_CONFIG_HOME="$D/config" \
        XDG_DATA_HOME="$D/data" HEX_APPLICATION_SUPPORT_DIR="$D/support" \
        CARGO_HOME="$cargo_cache" RUSTUP_HOME="$rustup_cache" RUSTUP_TOOLCHAIN="$toolchain" \
        CARGO_NET_OFFLINE=true CARGO_TERM_COLOR=never NEXTEST_STATUS_LEVEL=pass \
        HEX_DISABLE_UPDATES=1 PATH="$tool_path" "$@"
}

offline() {
    qa_env /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "$@"
}

check_passes() {
    local log=$1 test
    shift
    for test; do
        awk -v name="$test" '$1 == "PASS" && $NF ~ ("::" name "$") { found = 1 }
            END { exit !found }' "$log" || die "Expected a passing test named $test (see $log)."
    done
}

seal() {
    offline python3 -B - "$action" "$D" <<'PY'
import hashlib
import json
import pathlib
import subprocess
import sys

action, directory = sys.argv[1:]
directory = pathlib.Path(directory)
dev = json.loads((directory / "qa-dev.json").read_bytes())
files = [
    "tests/fixtures/numerals-qa/dev.json",
    "tests/fixtures/numerals-qa/holdout.json",
    "fork/transforms/zh-tw-numerals.ts",
    "src/personal_commands/tests/personalization_eval.rs",
    "src/personal_commands/tests/personalization_eval/numerals.rs",
    "src/personal_commands/tests/personalization_eval/numerals/score.rs",
    "scripts/numerals-eval.sh",
    "scripts/check",
]

if subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=all"]):
    sys.exit("The worktree must be clean for freeze and holdout.")
commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
digests = {name: hashlib.sha256(pathlib.Path(name).read_bytes()).hexdigest() for name in files}
if (dev.get("passed") is not True or dev.get("split") != "dev" or dev.get("commit") != commit
        or dev.get("fixture_sha256") != digests[files[0]] or dev.get("rule_sha256") != digests[files[2]]):
    sys.exit("Dev must pass on the exact commit and inputs being frozen.")
thresholds = json.dumps(dev["thresholds"], sort_keys=True, separators=(",", ":"))
lock = dict(schema_version=1, commit=commit, files=digests,
            thresholds_sha256=hashlib.sha256(thresholds.encode()).hexdigest())
path = directory / "qa-lock.json"
if action == "freeze":
    with path.open("x") as stream:
        json.dump(lock, stream, indent=2)
        stream.write("\n")
    print(f"Frozen commit {commit}")
else:
    if json.loads(path.read_bytes()) != lock:
        sys.exit("Frozen commit, evaluation files, or thresholds no longer match.")
    with (directory / "qa-holdout.receipt.json").open("x") as stream:
        json.dump({"commit": commit, "fixture_sha256": digests[files[1]]}, stream)
        stream.write("\n")
    print(f"Recorded first holdout attempt on {commit}")
PY
}

evaluate() {
    local split=$1 out="$D/qa-$1.json" status=0 commit environment
    [[ ! -e "$out" ]] || die "Refusing to overwrite $out."
    [[ -z "$(offline git status --porcelain --untracked-files=all)" ]] \
        || die "Evaluate the exact files in a clean commit."
    commit="$(offline git rev-parse HEAD)"
    environment="$(offline sw_vers -productVersion) ($(offline sw_vers -buildVersion)), $(offline uname -m); $(offline cargo --version); $(offline cargo nextest --version | sed -n '1p')"
    offline /usr/bin/env "HEX_NUMERALS_QA_SPLIT=$split" "HEX_NUMERALS_QA_OUT=$out" \
        "HEX_NUMERALS_QA_COMMIT=$commit" "HEX_NUMERALS_QA_ENV=$environment" \
        scripts/check --run-ignored only -E 'test(=personal_commands::tests::personalization_eval::numerals::evaluate)' \
        2>&1 | tee "$D/$split.log" || status=$?
    [[ -f "$out" ]] || die "Evaluation did not produce $out (exit $status)."
    offline python3 -B - "$out" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    report = json.load(stream)
print(f"{report['split']}: {report['cases']} cases; accepted={report['passed']}")
for mode in ("default", "tier3_off"):
    result = report[mode]
    for arm in ("b0", "b1"):
        metrics = result[arm]
        counts = ", ".join(f"{key}={metrics[key]['correct']}/{metrics[key]['total']}"
                           for key in ("keep", "non_numeric", "format", "tier1", "recall"))
        print(f"{mode} {arm}: {counts}")
    print(f"{mode}: format_gain={result['format_gain']}; accepted={result['passed']}")
for arm in ("b0", "b1"):
    timing = report[f"timing_{arm}"]
    print(f"{arm}: P99={timing['p99_ns']} ns ({timing['samples']} samples)")
sys.exit(0 if report["passed"] is True else 1)
PY
    [[ "$status" == 0 ]] || return "$status"
    check_passes "$D/$split.log" evaluate
}

if [[ "$action" == prepare ]]; then
    [[ -z "$(ls -A "$D")" ]] || die "Prepare requires an empty run directory."
    mkdir "$D"/{home,tmp,config,data,support}
    pkgid="$(qa_env cargo pkgid)"
    qa_env cargo nextest run --locked --no-run -p "hex@${pkgid##*[#@]}" \
        -p scrawl-router -p scrawl-capture -p capture-core
    offline /usr/bin/true
    touch "$D/prepared"
    exit 0
fi

[[ -f "$D/prepared" ]] || die "Run prepare successfully first."
case "$action" in
    check)
        offline scripts/check numerals_smoke 2>&1 | tee "$D/numerals-smoke.log"
        check_passes "$D/numerals-smoke.log" numerals_smoke_fixture_schema_and_split_isolation \
            numerals_smoke_regressions_and_idempotence numerals_smoke_score_guards_position_and_fixed_text
        offline scripts/check personalization_eval_smoke 2>&1 | tee "$D/personalization-smoke.log"
        check_passes "$D/personalization-smoke.log" personalization_eval_smoke_identity_and_candidate_boundaries \
            personalization_eval_smoke_denies_host_io personalization_eval_smoke_whisper_prompt_source
        ;;
    dev) evaluate dev ;;
    freeze) seal ;;
    holdout) seal; evaluate holdout ;;
    *) die "Unknown action: $action" ;;
esac
