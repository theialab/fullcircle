"""Downsample the fisheye frames of a scene: <scene>/images/ -> <scene>/images_<factor>/.

Training with dataset.downsample_factor=4 reads <scene>/images_4/.
"""

import argparse
import os

import cv2

parser = argparse.ArgumentParser()
parser.add_argument("--scene", required=True)
parser.add_argument("--data_root", default="data")
parser.add_argument("--factor", type=int, default=4)
args = parser.parse_args()

scene_dir = os.path.join(args.data_root, args.scene)
src_root = os.path.join(scene_dir, "images")
dst_root = os.path.join(scene_dir, f"images_{args.factor}")

n = 0
for folder, _, files in os.walk(src_root):
    out_folder = os.path.join(dst_root, os.path.relpath(folder, src_root))
    for name in sorted(files):
        if os.path.splitext(name)[1].lower() not in (".png", ".jpg", ".jpeg"):
            continue
        image = cv2.imread(os.path.join(folder, name), cv2.IMREAD_UNCHANGED)
        height, width = image.shape[:2]
        small = cv2.resize(image, (width // args.factor, height // args.factor), interpolation=cv2.INTER_AREA)
        os.makedirs(out_folder, exist_ok=True)
        cv2.imwrite(os.path.join(out_folder, name), small)
        n += 1

print(f"{n} images saved in {dst_root}")
