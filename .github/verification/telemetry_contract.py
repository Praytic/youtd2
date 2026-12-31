"""Validate and project the synthetic YouTD2 replay pilot into typed rows."""

import argparse
from copy import deepcopy
from dataclasses import dataclass
from datetime import date, datetime, timezone
import hashlib
import json
from pathlib import Path
import re
from threading import Lock


MAX_WIRE_BYTES = 1024 * 1024
MAX_TYPED_LOGICAL_BYTES = 1024 * 1024
MAX_TICK = 10000
MAX_ACTIONS = 5
MAX_CHECKPOINTS = 4096
MAX_WISDOM_ID = 23
PILOT_ACTION_ORDER = (
    "select_builder", "select_wisdom_upgrades", "ready", "pause", "unpause",
)

MATCH_FIELDS = {
    "schema_version", "match_id", "provenance", "build_sha", "asset_sha256",
    "seed", "tick_hz", "turn_length", "last_tick", "complete",
    "actions", "checkpoints",
}
ACTION_FIELDS = {"tick", "action_index", "seat", "kind"}
ACTION_ARGUMENTS = {
    "select_builder": {"builder_id"},
    "ready": set(),
    "pause": set(),
    "unpause": set(),
    "select_wisdom_upgrades": {"wisdom_ids"},
}

COMMON_COLUMNS = {
    "ingest_date": "DATE",
    "match_id": "STRING",
    "provenance": "STRING",
    "build_sha": "STRING",
}
TABLE_COLUMNS = {
    "matches": {
        **COMMON_COLUMNS,
        "schema_version": "INT64",
        "asset_sha256": "STRING",
        "seed": "INT64",
        "tick_hz": "INT64",
        "turn_length": "INT64",
        "last_tick": "INT64",
        "complete": "BOOL",
        "action_count": "INT64",
        "checkpoint_count": "INT64",
        "normalized_wire_bytes": "INT64",
        "content_sha256": "STRING",
    },
    "actions": {
        **COMMON_COLUMNS,
        "tick": "INT64",
        "action_index": "INT64",
        "seat": "INT64",
        "kind": "STRING",
        "builder_id": "INT64",
        "wisdom_ids": "ARRAY<INT64>",
    },
    "checkpoints": {
        **COMMON_COLUMNS,
        "tick": "INT64",
        "state_sha256": "STRING",
    },
    "seats": {
        **COMMON_COLUMNS,
        "seat": "INT64",
        "action_count": "INT64",
        "first_action_tick": "INT64",
        "last_action_tick": "INT64",
    },
    "action_kinds": {
        **COMMON_COLUMNS,
        "kind": "STRING",
        "action_count": "INT64",
    },
}


class ContractError(ValueError):
    """The input is outside the complete synthetic-v1 contract."""


def _require(condition, message):
    if not condition:
        raise ContractError(message)


def _exact_object(value, fields, label):
    _require(type(value) is dict and value.keys() == fields,
             f"{label} has missing or unexpected fields")


def _integer(value, minimum, maximum, label):
    _require(type(value) is int and minimum <= value <= maximum,
             f"{label} is outside its integer range")


def _hex(value, length, label):
    _require(type(value) is str and re.fullmatch(rf"[0-9a-f]{{{length}}}", value),
             f"{label} must be {length} lowercase hex digits")


def _array(value, minimum, maximum, label):
    _require(type(value) is list and minimum <= len(value) <= maximum,
             f"{label} is outside its array length limit")


def _unique_object(pairs):
    obj = dict(pairs)
    _require(len(obj) == len(pairs), "duplicate object field")
    return obj


def _reject_constant(_value):
    raise ContractError("invalid JSON number")


def _validate_match(match):
    _exact_object(match, MATCH_FIELDS, "match")
    _integer(match["schema_version"], 1, 1, "schema_version")
    _hex(match["match_id"], 32, "match_id")
    _require(match["provenance"] == "synthetic", "match must be synthetic")
    _hex(match["build_sha"], 40, "build_sha")
    _hex(match["asset_sha256"], 64, "asset_sha256")
    _integer(match["seed"], 42973, 42973, "seed")
    _integer(match["tick_hz"], 30, 30, "tick_hz")
    _integer(match["turn_length"], 1, 1, "turn_length")
    _require(match["complete"] is True, "match must be complete")
    last_tick = match["last_tick"]
    _integer(last_tick, 0, MAX_TICK, "last_tick")

    actions = match["actions"]
    _array(actions, 0, MAX_ACTIONS, "actions")
    prior_tick = -1
    prior_index = -1
    kinds = []
    for action in actions:
        _require(type(action) is dict, "action must be an object")
        kind = action.get("kind")
        _require(type(kind) is str and kind in ACTION_ARGUMENTS, "unknown action kind")
        _exact_object(action, ACTION_FIELDS | ACTION_ARGUMENTS[kind], "action")
        tick = action["tick"]
        index = action["action_index"]
        _integer(tick, 0, last_tick, "action tick")
        next_index = prior_index + 1 if tick == prior_tick else 0
        _integer(index, next_index, next_index, "action_index")
        _require(tick >= prior_tick, "action ticks must be ordered")
        _integer(action["seat"], 0, 0, "action seat")
        if kind == "select_builder":
            _integer(action["builder_id"], 1, 1, "builder_id")
        if kind == "select_wisdom_upgrades":
            ids = action["wisdom_ids"]
            _array(ids, 0, MAX_WISDOM_ID + 1, "wisdom_ids")
            previous_id = -1
            for wisdom_id in ids:
                _integer(wisdom_id, previous_id + 1, MAX_WISDOM_ID, "wisdom_id")
                previous_id = wisdom_id
        kinds.append(kind)
        prior_tick, prior_index = tick, index
    _require(tuple(kinds) == PILOT_ACTION_ORDER,
             "match must record the full pilot action sequence")

    validate_checkpoints(match["checkpoints"], last_tick)


