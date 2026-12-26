"""Measure the reference plate in a reconstruction, and refuse if it cannot be trusted.

The base is the only physical scale in these captures: its TOP FACE is a known 13 x 19 cm
(the conservator's record says "Top of the tree base (blue metal base) = 13x19cm" -- top,
because the base is a trapezoid and tapers). Measuring it in reconstruction units gives the
factor that turns every downstream mesh metric.

WHY NOT COLOUR. Three attempts at isolating the plate by colour failed, all the same way:
the clamp knobs are blue too, there are dozens of them along the whole rod, and they
dominate any fit. The rendered selection made it obvious and the numbers never did --
aspect ratios of 1.66, 1.95, 2.50 against a true 1.462, and scale factors disagreeing by
13-29%. SAM 3 prompted with "blue board" finds exactly ONE region at 0.94 confidence and no
knobs, so the isolation is done semantically and the geometry is only asked to measure.
For captures with a gray plate, use the rectangular metal plate prompt (top-1 at threshold
0.5) and let the same multi-view vote select from the full cloud, without a colour prefilter.

WHAT MAKES THE ANSWER CHECKABLE. A rectangle of known proportions is self-validating: the
long and short edges give two independent scale factors, and they can only agree if the
thing measured really is the plate. The aspect ratio is the same check stated as a shape,
and it is scale-free, so it catches a wrong region before any factor is computed. This
script refuses rather than reports when the checks fail -- a wrong scale is worse than no
scale, because nothing downstream would ever reveal it.

BOTH CLOUDS, AND THE COMPARISON IS A THIRD CHECK. The plate is measured in the SPARSE model
as well as the dense one. They share a coordinate frame and describe the same physical
object, so the two figures should match -- but they are produced by opposite methods.
Sparse keeps only points that many views agreed on and throws the rest away; dense must
return a depth for every pixel and has no way to abstain. On a smooth, low-texture surface
like this plate that difference matters: tree A03's dense stage built the plate TWICE, at
an angle, while its sparse model held one. Measuring only the dense cloud reported a
nonsense aspect ratio with no indication of why. A gap between the two is therefore not a
measurement problem to be tuned away -- it says the reconstruction is wrong, and which half.

When both pass, the figure taken is whichever fit's own two edges agree best -- a property
of the fit, not of the stage that produced it. Sparse is the more trustworthy cloud for
WHERE something is, but not for how big a low-texture flat thing is: a featureless plate
gives features only at its rim, so its rectangle is fitted to an outline. On A03 rebuilt
correctly that meant 8,467 sparse points against 666,682 dense, and the dense figure was
the right one. Use --dense-only to skip the cross-check, though that removes the check
that catches a duplicated plate.

Usage:
    python measure_base.py --dense <dense_workspace> --cloud <fused .ply> \\
        --out <dir> [--plate gray] [--views 24] [--dense-only] [--write-measurement-env]
"""
import argparse
import json
import os
import struct
import subprocess
import sys
from functools import cache
from pathlib import Path

import numpy as np
from PIL import Image
from scale_sidecar import plate_for_capture

LONG_MM, SHORT_MM = 190.0, 130.0          # top face of the base, from the record
TRUE_ASPECT = LONG_MM / SHORT_MM          # 1.4615
ASPECT_TOL = 0.05                         # ~3.4%; looser than this and the region is wrong
GRAY_BASE_PROMPT = "rectangular metal plate"
GRAY_BASE_THRESHOLD = 0.5


def plate_prompt_config(plate):
    """Return (prompt, threshold, max_instances) for the seasonal reference plate."""
    if plate == "gray":
        return GRAY_BASE_PROMPT, GRAY_BASE_THRESHOLD, 1
    return "blue board", 0.3, None


# ----------------------------------------------------------------- COLMAP model (undistorted)
def read_cameras(path):
    cams = {}
    with open(path, "rb") as f:
        (n,) = struct.unpack("<Q", f.read(8))
        for _ in range(n):
            cid, model, w, h = struct.unpack("<iiQQ", f.read(24))
            npar = {0: 3, 1: 4, 2: 4, 3: 5, 4: 8}.get(model, 4)
            par = struct.unpack("<" + "d" * npar, f.read(8 * npar))
            cams[cid] = dict(model=model, w=w, h=h, params=par)
    return cams


