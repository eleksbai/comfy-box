# 通用 ComfyUI 运行镜像：ComfyUI 源码、python venv、torch、内置自定义节点全部打进镜像，
# 运行时不依赖宿主任何本地文件，唯一的运行时映射是模型权重目录（见 docker-compose.yaml）。
# 构建走 ./build.sh（产物 tag: comfy-box:latest），构建上下文就是本目录，只 COPY 入口脚本
# entrypoint.sh 和 box/ 目录（其余内容靠 .dockerignore 挡掉，模型目录几十 G 不会进上下文）：
#   ./build.sh
#   或 docker build -t comfy-box:latest .
#
# 宿主要求：NVIDIA 驱动 >= 580 + NVIDIA Container Toolkit（torch cu130 wheel 的下限）。
FROM nvidia/cuda:13.0.2-cudnn-devel-ubuntu24.04

# 选 devel 而非 runtime：triton JIT 编译需要 ptxas。
# 构建期代理，只给 apt / git / pip 用，默认不启用：
#   docker build --build-arg PROXY=http://host:port .
ARG PROXY=

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PATH=/home/ubuntu/venv/bin:$PATH

RUN http_proxy=$PROXY https_proxy=$PROXY all_proxy=$PROXY no_proxy=localhost,127.0.0.1 \
    apt-get update \
 && apt-get install -y --no-install-recommends \
        python3 \
        python3-venv \
        python3-dev \
        git \
        ca-certificates \
        build-essential \
        gdb \
        ffmpeg \
        nano \
        libgl1 \
        libglib2.0-0t64 \
 && rm -rf /var/lib/apt/lists/*

# 基础镜像自带 ubuntu 用户（uid/gid 1000），直接用它安装运行
USER ubuntu

# torch 从 cu130 索引装（20 系及以上要求 cu130+），requirements.txt 里的 torch
# 无版本约束，不会被后续 pip 覆盖。不依赖 ComfyUI 源码，且是构建里最贵的一层，
# 所以在克隆之前单独装：改源码来源只重跑克隆之后的层，不会重下 torch。
RUN python3 -m venv /home/ubuntu/venv \
 && pip install --proxy $PROXY --upgrade pip

# torch 单独一层：几个 G 的 wheel，后面任何一步失败重试都能命中这层缓存。
RUN pip install --proxy $PROXY --index-url https://download.pytorch.org/whl/cu130 torch torchvision

# ComfyUI 源码来源，可换成自己的 fork 或固定到某个分支 / tag：
#   docker build --build-arg COMFYUI_REF=v0.3.40 .
# 声明放在 torch 之后、紧挨克隆：ref 变动只影响克隆及之后的层。
ARG COMFYUI_REPO=https://github.com/Comfy-Org/ComfyUI.git
ARG COMFYUI_REF=master

RUN http_proxy=$PROXY https_proxy=$PROXY all_proxy=$PROXY no_proxy=localhost,127.0.0.1 \
    git clone --depth 1 --branch "$COMFYUI_REF" "$COMFYUI_REPO" /home/ubuntu/ComfyUI

WORKDIR /home/ubuntu/ComfyUI

# 单独一层：这一步最常调整 / 失败，重试不用重下 torch。
RUN pip install --proxy $PROXY -r requirements.txt

# 内置自定义节点 ComfyArt（图层拆分 / 矢量化 / OCR 等），依赖一并装进 venv。
RUN http_proxy=$PROXY https_proxy=$PROXY all_proxy=$PROXY no_proxy=localhost,127.0.0.1 \
    git clone --depth 1 https://github.com/jtydhr88/ComfyArt.git custom_nodes/ComfyArt \
 && pip install --proxy $PROXY -r custom_nodes/ComfyArt/requirements.txt

# 浏览器文件管理器 online-explorer（镜像入口固定附带，后台随容器启动），
# 提供 online-explorer 命令，默认监听 8000 端口。
RUN pip install --proxy $PROXY online-explorer

# CUDA < 13 会让 comfy-kitchen 的 CUDA 后端被整体关掉（comfy/quant_ops.py），构建时就拦住。
RUN python -c "import torch, sys; c = torch.version.cuda; sys.exit(0 if c and int(c.split('.')[0]) >= 13 else f'torch 是 CUDA {c} 构建的，需要 cu130 及以上')"

# 预建 user/ 目录：ComfyUI 首次启动才创建它。镜像里若没有这个目录，Docker 初始化空的
# user 命名卷时无处复制属主，会建成 root:root，容器内（1000:1000）保存工作流就会
# Permission denied；预先建好，空卷首次加载就能继承 1000:1000。
RUN mkdir -p user

EXPOSE 8188
# 8000：online-explorer（入口脚本固定启动）
EXPOSE 8000

# ComfyArt 补丁：settings.py 的 LOCAL_ONLY 定义后追加空元组，去掉「enable-mcp /
# enable-bot 只能从回环地址修改」的限制（容器走端口映射时来源永远是网桥 IP，
# 页面按钮和 curl 都会被 403）。构建期执行一次，补丁进镜像，重建容器不丢。
# box/ 整个目录进镜像（平铺：两个脚本 + COMFYART-MCP.md 文档），镜像内落在
# /home/ubuntu/ComfyUI/box/（与 output / user 同级）。放靠后的层：改脚本 / 文档只重跑
# 本层和后面入口脚本的 COPY，不连累安装层。COPY 默认 root 属主，统一补可执行位
# （文档多这一位也无害）。
USER root
COPY box/ /home/ubuntu/ComfyUI/box/
RUN chmod -R 0755 /home/ubuntu/ComfyUI/box
USER ubuntu
RUN /home/ubuntu/ComfyUI/box/patch-comfyart.sh

# 启动入口：脚本随仓库维护（entrypoint.sh），固定后台附带 online-explorer，
# 再 exec CMD（ComfyUI 保持 PID 1）；参数说明见脚本头部注释。
# 放在最后一层：改脚本不会连累前面的安装层。COPY 出来的文件默认 root 属主，
# 只要 0755，ubuntu 用户就能执行；所以临时切 root 补个可执行位再切回，
# 不用 --chown / --chmod，也不用 install 中转。
USER root
COPY entrypoint.sh /home/ubuntu/entrypoint.sh
RUN chmod 0755 /home/ubuntu/entrypoint.sh
USER ubuntu

# 默认只用 ComfyUI 默认参数，只加 --listen（默认只监听 127.0.0.1，容器外访问不到）。
# 显存/内存调参统一在 docker-compose.yaml 的 command 里覆盖（覆盖 CMD，入口仍生效）。
# ENTRYPOINT 固定为上面的入口脚本，不要用 command 覆盖掉它，否则 explorer 不会启动。
ENTRYPOINT ["/home/ubuntu/entrypoint.sh"]
CMD ["python", "main.py", "--listen", "0.0.0.0"]
