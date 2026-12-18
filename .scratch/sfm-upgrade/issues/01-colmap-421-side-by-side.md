# 01: COLMAP 4.2.1 beside 4.1.1, selectable per run

**What to build:** a COLMAP 4.2.1 + OpenMVS 2.4.0 toolchain in its own folders
(`tools/sfm-4.2.1`, `tools/openmvs-2.4.0-colmap4.2.1`), and pipeline jobs that use it when
`SFM_ENV` / `OPENMVS_BIN` are set at submit time, while the default stays the live 4.1.1
(`tools/sfm`, `tools/openmvs-2.4.0`). Jobs already queued are untouched.

**Answers:** none

**Blocked by:** None (can start immediately)

**Status:** in-progress

**Working in:** laptop chat "Loc 1103 builds for Claudia" (2026-12-18)

**Branch:** 01-colmap-421-side-by-side, in C:/PR/worktrees/milo/sfm-upgrade-01 (made with
`git worktree add -b` from origin/m7-alt-extractors: `ticket_start.sh` bases on origin/HEAD,
which is master here, 308 commits behind the line Spartan runs)

**Worker:** lead -- small change: 21 lines across 7 Slurm scripts; DSH is not reachable from
this Cursor session

**Budget:** small 3

**Hand-over:** none (lead small change, user asked 2026-12-18 "update colmap")

## Why (user, 2026-12-18: "update colmap, get the new sam 3.1")

COLMAP 4.2.0/4.2.1 (2026-09) vs our 4.1.1: release notes report ~1.2-1.55x faster
incremental mapping, MSAC + Sampson-refined two-view geometry, and 4.2.1 fixes a
non-terminating Delaunay mesher and PoissonRecon binary PLY corruption; `colmap_mesh.slurm`
runs both meshers. FindDependencies 4.1.1...4.2.1 adds no required dependency (HIP and the
hash-map backend are options, defaults CUDA/STD). conda-forge's 4.2.1 CUDA builds need
`__cuda >= 12.9`; Spartan's driver 570.211.01 is CUDA 12.8, so it is compiled from source
against CUDA/12.8.0, as 4.1.1 was.

## Change (commit on this branch)

- `build_sfm_tools.slurm`: `ENV_PREFIX`, `OPENMVS_PREFIX`, `OPENMVS_BUILD`, `COLMAP_SRC`,
  `COLMAP_BUILD_DIR` overridable; `numpy` added to the env (check_turntable.py, scale_mesh.py).
- `reconstruct_group`, `dense_from_model`, `colmap_mesh`, `scale_from_board`: `SFM_ENV`
  (and `OPENMVS_BIN`) overridable, default unchanged.
- `sam3_masks`, `measure_base`, `scale_from_board`: `export HF_HUB_OFFLINE=1` (job 37198078
  got a gated-repo 401 from a compute node although the weights are cached).

## Build

```
COLMAP_FROM_SOURCE=1 COLMAP_VERSION=4.2.1 ENV_PREFIX=$TOOLS/sfm-4.2.1 \
OPENMVS_PREFIX=$TOOLS/openmvs-2.4.0-colmap4.2.1 OPENMVS_BUILD=$TOOLS/src/openMVS_build-c421 \
COLMAP_SRC=$TOOLS/src/colmap-4.2.1 COLMAP_BUILD_DIR=$TOOLS/src/colmap_build-4.2.1 \
sbatch slurm/build_sfm_tools.slurm
```

Submitted 2026-12-18 15:03 as **job 37199761** (`-p gpu-a100-short,gpu-a100,gpu-a100-preempt
-c 8 -t 4:00:00`; rerun skips COLMAP if it installed before a timeout). Run:
`MILo/runs/20261218-1503_3da0b2f_build-colmap-4.2.1` (README lists the variables).

- [ ] Build job reaches COMPLETED with "Verified on <node> with a GPU present"; `colmap -h`
      banner reads 4.2.1 with CUDA
- [ ] One already-good capture re-run with `SFM_ENV=$TOOLS/sfm-4.2.1
      OPENMVS_BIN=$TOOLS/openmvs-2.4.0-colmap4.2.1/bin/OpenMVS`: registered photos, turntable
      gate and rendered meshes compared side by side with its 4.1.1 run before 4.2.1 becomes
      the default
- [ ] Branch merged into m7-alt-extractors and pushed, worktree removed, branch deleted
