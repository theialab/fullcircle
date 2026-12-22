#!/usr/bin/env bash
# Camera calibration for one scene.
#   bash scripts/run_colmap.sh <scene_name> [data_root]
# Reads  <data_root>/<scene_name>/images/camera{1,2}/  and  masks/masks-5/
# Writes <data_root>/<scene_name>/masks-colmap/, database.db and sparse/0/
set -euo pipefail

SCENE="${1:?usage: bash scripts/run_colmap.sh <scene_name> [data_root]}"
DATAROOT="${2:-data}"
DATAPATH="${DATAROOT}/${SCENE}"

# COLMAP binary (tested with 3.12). Set COLMAP=/path/to/colmap if it is not on PATH.
COLMAP="${COLMAP:-colmap}"
# Set COLMAP_USE_GPU=0 on machines without a display or a CUDA build of COLMAP (slower).
COLMAP_USE_GPU="${COLMAP_USE_GPU:-1}"

if ! command -v "${COLMAP}" > /dev/null; then
    echo "ERROR: '${COLMAP}' not found. Install COLMAP or set COLMAP=/path/to/colmap." >&2
    exit 1
fi

EXTRACT_GPU=()
MATCH_GPU=()
if [ "${COLMAP_USE_GPU}" = "0" ]; then
    # The option was renamed in COLMAP 3.12.
    if "${COLMAP}" feature_extractor -h 2>&1 | grep -q "FeatureExtraction.use_gpu"; then
        EXTRACT_GPU=(--FeatureExtraction.use_gpu 0)
        MATCH_GPU=(--FeatureMatching.use_gpu 0)
    else
        EXTRACT_GPU=(--SiftExtraction.use_gpu 0)
        MATCH_GPU=(--SiftMatching.use_gpu 0)
    fi
fi

## Step 0 - COLMAP masks: fisheye border with the capturer removed
python masking/make_colmap_masks.py --scene "${SCENE}" --data_root "${DATAROOT}"

## Step 1 - feature extraction
"${COLMAP}" feature_extractor \
    --image_path "${DATAPATH}/images" \
    --database_path "${DATAPATH}/database.db" \
    --ImageReader.mask_path "${DATAPATH}/masks-colmap" \
    --ImageReader.single_camera_per_folder 1 \
    --ImageReader.camera_model OPENCV_FISHEYE \
    ${EXTRACT_GPU[@]+"${EXTRACT_GPU[@]}"}

## Step 2 - exhaustive matching
"${COLMAP}" exhaustive_matcher \
    --database_path "${DATAPATH}/database.db" \
    ${MATCH_GPU[@]+"${MATCH_GPU[@]}"}

## Step 3 - sparse reconstruction
mkdir -p "${DATAPATH}/sparse"
"${COLMAP}" mapper \
    --image_path "${DATAPATH}/images" \
    --database_path "${DATAPATH}/database.db" \
    --output_path "${DATAPATH}/sparse"

# COLMAP can return several models; training reads sparse/0, so keep the largest one there.
LARGEST="$(dirname "$(ls -S "${DATAPATH}"/sparse/*/images.bin | head -n 1)")"
if [ "$(basename "${LARGEST}")" != "0" ]; then
    echo "COLMAP returned $(ls -d "${DATAPATH}"/sparse/*/ | wc -l) models; moving the largest ($(basename "${LARGEST}")) to sparse/0."
    mv "${DATAPATH}/sparse/0" "${DATAPATH}/sparse/_swap"
    mv "${LARGEST}" "${DATAPATH}/sparse/0"
    mv "${DATAPATH}/sparse/_swap" "${LARGEST}"
fi

echo "Calibration saved in ${DATAPATH}/sparse/0/"
