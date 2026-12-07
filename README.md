# comfy-box

通用 ComfyUI 运行镜像 + 一份 compose。镜像自包含：ComfyUI 源码、venv、torch（cu130）、内置自定义
节点（ComfyArt）全部打进镜像，宿主只需要满足 NVIDIA 驱动要求，不依赖仓库里的源码。

唯一需要映射的目录是模型权重；输入输出全部走 HTTP API。宿主要求：NVIDIA 驱动 >= 580 +
NVIDIA Container Toolkit。

## 镜像的用法（docker run）

镜像入口是 `/home/ubuntu/entrypoint.sh`：前台执行 `python main.py --listen 0.0.0.0`，同时在后台
固定附带 online-explorer（:8000，浏览器里只读浏览整个 ComfyUI 目录），再 `exec` ComfyUI，
保证 PID 1 收到 SIGTERM。

容器内关键路径：

| 路径 | 内容 |
| --- | --- |
| `/home/ubuntu/ComfyUI` | 工作目录，ComfyUI 源码 |
| `/home/ubuntu/ComfyUI/models` | 模型权重，唯一建议映射的目录 |
| `/home/ubuntu/ComfyUI/output` | 产物（图片 / 视频） |
| `/home/ubuntu/ComfyUI/user` | 工作流与设置 |
| `/home/ubuntu/venv` | python 环境，已在 PATH 里 |

容器固定以 uid/gid `1000:1000` 运行（即镜像自带的 ubuntu 用户，compose 里显式写了
`user: "1000:1000"`，不靠镜像 USER 指令隐含决定）：全新的容器和命名卷默认就可写，
bind mount 的宿主目录只要属主是 1000 就行。用 `id -u` 确认宿主用户：

- 宿主用户也是 1000（常见情况）：什么都不用做，`mkdir -p models` 建完即可用；
- 宿主用户不是 1000：`sudo chown -R 1000:1000 models`（只需一次），不要在 compose 里
  改成其他 uid，也别用 `chmod 777`——explorer 默认开着在线编辑，777 等于对其文件内容不设防。

```bash
docker run -d --name comfy-box \
  --gpus all \
  -p 8188:8188 \
  -p 8000:8000 \
  comfy-box:latest
```

- 示例不映射任何目录；模型权重自己加 `-v`，宿主路径必须写绝对路径（`-v models:...` 里的
  `models` 会被当成命名卷）：`-v "$PWD/models":/home/ubuntu/ComfyUI/models`，
  Windows 写作 `-v D:\models:/home/ubuntu/ComfyUI/models`。宿主目录要先手工创建，
  否则 Docker 会建成 root 属主，容器内（ubuntu 用户）写不进去。
- 文件浏览器随容器固定启动（只读）；不需要对外时删掉 `-p 8000:8000`。
- `:8000` 对局域网 / 公网开放时建议加 `-e EXPLORER_PASSWORD=change-me` 设访问密码。
- 想保留产物和工作流：追加 `-v comfy-box-output:/home/ubuntu/ComfyUI/output` 和
  `-v comfy-box-user:/home/ubuntu/ComfyUI/user`（命名卷，首次自动创建）；不建时容器重建后丢失。
- 改启动参数：直接在镜像名后追加 CMD，例如
  `docker run ... comfy-box:latest python main.py --listen 0.0.0.0 --verbose DEBUG`。
  不要用 `--entrypoint` 覆盖入口脚本，否则 explorer 不会随容器启动。
- 日志建议加 `--log-opt max-size=20m --log-opt max-file=3`，出片时日志量很大。

## docker compose 的用法

仓库自带 `docker-compose.yaml`，只引用 `comfy-box:latest`，默认把 `./models` 映射成容器权重目录，
`output` / `user` 用命名卷，并带健康检查、日志限额、失败重试。文件里没有变量插值，
复制到别的机器也能直接用，改参数就是改对应那一行。

```bash
docker compose up -d                 # 启动（explorer 随容器一起启动）
docker compose ps                    # healthy 表示 ComfyUI 已就绪
docker compose logs -f comfy-box     # 看日志
docker compose down                  # 删容器，保留命名卷
docker compose down -v               # 连 output/user 卷一起删（产物丢失，慎用）
```

