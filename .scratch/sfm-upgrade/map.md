# sfm-upgrade: newer COLMAP and SAM 3.1 for the turntable pipeline

**Answers:** none

User, 2026-12-18: "update colmap, get the new sam 3.1". The live pipeline (`run_tree.sh`)
stays on COLMAP 4.1.1 and SAM 3 until a side-by-side run on an already-good capture shows
the newer one is at least as good; then the defaults move.

**Prior work searched:** GitHub https://github.com/colmap/colmap/releases (4.2.1 latest) and
https://github.com/colmap/colmap/compare/4.1.1...4.2.1 (no new required dependency);
https://anaconda.org/conda-forge/colmap (4.2.1 builds are CUDA 12.9/13.0/13.4 or CPU);
https://github.com/cdcseacave/openMVS/releases (2.4.0 is latest);
https://github.com/facebookresearch/sam3/blob/main/RELEASE_SAM3p1.md and
https://ai.meta.com/blog/segment-anything-model-3/ (video tracking change, image results
unchanged); Hugging Face https://huggingface.co/facebook/sam3.1 (no safetensors, only
`sam3.1_multiplex.pt`); this repo's `slurm/build_sfm_tools.slurm` notes on the CUDA 12.8 driver.

- `issues/01-colmap-421-side-by-side.md`: build 4.2.1 into `tools/sfm-4.2.1`, select per run.
- `issues/02-sam31-masks.md`: SAM 3.1 through Meta's package, as an option.
