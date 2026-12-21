"""Reconstruct omnidirectional masks from the masks of the cubemap faces.

For every frame this writes the omni mask (union of the face masks) and
centers/<frame>.csv with the direction of the mask centre seen by each face,
weighted by the area of the masked object; omni2synthetic.py re-centers on it.
"""

import logging
from pathlib import Path

import cv2
import numpy as np
import PIL.Image
from tqdm import tqdm

try:
    from omni2perspective_two_cubes import create_virtual_camera, get_virtual_rotations
except ImportError:
    from masking.omni2perspective_two_cubes import create_virtual_camera, get_virtual_rotations


def omni_directions(omni_size, row_start: int, row_end: int) -> np.ndarray:
    """Unit directions of the omni pixels in rows [row_start, row_end)."""
    omni_width, omni_height = omni_size
    v_coords, u_coords = np.meshgrid(np.arange(row_start, row_end), np.arange(omni_width), indexing="ij")
    u = (u_coords.ravel() + 0.5) / omni_width
    v = (v_coords.ravel() + 0.5) / omni_height
    yaw = (u * 2 - 1) * np.pi
    pitch = -(v * 2 - 1) * np.pi / 2
    return np.stack([np.sin(yaw) * np.cos(pitch), -np.sin(pitch), np.cos(yaw) * np.cos(pitch)], axis=1)


def reconstruct_omni_mask(masks, rotations, omni_size, camera, chunk_rows: int = 128) -> np.ndarray:
    """Union of the face masks, sampled with nearest neighbour."""
    omni_width, omni_height = omni_size
    fx, fy, cx0, cy0 = camera.params
    omni_mask = np.zeros((omni_height, omni_width), dtype=np.uint8)

    for row_start in range(0, omni_height, chunk_rows):
        row_end = min(row_start + chunk_rows, omni_height)
        directions = omni_directions(omni_size, row_start, row_end)
        chunk = omni_mask[row_start:row_end].reshape(-1)

        for mask, cam_from_omni_r in zip(masks, rotations):
            if mask is None:
                continue
            directions_cam = directions @ cam_from_omni_r.T
            valid = np.where(directions_cam[:, 2] > 0)[0]
            d = directions_cam[valid]
            x = fx * d[:, 0] / d[:, 2] + cx0
            y = fy * d[:, 1] / d[:, 2] + cy0
            in_bounds = (x >= 0) & (x < camera.width) & (y >= 0) & (y < camera.height)
            if not np.any(in_bounds):
                continue
            h, w = mask.shape[:2]
            # pixel (i, j) covers [i, i + 1) x [j, j + 1)
            x_int = np.clip(np.floor(x[in_bounds]), 0, w - 1).astype(np.int32)
            y_int = np.clip(np.floor(y[in_bounds]), 0, h - 1).astype(np.int32)
            sampled = ((mask > 127).astype(np.uint8) * 255)[y_int, x_int]
            idx = valid[in_bounds]
            chunk[idx] = np.maximum(chunk[idx], sampled)

    return omni_mask


def component_area_at_point(mask: np.ndarray, cx: float, cy: float) -> int:
    """Pixel area of the connected component containing (cx, cy); 0 if there is none."""
    if mask is None:
        return 0
    bin_mask = (mask > 127).astype(np.uint8)
    if bin_mask.sum() == 0:
        return 0
    num_labels, labels, stats, _ = cv2.connectedComponentsWithStats(bin_mask, connectivity=8)
    x = int(np.clip(round(cx), 0, bin_mask.shape[1] - 1))
    y = int(np.clip(round(cy), 0, bin_mask.shape[0] - 1))
    lbl = labels[y, x]
    if lbl <= 0 or lbl >= num_labels:
        return 0
    return int(stats[lbl, cv2.CC_STAT_AREA])


def load_centers(centers_path: Path) -> dict:
    """centers.csv of one face (filename,cx,cy) as {filename: (cx, cy)}."""
    centers = {}
    if not centers_path.exists():
        return centers
    with open(centers_path, "r") as f:
        f.readline()  # header
        for line in f:
            parts = line.strip().split(",")
            if len(parts) == 3:
                centers[parts[0]] = (float(parts[1]), float(parts[2]))
    return centers


