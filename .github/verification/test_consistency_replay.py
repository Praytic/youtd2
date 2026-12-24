import os
from pathlib import Path
import tempfile
import unittest

from lockstep_replay import check_trace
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

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_tlc_rejects_incorrect_reported_queue_length(self):
        trace = self.trace(LOG.replace("slot_length=1", "slot_length=0"))
        with self.assertRaisesRegex(ValueError, "deadlock at record 1"):
            check_trace("Consistency", trace, Path(os.environ["TLA2TOOLS_JAR"]))

    def test_multiline_declarations(self):
        for text, declaration in (("func emit(\n\tx: int,\n) -> void:\n\tpass\n", "func emit"),
                                  ("enum State {\n\tRUNNING,\n}\n", "enum State")):
            self.assertEqual(text, extract(text + "func next():\n\tpass\n", declaration))
