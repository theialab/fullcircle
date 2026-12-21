#!/usr/bin/env bash
# Capturer masks for one scene.
#   bash scripts/run_masking.sh <scene_name> [data_root]
# Reads  <data_root>/<scene_name>/omni/images/*.png  (stitched 360° frames)
# Writes <data_root>/<scene_name>/masks/masks-{1,5}/camera{1,2}/<frame>_mask.png
set -euo pipefail

SCENE="${1:?usage: bash scripts/run_masking.sh <scene_name> [data_root]}"
DATAROOT="${2:-data}"

# Conda environments created by install_env.sh: the main one (masking, SAM 2, training)
# and a small one for the SAM 3 step, which needs a newer PyTorch.
MASK_ENV="${MASK_ENV:-fc}"
SAM3_ENV="${SAM3_ENV:-${MASK_ENV}-sam3}"
SAM3_MODEL="${SAM3_MODEL:-${HOME}/models/sam3/sam3.pt}"

DATAPATH="${DATAROOT}/${SCENE}"
PRE="pre_masking/sam3"
PRE_ABS="${DATAPATH}/${PRE}"
PERSPECTIVES="${DATAPATH}/pre_masking/perspectives"
PERSPECTIVE_MASKS="${PRE_ABS}/perspective_masks"
MASKS="masks"
LOGS="${PRE_ABS}/logs"
COMMON=(--scene "${SCENE}" --data_root "${DATAROOT}" --pre_masking "${PRE}")

if [ ! -d "${DATAPATH}/omni/images" ]; then
    echo "ERROR: ${DATAPATH}/omni/images not found (stitched 360° frames, one PNG per frame)." >&2
    exit 1
fi
if [ ! -f "${SAM3_MODEL}" ]; then
    echo "ERROR: SAM 3 checkpoint not found at ${SAM3_MODEL}." >&2
    echo "Download sam3.pt (https://huggingface.co/facebook/sam3) and set SAM3_MODEL=/path/to/sam3.pt." >&2
    exit 1
fi

if [ "${CONDA_DEFAULT_ENV:-}" != "${MASK_ENV}" ] && command -v conda > /dev/null; then
    source "$(conda info --base)/etc/profile.d/conda.sh"
    set +u; conda activate "${MASK_ENV}"; set -u
fi

if ! conda env list | grep -q "^${SAM3_ENV} "; then
    echo "ERROR: conda environment '${SAM3_ENV}' not found (install_env.sh creates it). Set SAM3_ENV=<name> to use another one." >&2
    exit 1
fi

mkdir -p "${LOGS}"

# Run one step, keep its output in a log file and show the end of it on failure.
step() {
    local name="$1" title="$2"
    shift 2
    echo "${title}"
    if ! "$@" > "${LOGS}/${name}.log" 2>&1; then
        echo "FAILED at: ${title}" >&2
        echo "Last lines of ${LOGS}/${name}.log:" >&2
        tail -n 25 "${LOGS}/${name}.log" >&2
        exit 1
    fi
}

rm -rf "${PERSPECTIVES}" "${PERSPECTIVE_MASKS}"

step 1_perspectives "[1/8] omnidirectionals → 6 cubemap faces" \
    python masking/omni2perspectives.py \
        --input_path "${DATAPATH}/omni/images" \
        --output_path "${PERSPECTIVES}"

step 2_sam3 "[2/8] mask perspectives (SAM 3)" \
    conda run --no-capture-output -n "${SAM3_ENV}" python masking/mask_perspectives.py \
        --input_path "${PERSPECTIVES}" \
        --output_path "${PERSPECTIVE_MASKS}" \
        --sam3-model "${SAM3_MODEL}"

step 3_primary "[3/8] perspective masks → omnidirectional masks (primary) & directions" \
    python masking/perspectives2omni.py \
        --input_path "${PERSPECTIVE_MASKS}" \
        --output_path "${PRE_ABS}/omni_masks_primary"

step 4_synthetic "[4/8] omnidirectional directions → synthetic fisheyes" \
    python masking/omni2synthetic.py "${COMMON[@]}"

step 5_sam2 "[5/8] mask synthetic fisheyes (SAM 2 automatic segmentation & tracking)" \
    python thirdparty/sam-ui/scripts/tracking_gui.py \
        --frames-path "${PRE_ABS}/synthetics" \
        --output-path "${PRE_ABS}/synthetic_masks" \
        --headless

step 6_final "[6/8] synthetic fisheye masks → omnidirectional masks (final)" \
    python masking/synthetic2omni.py "${COMMON[@]}"

step 7_fisheyes "[7/8] omnidirectional masks → raw fisheye masks" \
    python masking/omni2fisheyes.py "${COMMON[@]}"

step 8_dilate "[8/8] dilate raw fisheye masks" \
    python masking/dilate.py "${COMMON[@]}" --masks_dir "${MASKS}"

echo "Masks saved in ${DATAPATH}/${MASKS}/ (logs in ${LOGS}/)"
