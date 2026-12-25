"""Slumbering Parasite trace framing and semantic counterexamples."""

import os
from pathlib import Path
import unittest

from lockstep_replay import check_trace
import parasite_scenario
import tlc


def sample():
    """Godot observations with both strikes, neither strike or only the first."""
    lines = []
    for tier, snapshots in enumerate((
        [(10255, 0, 0), (10630, 0, 0), (10630, 0, 0),
         (10375, 1, 10630), (10000, 2, 10375), (10000, 2, 10375)],
        [(10450, 0, 0), (10756, 0, 0), (10756, 0, 0),
         (10306, 1, 10756), (10000, 2, 10306), (10000, 2, 10306)],
        [(10560, 0, 0)] + [(11120, 0, 0)] * 5,
        [(10640, 0, 0), (11048, 0, 0), (11048, 0, 0)] + [(10408, 1, 11048)] * 3,
    ), 1):
        target = tier + 10
        lines.extend([
            f"unit_buff_added target_uid={tier} buff_type=-triggers_bt buff_list_size=1 buff_map_size=1",
            f"buff_applied caster_uid={tier} target_uid={tier} buff_type=-triggers_bt level=0 time=-1 result=created",
            f"unit_buff_added target_uid={target} buff_type=-parasite_bt buff_list_size=1 buff_map_size=1",
        ])
        for sec, (nature, count, seen) in enumerate(snapshots):
            if sec < 2:
                result = "created" if sec == 0 else "refreshed"
                lines.append(f"buff_applied caster_uid={tier} target_uid={target} "
                             f"buff_type=-parasite_bt level=0 time=1.5 result={result}")
            lines.append(f"parasite tier={tier} sec={sec} nature={nature} strikes={count} seen={seen}")
    return lines


class ParasiteReplayTest(unittest.TestCase):
    def test_towers_suite(self):
        checks = [check for check in tlc.suite() if check.config.startswith("Parasite")]
        self.assertCountEqual(checks, [
            tlc.Check("Towers", "Parasite", "Parasite"),
            tlc.Check("Towers", "ParasiteTrace", "ParasiteTrace"),
            tlc.Check("Towers", "ParasiteTraceBad", "ParasiteTrace", record=4),
        ])

    def test_requires_complete_ordered_observations(self):
        lines = sample()
        self.assertEqual(24, len(parasite_scenario.convert(lines)))
        for i in range(len(lines)):
            with self.subTest(missing=i), self.assertRaises(ValueError):
                parasite_scenario.convert(lines[:i] + lines[i + 1:])
        with self.assertRaises(ValueError):
            parasite_scenario.convert(lines + lines[-1:])
        for old, new in (("refreshed", "created"), ("target_uid=11", "target_uid=12"),
                         ("sec=2", "sec=3"), ("nature=10255", "nature=1+2")):
            with self.subTest(field=old), self.assertRaises(ValueError):
                parasite_scenario.convert([line.replace(old, new) for line in lines])

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_tlc_rejects_early_cleanup_and_invalid_target_strike(self):
        def replay(lines):
            trace = "<<" + ",\n".join(parasite_scenario.convert(lines)) + ">>"
            check_trace("Parasite", trace, Path(os.environ["TLA2TOOLS_JAR"]))

        replay(sample())
        for old, new, record in (("nature=10375", "nature=10000", 4),
                                 ("tier=3 sec=3 nature=11120 strikes=0",
                                  "tier=3 sec=3 nature=11120 strikes=1", 16)):
            with self.subTest(record=record), self.assertRaisesRegex(ValueError, f"deadlock at record {record}\n"):
                replay([line.replace(old, new) for line in sample()])
