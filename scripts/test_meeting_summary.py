import unittest
from meeting_summary import chunks, validate


class SummaryTests(unittest.TestCase):
    lines = [dict(start=2, text="决定上线"), dict(start=5, text="待确认")]

    def test_chunks_preserve_indices(self):
        self.assertEqual(list(chunks(self.lines, 5)), [{0: "决定上线"}, {1: "待确认"}])

    def test_reference_check(self):
        for raw in ('[{"id":1,"kind":"讨论","text":"test"}]', '[]', 'not json',
                    '[{"id":true,"kind":"讨论","text":"test"}]'):
            with self.assertRaises(ValueError):
                validate(raw, {0: "决定上线"}, self.lines)

    def test_times_come_from_source(self):
        result = validate('[{"id":0,"kind":"决定","text":"上线","start":999}]',
                          {0: "决定上线"}, self.lines)
        self.assertEqual(result, [dict(index=0, kind="决定", text="上线")])
