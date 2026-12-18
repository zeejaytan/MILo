#!/bin/bash
#SBATCH --job-name=build-sfm
#SBATCH --account=punim2657
#SBATCH --partition=gpu-a100
#SBATCH --gres=gpu:1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=16
#SBATCH --mem=128G
#SBATCH --time=08:00:00
#SBATCH --output=/data/gpfs/projects/punim2657/MILo/logs/build_sfm_%j.log

set -euo pipefail

# Build current COLMAP and OpenMVS for the pottery captures.
#
# WHY. Spartan's COLMAP module is 3.9, built from a commit dated 2023-10-09 and installed
# in October 2023 — nearly three years old and a major version behind. Upstream is 4.1.1.
# Two changes since then bear on the registration trouble on these captures:
#
#   * COLMAP 4.0 absorbed GLOMAP as a first-class `global_mapper`. It solves all camera
#     poses together instead of growing from a seed pair, so it does not have the failure
#     that registered 2 of 68 photographs on A11.
#   * One-to-many matches are now kept in the correspondence graph. Previously only
#     one-to-one matches were used during reconstruction, discarding verified matches.
#
# The locally built OpenMVS is 2.3.0 (October 2025); upstream is 2.4.0.
#
# HOW. COLMAP comes prebuilt with CUDA from conda-forge, so it is installed, not compiled.
# OpenMVS is not packaged anywhere and must be built — but its dependencies (OpenCV, CGAL,
# Boost, Eigen) come from conda-forge rather than vcpkg, which is what made the previous
# build take hours: vcpkg compiles all of them from source, conda-forge ships them built.
#
# Nothing here touches the existing COLMAP module or the existing OpenMVS install. Both
# stay exactly where they are, so a comparison against the old toolchain remains possible
# and nothing that currently works is put at risk.
#
# WHY A GPU NODE. Compiling does not need one — nvcc cross-compiles, and the target
# architectures are set explicitly below rather than auto-detected. Two other things do:
#   * Linking. Anything touching the CUDA driver API needs libcuda.so.1, which ships with
#     the driver and is absent on CPU nodes. A stub exists for this, but only if cmake
#     finds it; on the login node OpenMVS already failed with
#     "libcuda.so.1: cannot open shared object file".
#   * Testing. A build that COMPILES is not a build that WORKS. Verifying here costs
#     minutes; discovering it during a reconstruction wastes a GPU job and muddles the
#     diagnosis of whatever else that run was meant to answer.
#
# Usage:
#   ./scripts/remote/pull_and_sbatch.sh slurm/build_sfm_tools.slurm

TOOLS=/data/gpfs/projects/punim2657/tools
# All overridable so a newer toolchain can be built beside the live one, e.g.
#   COLMAP_FROM_SOURCE=1 COLMAP_VERSION=4.2.1 ENV_PREFIX=$TOOLS/sfm-4.2.1 \
#   OPENMVS_PREFIX=$TOOLS/openmvs-2.4.0-colmap4.2.1 COLMAP_SRC=$TOOLS/src/colmap-4.2.1 ...
# The source checkouts are reused when present, so a new version needs its own COLMAP_SRC.
ENV_PREFIX="${ENV_PREFIX:-$TOOLS/sfm}"
OPENMVS_SRC=$TOOLS/src/openMVS
VCG_SRC=$TOOLS/src/VCG
OPENMVS_BUILD="${OPENMVS_BUILD:-$TOOLS/src/openMVS_build}"
OPENMVS_PREFIX="${OPENMVS_PREFIX:-$TOOLS/openmvs-2.4.0}"

COLMAP_VERSION="${COLMAP_VERSION:-4.1.1}"
# cuda | cpu. The cpu build still provides global_mapper, which is CPU work anyway, so it
# is a real fallback rather than a defeat if the CUDA override below does not hold.
COLMAP_BUILD="${COLMAP_BUILD:-cuda}"
# 1 = compile COLMAP against the CUDA 12.8 toolkit instead of installing the conda
# package. This is the honest way out of the driver-version problem rather than a
# fallback: every conda-forge COLMAP CUDA build demands a 12.9 driver and Spartan's is
# 12.8, so the packaged route needs CONDA_OVERRIDE_CUDA and depends on CUDA's
# minor-version compatibility holding for every code path the reconstruction touches.
# Compiled against 12.8, the binary needs 12.8, and that is the end of the question.
# The constraint belongs to the colmap PACKAGE, not to its dependencies, so ceres, eigen,
# freeimage, glog, flann and the rest still come prebuilt from conda-forge and only
# COLMAP itself is compiled.
COLMAP_FROM_SOURCE="${COLMAP_FROM_SOURCE:-0}"
COLMAP_SRC="${COLMAP_SRC:-$TOOLS/src/colmap}"
COLMAP_BUILD_DIR="${COLMAP_BUILD_DIR:-$TOOLS/src/colmap_build}"
OPENMVS_TAG="${OPENMVS_TAG:-v2.4.0}"
NPROC="${SLURM_CPUS_PER_TASK:-16}"