- 换参数：这份 compose 不做变量插值、不读 `.env`，直接改文件里对应的值（`image`、`ports`、
  `./models`、`EXPLORER_*`），改完 `up -d` 重建容器才生效。
- 容器内用户固定为 uid/gid `1000:1000`（compose 里 `user: "1000:1000"`）。宿主用户不是 1000 时只调
  宿主目录属主（`sudo chown -R 1000:1000 models`），不要改这个值。
- 命名卷不写显式 `name:`，卷名跟随 compose 项目名：`<项目名>_<卷键名>`。在仓库目录下项目名就是
  `comfy-box`，实际卷名是 `comfy-box_comfy-box-output` / `comfy-box_comfy-box-user`；
  容器名由 compose 生成（`<项目名>-<服务名>-1`），不参与卷名计算。换目录或用 `-p` 启动会得到新的一套空卷，
  旧卷数据不会自动跟过来（`docker volume ls` 可查实际名字）。
- 导出产物：
  ```bash
  docker run --rm -v comfy-box_comfy-box-output:/data -v "$PWD":/out \
    alpine tar -czf /out/output.tar.gz -C /data .
  ```
  卷名带项目名前缀；换过目录或 `-p` 时先 `docker volume ls | grep output` 查一下再填。

常见问题：

| 现象 | 处理 |
| --- | --- |
| 容器 `Exited 137` | 被 OOM killer 杀掉（显存 / 内存不足）。降分辨率、批大小或换小模型；`on-failure:3` 重试 3 次后会停住 |
| 模型写不进去 | 宿主目录不存在被建成 root 属主。先建目录再拷权重，必要时 `sudo chown` |
| `:8000` 打不开 | 确认端口已映射、explorer 进程在跑（`docker compose logs comfy-box \| grep -i explorer`）；compose 下容器内固定监听 8000 |
| 构建卡在 apt / pip | 设置 `PROXY` 指向可用代理，`nvidia/cuda` 基础镜像和 pytorch 索引都要外网 |

## 快速开始

```bash
# 1. 构建镜像（已有镜像可跳过；默认走 http://192.168.1.47:7897 代理）
./build.sh

# 2. 创建模型目录（必须先手工创建）
mkdir -p models

# 3. 启动
docker compose up -d

# 4. 打开
#    ComfyUI        http://localhost:8188
#    ComfyArt 画布   http://localhost:8188/comfyart/
#    文件浏览        http://localhost:8000
```

想让 Claude Code、Codex、Qoder 这类外部 agent 驱动 ComfyArt 画布（MCP 地址、启用 MCP、
各客户端配置、工具清单、可直接贴给 agent 的提示词），见 **[box/COMFYART-MCP.md](box/COMFYART-MCP.md)**。

模型按 ComfyUI 的目录结构放进 `models/`（`checkpoints`、`loras`、`vae`、`controlnet` ...），
容器内看到的就是 `ComfyUI/models/`。只用现成镜像不自己构建时，跳过第 1 步。

## 环境变量清单

布尔开关（`EXPLORER_EDIT`、`EXPLORER_PUBLIC_FILES`）大小写不敏感：`true` / `yes` / `on` / `1` 视为开启，
其余值（包括拼写错误）一律关闭，默认关；与 Python `strtobool` / pydantic 的布尔解析一致。

### 镜像入口变量（`entrypoint.sh` 读取，`docker run -e` 或 compose `environment` 传入）

| 变量名 | 默认值 | 用途 |
| --- | --- | --- |
| `EXPLORER_PORT` | `8000` | explorer 在容器内监听的端口；compose 不传这个变量，端口直接写在 `ports` 里 |
| `EXPLORER_PASSWORD` | 空 | 设置后浏览器访问要密码（`-P`）；留空不设 |
| `EXPLORER_EDIT` | `false` | 开启后允许在线编辑 / 上传 / 改名 / 删除（`-E`）；默认只读 |
| `EXPLORER_PUBLIC_FILES` | `false` | 开启后即使设了 `EXPLORER_PASSWORD`，`/raw/...` 直链仍免密可下载（`--public-files`），供第三方工具按 URL 取文件；目录浏览与 API 仍要密码 |

### compose 里写死的值（不改环境变量，直接改 `docker-compose.yaml` 对应行）

