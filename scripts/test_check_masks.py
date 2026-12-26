#!/usr/bin/env python3
"""Unit tests for mask-aware check_masks.py and seasonal plate_for_capture routing."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import check_masks  # noqa: E402
from scale_sidecar import plate_for_capture  # noqa: E402


def write_fixture(root: Path, mask_dir: Path, mask_arr: np.ndarray,
                  img_name: str = "DSC_0001.JPG", naming: str = "colmap"):
    img_dir = root / "images"
    img_dir.mkdir(parents=True, exist_ok=True)
    mask_dir.mkdir(parents=True, exist_ok=True)
    h, w = mask_arr.shape
    Image.fromarray(np.zeros((h, w, 3), dtype=np.uint8), mode="RGB").save(img_dir / img_name)
    mname = img_name + ".png" if naming == "colmap" else Path(img_name).stem + ".mask.png"
    Image.fromarray(mask_arr.astype(np.uint8), mode="L").save(mask_dir / mname)
    return img_dir


class TestCheckMasks(unittest.TestCase):
    def test_default_min_kept(self):
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks_object")), 0.02)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/custom_masks")), 0.02)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks_measure")), 0.005)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks_sherds")), 0.005)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks_dial")), 0.005)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks/colmap")), 0.005)
        self.assertEqual(check_masks.default_min_kept(Path("/tmp/x/masks/openmvs")), 0.005)

    def _run_case(self, subdir: str, kept_px: int, mid_val: int | None = None,
                  extra_args: list[str] | None = None) -> subprocess.CompletedProcess:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            mask_dir = root / subdir
            arr = np.zeros((100, 100), dtype=np.uint8)
            if kept_px > 0:
                arr.ravel()[:kept_px] = 255
            if mid_val is not None:
                arr.ravel()[kept_px] = mid_val
            img_dir = write_fixture(root, mask_dir, arr)
            cmd = [
                sys.executable, str(SCRIPTS_DIR / "check_masks.py"),
                "--images", str(img_dir),
                "--masks", str(mask_dir),
                *(extra_args or []),
            ]
            return subprocess.run(cmd, capture_output=True, text=True)

    def test_1_1_pct_passes_masks_measure_fails_masks_object(self):
        r_meas = self._run_case("masks_measure", 110)
        self.assertEqual(r_meas.returncode, 0, r_meas.stdout + r_meas.stderr)
        self.assertIn("0.50%", r_meas.stdout)

        r_obj = self._run_case("masks_object", 110)
        self.assertEqual(r_obj.returncode, 1, r_obj.stdout + r_obj.stderr)
        self.assertIn("1.10%", r_obj.stdout)
        self.assertIn("2.00%", r_obj.stdout)

    def test_empty_mask_fails_even_on_masks_measure(self):
        r = self._run_case("masks_measure", 0)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("completely empty", r.stdout)

    def test_all_white_mask_fails(self):
        r = self._run_case("masks_measure", 10000)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("entirely white", r.stdout)

    def test_0_3_pct_fails_on_masks_measure(self):
        r = self._run_case("masks_measure", 30)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("0.30%", r.stdout)
        self.assertIn("0.50%", r.stdout)

    def test_nonbinary_mask_fails(self):
        r = self._run_case("masks_measure", 300, mid_val=128)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("non-binary", r.stdout)

    def test_explicit_min_kept_override(self):
        r = self._run_case("masks_measure", 30, extra_args=["--min-kept", "0.002"])
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("0.20%", r.stdout)

    def test_plate_for_capture(self):
        self.assertEqual(plate_for_capture("03072025/M04"), "blue")
        self.assertEqual(plate_for_capture("03072025/N01"), "blue")
        self.assertEqual(plate_for_capture("18062026/D05"), "gray")


if __name__ == "__main__":
    unittest.main()
