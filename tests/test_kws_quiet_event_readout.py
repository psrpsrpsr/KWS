"""Checks at the score, timestamp and action boundaries of software-only event replay."""
import unittest

import numpy as np

from scripts.research.kws_quiet_event_decoders import Rule, decode
from scripts.research.kws_quiet_event_scoring import score_session, summarize
from scripts.research.kws_silence_experiment import events


class QuietEventReadoutTest(unittest.TestCase):
    def test_three_matches_archived_clock_and_cooldown(self):
        rng = np.random.default_rng(29)
        scores = rng.integers(-128, 128, (505, 12), dtype=np.int16).astype(np.int8)
        scores[50:199] = -128
        scores[50:199, 6] = 127
        times = np.arange(len(scores)) / 100 + .0160625
        valid = np.ones(len(scores), dtype=bool)
        valid[[53,102,103,104]] = False
        expected = events(dict(logits=scores.T,valid=valid),times)
        actual = decode(scores,valid,Rule("three",4),times)
        self.assertEqual(expected,[(times[i],k) for i,k in actual])

    def test_window_ranks_all_classes_and_breaks_at_sleep(self):
        scores = np.full((12,12),-127,dtype=np.int8)
        scores[:,7] = 110
        scores[:3,4] = 120
        scores[3:5,6] = 120
        valid = np.ones(12,dtype=bool)
        valid[5] = False
        self.assertEqual(decode(scores[:5],valid[:5],Rule("sum",4)),[(4,7)])
        scores[6:,1] = 127
        self.assertEqual(decode(scores,valid,Rule("sum",4)),[(4,7)])

    def test_window_boundaries_and_first_action(self):
        row = dict(id="test",kind="keywords",pcm_samples=3*16000,
                   a_label=1,a_source="x.wav",a_speaker="a",
                   a_active_start_seconds=.3,a_active_end_seconds=.8,
                   b_label=7,b_source="on.wav",b_speaker="b",
                   b_active_start_seconds=1.2,b_active_end_seconds=1.8)
        times = np.arange(300)/100
        obs = score_session(row,times,[(110,5),(120,6),(230,7)])
        self.assertEqual(obs["targets"][0]["status"],"first_wrong")
        self.assertEqual(obs["oov"][0]["events"],1)
        self.assertEqual(obs["targets"][0]["first_correct_end_ms"],500.)
        self.assertEqual(summarize([obs])["ever_correct_missed"],0)
        self.assertEqual(score_session(row,times,[(230,7)])["targets"][0]["status"],"first_correct_ontime")
        self.assertEqual(score_session(row,times,[(231,7)])["targets"][0]["status"],"first_correct_late")
        self.assertEqual(score_session(row,times,[])["targets"][0]["status"],"no_event")


if __name__ == "__main__":
    unittest.main()