def validate_checkpoints(checkpoints, last_tick):
    _array(checkpoints, 1, MAX_CHECKPOINTS, "checkpoints")
    prior_tick = -1
    for checkpoint in checkpoints:
        _exact_object(checkpoint, {"tick", "state_sha256"}, "checkpoint")
        tick = checkpoint["tick"]
        _integer(tick, prior_tick + 1, last_tick, "checkpoint tick")
        _hex(checkpoint["state_sha256"], 64, "state_sha256")
        prior_tick = tick
    _require(checkpoints[0]["tick"] == 0 and prior_tick == last_tick,
             "checkpoints must include tick 0 and last_tick")


def validate_match(wire: bytes) -> dict:
    """Parse bounded UTF-8 JSON and return a validated synthetic match."""
    _require(len(wire) <= MAX_WIRE_BYTES, "match exceeds wire byte limit")
    try:
        match = json.loads(wire.decode("utf-8"),
                           object_pairs_hook=_unique_object,
                           parse_constant=_reject_constant)
    except ContractError:
        raise
    except (ValueError, RecursionError):
        raise ContractError("match must be valid UTF-8 JSON") from None
    _validate_match(match)
    return match


def _canonical_wire(match):
    return json.dumps(match, sort_keys=True, separators=(",", ":")).encode("utf-8")


def _read_match(path: Path) -> bytes:
    with path.open("rb") as source:
        return source.read(MAX_WIRE_BYTES + 1)


def load_match(path: Path) -> dict:
    """Load and validate a synthetic match file."""
    return validate_match(_read_match(path))


def _logical_bytes(columns, row):
    # BigQuery logical widths for these types, excluding any storage overhead.
    total = 0
    for field, kind in columns.items():
        value = row[field]
        if value is None:
            continue
        if kind == "STRING":
            total += 2 + len(value.encode("utf-8"))
        elif kind == "ARRAY<INT64>":
            total += 8 * len(value)
        elif kind == "BOOL":
            total += 1
        else:
            total += 8  # DATE and INT64
    return total


def _project(match, ingest_date, digest, normalized_wire_bytes):
    common = {
        "ingest_date": ingest_date.isoformat(),
        "match_id": match["match_id"],
        "provenance": match["provenance"],
        "build_sha": match["build_sha"],
    }
    actions = match["actions"]
    counts = {kind: 0 for kind in ACTION_ARGUMENTS}
    for action in actions:
        counts[action["kind"]] += 1
    return {
        "matches": [{
            **common,
            "schema_version": match["schema_version"],
            "asset_sha256": match["asset_sha256"],
            "seed": match["seed"],
            "tick_hz": match["tick_hz"],
            "turn_length": match["turn_length"],
            "last_tick": match["last_tick"],
            "complete": match["complete"],
            "action_count": len(actions),
            "checkpoint_count": len(match["checkpoints"]),
            "normalized_wire_bytes": normalized_wire_bytes,
            "content_sha256": digest,
        }],
        "actions": [
            {**common, "builder_id": None, "wisdom_ids": [], **action}
            for action in actions
        ],
        "checkpoints": [{**common, **checkpoint} for checkpoint in match["checkpoints"]],
        "seats": [{
            **common,
            "seat": 0,
            "action_count": len(actions),
            "first_action_tick": actions[0]["tick"] if actions else None,
            "last_action_tick": actions[-1]["tick"] if actions else None,
        }],
        "action_kinds": [
            {**common, "kind": kind, "action_count": count}
            for kind, count in counts.items() if count
        ],
    }


@dataclass(frozen=True)
class IngestResult:
    inserted: bool
    input_wire_bytes: int
    normalized_wire_bytes: int
    estimated_typed_logical_bytes: dict[str, int]
    row_counts: dict[str, int]