def read_images(path):
    out = []
    with open(path, "rb") as f:
        (n,) = struct.unpack("<Q", f.read(8))
        for _ in range(n):
            _, qw, qx, qy, qz, tx, ty, tz, cid = struct.unpack("<idddddddi", f.read(64))
            nm = b""
            while (c := f.read(1)) != b"\x00":
                nm += c
            (p,) = struct.unpack("<Q", f.read(8))
            f.seek(24 * p, 1)
            R = np.array([
                [1-2*(qy*qy+qz*qz), 2*(qx*qy-qz*qw), 2*(qx*qz+qy*qw)],
                [2*(qx*qy+qz*qw), 1-2*(qx*qx+qz*qz), 2*(qy*qz-qx*qw)],
                [2*(qx*qz-qy*qw), 2*(qy*qz+qx*qw), 1-2*(qx*qx+qy*qy)]])
            out.append(dict(name=nm.decode(), R=R, t=np.array([tx, ty, tz]), cam=cid))
    return out


def project(P, im, cam):
    """World points -> pixels, for an UNDISTORTED (pinhole) camera."""
    X = (im["R"] @ P.T).T + im["t"]
    z = X[:, 2]
    ok = z > 1e-6
    p = np.full((len(P), 2), -1.0)
    pr = X[ok, :2] / z[ok, None]
    m, par = cam["model"], cam["params"]
    if m == 1:                                    # PINHOLE fx fy cx cy
        fx, fy, cx, cy = par[:4]
    else:                                         # SIMPLE_PINHOLE / fallback
        fx = fy = par[0]; cx, cy = par[1], par[2]
    p[ok, 0] = fx * pr[:, 0] + cx
    p[ok, 1] = fy * pr[:, 1] + cy
    return p, ok


# ----------------------------------------------------------------- PLY (binary, list-tolerant)
def read_ply_xyzrgb(path):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from look_at_cloud import read_ply
    return read_ply(path)


def read_points3D(path):
    """The SPARSE cloud, straight out of the model, in the same frame as the dense one.

    Undistortion rewrites images and intrinsics but never moves a 3D point, so the model
    beside the dense workspace shares its coordinates and the two measurements are directly
    comparable -- which is the whole point of taking both.
    """
    xyz, rgb = [], []
    with open(path, "rb") as fh:
        (n,) = struct.unpack("<Q", fh.read(8))
        for _ in range(n):
            _, x, y, z, r, g, b, _err = struct.unpack("<QdddBBBd", fh.read(43))
            (track,) = struct.unpack("<Q", fh.read(8))
            fh.seek(8 * track, 1)
            xyz.append((x, y, z))
            rgb.append((r, g, b))
    return np.asarray(xyz), np.asarray(rgb, np.uint8)


def fuse_reference_depth(args, cams, imgs, mask_for_image):
    """Fuse only plate pixels from existing depth maps into the scale report directory."""
    mask_dir = args.out / "plate_masks"
    mask_dir.mkdir()
    detections = 0
    for index, im in enumerate(imgs, 1):
        mask = mask_for_image(im["name"])
        if mask is None:
            # Missing masks mean unmasked fusion in COLMAP. A missed view must be black.
            cam = cams[im["cam"]]
            mask = np.zeros((cam["h"], cam["w"]), dtype=np.uint8)
        else:
            detections += 1
        path = mask_dir / (im["name"] + ".png")
        path.parent.mkdir(parents=True, exist_ok=True)
        Image.fromarray(mask * 255).save(path)
        if index % 16 == 0:
            print(f"  plate masks {index}/{len(imgs)} ({detections} detections)", flush=True)
    print(f"  plate detected in {detections}/{len(imgs)} depth-map views", flush=True)
    output = args.out / "plate_fused.ply"
    subprocess.run([
        str(args.fuse_saved_depth), "stereo_fusion", "--workspace_path", str(args.dense),
        "--workspace_format", "COLMAP", "--input_type", "geometric",
        "--output_path", str(output), "--StereoFusion.mask_path", str(mask_dir),
        "--StereoFusion.cache_size", "8", "--StereoFusion.num_threads",
        os.environ.get("SLURM_CPUS_PER_TASK", "8"),
    ], check=True)
    return output


