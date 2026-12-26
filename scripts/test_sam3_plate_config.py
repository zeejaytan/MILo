import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import measure_base
import sam3_masks


class Sam3PlateConfigTests(unittest.TestCase):
    def test_gray_plate_config_uses_rectangular_metal_plate_top1(self):
        self.assertEqual(
            sam3_masks.base_prompt_config("gray", 0.3),
            (["rectangular metal plate"], 0.5, 1),
        )
        self.assertEqual(
            sam3_masks.base_prompt_config("gray", 0.65),
            (["rectangular metal plate"], 0.65, 1),
        )

    def test_blue_plate_config_unchanged(self):
        self.assertEqual(
            sam3_masks.base_prompt_config("blue", 0.3),
            (sam3_masks.BASE_PROMPTS, 0.3, None),
        )

    def test_combine_instance_masks_unions_all_when_unlimited(self):
        m = np.zeros((2, 4, 4), dtype=np.float32)
        m[0, 0, 0] = 1.0
        m[1, 3, 3] = 1.0
        combined, count, best = sam3_masks.combine_instance_masks(m, [0.4, 0.8])
        self.assertEqual(count, 2)
        self.assertAlmostEqual(best, 0.8)
        self.assertTrue(combined[0, 0])
        self.assertTrue(combined[3, 3])
        self.assertEqual(int(combined.sum()), 2)

    def test_combine_instance_masks_keeps_highest_scoring_unsorted(self):
        m = np.zeros((3, 1, 4, 4), dtype=np.float32)
        m[0, 0, 0, 0] = 1.0
        m[1, 0, 1, 1] = 1.0
        m[2, 0, 2, 2] = 1.0
        combined, count, best = sam3_masks.combine_instance_masks(
            m, [0.35, 0.88, 0.51], max_instances=1
        )
        self.assertEqual(count, 1)
        self.assertAlmostEqual(best, 0.88)
        self.assertFalse(combined[0, 0])
        self.assertTrue(combined[1, 1])
        self.assertFalse(combined[2, 2])
        self.assertEqual(int(combined.sum()), 1)

    def test_combine_instance_masks_handles_empty(self):
        self.assertEqual(sam3_masks.combine_instance_masks(None, None), (None, 0, 0.0))
        self.assertEqual(
            sam3_masks.combine_instance_masks(np.zeros((0, 4, 4)), []),
            (None, 0, 0.0),
        )

    def test_measure_base_plate_prompt_config(self):
        self.assertEqual(
            measure_base.plate_prompt_config("gray"),
            ("rectangular metal plate", 0.5, 1),
        )
        self.assertEqual(
            measure_base.plate_prompt_config("blue"),
            ("blue board", 0.3, None),
        )


if __name__ == "__main__":
    unittest.main()
