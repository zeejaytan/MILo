#!/bin/bash
#SBATCH --job-name=colmap-mesh
#SBATCH --account=punim2657
#SBATCH --partition=gpu-a100-short
#SBATCH --gres=gpu:1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=8
#SBATCH --mem=120G
#SBATCH --time=4:00:00
#SBATCH --output=/data/gpfs/projects/punim2657/MILo/logs/colmap_mesh_%j.log

set -uo pipefail   # NOT -e: colmap segfaults in its exit handlers after finishing its work

# COLMAP's OWN dense pipeline, as a third method independent of OpenMVS.
#
# Same camera poses, same undistorted photographs, different machinery the whole way down:
# COLMAP computes its own depth maps, fuses its own point cloud, and extracts its own
# surface. It has no ROI estimation and no automatic decimation, which are the two
# OpenMVS 2.4.0 defaults that damaged the first mesh -- so it is also a check on whether
# those were really the whole story.
#
# Following COLMAP's own tutorial (doc/tutorial.rst, "Dense Reconstruction"):
#   image_undistorter -> patch_match_stereo -> stereo_fusion -> poisson_mesher
#                                                            -> delaunay_mesher
# Undistortion is already done by dense_from_model.slurm, so this starts at stereo.
#
# BOTH meshers are run, because they fail in opposite directions and the choice is a
# judgement about the object, not about the software:
#   poisson   watertight and smooth; rounds off sharp features -- a fracture edge included
#   delaunay  graph-cut on point visibility; keeps edges, but can leave holes
#
# From doc/faq.rst: cache_size is in GIGABYTES and is CPU memory, so it must stay well
# under the job's allocation; geom_consistency raises GPU memory but is what makes the
# depth maps trustworthy; and patch-match is RESUMABLE -- "any already processed views
# will be skipped" -- so a wall-clock timeout costs only a resubmit, not the work.
#
# Usage:
#   sbatch slurm/colmap_mesh.slurm 16062025 dense_incremental

CAPTURE="${1:?usage: sbatch colmap_mesh.slurm <capture> [dense-subdir]}"
DENSE_DIR="${2:-dense_incremental}"

TOOLS=/data/gpfs/projects/punim2657/tools
SFM_ENV="${SFM_ENV:-$TOOLS/sfm}"
MILO=/data/gpfs/projects/punim2657/MILo
W="/data/gpfs/projects/punim2657/Rabati2025/$CAPTURE/work_colmap_openmvs"
DENSE="$W/$DENSE_DIR"

# Well under --mem=120G, leaving room for the fusion's own structures (FAQ: too low a
# value only makes it slow, whereas too high gets the job killed).
CACHE_GB="${CACHE_GB:-32}"

echo "=== COLMAP dense + mesh for $CAPTURE ($DENSE_DIR) started $(date) on $(hostname) ==="
[[ -d "$DENSE/images" ]] || { echo "No undistorted workspace at $DENSE" >&2; exit 1; }

module purge
module load Miniforge3/24.7.1-2
eval "$(conda shell.bash hook)"
conda activate "$SFM_ENV"
export PYTHONNOUSERSITE=1

step() { echo; echo "=== $* ($(date +%H:%M:%S)) ==="; }

step "turntable check"
python "$MILO/repo/scripts/check_turntable.py" "$DENSE/sparse" | tee /tmp/cm_$$.txt
grep -q "COLLAPSED" /tmp/cm_$$.txt && {
    echo "Model collapsed the turntable rotation; not meshing it." >&2; exit 1; }

nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>/dev/null | sed 's/^/  GPU: /'

step "patch match stereo (resumable: processed views are skipped)"
colmap patch_match_stereo --workspace_path "$DENSE" --workspace_format COLMAP \
    --PatchMatchStereo.geom_consistency true \
    --PatchMatchStereo.cache_size "$CACHE_GB" \
    --PatchMatchStereo.gpu_index 0
echo "  (exit $? -- judged by the depth maps below)"
find "$DENSE/stereo/depth_maps" -name "*.geometric.bin" 2>/dev/null | wc -l \
    | xargs echo "  geometric depth maps:"

NIMG=$(ls "$DENSE/images" | wc -l)
NDEPTH=$(find "$DENSE/stereo/depth_maps" -name "*.geometric.bin" 2>/dev/null | wc -l)
if [[ "$NDEPTH" -lt "$NIMG" ]]; then
    echo
    echo "Only $NDEPTH of $NIMG views have depth maps. Stereo did not finish -- most" >&2
    echo "likely the 4-hour limit. Resubmit this same job: COLMAP skips completed views." >&2
    exit 1
