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
- `issues/02-sam31-masks.md`: SAM 3.1, wontfix (video-only change; weights deleted).

Model cache moved to project storage 2026-12-18 (user: work files belong under
`/data/gpfs/projects/punim2657/`, not home): `MILo/hf_cache/hub`, copy job 37199941
COMPLETED, sha256 of every weight blob and `cmp` of every file against home passed. The
SAM 3 jobs set `HF_HUB_CACHE` to it from MILo commit after 349ca72. **Pending:** delete
`~/.cache/huggingface/hub/models--facebook--sam3` (6.5 GB) once the Loc 1103 masks/scale
jobs submitted before that commit (D01 37198682/37198685, D04 37198676/37198679, D05
37198687/37198690, held 37194054/37194103 chains) have finished; they still read home.
