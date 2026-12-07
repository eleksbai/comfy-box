#!/usr/bin/env bash
# 构建 ComfyUI 运行镜像 comfy-box:latest —— docker-compose.yaml 唯一引用的 tag。
#   ./build.sh                              # 默认代理 http://192.168.1.47:7897
#   PROXY=http://x.x.x.x:7890 ./build.sh    # 换代理
set -euo pipefail

# build context 就是本目录；Dockerfile 只 COPY entrypoint.sh 和 box/，其余内容由 .dockerignore 挡掉，
# 模型目录（可达几十 G）、.venv、.idea 都不会进构建
cd "$(dirname "$0")"

# COPY 的入口脚本缺失时提前报错，不要等 docker build 才失败
[ -f entrypoint.sh ] || { echo "entrypoint.sh 不存在，无法构建镜像" >&2; exit 1; }

# 构建期 apt / git / pip 全走宿主机 LAN 代理（github 与 download.pytorch.org 直连拉不动），
# 以 build-arg 注入 Dockerfile 的每个 RUN，运行期不受影响；Dockerfile 里默认不启用代理。
# 用 ${PROXY-...} 而不是 :-：PROXY= ./build.sh 传空值即显式不走代理。
PROXY="${PROXY-http://192.168.1.47:7897}"

# Dockerfile 只用基础语法（不依赖 BuildKit 专用参数），构建器用默认的即可
docker build -t comfy-box:latest --build-arg PROXY="$PROXY" .

# $ docker login --username=eleksbai crpi-xv8589d4arr9fcmd.cn-guangzhou.personal.cr.aliyuncs.com
  #$ docker tag [ImageId] crpi-xv8589d4arr9fcmd.cn-guangzhou.personal.cr.aliyuncs.com/eb_public/comfy-box:[镜像版本号]
  #$ docker push crpi-xv8589d4arr9fcmd.cn-guangzhou.personal.cr.aliyuncs.com/eb_public/comfy-box:[镜像版本号]
