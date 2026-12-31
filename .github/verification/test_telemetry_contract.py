"""Offline fixtures and contract regression tests for the synthetic pilot."""

from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
from datetime import date
from pathlib import Path
import json
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from telemetry_contract import (
    ContractError,
    LocalIngest,
    MAX_ACTIONS,
    MAX_CHECKPOINTS,
    MAX_TICK,
    MAX_WIRE_BYTES,
    TABLE_COLUMNS,
    load_match,
    validate_match,
)


INGEST_DATE = date(2026, 1, 11)


def synthetic_match():
    return {
        "schema_version": 1,
        "match_id": "a" * 32,
        "provenance": "synthetic",
        "build_sha": "b" * 40,
        "asset_sha256": "c" * 64,
        "seed": 42973,
        "tick_hz": 30,
        "turn_length": 1,
        "last_tick": 4,
        "complete": True,
        "actions": [
            {"tick": 0, "action_index": 0, "seat": 0,
             "kind": "select_builder", "builder_id": 1},
            {"tick": 0, "action_index": 1, "seat": 0,
             "kind": "select_wisdom_upgrades", "wisdom_ids": [0, 23]},
            {"tick": 1, "action_index": 0, "seat": 0, "kind": "ready"},
            {"tick": 2, "action_index": 0, "seat": 0, "kind": "pause"},
            {"tick": 3, "action_index": 0, "seat": 0, "kind": "unpause"},
        ],
        "checkpoints": [
            {"tick": 0, "state_sha256": "d" * 64},
            {"tick": 4, "state_sha256": "e" * 64},
        ],
    }


def wire(match, **options):
    return json.dumps(match, **options).encode("utf-8")


class ValidationTests(unittest.TestCase):
    def test_validates_exactly_typed_fixture(self):
        fixture = synthetic_match()
        self.assertEqual(validate_match(wire(fixture)), fixture)

    def test_rejects_unknown_missing_or_wrongly_typed_manifest_fields(self):
        invalid_fields = {
            "account_id": "fixture-only",
            "schema_version": True,
            "match_id": "A" * 32,
            "provenance": "production",
            "build_sha": "b" * 39,
            "asset_sha256": "g" * 64,
            "seed": 42974,
            "tick_hz": 30.0,
            "turn_length": 0,
            "last_tick": MAX_TICK + 1,
            "complete": 1,
        }
        for field, value in invalid_fields.items():
            with self.subTest(field=field), self.assertRaises(ContractError):
                validate_match(wire({**synthetic_match(), field: value}))
        for missing in ("actions", "complete"):
            with self.subTest(missing=missing), self.assertRaises(ContractError):
                fixture = synthetic_match()
                del fixture[missing]
                validate_match(wire(fixture))

    def test_rejects_invalid_action_shapes(self):
        invalid_fields = {
            "tick": True,
            "action_index": 1,
            "seat": 1,
            "kind": "unrecognized",
            "builder_id": 0,
            "wisdom_ids": [],
            "player_name": "fixture-only",
        }
        for field, value in invalid_fields.items():
            with self.subTest(field=field), self.assertRaises(ContractError):
                fixture = synthetic_match()
                fixture["actions"][0][field] = value
                validate_match(wire(fixture))

    def test_rejects_invalid_wisdom_ids(self):
        for ids in ([False], [-1], [24], [1, 1], [23, 0], [0.0], "0"):
            with self.subTest(ids=ids), self.assertRaises(ContractError):
                fixture = synthetic_match()
                fixture["actions"][1]["wisdom_ids"] = ids
                validate_match(wire(fixture))

    def test_rejects_disordered_actions(self):
        fixture = synthetic_match()
        fixture["actions"][2], fixture["actions"][3] = (
            fixture["actions"][3], fixture["actions"][2]
        )
        with self.assertRaisesRegex(ContractError, "action ticks must be ordered"):
            validate_match(wire(fixture))

    def test_rejects_missing_or_repeated_pilot_actions(self):
        for index in range(len(synthetic_match()["actions"])):
            with self.subTest(index=index), self.assertRaises(ContractError):
                fixture = synthetic_match()
                del fixture["actions"][index]
                validate_match(wire(fixture))
        fixture = synthetic_match()
        fixture["actions"].append({**fixture["actions"][-1], "action_index": 1})
        with self.assertRaises(ContractError):
            validate_match(wire(fixture))

    def test_rejects_invalid_or_missing_endpoint_checkpoints(self):
        checkpoints = synthetic_match()["checkpoints"]
        invalid = [
            [],
            checkpoints[:1],
            checkpoints[1:],
            list(reversed(checkpoints)),
            [checkpoints[0], {**checkpoints[1], "tick": 5}],
            [checkpoints[0], {**checkpoints[1], "state_sha256": "d" * 63}],
            [checkpoints[0], {**checkpoints[1], "raw_state": {}}],
        ]
        for window in invalid:
            with self.subTest(window=window), self.assertRaises(ContractError):
                validate_match(wire({**synthetic_match(), "checkpoints": window}))

    def test_rejects_invalid_json_and_duplicate_nested_fields(self):
        encoded = wire(synthetic_match())
        invalid = [
            b"\xff",
            b"[" * 2000,
            encoded.replace(b"42973", b"NaN", 1),
            encoded.replace(b'"seat": 0', b'"seat": 0, "seat": 0', 1),
        ]
        for index, malformed in enumerate(invalid):
            with self.subTest(input_index=index), self.assertRaises(ContractError):
                validate_match(malformed)

    def test_rejects_excess_bytes_and_rows(self):
        with self.assertRaisesRegex(ContractError, "wire byte limit"):
            validate_match(b" " * (MAX_WIRE_BYTES + 1))
        for field, limit in (("actions", MAX_ACTIONS), ("checkpoints", MAX_CHECKPOINTS)):
            with self.subTest(field=field), self.assertRaisesRegex(ContractError, field):
                validate_match(wire({**synthetic_match(), field: [{}] * (limit + 1)}))

    def test_validation_errors_do_not_echo_unknown_values(self):
        with self.assertRaises(ContractError) as raised:
            validate_match(wire({**synthetic_match(), "example@example.com": "private"}))
        self.assertNotIn("example@example.com", str(raised.exception))
        self.assertNotIn("private", str(raised.exception))


