#!/bin/bash

# SPDX-FileCopyrightText: Copyright (c) 2025 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.


# Exit on error
set -e

CONDA_ENV=${1:-"fc"}

# parse an optional second arg WITH_GCC11 to also manually use gcc-11 within the environment
WITH_GCC11=false
if [ $# -ge 2 ]; then
    if [ "$2" = "WITH_GCC11" ]; then
        WITH_GCC11=true
    fi
fi

CUDA_VERSION=${CUDA_VERSION:-"11.8.0"}

# Verify user arguments
echo "Arguments:"
echo "  CONDA_ENV: $CONDA_ENV"
echo "  WITH_GCC11: $WITH_GCC11"
echo "  CUDA_VERSION: $CUDA_VERSION"
echo ""

# Make sure TORCH_CUDA_ARCH_LIST matches the pytorch wheel setting.
# Reference: https://github.com/pytorch/pytorch/blob/main/.ci/manywheel/build_cuda.sh#L54
#
# (cuda11) $ python -c "import torch; print(torch.version.cuda, torch.cuda.get_arch_list())"
# 11.8 ['sm_50', 'sm_60', 'sm_61', 'sm_70', 'sm_75', 'sm_80', 'sm_86', 'sm_37', 'sm_90', 'compute_37']
#
# (cuda12) $ python -c "import torch; print(torch.version.cuda, torch.cuda.get_arch_list())"
# 12.8 ['sm_75', 'sm_80', 'sm_86', 'sm_90', 'sm_100', 'sm_120', 'compute_120']
#
# Check if CUDA_VERSION is supported
if [ "$CUDA_VERSION" = "11.8.0" ]; then
    export TORCH_CUDA_ARCH_LIST="7.0;7.5;8.0;8.6;9.0";
elif [ "$CUDA_VERSION" = "12.8.1" ]; then
    export TORCH_CUDA_ARCH_LIST="7.5;8.0;8.6;9.0;10.0;12.0";
else
    echo "Unsupported CUDA version: $CUDA_VERSION, available options are 11.8.0 and 12.8.1"
    exit 1
fi
echo "TORCH_CUDA_ARCH_LIST=$TORCH_CUDA_ARCH_LIST"

# Test if we have GCC<=11, and early-out if not
if [ ! "$WITH_GCC11" = true ]; then
    # Make sure gcc is at most 11 for nvcc compatibility
    gcc_version=$(gcc -dumpversion)
    if [ "$gcc_version" -gt 11 ]; then
        echo "Default gcc version $gcc_version is higher than 11. See note about installing gcc-11 (you may need 'sudo apt-get install gcc-11 g++-11') and rerun with ./install_env.sh fc WITH_GCC11"
        exit 1
    fi
fi

# If we're going to set gcc11, make sure it is available
if [ "$WITH_GCC11" = true ]; then
    # Ensure gcc-11 is on path
    if ! command -v gcc-11 2>&1 >/dev/null
    then
        echo "gcc-11 could not be found. Perhaps you need to run 'sudo apt-get install gcc-11 g++-11'?"
        exit 1
    fi
    if ! command -v g++-11 2>&1 >/dev/null
    then
        echo "g++-11 could not be found. Perhaps you need to run 'sudo apt-get install gcc-11 g++-11'?"
        exit 1
    fi

    HOST_CC_PATH=$(which gcc-11)
    HOST_CXX_PATH=$(which g++-11)
else
    HOST_CC_PATH=$(which gcc)
    HOST_CXX_PATH=$(which g++)
fi

# Create and activate conda environment
eval "$(conda shell.bash hook)"

# Finds the path of the environment if the environment already exists
CONDA_ENV_PATH=$(conda env list | sed -E -n "s/^${CONDA_ENV}[[:space:]]+\*?[[:space:]]*(.*)$/\1/p")
if [ -z "${CONDA_ENV_PATH}" ]; then
  echo "Conda environment '${CONDA_ENV}' not found, creating it"
  conda create --name ${CONDA_ENV} -y python=3.11
else
  echo "NOTE: Conda environment '${CONDA_ENV}' already exists at ${CONDA_ENV_PATH}, skipping environment creation"
fi
conda activate $CONDA_ENV

# Always clear stale compiler variables and set explicit host compiler paths.
# This prevents reuse of deleted env compiler paths (e.g. .../envs/OldEnv/bin/...-g++).
unset CC CXX CUDAHOSTCXX CMAKE_CUDA_HOST_COMPILER
conda env config vars unset CC CXX CUDAHOSTCXX CMAKE_CUDA_HOST_COMPILER >/dev/null 2>&1 || true
echo "Setting CC=$HOST_CC_PATH and CXX=$HOST_CXX_PATH in conda environment"
conda env config vars set CC=$HOST_CC_PATH CXX=$HOST_CXX_PATH CUDAHOSTCXX=$HOST_CXX_PATH

conda deactivate
conda activate $CONDA_ENV

# Make sure it worked
gcc_version=$($CC -dumpversion | cut -d '.' -f 1)
echo "gcc_version=$gcc_version"
if [ "$WITH_GCC11" = true ] && [ "$gcc_version" -gt 11 ]; then
    echo "gcc version $gcc_version is still higher than 11, setting gcc-11 failed"
    exit 1
fi

conda env config vars set TORCH_CUDA_ARCH_LIST=$TORCH_CUDA_ARCH_LIST
conda deactivate
conda activate $CONDA_ENV

# Install CUDA and PyTorch dependencies
# CUDA 11.8 supports until compute capability 9.0
if [ "$CUDA_VERSION" = "11.8.0" ]; then
    echo "Installing CUDA 11.8.0 ..."
    conda install -y cuda-toolkit cmake ninja -c nvidia/label/cuda-11.8.0
    # mkl 2024.1+ breaks this PyTorch build (undefined symbol: iJIT_NotifyEvent)
    conda install -y pytorch==2.1.2 torchvision==0.16.2 torchaudio==2.1.2 pytorch-cuda=11.8 "numpy<2.0" "mkl<2024.1" -c pytorch -c nvidia/label/cuda-11.8.0
    pip3 install --find-links https://nvidia-kaolin.s3.us-east-2.amazonaws.com/torch-2.1.2_cu118.html kaolin==0.17.0

# CUDA 12.8 supports compute capability 10.0 and 12.0
elif [ "$CUDA_VERSION" = "12.8.1" ]; then

    # get the GCC version so we can use it in the install command below
    # the _PATHs might already be set
    if [ ! "$WITH_GCC11" = true ]; then
        GCC_11_PATH=$(which gcc)
        GXX_11_PATH=$(which g++)
    fi

    gcc_version=$($GCC_11_PATH -dumpversion | cut -d '.' -f 1)

    echo "Installing CUDA 12.8.1 ..."
    conda install -y cuda-toolkit cmake ninja gcc_linux-64=$gcc_version -c nvidia/label/cuda-12.8.1
    pip3 install torch torchvision torchaudio --index-url https://download.pytorch.org/whl/cu128
    pip3 install --force-reinstall "numpy<2"

    # TODO move to using wheel once kaolin is available
    rm -fr thirdparty/kaolin
    git clone --recursive https://github.com/NVIDIAGameWorks/kaolin.git thirdparty/kaolin
    pushd thirdparty/kaolin
    git checkout c2da967b9e0d8e3ebdbd65d3e8464d7e39005203  # ping to a fixed commit for reproducibility
    sed -i 's!AT_DISPATCH_FLOATING_TYPES_AND_HALF(feats_in.type()!AT_DISPATCH_FLOATING_TYPES_AND_HALF(feats_in.scalar_type()!g' kaolin/csrc/render/spc/raytrace_cuda.cu
    pip install --upgrade pip
    pip install --no-cache-dir ninja imageio imageio-ffmpeg
    pip install --no-cache-dir        \
        -r tools/viz_requirements.txt \
        -r tools/requirements.txt     \
        -r tools/build_requirements.txt
    IGNORE_TORCH_VER=1 python setup.py install
    popd
    rm -fr thirdparty/kaolin

# Unsupported CUDA version
else
    echo "Unsupported CUDA version: $CUDA_VERSION, available options are 11.8.0 and 12.8.1"
    exit 1
fi

# Keep the PyTorch build installed above for every pip step below. Without this, pip replaces it
# with the latest torch (and numpy 2) as soon as a newer dependency asks for one, which breaks the
# compiled CUDA extensions (fused-ssim, the tracer) without any install error.
PIP_CONSTRAINT_FILE="$(pwd)/.pip-constraints.txt"
python - > "$PIP_CONSTRAINT_FILE" <<'PYEOF'
import torch, torchvision
print(f"torch=={torch.__version__}")
print(f"torchvision=={torchvision.__version__}")
print("numpy<2")
PYEOF
export PIP_CONSTRAINT="$PIP_CONSTRAINT_FILE"
echo "pip constraints: $(tr '\n' ' ' < "$PIP_CONSTRAINT_FILE")"

# Install OpenGL headers for the playground
# Use --override-channels to avoid conflicts with nvidia channel's cuda-toolkit spec
conda install -c conda-forge --override-channels mesa-libgl-devel-cos7-x86_64 -y

# Initialize git submodules and install Python requirements
git submodule update --init --recursive

# setuptools >=72 removed pkg_resources which torch 2.1 cpp_extension still needs
pip install "setuptools<72.1.0"

# --no-build-isolation lets fused-ssim's setup.py see the conda-installed torch
pip install --no-build-isolation -r requirements.txt
pip install -e .

# ── FullCircle masking pipeline ──────────────────────────────────────────
# Everything below lands in the SAME environment as training, except SAM 3,
# which gets its own environment at the end of this script.
pip install -r masking/requirements.txt

# SAM 2: install without deps to avoid upgrading torch (requires >=2.3.1
# but works fine at runtime with the torch version installed above).
# Used by thirdparty/sam-ui for the tracking step.
pip install --no-deps "git+https://github.com/facebookresearch/sam2.git"

# sam-ui tracking tool (used by run_masking.sh step 5)
pip install -e thirdparty/sam-ui

# Final check: the environment must still have the CUDA build of PyTorch and import the extensions
python - <<'PYEOF'
import torch
assert torch.version.cuda is not None, f"torch {torch.__version__} is not a CUDA build"
import fused_ssim, ncore, sam2  # noqa: F401
print(f"torch {torch.__version__} (CUDA {torch.version.cuda})")
PYEOF

# ── SAM 3 environment ────────────────────────────────────────────────────
# SAM 3 (ultralytics) needs torch >= 2.3, newer than the torch 2.1.2 used for
# training, so step 2 of scripts/run_masking.sh runs in its own environment.
SAM3_ENV="${CONDA_ENV}-sam3"
unset PIP_CONSTRAINT
conda deactivate
if [ -z "$(conda env list | sed -E -n "s/^${SAM3_ENV}[[:space:]]+.*$/found/p")" ]; then
    conda create --name ${SAM3_ENV} -y python=3.11
fi
conda activate ${SAM3_ENV}
if [ "$CUDA_VERSION" = "11.8.0" ]; then
    pip install torch==2.5.1 torchvision==0.20.1 --index-url https://download.pytorch.org/whl/cu118
else
    pip install torch torchvision --index-url https://download.pytorch.org/whl/cu128
fi
# CLIP is the text encoder of SAM 3; ultralytics would otherwise install it at the first run
pip install "ultralytics>=8.4.37" "git+https://github.com/ultralytics/CLIP.git"
python -c "from ultralytics.models.sam import SAM3SemanticPredictor; import torch, ultralytics; print(f'SAM 3 environment: torch {torch.__version__}, ultralytics {ultralytics.__version__}')"
conda deactivate
conda activate $CONDA_ENV

echo "Setup completed successfully!"