echo "=== SfM toolchain build started $(date) on $(hostname) ==="
echo "COLMAP  : $COLMAP_VERSION (conda-forge, CUDA build)"
echo "OpenMVS : $OPENMVS_TAG (source)"
echo "Prefix  : $TOOLS"

module purge
module load Miniforge3/24.7.1-2
eval "$(conda shell.bash hook)"
export PYTHONNOUSERSITE=1

mkdir -p "$TOOLS/src"

# ---------------------------------------------------------------------------------------
step() { echo; echo "=== $* ==="; }

step "COLMAP $COLMAP_VERSION + OpenMVS build dependencies (conda-forge)"
# The CUDA variant is selected explicitly: conda will otherwise happily pick the cpu_
# build, which would silently drop GPU feature extraction and matching and only show up
# as a very slow reconstruction.
#
# EVERY conda-forge COLMAP 4.x CUDA build declares `__cuda >= 12.9`. Spartan's driver is
# 570.211.01, which supports CUDA 12.8 — one minor version short, so the solver refuses:
#   "nothing provides __cuda >=12.9 needed by colmap-4.1.1-cuda_129ha585b08_1"
#
# That declaration is conda-forge's packaging metadata, not an NVIDIA requirement. CUDA
# 12.x guarantees minor-version compatibility: a binary built against the 12.9 runtime
# runs on any 12.x driver, unless it calls a driver entry point introduced after the
# driver's own version. Overriding the check is therefore reasonable, but it IS a
# gamble — which is precisely why the GPU verification below is not optional. If COLMAP
# cannot initialise the GPU, this job fails rather than leaving a toolchain that installs
# cleanly and dies during a reconstruction.
export CONDA_OVERRIDE_CUDA="${CONDA_OVERRIDE_CUDA:-12.9}"
echo "CONDA_OVERRIDE_CUDA=$CONDA_OVERRIDE_CUDA (driver reports CUDA 12.8)"
# Only what OpenMVS needs to BUILD is listed. An earlier attempt also pinned boost-cpp,
# zlib, libpng, libjpeg-turbo and libtiff, and the solve failed: boost-cpp is the retired
# package name and conflicts with COLMAP's libboost >=1.90, while pinning zlib conflicts
# with the libzlib >=1.3.2 that libsqlite wants. The image libraries arrive with opencv
# anyway. Naming fewer packages leaves the solver free to find a consistent set.
if [[ "$COLMAP_FROM_SOURCE" == "1" ]]; then
    # COLMAP's own build dependencies, plus OpenMVS's. No colmap package, so no
    # __cuda constraint enters the solve at all.
    #
    # The list comes from colmap/cmake/FindDependencies.cmake at tag 4.1.1 rather than
    # from memory: 4.x added OpenImageIO (replacing FreeImage) and requires CHOLMOD from
    # SuiteSparse, neither of which 3.9 needed. PoseLib, faiss and ONNX are NOT listed
    # here on purpose — COLMAP fetches those itself, FETCH_POSELIB/FETCH_FAISS/FETCH_ONNX
    # all default to ON.
    #
    # conda install rather than create only-if-missing: an earlier run left the
    # environment half-built when cmake failed, and skipping the step because the
    # directory existed would have repeated the same failure.
    [[ -d "$ENV_PREFIX" ]] || conda create -y -p "$ENV_PREFIX" -c conda-forge python=3.11
    # ceres-solver is pinned to a CPU build (build strings starting "h", as against the
    # GPU ones starting "gpulgpl"). conda otherwise picks a GPU build, whose build number
    # is higher — and those are compiled against CUDA 12.9, so CeresConfig.cmake demands
    # CUDAToolkit >= 12.9.86 and the COLMAP configure dies against Spartan's 12.8 module:
    #   "required is at least 12.9.86 (found .../CUDA/12.8.0/targets/x86_64-linux/include)"
    # That is the same driver-version problem arriving through a dependency instead of
    # through COLMAP itself. Ceres only uses CUDA for dense linear solvers, which COLMAP's
    # bundle adjustment does not use — it goes through SuiteSparse — so nothing is lost.
    conda install -y -p "$ENV_PREFIX" -c conda-forge \
        cmake ninja pkg-config git \
        "gcc_linux-64=14.*" "gxx_linux-64=14.*" \
        "ceres-solver=2.2.0=h*" suitesparse eigen openimageio glew glog gflags \
        flann metis sqlite lz4 curl openssl \
        "opencv=4.*" cgal-cpp libboost-devel gmp mpfr nanoflann zlib openblas numpy
    # nanoflann is required by OpenMVS's libs/Common. It was missed the first time
    # because only the TOP-LEVEL CMakeLists was read; the sub-project CMakeLists carry
    # dependencies of their own. The full set, from grepping every CMakeLists at v2.4.0:
    # Boost, Ceres, CGAL, CUDAToolkit, Eigen3, OpenCV, OpenMP, VCG, nanoflann, plus
    # JPEG/PNG/TIFF (arriving with opencv), and glad/glfw3/imgui/Python3/BREAKPAD which
    # only matter for the viewer and bindings this build disables.
    #
    # zlib, not libzlib: conda-forge splits the runtime library from the headers, and
    # OpenMVS includes <zlib.h> directly in libs/IO/ImagePNG.cpp. An earlier attempt
    # dropped zlib because PINNING it conflicted with the colmap package; unpinned,
    # and with colmap now built from source, it resolves cleanly.
    # opencv is pinned to 4.x. conda-forge now defaults to OpenCV 5.0.0, and OpenMVS
    # 2.4.0 (January 2026) predates it. OpenMVS does a bare FIND_PACKAGE(OpenCV REQUIRED)
    # with NO version guard, so 5.0 is accepted at configure time and would fail later
    # during compilation on the API changes — after COLMAP had already built. Found by
    # checking what was in the environment rather than by building and waiting.
