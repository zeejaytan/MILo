# 02: SAM 3.1 as an option for the masking and plate-measuring stages

**What to build:** nothing. Kept as the record of why SAM 3.1 is not used.

**Answers:** none

**Blocked by:** None

**Status:** wontfix

**Worker:** unassigned

**Budget:** none

**Hand-over:** none

## Decision (user, 2026-12-18: "keep this note about 3.1 and delete the weights")

Stay on SAM 3 (`facebook/sam3` through transformers). SAM 3.1 is not used and its weights
were deleted.

- **What SAM 3.1 changes:** video tracking only (Object Multiplex: several objects tracked
  in one pass). The detector that finds an object in one image is the same as SAM 3's; Meta
  claims no single-image improvement. Sources:
  https://github.com/facebookresearch/sam3/blob/main/RELEASE_SAM3p1.md,
  https://ai.meta.com/blog/segment-anything-model-3/ (2026-03-27).
- **Why that settles it here:** our masks are made photo by photo; nothing in the pipeline
  tracks sherds across frames. Expected result of switching: the same masks.
- **What switching would cost:** `facebook/sam3.1` ships only Meta's checkpoint
  `sam3.1_multiplex.pt`, no `model.safetensors`, so transformers (5.15 in `tools/sam3`)
  cannot load it. It would need a new env with Meta's `sam3` package and a second code path
  in `sam3_masks.py` and `measure_base.py`.
- **Reopen only if** a step starts treating the turntable photos as a video and tracking
  sherds across frames.

## Weights: downloaded, then deleted (2026-12-18)

- Account `zjtan` has access to the gated repo (download tested 2026-12-18).
- Revision `daa63191845a41281374e725f4c9e51c7a824460`; `sam3.1_multiplex.pt` is blob
  sha256 `0567debeec80ba4ac6369540c6c248025283cb3ff2b92827509e57e2b3541cb6`,
  3,502,755,717 bytes (3.3 GB with configs). Re-download exactly with
  `HF_HUB_CACHE=/data/gpfs/projects/punim2657/MILo/hf_cache/hub` and
  `snapshot_download("facebook/sam3.1", revision="daa63191845a41281374e725f4c9e51c7a824460")`.
- Deleted from `~/.cache/huggingface/hub/models--facebook--sam3.1` and
  `MILo/hf_cache/hub/models--facebook--sam3.1`; no job used them.
