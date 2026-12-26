import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np

import nexus_transcribe as worker


class Engine:
    def speech(self, samples):
        return [(0.1, 0.6)]

    def text(self, clip):
        return "Nexus"


def part(role, start):
    return dict(role=role, name=f"{role}-00000.m4a", start=start, end=start + 1)


def run(parts):
    return worker.transcribe(Path("."), dict(version=1, state="finished", parts=parts), Engine(), "ffmpeg")


class WorkerTests(unittest.TestCase):
    @patch("nexus_transcribe.decode")
    def test_silence_does_not_enter_asr(self, decode):
        decode.side_effect = [np.ones(worker.RATE), np.zeros(worker.RATE)]
        result = run([part("mic", 15.2), part("remote", 15)])
        self.assertEqual(result["tracks"]["remote"], worker.SILENT)
        self.assertEqual(len(result["segments"]), 1)
        self.assertEqual(result["segments"][0]["start"], 0.3)

    @patch("nexus_transcribe.decode")
    def test_two_tracks_and_gap(self, decode):
        decode.return_value = np.ones(worker.RATE)
        result = run([part("mic", 18), part("remote", 15), part("mic", 16)])
        self.assertEqual([s["start"] for s in result["segments"]], [0.1, 1.1, 3.1])
        self.assertEqual(result["segments"][0]["role"], "remote")

    @patch("nexus_transcribe.decode")
    def test_import_keeps_offsets_and_source(self, decode):
        decode.return_value = np.ones(worker.RATE)
        manifest = dict(version=1, state="finished", bundle="Imported",
                        parts=[dict(role="import", name="review.m4a", start=0, end=123)])
        result = worker.transcribe(Path("."), manifest, Engine(), "ffmpeg")
        self.assertEqual(list(result["tracks"]), ["import"])
        self.assertEqual([s["start"] for s in result["segments"]], [0.1, 120.1])

    def test_invalid_path(self):
        with self.assertRaises(ValueError):
            run([dict(part("mic", 1), name="../other.m4a")])

    def test_repetition_and_grouping(self):
        self.assertNotIn("重复词", worker.clean("重复词" * 9, 10))
        self.assertEqual(worker.groups([dict(start=1, end=2), dict(start=3, end=4),
                                        dict(start=5, end=25)]), [[1, 4], [5, 25]])

    def test_unfinished(self):
        with self.assertRaises(ValueError):
            worker.transcribe(Path("."), dict(version=1, state="recording"), Engine(), "ffmpeg")


if __name__ == "__main__":
    unittest.main()