def gray_top_face(points, rig_center):
    """Select the major plane nearest the sherds from parallel plate and dial surfaces."""
    rng = np.random.default_rng(0)
    sample = points[rng.choice(len(points), min(len(points), 8000), replace=False)]
    center = np.median(sample, axis=0)
    _, _, axes = np.linalg.svd(sample - center, full_matrices=False)
    axis = axes[-1]
    if axis @ (rig_center - center) < 0:
        axis = -axis
    span = np.linalg.norm(np.percentile(sample, 98, axis=0) - np.percentile(sample, 2, axis=0))
    tolerance = 0.004 * span
    minimum_support = max(50, int(0.10 * len(sample)))
    planes = []
    remaining = sample - center
    for _ in range(3):
        if len(remaining) < minimum_support:
            break
        triangles = remaining[rng.integers(len(remaining), size=(192, 3))]
        normals = np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0])
        lengths = np.linalg.norm(normals, axis=1)
        nonzero = lengths > 0
        normals = normals[nonzero] / lengths[nonzero, None]
        offsets = np.einsum("ij,ij->i", normals, triangles[nonzero, 0])
        aligned = np.abs(normals @ axis) >= np.cos(np.deg2rad(20))
        normals, offsets = normals[aligned], offsets[aligned]
        if not len(normals):
            break
        inliers = np.abs(remaining @ normals.T - offsets) < tolerance
        best = np.argmax(inliers.sum(axis=0))
        support = inliers[:, best]
        if support.sum() < minimum_support:
            break
        plane_points = remaining[support]
        anchor = plane_points.mean(axis=0)
        _, _, plane_axes = np.linalg.svd(plane_points - anchor, full_matrices=False)
        normal = plane_axes[-1]
        height = (anchor @ normal) / (axis @ normal)
        planes.append((height, anchor, normal))
        remaining = remaining[~support]
    if not planes:
        return None
    height, anchor, normal = max(planes, key=lambda plane: plane[0])
    print(f"  {len(planes)} supported plane(s); selected rig-facing surface at {height:.5f} units")
    if normal @ axis < 0:
        normal = -normal
    return np.abs((points - center - anchor) @ normal) < tolerance, normal