elif [[ ! -x "$ENV_PREFIX/bin/colmap" ]]; then
    conda create -y -p "$ENV_PREFIX" -c conda-forge \
        "colmap=${COLMAP_VERSION}=${COLMAP_BUILD}*" \
        cmake ninja pkg-config \
        opencv cgal-cpp libboost-devel eigen glew gmp mpfr
else
    echo "packaged COLMAP already present at $ENV_PREFIX"
fi
conda activate "$ENV_PREFIX"

# CUDA comes from the module system, so the binaries need exactly the driver this cluster
# has. The COMPILER comes from conda, which is the opposite choice and deliberate.
#
# COLMAP compiled 360 of 412 objects with the GCC/11.3.0 module and then failed at the
# final link:
#   undefined reference to ...@GLIBCXX_3.4.31 / @GLIBCXX_3.4.32
#   undefined reference to __extendhfdf2@GCC_12.0.0
#   undefined reference to __cxa_call_terminate@CXXABI_1.3.15
# Those symbols do not exist in GCC 11's runtime: every conda-forge library here is built
# against a much newer libstdc++. The module system cannot fix it — GCC/13.3.0 appears in
# `module avail` but loading it is a silent no-op that leaves the system compiler in place
# (verified: `module purge; module load GCC/13.3.0` exits 0 and loads nothing).
#
# Compiling with conda's own toolchain removes the mismatch by construction, since that is
# what conda-forge's packages were built with. GCC 14 is the newest CUDA 12.8 accepts as a
# host compiler. OpenMPI is dropped: nothing here uses MPI; it existed only to satisfy the
# module hierarchy for COLMAP 3.9.
module load CUDA/12.8.0
export CC="$ENV_PREFIX/bin/x86_64-conda-linux-gnu-gcc"
export CXX="$ENV_PREFIX/bin/x86_64-conda-linux-gnu-g++"
[[ -x "$CC" && -x "$CXX" ]] || { echo "conda compilers missing from $ENV_PREFIX" >&2; exit 1; }
"$CXX" --version | head -1
export CUDA_HOME="${EBROOTCUDA:?}"
export PATH="$CUDA_HOME/bin:$PATH"
export LD_LIBRARY_PATH="$CUDA_HOME/targets/x86_64-linux/lib:${LD_LIBRARY_PATH:-}"
nvcc --version | tail -2

