#!/bin/bash
#SBATCH --job-name=measure-base
#SBATCH --account=punim2657
#SBATCH --partition=sapphire
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=16
#SBATCH --mem=128G
#SBATCH --time=3:00:00
#SBATCH --output=/data/gpfs/projects/punim2657/MILo/logs/measure_base_%j.log

set -uo pipefail

# Measure the reference plate and record the conversion to millimetres.
#
# Runs on CPU deliberately. It needs only ~16 SAM 3 inferences, and queueing it behind the
# project's own GPU reconstruction jobs wasted an hour for work that does not need a GPU.
#
# BEST EFFORT, NEVER SILENT. measure_base.py refuses unless the fitted top face has the
# base's known 1.462 aspect ratio AND both edges give scale factors agreeing within 2%.
# When it refuses, this job exits 0 and the tree stays in arbitrary units with a clear
# message, because a wrong scale is far worse than no scale: nothing downstream reveals it
# and every measurement taken from all four meshes would inherit it.
#
# Usage:
#   sbatch slurm/measure_base.slurm 17062025/A02 dense_masked

CAPTURE="${1:?usage: sbatch measure_base.slurm <date>/<tree> [dense-subdir]}"
DENSE_DIR="${2:-dense_masked}"

MILO=/data/gpfs/projects/punim2657/MILo
W="/data/gpfs/projects/punim2657/Rabati2025/$CAPTURE/work_colmap_openmvs"
D="$W/$DENSE_DIR"
OUT="${MEASUREMENT_OUT:-$MILO/base/$CAPTURE}"
REPO="${MILO_REPO:-$MILO/repo}"
if [[ "${APPLY_PLATE_SCALE:-0}" == "1" && -z "${MEASUREMENT_OUT:-}" ]]; then
    OUT="$D/plate-scale-${SLURM_JOB_ID:?missing Slurm job ID}"
fi

echo "=== base measurement for $CAPTURE ($DENSE_DIR) started $(date) ==="
[[ -d "$D/sparse" ]] || { echo "No undistorted model at $D/sparse" >&2; exit 1; }
[[ -s "$D/scene_dense.ply" ]] || { echo "No dense cloud at $D/scene_dense.ply" >&2; exit 1; }

module purge
module load Miniforge3/24.7.1-2
eval "$(conda shell.bash hook)"
conda activate /data/gpfs/projects/punim2657/tools/sam3
export PYTHONNOUSERSITE=1
export HF_HUB_OFFLINE=1
export HF_HUB_CACHE=/data/gpfs/projects/punim2657/MILo/hf_cache/hub
export OMP_NUM_THREADS="${SLURM_CPUS_PER_TASK:-16}"
export PYTHONDONTWRITEBYTECODE=1

write_env=()
if [[ "${MEASUREMENT_WRITE_ENV:-1}" == "1" && ! -e "$W/measurement.env" ]]; then
    write_env=(--write-measurement-env)
fi
plate="${PLATE_REFERENCE:-$(PYTHONPATH="$REPO/scripts" python -c \
    'import sys; from scale_sidecar import plate_for_capture; print(plate_for_capture(sys.argv[1]) or "blue")' \
    "$CAPTURE")}"
views=16
seg_side=1600
if [[ "$plate" == "gray" ]]; then
    views=32
    seg_side=2000
    if [[ "${APPLY_PLATE_SCALE:-0}" == "1" && -z "${COLMAP_FOR_SCALE:-}${PLATE_DEPTH_REPORT:-}" ]] &&
       compgen -G "$D/stereo/depth_maps/*.geometric.bin" >/dev/null; then
        sfm_env="${SFM_ENV:-/data/gpfs/projects/punim2657/tools/sfm}"
        COLMAP_FOR_SCALE="$sfm_env/bin/colmap"
        export LD_LIBRARY_PATH="$sfm_env/lib:${LD_LIBRARY_PATH:-}"
    fi
fi
depth_args=()
if [[ -n "${COLMAP_FOR_SCALE:-}" ]]; then
    depth_args=(--fuse-saved-depth "$COLMAP_FOR_SCALE")
fi
if [[ -n "${PLATE_DEPTH_REPORT:-}" ]]; then
    depth_args+=(--reuse-plate-depth "$PLATE_DEPTH_REPORT")
fi
python "$REPO/scripts/measure_base.py" \
    --capture "$CAPTURE" --dense "$D" --cloud "$D/scene_dense.ply" --out "$OUT" \
    --plate "$plate" --views "${VIEWS:-$views}" \
    --seg-side "${SEG_SIDE:-$seg_side}" "${write_env[@]}" "${depth_args[@]}"
rc=$?

echo
if [[ "$rc" -eq 0 && "${APPLY_PLATE_SCALE:-0}" == "1" ]]; then
    for mesh in "$D/scene_dense_mesh.ply" "$D/scene_refined_mesh.ply" \
                "$D/colmap_delaunay_mesh.ply" "$D/colmap_poisson_mesh.ply"; do
        [[ -s "$mesh" ]] || continue
        if ! LC_ALL=C head -c 4096 "$mesh" | awk '/^end_header/{exit} /^element face [1-9][0-9]*/{found=1} END{exit !found}'; then
            echo "  no faces in $(basename "$mesh"); leaving it out of the millimetre outputs"
            continue
        fi
        name=$(basename "${mesh%.ply}")
        target="$D/mesh_mm/${name}_mm.ply"
        if [[ -e "$target" || -e "${target%.ply}.scale.json" ]]; then
            echo "  existing millimetre output for $name; leaving it intact"
            continue
        fi
        python "$REPO/scripts/scale_mesh.py" --mesh "$mesh" --out "$target" \
            --measurement "$OUT/base_measurement.json" --capture "$CAPTURE" --method "$name" || exit 1
    done
elif [[ "$rc" -eq 0 && "${#write_env[@]}" -eq 0 ]]; then
    echo "  candidate scale recorded in $OUT/base_measurement.json for review"
elif [[ "$rc" -eq 0 ]]; then
    echo "  scale accepted; measurement.env written to $W"
    echo "  apply it with the photogrammetry pipeline's scale_apply.py, which rewrites the"
    echo "  sparse model so every downstream mesh inherits the scale rather than each mesh"
    echo "  being scaled separately."
elif [[ ! -s "$OUT/base_measurement.json" ]]; then
    echo "  scale check failed before writing its report" >&2
    exit "$rc"
else
    echo "  MEASUREMENT REJECTED -- this tree stays in arbitrary units."
    echo "  That is the intended outcome when the checks fail, not a job failure: a scale"
    echo "  that is quietly 10% wrong would corrupt every measurement taken from all four"
    echo "  meshes and nothing downstream would ever show it."
    echo "  LOOK AT $OUT/base_dense_*.png AND $OUT/base_sparse_*.png -- comparing the"
    echo "  two shows whether the plate itself reconstructed properly, then measure the"
    echo "  base by hand if it needs doing."
fi
echo "=== finished $(date) ==="
exit 0     # a refusal is a valid result; the chain continues unscaled
