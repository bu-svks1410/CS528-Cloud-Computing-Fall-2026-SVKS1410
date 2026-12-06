import unittest
from run import summary


def sample(t, zone="b", error=None):
    return dict(
        sent=t,
        received=t + 0.2,
        zone="us-central1-" + zone,
        status=200 if not error else None,
        error=error,
    )


class TimingTests(unittest.TestCase):
    def test_transient(self):
        rows = [
            sample(-2, "a"),
            sample(-1),
            sample(1),
            sample(2, "a"),
            sample(3, error="timed out"),
        ]
        result = summary(rows + [sample(t) for t in range(4, 19)], 0)
        self.assertEqual(result["elapsed_seconds"], 4.2)
        self.assertEqual(result["timeouts"], 1)
        self.assertTrue(result["within_60_seconds"])

    def test_short(self):
        self.assertIsNone(summary([sample(t) for t in range(9)], 0)["elapsed_seconds"])

    def test_late(self):
        self.assertFalse(
            summary([sample(t) for t in range(61, 75)], 0)["within_60_seconds"]
        )