def measure_cloud(tag, xyz, rgb, cams, imgs, args, mask_for_image, cv2, rig_center):
    """Isolate the reference plate in one cloud and measure its top face.

    Returns None when the cloud cannot support a measurement at all, so that the other
    cloud still gets its turn rather than the whole job stopping.
    """
    print("\n=== %s cloud: %s points ===" % (tag.upper(), format(len(xyz), ",")))
    if args.plate == "blue":
        r, b = rgb[:, 0].astype(int), rgb[:, 2].astype(int)
        cand = np.flatnonzero((b > r + 8) & (b > 30))
        print(f"  loose blue candidates: {len(cand):,}")
        floor = 5000 if tag == "dense" else 300
        if len(cand) < floor:
            print(f"  too few blue candidates ({len(cand)} < {floor}) -- skipping this cloud")
            return None
    else:
        cand = slice(None)
        print("  full cloud eligible for gray-plate voting")

    P = xyz[cand]
    inside = np.zeros(len(P), np.int32)
    seen = np.zeros(len(P), np.int32)
    detected = 0

    for k, im in enumerate(imgs, 1):
        mask = mask_for_image(im["name"])
        if mask is None:
            continue
        detected += 1
        H, W = mask.shape
        px, ok = project(P, im, cams[im["cam"]])
        u = np.round(px[:, 0]).astype(int)
        v = np.round(px[:, 1]).astype(int)
        vis = ok & (u >= 0) & (u < W) & (v >= 0) & (v < H)
        seen += vis
        inside[vis] += mask[v[vis], u[vis]] > 0
        if k % 8 == 0:
            print(f"  {k}/{len(imgs)} views", flush=True)
    print(f"  plate detected in {detected}/{len(imgs)} sampled views")

    ratio = np.divide(inside, np.maximum(seen, 1))
    keep = (seen >= 4) & (ratio >= args.vote)
    B = P[keep]
    print("  base points after voting: %s" % format(len(B), ","))
    if len(B) < (2000 if tag == "dense" else 150):
        print("  too few points survived the vote -- no stable plate in this cloud")
        return None

    # The plate is a tapered solid and the record's 190 x 130 is the TOP face, so the face
    # has to be chosen rather than averaged over.
    if args.plate == "gray":
        found = gray_top_face(B, rig_center)
        if found is None:
            print("  no supported plate plane")
            return None
        on_face, n = found
        face = B[on_face]
        if len(face) < (1000 if tag == "dense" else 80):
            print("  too few points on the rig-facing plane")
            return None
        _, _, Vt = np.linalg.svd(face - face.mean(0), full_matrices=False)
    else:
        ctr = B.mean(0)
        _, _, Vt = np.linalg.svd(B - ctr, full_matrices=False)
        n = Vt[2]
        if n @ (xyz.mean(0) - ctr) < 0:
            n = -n
        d = (B - ctr) @ n
        top = np.percentile(d, 97)
        face = B[d > top - 0.12 * (d.max() - d.min())]
        if len(face) < (1000 if tag == "dense" else 80):
            face = B[d > np.percentile(d, 80)]

    e1 = Vt[0] - (Vt[0] @ n) * n
    e1 /= np.linalg.norm(e1)
    e2 = np.cross(n, e1)
    uv = np.stack([(face - face.mean(0)) @ e1,
                   (face - face.mean(0)) @ e2], 1).astype(np.float32)
    c2 = np.median(uv, axis=0)
    rad = np.linalg.norm(uv - c2, axis=1)
    rect = cv2.minAreaRect(uv[rad < np.percentile(rad, 99.5)])
    w_r, h_r = rect[1]
    L, Sh = max(w_r, h_r), min(w_r, h_r)
    aspect = L / Sh
    s_long, s_short = LONG_MM / L, SHORT_MM / Sh
    disagree = abs(s_long - s_short) / ((s_long + s_short) / 2)

    print("  fitted top face: %.5f x %.5f units from %s points"
          % (L, Sh, format(len(face), ",")))
    print("  aspect ratio   : %.3f      (true %.3f)" % (aspect, TRUE_ASPECT))
    print("  mm/unit  long %9.3f   short %9.3f   disagreeing by %.1f%%"
          % (s_long, s_short, 100 * disagree))

    # Always render the selection. Every failure here came from fitting geometry to a
    # selection nobody had looked at.
    from look_at_cloud import render, basis
    vis_rgb = rgb.copy()
    selected = np.flatnonzero(keep) if args.plate == "gray" else cand[keep]
    vis_rgb[selected] = [255, 40, 40]
    if args.plate == "gray":
        vis_rgb[selected[on_face]] = [40, 240, 100]
    for nm, dirn in (("side", (0, 1, 0)), ("face", tuple(n))):
        Bb = basis(dirn)
        q = xyz @ Bb.T
        c = np.median(q[selected, :2], axis=0)
        e = float(np.ptp(q[selected, :2], axis=0).max()) * 2.0
        img, _, _ = render(xyz, vis_rgb, dirn, 1200, centre=c, extent=e, point_px=1)
        Image.fromarray(img).save(args.out / ("base_%s_%s.png" % (tag, nm)))

    ok_aspect = abs(aspect - TRUE_ASPECT) <= ASPECT_TOL
    return dict(cloud=tag, long_units=float(L), short_units=float(Sh), aspect=float(aspect),
                mm_per_unit_long=float(s_long), mm_per_unit_short=float(s_short),
                mm_per_unit=float(0.5 * (s_long + s_short)),
                disagreement=float(disagree), points=int(len(face)),
                accepted=bool(ok_aspect and disagree < 0.02))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dense", required=True, type=Path,
                    help="undistorted workspace: images/ and sparse/ inside")
    ap.add_argument("--cloud", required=True, type=Path, help="dense point cloud (.ply)")
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--views", type=int, default=24)
    ap.add_argument("--vote", type=float, default=0.6)
    ap.add_argument("--seg-side", type=int, default=1600)
    ap.add_argument("--capture", default="", help="DDMMYYYY/tree, for the season's reference plate")
    ap.add_argument("--plate", choices=("blue", "gray"),
                    help="reference appearance if the capture season is unspecified")
    ap.add_argument("--fuse-saved-depth", type=Path, metavar="COLMAP",
                    help="make a gray-plate-only cloud from existing geometric depth maps")
    ap.add_argument("--reuse-plate-depth", type=Path, metavar="REPORT_DIR",
                    help="read a previous gray plate fusion and masks without running SAM 3 again")
    ap.add_argument("--dense-only", action="store_true",
                    help="skip the sparse cross-check. Not recommended: that check is what "
                         "catches a dense cloud that has built the plate twice.")
    ap.add_argument("--write-measurement-env", action="store_true")
    args = ap.parse_args()
    if not args.capture and args.dense.parent.name == "work_colmap_openmvs":
        args.capture = "/".join(args.dense.parent.parent.parts[-2:])
    expected = plate_for_capture(args.capture)
    if expected and args.plate and args.plate != expected:
        ap.error(f"{args.capture} uses the {expected} plate")
    args.plate = expected or args.plate or "blue"
    if args.views < 1:
        ap.error("--views must be positive")
    if (args.fuse_saved_depth or args.reuse_plate_depth) and args.plate != "gray":
        ap.error("plate-depth options require --plate gray")
    if args.fuse_saved_depth and args.reuse_plate_depth:
        ap.error("choose either --fuse-saved-depth or --reuse-plate-depth")

    import cv2

    args.out.mkdir(parents=True, exist_ok=True)
    cams = read_cameras(args.dense / "sparse" / "cameras.bin")
    imgs = read_images(args.dense / "sparse" / "images.bin")
    print("model: %d views, %d camera(s)" % (len(imgs), len(cams)))

    if not args.reuse_plate_depth:
        import torch
        from transformers import Sam3Model, Sam3Processor

        dev = "cuda" if torch.cuda.is_available() else "cpu"
        model = Sam3Model.from_pretrained("facebook/sam3").to(dev).eval()
        proc = Sam3Processor.from_pretrained("facebook/sam3")

    if args.plate == "gray":
        imgs.sort(key=lambda im: im["name"])
        indices = np.linspace(0, len(imgs) - 1, min(len(imgs), args.views), dtype=int)
        sampled = [imgs[i] for i in indices]
    else:
        step = max(1, len(imgs) // args.views)
        sampled = imgs[::step][:args.views]
    prompt, prompt_threshold, prompt_max_instances = plate_prompt_config(args.plate)
    print(f"reference prompt: {prompt!r} "
          f"(threshold={prompt_threshold}, max_instances={prompt_max_instances or 'all'})")

    @cache
    def mask_for_image(name):
        if args.reuse_plate_depth:
            path = args.reuse_plate_depth / "plate_masks" / (name + ".png")
            with Image.open(path) as source:
                mask = np.array(source.convert("L"))
            return mask if mask.any() else None
        path = args.dense / "images" / name
        if not path.exists():
            return None
        with Image.open(path) as source:
            small = source.convert("RGB")
        width, height = small.size
        small.thumbnail((args.seg_side, args.seg_side))
        inputs = proc(images=small, text=prompt, return_tensors="pt").to(dev)
        with torch.inference_mode():
            outputs = model(**inputs)
        result = proc.post_process_instance_segmentation(
            outputs, threshold=prompt_threshold, mask_threshold=0.5,
            target_sizes=[(small.height, small.width)])[0]
        masks = result.get("masks")
        if masks is None or not len(masks):
            return None
        masks = masks.detach().cpu().numpy()
        if masks.ndim == 4:
            masks = masks[:, 0]
        if prompt_max_instances is not None and len(masks) > prompt_max_instances:
            scores = result.get("scores")
            if scores is not None and len(scores) == len(masks):
                order = np.argsort(-scores.detach().float().cpu().numpy().ravel())
                masks = masks[order[:prompt_max_instances]]
            else:
                masks = masks[:prompt_max_instances]
        mask = np.any(masks > 0.5, axis=0)
        return cv2.resize(mask.astype(np.uint8), (width, height), interpolation=cv2.INTER_NEAREST)

    # BOTH CLOUDS, and the comparison is the point. They describe the same plate, in the
    # same coordinate frame, by two different routes: sparse keeps only points that many
    # views agreed on and discards the rest, while dense must assign a depth to every pixel
    # and cannot abstain. Agreement means the scale is corroborated by two independent
    # methods. Disagreement means the reconstruction is at fault, not the ruler -- which is
    # what happened on tree A03, where the dense stage built the plate TWICE at an angle
    # while the sparse model had one. Measuring the dense cloud alone reported a bad aspect
    # ratio and left the cause invisible.
    xyz_d, rgb_d = read_ply_xyzrgb(args.cloud)
    rig_center = xyz_d.mean(0)
    cloud = args.cloud
    if args.fuse_saved_depth:
        cloud = fuse_reference_depth(args, cams, imgs, mask_for_image)
    elif args.reuse_plate_depth:
        cloud = args.reuse_plate_depth / "plate_fused.ply"
    if cloud != args.cloud:
        xyz_d, rgb_d = read_ply_xyzrgb(cloud)
    results = []
    r = measure_cloud("dense", xyz_d, rgb_d, cams, sampled, args, mask_for_image, cv2, rig_center)
    if r:
        results.append(r)
    if not args.dense_only:
        pts = args.dense / "sparse" / "points3D.bin"
        if pts.exists():
            xyz_s, rgb_s = read_points3D(pts)
            r = measure_cloud("sparse", xyz_s, rgb_s, cams, sampled, args, mask_for_image,
                              cv2, rig_center)
            if r:
                results.append(r)
        else:
            print("\n  no sparse points at %s -- cross-check skipped" % pts)

    print("\n" + "=" * 70)
    print("%-8s %8s %10s %15s  verdict" % ("cloud", "aspect", "mm/unit", "edge disagree"))
    for r in results:
        print("%-8s %8.3f %10.2f %14.1f%%  %s"
              % (r["cloud"], r["aspect"], r["mm_per_unit"], 100 * r["disagreement"],
                 "ok" if r["accepted"] else "FAILS ITS OWN CHECKS"))

    by = {r["cloud"]: r for r in results}
    cross = None
    if "dense" in by and "sparse" in by:
        a, b = by["dense"]["mm_per_unit"], by["sparse"]["mm_per_unit"]
        cross = abs(a - b) / ((a + b) / 2)
        print("\nsparse vs dense scale: %.1f%% apart" % (100 * cross))
        if cross > 0.03:
            print("  THE TWO CLOUDS DISAGREE ABOUT THE SAME PLATE. Two things cause this")
            print("  and they lead opposite ways, so LOOK AT base_dense_face.png AND")
            print("  base_sparse_face.png side by side before deciding which:")
            print("    DENSE built the plate more than once. It is smooth and low-texture,")
            print("      and dense stereo must return a depth for every pixel whether the")
            print("      photographs support one or not. A03 did exactly this while its")
            print("      camera solve was bent: aspect 2.341 against a true 1.462.")
            print("    SPARSE has too few points to fit a rectangle. A featureless plate")
            print("      yields features only at its edges and marks, so the fit rests on a")
            print("      rim rather than a face. On A03 rebuilt correctly that was 8,467")
            print("      points against 666,682 -- and the sparse figure was the wrong one.")
            print("  The per-cloud edge disagreement above says which fit is internally")
            print("  consistent, and that is a better guide than which stage produced it.")
        else:
            print("  they agree -- the scale is corroborated by two independent routes")

    ok = [r for r in results if r["accepted"]]
    # When both pass, take whichever fit's OWN two edges agree best. That is a property of
    # the fit rather than of the pipeline stage, and it is the honest tie-break: sparse is
    # the more trustworthy cloud for WHERE a thing is, but not for how big a low-texture
    # flat thing is, because it only carries points around its rim.
    chosen = min(ok, key=lambda r: r["disagreement"]) if ok else None
    cross_rejected = args.plate == "gray" and len(ok) == 2 and cross > 0.03
    if cross_rejected:
        chosen = None
    out = dict(reference=args.plate, capture=args.capture, dense_source=str(cloud), measurements=results,
               cross_cloud_disagreement=cross,
               chosen=(chosen["cloud"] if chosen else None), accepted=bool(chosen))
    if chosen:
        out.update({k: v for k, v in chosen.items() if k != "cloud"})
    (args.out / "base_measurement.json").write_text(json.dumps(out, indent=2))
    print("\nwrote %s/base_measurement.json and the selection renders -- LOOK AT THEM"
          % args.out)

    if not chosen:
        if cross_rejected:
            print("\n  REJECTED: individually plausible fits disagree between the two clouds.")
        else:
            print("\n  REJECTED: neither cloud produced a plate that passes its own checks.")
        print("  A wrong scale is worse than no scale -- nothing downstream would reveal it.")
        return 1
    if len(ok) == 1 and len(results) == 2:
        print("\n  NOTE: only the %s cloud passed. The other measured the same plate and"
              % chosen["cloud"])
        print("  failed, which is a finding about that cloud -- look at it before trusting")
        print("  anything else built from it.")

    print("\n  ACCEPTED from the %s cloud: %.3f mm per reconstruction unit"
          % (chosen["cloud"], chosen["mm_per_unit"]))
    if args.write_measurement_env:
        env = args.dense.parent / "measurement.env"
        env.write_text("d1_real_m=%.4f\nd1_rec_units=%.9f\nd2_real_m=%.4f\nd2_rec_units=%.9f\n"
                       % (LONG_MM / 1000, chosen["long_units"],
                          SHORT_MM / 1000, chosen["short_units"]))
        print("  wrote %s for scale_apply.py" % env)
    return 0


if __name__ == "__main__":
    sys.exit(main())
