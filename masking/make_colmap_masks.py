"""Write the masks COLMAP uses for feature extraction.

COLMAP ignores pixels where the mask is 0, so each mask is the fisheye border mask
with the capturer removed. For an image <camera>/<frame>.png the mask is saved as
<scene>/masks-colmap/<camera>/<frame>.png.png (COLMAP's naming rule).
"""

import argparse
import os

import cv2

parser = argparse.ArgumentParser()
parser.add_argument("--scene", required=True)
parser.add_argument("--data_root", default="data")
parser.add_argument("--masks", default="masks/masks-5", help="capturer masks, relative to the scene")
parser.add_argument("--out", default="masks-colmap", help="output folder, relative to the scene")
parser.add_argument("--border_train", default="masking/mask_train.png")
parser.add_argument("--border_test", default="masking/mask_test.png")
parser.add_argument("--test_frame_suffix", default="_test")
args = parser.parse_args()

scene_dir = os.path.join(args.data_root, args.scene)
images_dir = os.path.join(scene_dir, "images")
borders = {
    False: cv2.imread(args.border_train, cv2.IMREAD_GRAYSCALE),
    True: cv2.imread(args.border_test, cv2.IMREAD_GRAYSCALE),
}

n_images, n_without_capturer_mask = 0, 0
for camera in sorted(os.listdir(images_dir)):
    camera_dir = os.path.join(images_dir, camera)
    if not os.path.isdir(camera_dir):
        continue
    out_dir = os.path.join(scene_dir, args.out, camera)
    os.makedirs(out_dir, exist_ok=True)

    for name in sorted(os.listdir(camera_dir)):
        stem, ext = os.path.splitext(name)
        if ext.lower() not in (".png", ".jpg", ".jpeg"):
            continue
        is_test = bool(args.test_frame_suffix) and stem.endswith(args.test_frame_suffix)
        mask = borders[is_test].copy()

        capturer_path = os.path.join(scene_dir, args.masks, camera, stem + "_mask.png")
        capturer = cv2.imread(capturer_path, cv2.IMREAD_GRAYSCALE) if os.path.exists(capturer_path) else None
        if capturer is None:
            n_without_capturer_mask += 1
        else:
            if capturer.shape != mask.shape:
                mask = cv2.resize(mask, (capturer.shape[1], capturer.shape[0]), interpolation=cv2.INTER_NEAREST)
            mask[capturer > 127] = 0

        cv2.imwrite(os.path.join(out_dir, name + ".png"), mask)
        n_images += 1

print(f"{n_images} COLMAP masks saved in {os.path.join(scene_dir, args.out)}")
if n_without_capturer_mask:
    print(f"{n_without_capturer_mask} images have no capturer mask in {args.masks} (border mask only).")