class ProjectionTests(unittest.TestCase):
    def test_projected_rows_and_measurements(self):
        fixture = synthetic_match()
        input_bytes = wire(fixture, indent=2)
        ingest = LocalIngest()
        report = ingest.ingest(input_bytes, INGEST_DATE)
        self.assertTrue(report.inserted)
        self.assertEqual(report.input_wire_bytes, len(input_bytes))
        self.assertEqual(report.normalized_wire_bytes, len(wire(
            fixture, sort_keys=True, separators=(",", ":")
        )))
        self.assertLess(report.normalized_wire_bytes, report.input_wire_bytes)
        self.assertEqual(report.row_counts, {
            "matches": 1, "actions": 5, "checkpoints": 2, "seats": 1, "action_kinds": 5,
        })
        self.assertEqual(report.estimated_typed_logical_bytes, {
            "matches": 292, "actions": 682, "checkpoints": 338,
            "seats": 127, "action_kinds": 578,
        })
        match, = ingest.rows("matches")
        self.assertTrue(match["complete"])
        self.assertEqual(match["action_count"], len(ingest.rows("actions")))
        self.assertEqual(match["checkpoint_count"], len(ingest.rows("checkpoints")))
        for table, columns in TABLE_COLUMNS.items():
            for row in ingest.rows(table):
                self.assertEqual(set(row), set(columns))
                self.assertEqual(row["provenance"], "synthetic")
                self.assertEqual(row["ingest_date"], INGEST_DATE.isoformat())
        self.assertEqual(ingest.rows("seats")[0]["last_action_tick"], 3)
        self.assertEqual(ingest.rows("actions")[0]["builder_id"], 1)
        self.assertEqual(ingest.rows("actions")[1]["wisdom_ids"], [0, 23])

    def test_retry_and_conflict_keep_one_original_projection(self):
        ingest = LocalIngest()
        fixture = synthetic_match()
        first = ingest.ingest(wire(fixture), INGEST_DATE)
        original = ingest.rows("matches")
        retry = ingest.ingest(wire(fixture, indent=2, sort_keys=True), date(2026, 1, 12))
        self.assertFalse(retry.inserted)
        self.assertEqual(retry.row_counts, first.row_counts)
        self.assertEqual(retry.normalized_wire_bytes, first.normalized_wire_bytes)
        altered = deepcopy(fixture)
        altered["checkpoints"][1]["state_sha256"] = "f" * 64
        with self.assertRaisesRegex(ContractError, "match_id conflicts"):
            ingest.ingest(wire(altered), INGEST_DATE)
        self.assertEqual(ingest.rows("matches"), original)
        self.assertEqual(len(ingest.rows("checkpoints")), 2)

    def test_concurrent_retry_and_detached_rows(self):
        ingest = LocalIngest()
        encoded = wire(synthetic_match())
        with ThreadPoolExecutor(max_workers=4) as executor:
            reports = list(executor.map(lambda _: ingest.ingest(encoded, INGEST_DATE), range(8)))
        self.assertEqual(sum(report.inserted for report in reports), 1)
        exported = ingest.rows("actions")
        exported[1]["wisdom_ids"].clear()
        self.assertEqual(ingest.rows("actions")[1]["wisdom_ids"], [0, 23])

    def test_reconstructs_canonical_wire_from_sorted_typed_rows(self):
        fixture = synthetic_match()
        ingest = LocalIngest()
        ingest.ingest(wire(fixture, indent=2), INGEST_DATE)
        tables = ingest._matches[fixture["match_id"]]
        tables["actions"].reverse()
        tables["checkpoints"].reverse()
        expected = wire(fixture, sort_keys=True, separators=(",", ":"))
        self.assertEqual(ingest.reconstruct(fixture["match_id"]), expected)

    def test_reconstruction_rejects_missing_and_tampered_rows(self):
        fixture = synthetic_match()
        ingest = LocalIngest()
        match_id = fixture["match_id"]
        with self.assertRaisesRegex(ContractError, "no typed projection"):
            ingest.reconstruct(match_id)
        ingest.ingest(wire(fixture), INGEST_DATE)
        tables = ingest._matches[match_id]
        removed = tables["checkpoints"].pop()
        with self.assertRaisesRegex(ContractError, "typed row counts"):
            ingest.reconstruct(match_id)
        tables["checkpoints"].append({**removed, "state_sha256": "f" * 64})
        with self.assertRaisesRegex(ContractError, "manifest digest"):
            ingest.reconstruct(match_id)

    def test_rejects_mixed_and_inapplicable_typed_columns(self):
        for table, key, value in (
            ("actions", "match_id", "d" * 32),
            ("actions", "build_sha", "d" * 40),
            ("checkpoints", "ingest_date", "2026-01-12"),
            ("checkpoints", "provenance", "live"),
            ("actions", "wisdom_ids", [7]),
            ("actions", "free_text", "invalid"),
        ):
            with self.subTest(table=table, column=key):
                fixture = synthetic_match()
                ingest = LocalIngest()
                ingest.ingest(wire(fixture), INGEST_DATE)
                match_id = fixture["match_id"]
                ingest._matches[match_id][table][0][key] = value
                with self.assertRaises(ContractError):
                    ingest.reconstruct(match_id)

    def test_typed_byte_limit_prevents_insert(self):
        ingest = LocalIngest()
        with patch("telemetry_contract.MAX_TYPED_LOGICAL_BYTES", 1):
            with self.assertRaisesRegex(ContractError, "typed logical byte limit"):
                ingest.ingest(wire(synthetic_match()), INGEST_DATE)
        self.assertEqual(ingest.rows("matches"), [])

    def test_file_api_and_cli(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "match.json"
            fixture = synthetic_match()
            path.write_bytes(wire(fixture))
            self.assertEqual(load_match(path), fixture)
            result = subprocess.run([
                sys.executable, str(Path(__file__).with_name("telemetry_contract.py")),
                str(path), "--ingest-date", INGEST_DATE.isoformat(),
            ], capture_output=True, text=True, check=True)
            report = json.loads(result.stdout)
            self.assertTrue(report["inserted"])
            self.assertFalse(report["retry_inserted"])

    def test_sql_columns_match_local_projection(self):
        sql_path = Path(__file__).with_name("telemetry_sql") / "tables.sql"
        ddl = sql_path.read_text(encoding="utf-8")
        for table, columns in TABLE_COLUMNS.items():
            with self.subTest(table=table):
                block = re.search(
                    r"telemetry_preview\." + table + r"\x60 \(\n(.*?)\n\)\n"
                    r"PARTITION BY ingest_date\nCLUSTER BY [^\n]+\n"
                    r"OPTIONS \(require_partition_filter = TRUE\);",
                    ddl, re.DOTALL,
                )
                self.assertIsNotNone(block)
                declarations = dict(re.findall(r"^  (\w+) ([A-Z0-9<>]+)", block[1], re.MULTILINE))
                self.assertEqual(declarations, columns)


if __name__ == "__main__":
    unittest.main()