def load_mask(path: Path):
    if not path.exists():
        return None
    mask = np.array(PIL.Image.open(path))
    if mask.ndim == 3:
        mask = cv2.cvtColor(mask[..., :3], cv2.COLOR_RGB2GRAY)
    return mask


def run(args) -> None:
    input_dir = Path(args.input_path)
    output_dir = Path(args.output_path)
    output_dir.mkdir(exist_ok=True, parents=True)
    centers_dir = output_dir / "centers"
    centers_dir.mkdir(exist_ok=True, parents=True)

    num_cameras = args.num_cameras
    rotations = get_virtual_rotations()[:num_cameras]
    mask_dirs = [input_dir / f"perspective_camera{idx}" / args.mask_subdir for idx in range(num_cameras)]

    mask_names = sorted({p.name for d in mask_dirs if d.exists() for p in d.glob(args.pattern) if p.suffix.lower() in (".png", ".jpg")})
    if not mask_names:
        raise FileNotFoundError(f"No masks matching {args.pattern!r} found in {input_dir}/perspective_camera*/{args.mask_subdir}.")

    omni_height = args.omni_height
    if omni_height is None:
        first = next(m for m in (load_mask(d / mask_names[0]) for d in mask_dirs) if m is not None)
        omni_height = int(first.shape[0] * 180 / args.fov_deg)
    omni_size = (omni_height * 2, omni_height)
    camera = create_virtual_camera(omni_height, args.fov_deg)
    fx, fy, cx0, cy0 = camera.params
    omni_w, omni_h = omni_size

    face_centers = [load_centers(input_dir / f"perspective_camera{idx}" / "centers.csv") for idx in range(num_cameras)]

    logging.info("Reconstructing %d omni masks (%dx%d) from %d faces.", len(mask_names), omni_w, omni_h, num_cameras)
    for mask_name in tqdm(mask_names, desc="Reconstructing omni masks"):
        masks = [load_mask(d / mask_name) for d in mask_dirs]
        if all(m is None for m in masks):
            logging.error("No valid masks found for %s", mask_name)
            continue

        omni_mask = reconstruct_omni_mask(masks, rotations, omni_size, camera, args.chunk_rows)

        rows = []
        for cam_idx, cam_from_omni_r in enumerate(rotations):
            cx, cy = face_centers[cam_idx].get(mask_name, (np.nan, np.nan))
            if not np.isfinite(cx) or not np.isfinite(cy):
                continue

            # area of the object that contains (cx, cy) in this face, used as weight
            area_px = component_area_at_point(masks[cam_idx], cx, cy)
            weight = float(area_px)

            # pixel -> camera ray -> omni direction -> equirectangular coordinates
            dir_cam = np.array([(cx - cx0) / fx, (cy - cy0) / fy, 1.0], dtype=np.float64)
            dir_cam /= np.linalg.norm(dir_cam)
            x, y, z = cam_from_omni_r.T @ dir_cam
            yaw = np.arctan2(x, z)
            pitch = -np.arcsin(y)
            u = (yaw / np.pi + 1.0) * 0.5
            v = (-2.0 * pitch / np.pi + 1.0) * 0.5
            px = int(np.clip(u * omni_w, 0, omni_w - 1))
            py = int(np.clip(v * omni_h, 0, omni_h - 1))
            rows.append((mask_name, cam_idx, u, v, px, py, float(yaw), float(pitch), area_px, weight))

        with open(centers_dir / Path(mask_name).with_suffix(".csv"), "w") as f:
            f.write("filename,cam_idx,u,v,px,py,yaw_rad,pitch_rad,area_px,weight\n")
            for fname, cami, uu, vv, pxx, pyy, yawr, pr, area_px, w in rows:
                f.write(f"{fname},{cami},{uu:.6f},{vv:.6f},{pxx},{pyy},{yawr:.9f},{pr:.9f},{area_px},{w:.3f}\n")

        PIL.Image.fromarray(omni_mask).save(output_dir / mask_name)

    logging.info("Done. Output saved to %s", output_dir)