class LocalIngest:
    """Process-local proof. A match and all its rows become visible together."""

    def __init__(self):
        self._matches = {}
        self._lock = Lock()

    def ingest(self, wire: bytes, ingest_date: date) -> IngestResult:
        _require(type(ingest_date) is date, "ingest_date must be a date")
        match = validate_match(wire)
        normalized = _canonical_wire(match)
        digest = hashlib.sha256(normalized).hexdigest()
        match_id = match["match_id"]
        with self._lock:
            tables = self._matches.get(match_id)
            inserted = tables is None
            if inserted:
                tables = _project(match, ingest_date, digest, len(normalized))
            else:
                _require(tables["matches"][0]["content_sha256"] == digest,
                         "match_id conflicts with previously ingested content")
            logical_bytes = {
                table: sum(_logical_bytes(TABLE_COLUMNS[table], row) for row in rows)
                for table, rows in tables.items()
            }
            _require(sum(logical_bytes.values()) <= MAX_TYPED_LOGICAL_BYTES,
                     "match exceeds estimated typed logical byte limit")
            if inserted:
                self._matches[match_id] = tables
        return IngestResult(
            inserted=inserted,
            input_wire_bytes=len(wire),
            normalized_wire_bytes=len(normalized),
            estimated_typed_logical_bytes=logical_bytes,
            row_counts={table: len(rows) for table, rows in tables.items()},
        )

    def reconstruct(self, match_id: str) -> bytes:
        """Rebuild replay wire from the typed manifest, actions and checkpoints."""
        with self._lock:
            tables = self._matches.get(match_id)
            _require(tables is not None, "match_id has no typed projection")
            _require(len(tables["matches"]) == 1, "expected one typed manifest")
            manifest = tables["matches"][0]
            _exact_object(manifest, set(TABLE_COLUMNS["matches"]), "typed manifest")
            _require(manifest["match_id"] == match_id, "wrong manifest identity")
            for table in ("actions", "checkpoints"):
                for row in tables[table]:
                    _exact_object(row, set(TABLE_COLUMNS[table]), "typed row")
                    _require(all(row[key] == manifest[key] for key in COMMON_COLUMNS),
                             "typed row does not belong to manifest")
            action_rows = sorted(tables["actions"], key=lambda row: (row["tick"], row["action_index"]))
            checkpoint_rows = sorted(tables["checkpoints"], key=lambda row: row["tick"])
            _require(len(action_rows) == manifest["action_count"]
                     and len(checkpoint_rows) == manifest["checkpoint_count"],
                     "typed row counts do not match the manifest")
            match = {field: manifest[field] for field in MATCH_FIELDS - {"actions", "checkpoints"}}
            actions = []
            for row in action_rows:
                kind = row["kind"]
                _require(type(kind) is str and kind in ACTION_ARGUMENTS, "unknown action kind")
                _require(kind == "select_builder" or row["builder_id"] is None,
                         "unexpected builder column")
                _require(kind == "select_wisdom_upgrades" or row["wisdom_ids"] == [],
                         "unexpected wisdom column")
                fields = ACTION_FIELDS | ACTION_ARGUMENTS[kind]
                actions.append({field: row[field] for field in fields})
            match["actions"] = actions
            match["checkpoints"] = [
                {"tick": row["tick"], "state_sha256": row["state_sha256"]}
                for row in checkpoint_rows
            ]
            _validate_match(match)
            normalized = _canonical_wire(match)
            _require(len(normalized) == manifest["normalized_wire_bytes"]
                     and hashlib.sha256(normalized).hexdigest() == manifest["content_sha256"],
                     "typed projection does not match the manifest digest")
            return normalized

    def rows(self, table: str) -> list[dict]:
        """Return a snapshot of one projected table."""
        if table not in TABLE_COLUMNS:
            raise KeyError(table)
        with self._lock:
            return deepcopy([row for tables in self._matches.values() for row in tables[table]])


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("match", type=Path)
    parser.add_argument(
        "--ingest-date",
        type=date.fromisoformat,
        default=datetime.now(timezone.utc).date(),
        help="UTC ingestion date, YYYY-MM-DD",
    )
    args = parser.parse_args(argv)
    try:
        wire = _read_match(args.match)
        store = LocalIngest()
        first = store.ingest(wire, args.ingest_date)
        retry = store.ingest(wire, args.ingest_date)
    except OSError:
        parser.error("could not read match file")
    except ContractError as error:
        parser.error(str(error))
    print(json.dumps({
        "inserted": first.inserted,
        "retry_inserted": retry.inserted,
        "input_wire_bytes": first.input_wire_bytes,
        "normalized_wire_bytes": first.normalized_wire_bytes,
        "estimated_typed_logical_bytes": first.estimated_typed_logical_bytes,
        "row_counts": first.row_counts,
    }, sort_keys=True))


if __name__ == "__main__":
    main()