| 位置 | 当前值 | 用途 |
| --- | --- | --- |
| `image` | `comfy-box:latest` | 使用的镜像 tag |
| `ports` 第一项 | `"8188:8188"` | ComfyUI 对外端口（左宿主 / 右容器） |
| `ports` 第二项 | `"8000:8000"` | explorer 对外端口（容器内始终 8000） |
| `volumes` 的 `./models` | `./models` | 模型权重目录，映射到 `/home/ubuntu/ComfyUI/models` |
| `EXPLORER_EDIT` | `"false"` | 是否允许在线编辑 |
| `EXPLORER_PUBLIC_FILES` | `"false"` | 是否保留 `/raw` 免密直链（取值规则见上方布尔说明） |
| `EXPLORER_PASSWORD` | `""` | 浏览器访问密码，留空不设 |

### 构建期变量（`build.sh` / `docker build`）

| 变量名 | 默认值 | 用途 |
| --- | --- | --- |
| `PROXY` | `http://192.168.1.47:7897` | 构建期 apt / git / pip 代理；`PROXY= ./build.sh` 传空值即不走代理 |
| `COMFYUI_REPO` | `https://github.com/Comfy-Org/ComfyUI.git` | ComfyUI 源码仓库，可换 fork |
| `COMFYUI_REF` | `master` | 分支 / tag，固定版本时指定 |

## 本项目的内容

| 文件 | 说明 |
| --- | --- |
| `Dockerfile` | 镜像定义：CUDA 基础镜像、apt 依赖、ComfyUI 源码、venv + torch cu130、ComfyArt、online-explorer，最后 COPY 入口脚本和 `box/` |
| `entrypoint.sh` | 容器入口：固定后台附加 explorer，前台 `exec` ComfyUI；环境变量说明都写在脚本头部 |
| `box/` | 随镜像一起打包的脚本与文档，容器内落在 `/home/ubuntu/ComfyUI/box/`（与 `output` / `user` 同级，平铺无子目录）：`patch-comfyart.sh`（构建期补 ComfyArt 的回环限制）、`download-4060ti.sh`（宿主手动下权重）、`COMFYART-MCP.md`（MCP 接入说明） |
| `build.sh` | 构建 `comfy-box:latest` 的封装：代理切换、入口脚本存在性检查 |
| `docker-compose.yaml` | 起服务：端口、模型目录、命名卷、GPU、健康检查、日志限额、失败重试 |
| `.dockerignore` | 构建上下文白名单，只放行 `Dockerfile`、`entrypoint.sh` 与 `box/` |

运行期不依赖本仓库任何文件：入口脚本和全部节点都在镜像里，compose 只负责端口、卷和环境变量。

## 镜像的构建方法

前置：任意较新的 Docker。Dockerfile 只用基础语法，不依赖 BuildKit 专用参数。

```bash
./build.sh                                   # 默认代理
PROXY=http://x.x.x.x:7890 ./build.sh         # 换代理
PROXY= ./build.sh                            # 不走代理（网络能直连 github / pytorch.org）
```

等价的手工构建：

```bash
docker build -t comfy-box:latest \
  --build-arg PROXY=http://192.168.1.47:7897 .
```

固定 ComfyUI 版本或换 fork：

```bash
docker build -t comfy-box:v0.3.40 \
  --build-arg COMFYUI_REF=v0.3.40 \
  --build-arg COMFYUI_REPO=https://github.com/your/ComfyUI.git .
```

要点：

- 构建上下文就是本目录，`.dockerignore` 用白名单（`*` + `!Dockerfile` + `!entrypoint.sh` + `!box`），
  `models/`、`.venv/`、`.idea/` 不会进上下文。以后要在 Dockerfile 里 `COPY` 新文件，
  记得在 `.dockerignore` 里加一条 `!文件名`。
- 模型权重不进镜像，只在运行时挂载；`custom_nodes` 全部在镜像里，运行期通过 UI 新装的节点
  随容器重建丢失，要长期使用就写进 Dockerfile（ComfyArt 就是这么装的）。
- 构建末尾会检查 `torch.version.cuda`，低于 13 直接失败（cu13 以下会关掉 comfy-kitchen 的 CUDA 后端）。
- 改了 `entrypoint.sh` 只需重新构建镜像，不需要改 compose。发布镜像：
  ```bash
  docker tag comfy-box:latest <registry>/<namespace>/comfy-box:<tag>
  docker push <registry>/<namespace>/comfy-box:<tag>
  ```
