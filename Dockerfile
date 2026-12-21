FROM ubuntu:24.04

ARG CUDA_VERSION=11.8.0
ENV CUDA_VERSION=${CUDA_VERSION}
ENV DEBIAN_FRONTEND=noninteractive

# colmap and ffmpeg are only needed for your own captures (calibration, frame extraction)
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates wget git curl \
       build-essential gcc-11 g++-11 \
       libgl1-mesa-dev libglib2.0-0 \
       colmap ffmpeg \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL -o /tmp/miniconda.sh \
        https://repo.anaconda.com/miniconda/Miniconda3-py311_25.1.1-2-Linux-x86_64.sh && \
    bash /tmp/miniconda.sh -b -p /opt/conda && \
    rm /tmp/miniconda.sh
ENV PATH=/opt/conda/bin:$PATH
RUN conda init bash

ENV NVIDIA_VISIBLE_DEVICES=all
ENV NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics
ENV FORCE_CUDA=1
# The apt build of COLMAP has no CUDA and the container has no display
ENV COLMAP_USE_GPU=0

WORKDIR /workspace
COPY . .

RUN bash install_env.sh fc WITH_GCC11 \
    && conda clean -afy && rm -rf /root/.cache/pip

# LPIPS weights for the test metrics, so that training does not download them at the first run
RUN conda run -n fc python -c "from torchmetrics.image.lpip import LearnedPerceptualImagePatchSimilarity as L; L(net_type='vgg', normalize=True)"

RUN echo "conda activate fc" >> ~/.bashrc

# Every command runs inside the fc environment:
#   docker run --gpus all --ipc=host -it ... fullcircle                      (interactive shell)
#   docker run --gpus all --ipc=host ... fullcircle python train.py ...      (one command)
ENTRYPOINT ["conda", "run", "--no-capture-output", "-n", "fc"]
CMD ["bash"]