if [[ "$COLMAP_FROM_SOURCE" == "1" ]]; then
    step "COLMAP $COLMAP_VERSION from source, against CUDA 12.8"
    if [[ ! -d "$COLMAP_SRC/.git" ]]; then
        git clone --depth 1 --branch "$COLMAP_VERSION" \
            https://github.com/colmap/colmap.git "$COLMAP_SRC"
    fi
    # Skip if already built and installed: a later stage failing should not cost the
    # COLMAP compile again on the next attempt. REBUILD_COLMAP=1 forces it.
    if [[ -x "$ENV_PREFIX/bin/colmap" && "${REBUILD_COLMAP:-0}" != "1" ]]; then
        echo "COLMAP already installed at $ENV_PREFIX/bin/colmap — skipping build"
        echo "(REBUILD_COLMAP=1 to force)"
    else
    rm -rf "$COLMAP_BUILD_DIR"
    cmake -S "$COLMAP_SRC" -B "$COLMAP_BUILD_DIR" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="$ENV_PREFIX" \
        -DCMAKE_PREFIX_PATH="$ENV_PREFIX" \
        -DCMAKE_C_COMPILER="$CC" \
        -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_CUDA_HOST_COMPILER="$CXX" \
        -DBLA_VENDOR=OpenBLAS \
        -DCUDA_ENABLED=ON \
        -DCMAKE_CUDA_ARCHITECTURES="80;89;90" \
        -DGUI_ENABLED=OFF \
        -DTESTS_ENABLED=OFF \
        -DCCACHE_ENABLED=OFF \
        -DONNX_ENABLED=OFF \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    # BLA_VENDOR=OpenBLAS is load-bearing, not cosmetic. Left alone, cmake picks the
    # system /usr/lib64/libflexiblas.so while conda's SuiteSparse/CHOLMOD carries its own
    # OpenBLAS — two BLAS implementations in one process. COLMAP then segfaults inside
    # rotation averaging:
    #   dtrsm_oltncopy_SKYLAKEX <- dpotrf_ <- cholmod_super_numeric
    #   <- SparseCholeskyWithFallbackSolver <- RotationAveragingSolver::SolveL1Regression
    # global_mapper died there every time, and the incremental mapper crashed in bundle
    # adjustment having registered only 17 of 68 photographs. OPENBLAS_NUM_THREADS=1 did
    # not help, which ruled out threading and left library duplication. One BLAS in the
    # process fixes it, and incidentally fixes COLMAP failing on the login node for want
    # of libflexiblas.so.3.
    #
    # ONNX is off deliberately: it exists for learned feature extraction, which this
    # workflow does not use, and enabling it would pull the whole onnxruntime in. GUI off
    # because compute nodes are headless. Tests off because a build is not what we are
    # validating here — the GPU checks at the end are.
    cmake --build "$COLMAP_BUILD_DIR" -j "$NPROC"
    cmake --install "$COLMAP_BUILD_DIR"
    fi
fi

step "verify the COLMAP build variant is the one asked for"
# `| head` closes the pipe, colmap dies of SIGPIPE, and with `set -o pipefail` that
# non-zero status ends the whole script — which is exactly what stopped this run after
# COLMAP installed and before OpenMVS was even cloned. Capture once, then inspect.
COLMAP_BANNER=$(colmap -h 2>&1 | head -3 || true)
echo "$COLMAP_BANNER"
if [[ "$COLMAP_BUILD" == "cuda" || "$COLMAP_FROM_SOURCE" == "1" ]]; then
    if ! grep -qi cuda <<< "$COLMAP_BANNER"; then
        echo "Expected a CUDA-enabled COLMAP but it reports none." >&2
        exit 1
    fi
fi

step "OpenMVS sources ($OPENMVS_TAG)"
if [[ ! -d "$OPENMVS_SRC/.git" ]]; then
    git clone --depth 1 --branch "$OPENMVS_TAG" \
        https://github.com/cdcseacave/openMVS.git "$OPENMVS_SRC"
else
    git -C "$OPENMVS_SRC" fetch --depth 1 origin "$OPENMVS_TAG"
    git -C "$OPENMVS_SRC" checkout -q FETCH_HEAD