fi

# The fused cloud MUST be written as <workspace>/fused.ply. delaunay_mesher with
# --input_type dense takes no point-cloud path: it reads the workspace by convention and
# looks for exactly that filename. Calling it colmap_fused.ply made it abort one second
# after starting -- "Could not open .../fused.ply" -- while stereo fusion before it and
# the Poisson mesher after it both worked, so the job still reported a mesh.
step "stereo fusion"
# The same surface masks the OpenMVS stage used, so all three meshes describe the same
# object. stereo_fusion takes them directly (patch_match_stereo has no mask option, so the
# depth maps still cover the rig -- fusion is where the clamps are dropped). COLMAP names
# them "<image filename>.png" with the extension kept, and finds nothing, silently, if the
# name is wrong: the dir is written and checked by undistort_masks.sh in the dense job.
FUSION_MASK_ARGS=()
if [[ -d "$DENSE/masks/colmap" ]]; then
    NM=$(find "$DENSE/masks/colmap" -maxdepth 1 -name '*.png' | wc -l)
    echo "  fusing with $NM surface masks (sherds + base, clamps and rod dropped)"
    FUSION_MASK_ARGS=(--StereoFusion.mask_path "$DENSE/masks/colmap")
else
    echo "  no surface masks in this workspace -- fusing the whole rig"
fi

colmap stereo_fusion --workspace_path "$DENSE" --workspace_format COLMAP \
    --input_type geometric --output_path "$DENSE/fused.ply" \
    "${FUSION_MASK_ARGS[@]}" \
    --StereoFusion.cache_size "$CACHE_GB"
echo "  (exit $?)"
ls -lh "$DENSE/fused.ply" 2>/dev/null | awk '{print "  fused cloud:", $5}'
[[ -s "$DENSE/fused.ply" ]] || { echo "Fusion produced nothing." >&2; exit 1; }

# max_proj_dist is a MERGE RADIUS IN PIXELS. COLMAP's default of 20 collapsed 6.9M fused
# points to 270k vertices on A01 and the sherds read as lumps; 5 gives 2.67M faces,
# comparable to the other methods. Below 5 gains little -- the point cloud's own density is
# the ceiling, and 20 -> 10 -> 5 roughly doubled rather than quadrupled the face count.
step "delaunay mesher (keeps sharp edges)"
colmap delaunay_mesher --input_path "$DENSE" --input_type dense \
    --DelaunayMeshing.max_proj_dist "${DELAUNAY_PROJ_DIST:-5}" \
    --output_path "$DENSE/colmap_delaunay_mesh.ply"
echo "  (exit $?)"

# COLMAP defaults to octree depth 13 against Poisson's own default of 8, and each level
# roughly quadruples the faces: on A01 that gave 47.2M faces / 1.2 GB from 6.9M measured
# points -- about seven faces per point measured, the rest interpolation. Depth 11 gives
# 3.06M. trim discards surface whose density falls below the value (the header is explicit;
# COLMAP's own FAQ states the direction backwards), so 12 removes the shell Poisson invents
# over space it never saw.
step "poisson mesher (watertight, smoother)"
colmap poisson_mesher --input_path "$DENSE/fused.ply" \
    --PoissonMeshing.depth "${POISSON_DEPTH:-11}" \
    --PoissonMeshing.trim "${POISSON_TRIM:-12}" \
    --output_path "$DENSE/colmap_poisson_mesh.ply"
echo "  (exit $?)"

step "done"
ls -lh "$DENSE"/colmap_*.ply 2>/dev/null | awk '{print $5, $9}'
[[ -s "$DENSE/colmap_delaunay_mesh.ply" || -s "$DENSE/colmap_poisson_mesh.ply" ]] || {
    echo "No mesh was produced." >&2; exit 1; }
echo
echo "Compare against the OpenMVS meshes in the same directory:"
echo "  scene_dense_mesh.ply / scene_refined_mesh.ply   (OpenMVS)"
echo "  colmap_delaunay_mesh.ply / colmap_poisson_mesh.ply   (COLMAP)"
echo "Same photographs, same camera poses. Any difference is the surface method."
echo "=== finished $(date) ==="
