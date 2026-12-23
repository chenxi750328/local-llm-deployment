import unittest
from kv_lanes import LaneError, LaneSwitcher, common_prefix


class PlanTests(unittest.TestCase):
    def test_first_fill_uses_the_whole_prompt(self):
        sw = LaneSwitcher(3)
        plan = sw.plan(1, [1, 2, 3])
        self.assertEqual(plan.action, "prefill")
        self.assertEqual(plan.new_tokens, [1, 2, 3])
        self.assertEqual(plan.reused, 0)
        self.assertTrue(plan.recomputes_prefix)

    def test_switch_restores_and_prefills_only_the_suffix(self):
        sw = LaneSwitcher(3)
        sw.commit(0, [1, 2, 3, 4], b"state-a")
        sw.commit(1, [9, 8], b"state-b")
        plan = sw.plan(0, [1, 2, 3, 4, 5, 6])
        self.assertEqual(plan.action, "restore")
        self.assertEqual(plan.state, b"state-a")
        self.assertEqual(plan.new_tokens, [5, 6])
        self.assertEqual(plan.reused, 4)
        self.assertFalse(plan.recomputes_prefix)

    def test_same_lane_extend_does_not_restore(self):
        sw = LaneSwitcher(3)
        sw.commit(0, [1, 2], b"state-a")
        plan = sw.plan(0, [1, 2, 7])
        self.assertEqual(plan.action, "extend")
        self.assertIsNone(plan.state)
        self.assertEqual(plan.new_tokens, [7])

    def test_diverged_prefix_prefills_again(self):
        sw = LaneSwitcher(3)
        sw.commit(0, [1, 2, 3], b"state-a")
        plan = sw.plan(0, [1, 9, 3])
        self.assertEqual(plan.action, "prefill")
        self.assertEqual(plan.new_tokens, [1, 9, 3])
        self.assertEqual(plan.reused, 0)

    def test_park_updates_bytes_without_changing_tokens(self):
        sw = LaneSwitcher(3)
        sw.commit(2, [4, 5], b"old")
        sw.park_active(b"newer-and-longer")
        self.assertEqual(sw.lanes[2].state, b"newer-and-longer")
        self.assertEqual(sw.lanes[2].tokens, [4, 5])
        self.assertEqual(sw.bytes_resident(), len(b"newer-and-longer"))

    def test_three_lanes_stay_independent(self):
        sw = LaneSwitcher(3)
        for i in range(3):
            sw.commit(i, [i], bytes([i + 1]))
        self.assertEqual(sw.bytes_resident(), 3)
        plan = sw.plan(2, [2, 8])
        self.assertEqual(plan.action, "extend")
        self.assertEqual(plan.new_tokens, [8])
        self.assertEqual(sw.lanes[2].state, bytes([3]))
        self.assertEqual(sw.plan(0, [0, 8]).state, bytes([1]))

    def test_bad_lane(self):
        sw = LaneSwitcher(3)
        with self.assertRaises(LaneError):
            sw.plan(3, [1])

    def test_partial_overlap_does_not_restore_a_longer_kv(self):
        sw = LaneSwitcher(3)
        sw.commit(0, [1, 2, 3, 4], b"full")
        plan = sw.plan(0, [1, 2, 9])
        self.assertEqual(plan.action, "prefill")
        self.assertEqual(plan.new_tokens, [1, 2, 9])
        self.assertIsNone(plan.state)

    def test_common_prefix(self):
        self.assertEqual(common_prefix([1, 2, 3], [1, 2, 9]), 2)
        self.assertEqual(common_prefix([], [1]), 0)


if __name__ == "__main__":
    unittest.main()