fi
# VCG is a header-only library OpenMVS needs and does not vendor.
if [[ ! -d "$VCG_SRC/.git" ]]; then
    git clone --depth 1 https://github.com/cdcseacave/VCG.git "$VCG_SRC"
fi
grep -E "OpenMVS_(MAJOR|MINOR|PATCH)_VERSION " "$OPENMVS_SRC/CMakeLists.txt" | head -3

step "configure OpenMVS"
# CUDA 12.8 was already loaded above and is used for everything compiled in this job:
# it is the highest the driver supports, so the binaries run here without relying on
# minor-version compatibility. An earlier version loaded 11.8 at this point, which would
# have built OpenMVS against a different CUDA from COLMAP in the same environment.
echo "building against CUDA $(nvcc --version | sed -n 's/.*release \([0-9.]*\).*/\1/p' | tail -1)"

rm -rf "$OPENMVS_BUILD"; mkdir -p "$OPENMVS_BUILD"
cmake -S "$OPENMVS_SRC" -B "$OPENMVS_BUILD" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$OPENMVS_PREFIX" \
    -DCMAKE_PREFIX_PATH="$ENV_PREFIX" \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_CUDA_HOST_COMPILER="$CXX" \
    -DVCG_ROOT="$VCG_SRC" \
    -DOpenMVS_USE_CUDA=ON \
    -DOpenMVS_USE_OPENMP=ON \
    -DOpenMVS_BUILD_TOOLS=ON \
    -DOpenMVS_BUILD_VIEWER=OFF \
    -DOpenMVS_USE_PYTHON=OFF \
    -DOpenMVS_USE_BREAKPAD=OFF \
    -DOpenMVS_ENABLE_TESTS=OFF \
    -DCMAKE_CUDA_ARCHITECTURES="80;89;90" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
# Four OpenMVS defaults are switched off, read from its CMakeLists at v2.4.0 rather than
# discovered by failing:
#   BUILD_VIEWER  ON by default and needs GLFW/OpenGL. Compute nodes are headless, so
#                 this would have failed the build AFTER COLMAP had finished compiling.
#   USE_PYTHON    ON by default and requires Python3 *Development* headers for bindings
#                 this workflow never calls.
#   USE_BREAKPAD  crash reporting; its find is QUIET so it would be skipped anyway, but
#                 there is no reason to link it.
#   ENABLE_TESTS  build time spent on something the GPU checks below cover better.
# Everything OpenMVS actually requires — Boost (iostreams, program_options, system,
# serialization), Eigen3, OpenCV, CGAL, VCG, CUDAToolkit — is already provided.

step "build OpenMVS with $NPROC cores"
cmake --build "$OPENMVS_BUILD" -j "$NPROC"
cmake --install "$OPENMVS_BUILD"

step "what was installed"
ls "$OPENMVS_PREFIX/bin/OpenMVS" 2>/dev/null || ls "$OPENMVS_PREFIX/bin"

step "verify on the GPU"
# The point of building here. A binary that compiled and linked is not a binary that
# runs: the driver library only exists on a node with a GPU, so this is the first moment
# either tool can actually be exercised.
FAILED=0

echo "--- OpenMVS binaries load the driver library"
for tool in DensifyPointCloud ReconstructMesh RefineMesh InterfaceCOLMAP TextureMesh; do
    if "$OPENMVS_PREFIX/bin/OpenMVS/$tool" --help >/dev/null 2>&1; then
        echo "    $tool: runs"
    else
        # --help exits non-zero in some OpenMVS tools; a missing library does not even
        # get that far, so distinguish the two. Captured, not piped — see the note by the
        # global_mapper check.
        TOOL_OUT=$("$OPENMVS_PREFIX/bin/OpenMVS/$tool" --help 2>&1 || true)
        if grep -qi "cannot open shared object" <<< "$TOOL_OUT"; then
            echo "    $tool: FAILED to load libraries" >&2; FAILED=1
        else
            echo "    $tool: runs (non-zero exit from --help, which is normal)"
        fi
    fi
done

echo "--- COLMAP sees the GPU"
# Feature extraction with use_gpu 1 on an empty database exercises the CUDA/OpenGL path
# far enough to fail loudly if the GPU is unusable, without needing any images.
TMPDB=$(mktemp -d)/probe.db
# Captured rather than piped into grep -q. Piping here would be actively dangerous: grep
# exits on its first match, colmap dies of SIGPIPE, pipefail marks the pipeline failed,
# and the `if` therefore reads FALSE — reporting "GPU initialised" precisely when a CUDA
# error WAS found. A safety check that inverts under its own failure mode is worse than
# no check.
GPU_PROBE=$(colmap feature_extractor --database_path "$TMPDB" --image_path "$TOOLS/src" \
        --FeatureExtraction.use_gpu 1 2>&1 || true)
