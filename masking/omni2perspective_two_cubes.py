"""Render a 2:1 omnidirectional (equirectangular) image into cubemap faces.

The six faces are 90° pinhole views: camera0-3 look front, right, back and left,
camera4 and camera5 look along the vertical axis.
"""

from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

import cv2
import numpy as np
import PIL.Image


@dataclass
class VirtualCamera:
    """Square pinhole camera with the principal point at the image centre."""

    width: int
    height: int
    focal: float

    @property
    def params(self):
        return (self.focal, self.focal, self.width / 2.0, self.height / 2.0)


# cam_from_omni rotations of the six cubemap faces
CUBE_ROTATIONS = (
    ((1, 0, 0), (0, 1, 0), (0, 0, 1)),
    ((0, 0, -1), (0, 1, 0), (1, 0, 0)),
    ((-1, 0, 0), (0, 1, 0), (0, 0, -1)),
    ((0, 0, 1), (0, 1, 0), (-1, 0, 0)),
    ((-1, 0, 0), (0, 0, -1), (0, -1, 0)),
    ((-1, 0, 0), (0, 0, 1), (0, 1, 0)),
)


def create_virtual_camera(omni_height: int, fov_deg: float = 90) -> VirtualCamera:
    """Create a virtual perspective camera."""
    image_size = int(omni_height * fov_deg / 180)
    focal = image_size / (2 * np.tan(np.deg2rad(fov_deg) / 2))
    return VirtualCamera(image_size, image_size, focal)


def get_virtual_rotations() -> Sequence[np.ndarray]:
    """Rotations of the virtual cameras w.r.t. the omni (cam_from_omni), one per cubemap face."""
    return [np.array(rotation, dtype=np.float64) for rotation in CUBE_ROTATIONS]


def get_virtual_camera_rays(camera: VirtualCamera) -> np.ndarray:
    fx, fy, cx, cy = camera.params
    y, x = np.indices((camera.height, camera.width)).astype(np.float32)
    # The center of the upper left most pixel has coordinate (0.5, 0.5)
    xy = np.column_stack([x.ravel(), y.ravel()]) + 0.5
    rays = np.stack([(xy[:, 0] - cx) / fx, (xy[:, 1] - cy) / fy, np.ones(len(xy))], -1)
    rays /= np.linalg.norm(rays, axis=-1, keepdims=True)
    return rays


def spherical_img_from_cam(image_size, rays_in_cam: np.ndarray) -> np.ndarray:
    """Project rays into a 360 omni (spherical) image."""
    if image_size[0] != image_size[1] * 2:
        raise ValueError("Only 360° omnis are supported.")
    r = rays_in_cam.T
    yaw = np.arctan2(r[0], r[2])
    pitch = -np.arctan2(r[1], np.linalg.norm(r[[0, 2]], axis=0))
    u = (1 + yaw / np.pi) / 2
    v = (1 - pitch * 2 / np.pi) / 2
    return np.stack([u, v], -1) * image_size


def render_all_perspectives(
    omni_image: np.ndarray, camera: VirtualCamera, rotations: Sequence[np.ndarray]
) -> list:
    """Render the omni image into one perspective image per rotation."""
    omni_height, omni_width = omni_image.shape[:2]
    rays_in_cam = get_virtual_camera_rays(camera)
    images = []
    for cam_from_omni_r in rotations:
        rays_in_omni = rays_in_cam @ cam_from_omni_r
        xy_in_omni = spherical_img_from_cam((omni_width, omni_height), rays_in_omni)
        xy_in_omni = xy_in_omni.reshape(camera.height, camera.width, 2).astype(np.float32)
        xy_in_omni -= 0.5  # COLMAP to OpenCV pixel origin.
        images.append(
            cv2.remap(
                omni_image,
                *np.moveaxis(xy_in_omni, -1, 0),
                cv2.INTER_LINEAR,
                borderMode=cv2.BORDER_WRAP,
            )
        )
    return images


def save_image(path: Path, image: np.ndarray) -> None:
    path = Path(path)
    path.parent.mkdir(exist_ok=True, parents=True)
    PIL.Image.fromarray(image).save(path)


def make_contact_sheet(images: Sequence[np.ndarray], labels: Sequence[str], tile_size: int = 360, columns: int = 3) -> np.ndarray:
    """All perspective images side by side, each with its label (for --visualize)."""
    rows = int(np.ceil(len(images) / columns))
    sheet = np.zeros((rows * tile_size, columns * tile_size, 3), dtype=np.uint8)
    for idx, (image, label) in enumerate(zip(images, labels)):
        tile = cv2.resize(image, (tile_size, tile_size), interpolation=cv2.INTER_AREA)
        if tile.ndim == 2:
            tile = np.repeat(tile[..., None], 3, axis=-1)
        tile = np.ascontiguousarray(tile[..., :3])
        cv2.putText(tile, label, (10, 28), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (255, 255, 255), 2, cv2.LINE_AA)
        row, col = divmod(idx, columns)
        sheet[row * tile_size : (row + 1) * tile_size, col * tile_size : (col + 1) * tile_size] = tile
    return sheet


def make_owner_overlay(omni_image: np.ndarray, rotations: Sequence[np.ndarray], output_width: int = 1440, alpha: float = 0.38) -> np.ndarray:
    """The omni image tinted by the cubemap face that covers each pixel (for --visualize)."""
    output_height = output_width // 2
    omni = cv2.resize(omni_image, (output_width, output_height), interpolation=cv2.INTER_AREA)
    if omni.ndim == 2:
        omni = np.repeat(omni[..., None], 3, axis=-1)
    omni = omni[..., :3].astype(np.float32)

    v, u = np.indices((output_height, output_width)).astype(np.float64)
    yaw = ((u + 0.5) / output_width * 2 - 1) * np.pi
    pitch = -((v + 0.5) / output_height * 2 - 1) * np.pi / 2
    directions = np.stack([np.sin(yaw) * np.cos(pitch), -np.sin(pitch), np.cos(yaw) * np.cos(pitch)], -1)
    centers = np.stack([np.asarray(r)[2] for r in rotations])  # viewing direction of each face in the omni frame
    owner = np.argmax(directions @ centers.T, axis=-1)

    colors = np.array(
        [(230, 60, 60), (60, 180, 75), (60, 110, 230), (245, 190, 40), (160, 70, 200), (60, 200, 200)],
        dtype=np.float32,
    )
    tint = colors[owner % len(colors)]
    return ((1 - alpha) * omni + alpha * tint).clip(0, 255).astype(np.uint8)
