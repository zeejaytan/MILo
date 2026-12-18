# sfm-upgrade: newer COLMAP and SAM 3.1 for the turntable pipeline

**Answers:** none

User, 2026-12-18: "update colmap, get the new sam 3.1". The live pipeline (`run_tree.sh`)
stays on COLMAP 4.1.1 and SAM 3 until a side-by-side run on an already-good capture shows
the newer one is at least as good; then the defaults move.

**Prior work searched:** COLMAP releases and 4.1.1...4.2.1 compare (github.com/colmap/colmap);
conda-forge colmap 4.2.1 builds (all CUDA 12.9/13.0/13.4 or CPU); openMVS releases (2.4.0 is
latest); facebookresearch/sam3 RELEASE_SAM3p1.md and Meta's SAM 3.1 post (video tracking
change, image results unchanged); HF `facebook/sam3.1` file list (no safetensors);
this repo's `slurm/build_sfm_tools.slurm` notes on the CUDA 12.8 driver.

- `issues/01-colmap-421-side-by-side.md`: build 4.2.1 into `tools/sfm-4.2.1`, select per run.
- `issues/02-sam31-masks.md`: SAM 3.1 through Meta's package, as an option.
