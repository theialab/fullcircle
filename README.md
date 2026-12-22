# FullCircle: Effortless 3D Reconstruction from Casual 360° Captures
[![Webpage](https://img.shields.io/badge/Webpage-1F6FEB?style=for-the-badge&logo=googlechrome&logoColor=white)](https://theialab.github.io/fullcircle/)
[![arXiv](https://img.shields.io/badge/arXiv-B31B1B?style=for-the-badge&logo=arxiv&logoColor=white)](https://arxiv.org/abs/2603.22572)
[![Data](https://img.shields.io/badge/Data-0F766E?style=for-the-badge&logo=huggingface&logoColor=white)](https://huggingface.co/datasets/youlenda/FullCircle)

[Yalda Foroutan](https://youlenda.github.io)\*,
[Ipek Oztas](https://ipekoztas.github.io)\*,
[Daniel Rebain](http://drebain.com),
[Aysegul Dundar](https://www.cs.bilkent.edu.tr/~adundar/),
[Kwang Moo Yi](https://www.cs.ubc.ca/~kmyi/),
[Lily Goli](https://lilygoli.github.io)†,
[Andrea Tagliasacchi](https://theialab.ca)†

Official implementation of **FullCircle**, a method for robust 3D reconstruction from casual 360° captures.

![Teaser](docs/static/images/teaser_v8.png)

## Installation

`install_env.sh` creates two conda environments: `fc` runs training, rendering
and the masking workflow, and `fc-sam3` is used only by the SAM 3 step of the
masking script (SAM 3 needs a newer PyTorch than the trainer).

### Option A: Conda (local)

```bash
git clone --recursive https://github.com/theialab/fullcircle.git
cd fullcircle
bash install_env.sh fc
conda activate fc
```

`install_env.sh` defaults to CUDA 11.8 (`torch 2.1.2`). For newer GPUs
(e.g. Blackwell / `sm_120`) build against CUDA 12.8 instead:

```bash
CUDA_VERSION=12.8.1 bash install_env.sh fc
```

If your system `gcc` is newer than 11 (common on Ubuntu 24.04), install
`gcc-11`/`g++-11` and pass `WITH_GCC11`:

```bash
sudo apt-get install gcc-11 g++-11
bash install_env.sh fc WITH_GCC11
```

### Option B: Docker

```bash
git clone --recursive https://github.com/theialab/fullcircle.git
cd fullcircle
docker build -t fullcircle .
docker run --gpus all --ipc=host -it \
  -v $(pwd)/data:/workspace/data \
  -v $(pwd)/runs:/workspace/runs \
  fullcircle
```

This opens a shell with the `fc` environment active; `data/` and `runs/` are shared
with the host; `--ipc=host` gives the data loader enough shared memory. The image
also has the SAM 3 environment, COLMAP and ffmpeg. If the build or the container
cannot reach the internet (name resolution errors), add `--network=host` to
`docker build` and `docker run`.

## Data

Download scenes from [HuggingFace](https://huggingface.co/datasets/youlenda/FullCircle) and extract them in the repository folder:

```bash
pip install -U huggingface_hub
# one scene (7-18 GB) and the capturer masks of all scenes (0.4 GB)
huggingface-cli download youlenda/FullCircle dataset/room1.tar.gz dataset/masks.tar \
  --repo-type dataset --local-dir .
mkdir -p data
tar xf dataset/room1.tar.gz --strip-components=1 -C data   # -> data/room1/
tar xf dataset/masks.tar    --strip-components=1 -C data   # -> data/<scene_name>/masks/ and masks_4/
```

Extract `masks.tar` after the scenes: it holds the current (SAM 3) capturer masks.

Each scene is organized as follows:
```
data/<scene_name>/
├── images/              # fisheye frames, 2880x2880 (camera1/, camera2/)
├── images_4/            # the same frames at 1/4 resolution (used for training)
├── masks/masks-5/       # capturer masks, 255 = capturer (camera1/, camera2/)
├── masks_4/masks-5_4/   # the same masks at 1/4 resolution
├── omni/images/         # 360° omnidirectional frames
└── sparse/0/            # COLMAP reconstruction
```

Test frames end with `_test` (a separate tripod capture, so they have no masks).

## Usage

### 1. Training

```bash
python train.py \
  --config-name apps/colmap_3dgrt.yaml \
  path=data/<scene_name> \
  out_dir=runs \
  dataset.downsample_factor=4 \
  dataset.test_frame_suffix="_test"
```

Training stops with an error if a training frame has no capturer mask. To train
on the unmasked images (plain 3DGRT baseline), add `dataset.use_masks=false`.
For a capture without separate test frames, add `dataset.test_split_interval=8`
to hold out every 8th frame.

### 2. Rendering

```bash
python render.py \
  --checkpoint runs/<scene_name>/ckpt_last.pt \
  --out-dir runs/<scene_name>
```

## Your own capture

Masks and COLMAP files are already provided in the released data; the steps
below are only needed for a new capture.

**Capture.** We used an Insta360 X4 and extracted frames at 5 FPS (2880x2880 per
lens). Use fixed manual exposure and white balance. Scenes with little texture
(e.g. empty rooms) can fail in COLMAP.

**Frames.** The raw camera file holds one video per lens. We split it into the
two fisheye videos with ffmpeg and extract their frames, e.g.
`ffmpeg -i <lens_video> -vf fps=5 images/camera1/frame_%04d.png`. The stitched
360° frames are exported with the camera's software, with direction lock,
stabilization and chromatic-aberration correction turned off: the masks are
mapped back to the fisheye frames with a fixed rotation, so the stitched frames
must not be re-oriented.

**Folder layout.** Put the frames in `data/<scene_name>/`, with the same file
name for the same time step:

```
data/<scene_name>/
├── images/camera1/frame_0001.png   # front fisheye
├── images/camera2/frame_0001.png   # rear fisheye
└── omni/images/frame_0001.png      # stitched 360° frame (equirectangular)
```

`masking/mapping.txt` holds the fisheye intrinsics and the lens rotations of our
camera, which map the stitched frame to the two fisheye frames. For a different
camera model or resolution, replace it with the values of your camera.

**1. Masking**

Download the SAM 3 checkpoint `sam3.pt` (access is requested on
[its model page](https://huggingface.co/facebook/sam3)), then:

```bash
SAM3_MODEL=/path/to/sam3.pt bash scripts/run_masking.sh <scene_name>
```

`SAM3_MODEL` defaults to `~/models/sam3/sam3.pt`. Masks are saved in
`data/<scene_name>/masks/`, and the log of every step in
`data/<scene_name>/pre_masking/sam3/logs/`. With Docker, mount the checkpoint
folder, e.g. `-v ~/models/sam3:/root/models/sam3`.

**2. Camera calibration with COLMAP**

```bash
bash scripts/run_colmap.sh <scene_name>
```

The script first writes the COLMAP masks (`masks-colmap/`): the fisheye border
(`masking/mask_train.png`) with the capturer removed; COLMAP ignores pixels where
the mask is 0. Set `COLMAP=/path/to/colmap` if COLMAP is not on your `PATH`, and
`COLMAP_USE_GPU=0` on a machine without a display or a CUDA build of COLMAP.
Check in the COLMAP GUI that the front and rear frames are all registered.

**3. Downsample and train**

```bash
python scripts/downsample_images.py --scene <scene_name>   # -> images_4/
```

Then train as above; the full-resolution masks are resized automatically.

## Troubleshooting

- **Black renders on Turing GPUs (RTX 20xx, Quadro RTX):** add
  `render.primitive_type=custom` to the training command and clear
  `~/.cache/torch_extensions/*/lib3dgrt_cc`.
- **Low PSNR on a held-out test set:** metrics should be computed outside the
  capturer masks; make sure the test frames have masks too.

## BibTeX
```bibtex
@article{foroutan2026fullcircle,
  title   = {FullCircle: Effortless 3D Reconstruction from Casual 360° Captures},
  author  = {Foroutan, Yalda and Oztas, Ipek and Rebain, Daniel and Dundar, Aysegul and Yi, Kwang Moo and Goli, Lily and Tagliasacchi, Andrea},
  journal = {arXiv preprint arXiv:2603.22572},
  year    = {2026}
}