# 'unrecognised option' is checked too, and this is why. The first version passed
# --SiftExtraction.use_gpu, COLMAP 3.9's name; 4.x moved the generic options to
# FeatureExtraction.*, so the probe aborted on a parse error, printed no CUDA text, and
# this check reported "GPU path initialised" for a command that never ran. A probe that
# passes when its own invocation is invalid tests nothing at all.
if grep -qiE "cuda error|no cuda|failed to initialize|unrecognised option|unrecognized option" \
        <<< "$GPU_PROBE"; then
    echo "    COLMAP could not use the GPU" >&2; FAILED=1
else
    echo "    COLMAP GPU path initialised"
fi

echo "--- global mapper present (the reason for upgrading)"
# `colmap -h` lists the subcommands; `colmap help` is not a command and errors out. The
# first version of this check used `colmap help`, so the grep always failed, and its
# fallback ran `colmap global_mapper -h >/dev/null 2>&1`, which segfaults with output
# redirected — reporting the feature MISSING when it works perfectly. A verification that
# fails on a working build is as bad as one that passes a broken one: it would have sent
# us rebuilding something that was already correct.
COLMAP_COMMANDS=$(colmap -h 2>&1 || true)
if grep -qw global_mapper <<< "$COLMAP_COMMANDS"; then
    echo "    global_mapper: available"
    # Prove it runs, not merely that it is listed.
    #
    # CAPTURE FIRST, THEN GREP. `cmd | grep -q x` exits the moment grep matches, which
    # closes the pipe, kills cmd with SIGPIPE, and under `set -o pipefail` marks the whole
    # pipeline failed — so a WORKING command tests as broken. This trap has now bitten
    # three times in this script (colmap -h | head, and twice here). Never pipe a
    # long-output command into an early-exiting reader inside a pipefail script.
    GLOBAL_MAPPER_HELP=$(colmap global_mapper -h 2>&1 || true)
    if grep -q "project_path" <<< "$GLOBAL_MAPPER_HELP"; then
        echo "    global_mapper: runs and accepts options"
    else
        echo "    global_mapper: listed but does not run" >&2; FAILED=1
    fi
else
    echo "    global_mapper: MISSING — this build cannot do global SfM" >&2; FAILED=1
fi

step "summary"
echo "COLMAP   : $ENV_PREFIX/bin/colmap"
echo "$COLMAP_BANNER" | head -2
# NOTE: this binary links the system BLAS (/usr/lib64/libflexiblas.so.3), which exists on
# compute nodes but NOT on the login node — there it fails with "libflexiblas.so.3:
# cannot open shared object file". That is harmless: COLMAP needs a GPU anyway, so it
# only ever runs on a compute node. Do not try to sanity-check it from the login node.
echo "OpenMVS  : $OPENMVS_PREFIX/bin/OpenMVS"
echo
echo "The old toolchain is untouched:"
echo "  COLMAP 3.9  : module load COLMAP/3.9-CUDA-11.7.0"
echo "  OpenMVS 2.3 : /data/gpfs/projects/punim2657/Photogrammetry/openmvs/install/bin/OpenMVS"

if [[ "$FAILED" -ne 0 ]]; then
    echo
    echo "BUILD COMPLETED BUT VERIFICATION FAILED — do not reconstruct with this." >&2
    echo >&2
    echo "If the failure is COLMAP not initialising the GPU, the 12.9-over-12.8 override" >&2
    echo "did not hold. There is a fallback that costs little: the global mapper is CPU" >&2
    echo "work, so the cpu_ build of COLMAP 4.1.1 still provides the thing we upgraded" >&2
    echo "for. Feature extraction and matching can keep using the GPU through the" >&2
    echo "existing COLMAP 3.9 module, whose database 4.x reads. Rebuild with:" >&2
    echo "  COLMAP_BUILD=cpu sbatch slurm/build_sfm_tools.slurm" >&2
    echo "and set MAPPER=global in reconstruct_group.slurm as usual." >&2
    exit 1
fi
echo
echo "Verified on $(hostname) with a GPU present."
echo "=== finished $(date) ==="
