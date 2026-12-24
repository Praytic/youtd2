import os
from pathlib import Path
import tempfile
import unittest

from lockstep_replay import check_trace
from network_scenario import desync
from record_lockstep import extract
from simulate import convert


LOG = """action_appended tick=0 player_id=1 action_type=5 slot_length=1
timeslot_sealed tick=0 action_count=1 actions=0:1:5
timeslots_received tick=0 player_id=1 batch_count=1 batch_ticks=0
tick_executed tick=0 action_count=1 actions=0:1:5 paused=false
checksum_sent tick=0 checksum=7b98d2564df78c56a60805f6e8e11a86
timeslots_received tick=0 player_id=2 batch_count=1 batch_ticks=0
tick_executed tick=0 action_count=1 actions=0:1:5 paused=false
checksum_sent tick=0 checksum=7b98d2564df78c56a60805f6e8e11a86
checksums_verified tick=0 mismatch_found=false desynced_count=0 desynced_player_ids= indicator_player_id=-1
"""

DESYNC = (
    LOG.splitlines()[:7]
    + ["checksum_sent tick=0 checksum=8b98d2564df78c56a60805f6e8e11a86",
       "checksums_verified tick=0 mismatch_found=true desynced_count=1 desynced_player_ids=2 indicator_player_id=1",
       "desync_notification_received tick=0 player_id=1",
       "desync_notification_received tick=0 player_id=2"]
)


class ConsistencyTest(unittest.TestCase):
    def trace(self, data):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "sim_trace.log"
            log.write_bytes(data.encode("ascii"))
            return convert(log, "Consistency")

    def test_execution_requires_both_clients_and_matching_checksums(self):
        self.assertEqual(2, self.trace(LOG).count('"tick_executed"'))
        for data in ("", LOG[:-1], LOG + LOG, LOG.replace("player_id=2", "player_id=1"),
                     LOG.replace("0:1:5", "0:1:2", 1), LOG.replace("checksum=7", "checksum=8", 1),
                     LOG.replace("paused=false", "paused=true"), LOG.replace("mismatch_found=false", "mismatch_found=true")):
            with self.subTest(data=data), self.assertRaises(ValueError):
                self.trace(data)

    def test_desync_requires_mismatch_and_both_notifications(self):
        self.assertEqual(4, len(desync(DESYNC)))
        for index, wrong in (
            (7, DESYNC[4]),
            (8, DESYNC[8].replace("mismatch_found=true", "mismatch_found=false")),
            (8, DESYNC[8].replace("desynced_player_ids=2", "desynced_player_ids=1")),
            (8, DESYNC[8].replace("indicator_player_id=1", "indicator_player_id=-1")),
            (9, DESYNC[9].replace("tick=0", "tick=1")),
            (10, DESYNC[9]),
            (10, None),
        ):
            lines = DESYNC[:index] + ([] if wrong is None else [wrong]) + DESYNC[index + 1:]
            with self.subTest(index=index, wrong=wrong), self.assertRaises(ValueError):
                desync(lines)

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_tlc_rejects_incorrect_reported_queue_length(self):
        trace = self.trace(LOG.replace("slot_length=1", "slot_length=0"))
        with self.assertRaisesRegex(ValueError, "deadlock at record 1"):
            check_trace("Consistency", trace, Path(os.environ["TLA2TOOLS_JAR"]))

    def test_multiline_declarations(self):
        for text, declaration in (("func emit(\n\tx: int,\n) -> void:\n\tpass\n", "func emit"),
                                  ("enum State {\n\tRUNNING,\n}\n", "enum State")):
            self.assertEqual(text, extract(text + "func next():\n\tpass\n", declaration))
