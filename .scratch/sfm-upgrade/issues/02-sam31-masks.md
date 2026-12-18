# 02: SAM 3.1 as an option for the masking and plate-measuring stages

**What to build:** `sam3_masks.py` and `measure_base.py` can run on SAM 3.1
(`facebook/sam3.1`, checkpoint `sam3.1_multiplex.pt`) when asked, in a new environment
`tools/sam31`, with SAM 3 through transformers staying the default. Mask outputs, file names
and the mask-count verification are unchanged.

**Answers:** none

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

**Worker:** unassigned

**Budget:** medium 5

**Hand-over:** DeepSeek: hidden check to be written by the lead before dispatch (from a
laptop Claude Code / Codex session; this Cursor session cannot reach DSH)

## Why, and what to watch (user, 2026-12-18: "get the new sam 3.1")

Lead's advice before the user reaffirmed: SAM 3.1 (2026-03-27) changes video tracking
(Object Multiplex); Meta and comparisons say single-image results are essentially the same as
SAM 3. Our masks are single photos, so expect no quality change; the result must be compared
on photos, not assumed.

Facts checked 2026-12-18:
- Account `zjtan` has access to the gated `facebook/sam3.1`; a file download succeeded.
- The repo holds `sam3.1_multiplex.pt` and configs but NO `model.safetensors`, so
  `transformers` `Sam3Model.from_pretrained` cannot load it (transformers 5.15 in
  `tools/sam3`; third-party comparisons say transformers support is not there yet).
  Loading it needs Meta's `sam3` package (github.com/facebookresearch/sam3).
- Weights downloaded 2026-12-18 to the HF cache on Spartan:
  `~/.cache/huggingface/hub/models--facebook--sam3.1/snapshots/daa63191...` (3.3 GB, no
  incomplete blobs). Jobs run with `HF_HUB_OFFLINE=1`. Home is at 41 of 50 GB.

## Approach (settled, worker does not design)

- New conda env `tools/sam31` (never modify `tools/sam3`): Python 3.12, torch with CUDA 12.8
  wheels (driver is 12.8), `pip install` Meta's `sam3` at a pinned commit, plus what
  `sam3_masks.py` / `measure_base.py` import.
- Add `--backend {transformers,sam3pkg}` (default `transformers`) to both scripts; the
  `sam3pkg` branch builds the image model from the 3.1 checkpoint and runs the same text
  prompts, returning masks in the same shape the existing code expects.
- `sam3_masks.slurm` / `measure_base.slurm`: `SAM3_ENV` and `SAM3_BACKEND` overridable,
  defaults unchanged.

- [ ] On one capture, SAM 3 and SAM 3.1 masks written for every photo; mask-count check passes
- [ ] Side-by-side overlays of both on the same photos, looked at by the lead
- [ ] Defaults unchanged: a run with no new variables is byte-identical in its commands
