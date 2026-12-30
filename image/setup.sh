#!/usr/bin/env bash
# Turns an AWS Deep Learning Base AMI (Ubuntu 24.04) into a llama.cpp server image.
# Run by Packer, or by hand on any NVIDIA GPU instance:  sudo ./setup.sh
set -euo pipefail

LLAMA_TAG="${LLAMA_TAG:-b13816}"      # NemoChonk needs b13468+, Glimmer 1.5 images b13489+
# GPUs the image can run on: 86 = A10G (g5), 89 = L4 and L40S (g6, g6e), 120 = RTX PRO 6000 (g7e)
CUDA_ARCHS="${CUDA_ARCHS:-86;89;120}"
CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC=/opt/llama.cpp-src

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 1; }

echo "==> Waiting for cloud-init"
cloud-init status --wait || true

echo "==> Installing build tools"
export DEBIAN_FRONTEND=noninteractive
apt-get -o DPkg::Lock::Timeout=600 update
apt-get -o DPkg::Lock::Timeout=600 install -y \
  git build-essential cmake ninja-build curl libssl-dev

echo "==> Checking GPU and CUDA"
nvidia-smi
[[ -x "$CUDA_HOME/bin/nvcc" ]] || { echo "nvcc not found in $CUDA_HOME" >&2; exit 1; }
echo "$CUDA_HOME/lib64" > /etc/ld.so.conf.d/llm-cuda.conf
ldconfig

echo "==> Building llama.cpp $LLAMA_TAG"
rm -rf "$SRC"
git clone --depth 1 --branch "$LLAMA_TAG" https://github.com/ggml-org/llama.cpp "$SRC"
PATH="$CUDA_HOME/bin:$PATH" cmake -S "$SRC" -B "$SRC/build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF \
  -DGGML_CUDA=ON \
  -DCMAKE_CUDA_ARCHITECTURES="$CUDA_ARCHS"
cmake --build "$SRC/build" --target llama-server
install -m 0755 "$SRC/build/bin/llama-server" /usr/local/bin/llama-server
rm -rf "$SRC"

echo "==> Installing services"
id llm &>/dev/null || useradd --system --home-dir /var/lib/llm --shell /usr/sbin/nologin llm
install -d -m 0755 /etc/llm
install -m 0755 "$HERE/files/llm-fetch"      /usr/local/bin/llm-fetch
install -m 0755 "$HERE/files/llm-work-sync"  /usr/local/bin/llm-work-sync
install -m 0644 "$HERE"/files/*.service      /etc/systemd/system/
systemctl daemon-reload
# These stay idle until user data writes /etc/llm/llm.env.
systemctl enable llm-fetch.service llama-server.service llm-work-sync.service

echo "==> Verifying"
if ldd /usr/local/bin/llama-server | grep 'not found'; then exit 1; fi
llama-server --version
devices="$(llama-server --list-devices 2>&1)"
echo "$devices"
grep -q CUDA0 <<<"$devices" || { echo "llama-server cannot see the GPU" >&2; exit 1; }
command -v aws
echo "==> Done"
