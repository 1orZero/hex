#!/usr/bin/env python3
"""Independent, hand-counted checks for the personalization scorer."""

import json
from pathlib import Path
import runpy
import tempfile
import unittest
import wave


eval_code = runpy.run_path(str(Path(__file__).with_name("personalization-eval.py")))
Invalid = eval_code["Invalid"]
distance = eval_code["distance"]
count_literal = eval_code["count_literal"]
case_metrics = eval_code["case_metrics"]
quality_rows = eval_code["quality_rows"]
decision = eval_code["decision"]
fraction = eval_code["fraction"]
p95 = eval_code["p95"]


class ScorerTests(unittest.TestCase):
    def test_cer_counts_codepoints_for_substitution_insertion_and_deletion(self):
        self.assertEqual(distance("代號霧衫", "代號霧杉"), 1)
        self.assertEqual(distance("霧衫、標記", "霧杉標"), 3)
        self.assertEqual(distance("e\u0301連", "é連"), 0)
        self.assertEqual(distance("AB 臺", "Ab台"), 3)
        case = {"raw_reference": "代號霧杉", "expected_terms": {"raw": ["霧杉"]}, "protected_spans": []}
        self.assertEqual(case_metrics(case, "代號霧衫", "raw", {"霧杉"})["cer"], (1, 4))
        self.assertEqual(case_metrics(case, "代號霧杉", "raw", {"霧杉"})["cer"], (0, 4))
        case["raw_reference"] = ""
        with self.assertRaises(Invalid):
            case_metrics(case, "代號霧杉", "raw", {"霧杉"})

    def test_exact_name_and_identifier_boundaries(self):
        self.assertEqual(count_literal("xNuvLoom NuvLoom_ nuvloom（NuvLoom）", "NuvLoom"), 1)
        self.assertEqual(count_literal("XqaRack_07 qaRack_071 qaRack_07", "qaRack_07", "identifier"), 1)
        self.assertEqual(count_literal("霧杉霧杉", "霧杉"), 2)

    def test_hits_are_capped_and_false_insertions_count_sentences(self):
        case = {"final_reference": "套件名稱霧杉", "expected_terms": {"final": ["霧杉"]},
                "protected_spans": []}
        row = case_metrics(case, "霧杉霧杉，芽磚", "final", {"霧杉", "芽磚"})
        self.assertEqual(row["hits"], (1, 1))
        self.assertEqual(row["extra_positive_terms"], (2, 1))
        case.update(final_reference="霧衫還沒乾", expected_terms={"final": []})
        clean = case_metrics(case, "霧衫還沒乾", "final", {"霧杉"})
        wrong = case_metrics(case, "霧杉霧杉還沒乾", "final", {"霧杉"})
        self.assertEqual(clean["false_insertions"], (0, 1))
        self.assertEqual(wrong["false_insertions"], (1, 1))
        self.assertIsNone(fraction(*wrong["hits"])["rate"])
        self.assertTrue(eval_code["new_insertions"](case, "霧杉", "霧杉芽磚", {"霧杉", "芽磚"}))
        self.assertFalse(eval_code["new_insertions"](case, "霧杉", "霧杉", {"霧杉", "芽磚"}))

    def test_protection_distinguishes_leading_zero_and_negation(self):
        self.assertEqual(count_literal("007 07 0007 1007", "007", "number"), 1)
        self.assertEqual(count_literal("10.75 0.750 0.75。", "0.75", "number"), 1)
        self.assertEqual(count_literal("負值 -18；原值 18", "-18", "number"), 1)
        case = {"final_reference": "請不要寄出包裹", "expected_terms": {"final": []},
                "protected_spans": [{"kind": "negation", "text": "不要寄出包裹"}]}
        before = case_metrics(case, "先請不要寄出包裹喔", "final", set())
        after = case_metrics(case, "請要寄出包裹", "final", set())
        self.assertLess(after["cer"][0], before["cer"][0])
        self.assertEqual(before["unique_protected"], (1, 1))
        self.assertEqual(after["unique_protected"], (0, 1))

    def test_safety_regressions_overrule_lower_cer(self):
        def metrics(delta, hits):
            return {
                "final": {"cer": {"delta_pp": delta}, "hits": {
                    "B0": {"numerator": 2}, "B1": {"numerator": hits}},
                    "false_insertions": {"B1": {"numerator": 0}},
                    "extra_positive_terms": {"regressed_ids": []}},
                "latency": {"B1": {"p95_ns": 3_000_000}, "delta_ns": 2_000_000},
            }

        protection = {kind: {"checked_ids": [f"qa-{kind}-{n}" for n in range(4)],
                             "changed_sentence_ids": []} for kind in ("number", "identifier", "negation")}
        probe = {"source": "probe", "metrics": {"all": metrics(-5.0, 8), "zh-tw": metrics(0, 0),
                                                 "distractor": metrics(0, 0)},
                 "protection": protection, "insertions": {"new_ids": []}}
        replay = dict(probe, source="asr-replay")
        self.assertEqual(decision(probe, replay)["code"], 0)
        self.assertEqual(decision(probe, None)["code"], 2)
        extra = eval_code["compare"]([
            {"id": "qa-add", "B0": {"extra_positive_terms": (0, 1)}, "B1": {"extra_positive_terms": (1, 1)}},
            {"id": "qa-remove", "B0": {"extra_positive_terms": (1, 1)}, "B1": {"extra_positive_terms": (0, 1)}},
        ], "extra_positive_terms", ("B0", "B1"))
        self.assertEqual(extra["delta_pp"], 0)
        replay["metrics"] = dict(replay["metrics"], all=metrics(-5.0, 8))
        replay["metrics"]["all"]["final"]["extra_positive_terms"] = extra
        verdict = decision(probe, replay)
        self.assertEqual(verdict["code"], 1)
        self.assertIn("asr-replay: extra terms in positive cases: qa-add", verdict["failures"])
        replay["metrics"]["all"]["final"]["extra_positive_terms"] = {"regressed_ids": []}
        protection["negation"]["changed_sentence_ids"] = ["qa-negation-0"]
        verdict = decision(probe, replay)
        self.assertEqual(verdict["code"], 1)
        self.assertIn("asr-replay: protected sentence changed", verdict["failures"])
        protection["identifier"]["checked_ids"] = []
        self.assertEqual(decision(probe, replay)["code"], 2)

    def test_nearest_rank_is_taken_over_samples(self):
        self.assertEqual(p95(list(range(20, 0, -1))), 19)
        self.assertEqual(p95([1, 1, 1, 100]), 100)
        self.assertIsNone(p95([]))

    def test_batch_rejects_missing_repeated_or_mismatched_observations(self):
        def validate(rows):
            return quality_rows(rows, ("B0",), ("qa-a", "qa-b"), {"qa-a": "a", "qa-b": "b"})

        rows = [{"id": f"qa-{x}", "arm": "B0", "round": n, "input_sha256": x,
                 "elapsed_ns": 50, "raw_pred": "原文", "final_pred": "原文"}
                for n in range(1, 8) for x in ("a", "b")]
        self.assertEqual(len(validate(rows)["B0"]["qa-b"]), 7)
        for batch in (rows[:-1], rows + [rows[0]], rows[1:] + [dict(rows[0], input_sha256="b")]):
            with self.subTest(length=len(batch)), self.assertRaises(Invalid):
                validate(batch)

    def test_wav_and_snapshot_require_whole_file_integrity(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            snapshot = root / "raw.jsonl"
            digest = eval_code["write_records"](snapshot, [{"id": "qa-1", "raw_pred": "原文"}])
            self.assertEqual(eval_code["read_records"](snapshot, digest)[0]["raw_pred"], "原文")
            snapshot.write_bytes(snapshot.read_bytes() + b"\n")
            with self.assertRaises(Invalid):
                eval_code["read_records"](snapshot, digest)

            audio = root / "qa.wav"
            with wave.open(str(audio), "wb") as out:
                out.setparams((1, 2, 16000, 1, "NONE", "not compressed"))
                out.writeframes(b"\x01\x00")
            original = eval_code["pcm_digest"](audio)
            audio.write_bytes(audio.read_bytes() + b"trailer")
            self.assertNotEqual(original, eval_code["pcm_digest"](audio))
            with wave.open(str(audio), "wb") as out:
                out.setparams((1, 2, 16000, 1, "NONE", "not compressed"))
                out.writeframes(b"\x00\x00")
            with self.assertRaises(Invalid):
                eval_code["pcm_digest"](audio)

    def test_freeze_rejects_changed_candidate_fingerprint(self):
        with tempfile.TemporaryDirectory() as directory:
            lock = Path(directory) / "qa-lock.json"
            lock.write_text(json.dumps({"candidate_sha256": "same"}), encoding="utf-8")
            eval_code["verify_lock"](lock, {"candidate_sha256": "same"})
            with self.assertRaises(Invalid):
                eval_code["verify_lock"](lock, {"candidate_sha256": "different"})


if __name__ == "__main__":
    unittest.main()
