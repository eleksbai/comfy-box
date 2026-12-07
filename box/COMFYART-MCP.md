# ComfyArt MCP 接入说明

镜像内置了 ComfyArt 节点，它把「设计画布」的全部能力以 MCP 服务器形式暴露在 ComfyUI 同一端口上。
接着它，外部 agent（Qoder / Claude Code / Codex / Cursor / 自己写的脚本）就能看一眼画布，
生成图片视频、改元素、排版，而 ComfyUI 本身不用改任何东西。

本文档给自己留档用，也给 agent 当说明书用；最后一节是可直接复制粘贴的提示词。

---

## 1. 接口地址

```
http://<host>:8188/comfyart/mcp?project=<项目 id>
```

- `<host>:8188` 就是 ComfyUI 的地址（compose 默认 `localhost:8188`）。
- `<项目 id>` 是 ComfyArt 网址里的 `project` 参数，例如
  `http://localhost:8188/comfyart/?project=0f65a329` → 项目 id 是 `0f65a329`。
- 不知道 id 时列出全部项目（含 `id` / `name` / `updated`）：

  ```bash
  curl -s http://localhost:8188/comfyart/projects
  ```

- 省略 `?project=` 时命令发给「唯一打开着的项目」；同时开着多个项目会直接报错，要求指定。
- 传输方式是 streamable HTTP，每个 POST 返回一个普通 JSON（**不提供 SSE 流**，
  `GET /comfyart/mcp` 会返回 405）。`DELETE /comfyart/mcp` 返回 200，用于关闭会话。

## 2. 启用 MCP（默认是关的）

`enable-mcp` 默认 `false`，此时任何 POST 都返回：

```json
{"jsonrpc": "2.0", "id": null, "error": {"code": -32000, "message": "ComfyArt MCP is off: turn it on in Agent settings"}}
```

镜像已内置补丁（构建期执行 `box/patch-comfyart.sh`，把 `settings.py` 的 `LOCAL_ONLY`
清空），页面里「Agent 设置 → 启用 MCP」直接打勾即可，远程访问也不会再报限制。

补丁之前构建的旧镜像没有这个补丁：`enable-mcp` / `enable-bot` 服务端限定只能从回环地址
修改。走 `-p 8188:8188` 端口映射进来时，容器看到的来源是网桥 IP（实测 `172.19.0.1`），
不是 `127.0.0.1`，于是无论页面按钮还是 curl 都会被拒：
`enable-mcp can only be changed from the machine running ComfyUI`。

旧镜像的解法：重建镜像（补丁在构建期随镜像走，`./build.sh` 即可）；不想重建镜像时，
也可以从**容器内部**访问自己的回环去改（容器里没有 curl，用 python）：

```bash
docker compose exec comfy-box python3 -c '
import json,urllib.request
r=urllib.request.Request("http://127.0.0.1:8188/comfyart/settings",
  data=json.dumps({"enable-mcp":True}).encode(),
  headers={"Content-Type":"application/json"},method="PUT")
print(json.load(urllib.request.urlopen(r,timeout=5))["enable-mcp"])'
```

不是 compose 起的容器就换成 `docker exec -i <容器名> python3 -c '...'`。

等价的手工做法：改容器里 `user/__comfyart/settings.json`（宿主机上是 `comfy-box_comfy-box-user`
这个命名卷），把 `"enable-mcp": false` 改成 `true`，保存即生效，不用重启。

几个要点：

- 这个开关只关乎 MCP 端点；页面内那个 Agent 面板还要额外打开 `enable-bot` 并配 provider，
  **外部客户端用不到**，保持关着就行。
- 设置落在 `user/` 命名卷里，重建容器不丢；`docker compose down -v` 会连设置一起删。
- 回环限制只对 `enable-mcp` / `enable-bot` 等少数项生效，打补丁后这些也能远程改；
  读设置、调用 MCP 本身任何时候从任何机器都能用。
- 想确认当前值（任何机器可读）：

  ```bash
  curl -s http://localhost:8188/comfyart/settings | python3 -c 'import json,sys;print(json.load(sys.stdin)["enable-mcp"])'
  ```

## 3. 客户端接入

所有客户端共用同一个地址，注意两点：**项目标签页要开着**、**工具超时要放宽**
（`wait_generation` 单次最长 170 秒）。

### Qoder（本机已经配好，留档）

```bash
qodercli mcp add -s user -t http comfyart "http://localhost:8188/comfyart/mcp?project=0f65a329"
qodercli mcp list            # ✓ Connected 即注册成功
qodercli mcp get comfyart    # 看 URL / 作用域 / 配置文件位置
qodercli mcp remove comfyart -s user
```

写进的是 `~/.qoder/settings.json` 的 `mcpServers`（user 作用域，所有项目可见）：

```json
{
  "mcpServers": {
    "comfyart": {
      "url": "http://localhost:8188/comfyart/mcp?project=0f65a329",
      "type": "http"
    }
  }
}
```

改完要在 IDE 的 MCP 面板刷新/重连（或重开对话窗口），当前会话才会挂上 `comfyart_*` 工具。

### Claude Code

```bash
claude mcp add --transport http comfyart "http://localhost:8188/comfyart/mcp?project=0f65a329"
MCP_TOOL_TIMEOUT=600000 claude     # 启动前设环境变量，给长任务留时间
```

进去后 `/mcp` 确认 `comfyart` 已连接。

### Codex

```bash
codex mcp add comfyart --url "http://localhost:8188/comfyart/mcp?project=0f65a329"
```

再在 `~/.codex/config.toml` 调大工具超时：

```toml
[mcp_servers.comfyart]
url = "http://localhost:8188/comfyart/mcp?project=0f65a329"
tool_timeout_sec = 600
```

### Gemini CLI / Qwen Code

`~/.gemini/settings.json` 或 `~/.qwen/settings.json`：

```json
{
  "mcpServers": {
    "comfyart": {
      "httpUrl": "http://localhost:8188/comfyart/mcp?project=0f65a329",
      "timeout": 600000
    }
  }
}
```

### Cursor

`~/.cursor/mcp.json` 或项目内 `.cursor/mcp.json`：

```json
{
  "mcpServers": {
    "comfyart": {
      "url": "http://localhost:8188/comfyart/mcp?project=0f65a329"
    }
  }
}
```

### VS Code（Copilot agent 模式）

`.vscode/mcp.json`：

```json
{
  "servers": {
    "comfyart": {
      "type": "http",
      "url": "http://localhost:8188/comfyart/mcp?project=0f65a329"
    }
  }
}
```

### Claude Desktop

它的配置只能启动本地命令，HTTP 服务器要用 `mcp-remote` 桥接（需要 Node.js）：

```json
{
  "mcpServers": {
    "comfyart": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "http://localhost:8188/comfyart/mcp?project=0f65a329"]
    }
  }
}
```

### 自写脚本 / curl

纯 JSON-RPC 2.0 over POST，一次请求一次响应，不需要 SDK 也能用：

```bash
MCP='http://localhost:8188/comfyart/mcp?project=0f65a329'

curl -s -X POST "$MCP" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'

curl -s -X POST "$MCP" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_canvas","arguments":{}}}'
```

返回值里 `content` 是数组：文本块装着工具输出的 JSON，`view_canvas` 之类的工具还会多一个
图片块；`isError: true` 表示工具本身执行失败。SDK 用各自的 streamable HTTP 客户端接即可。

## 4. 工具清单（47 个，v1.7.0 实测）

| 分类 | 工具 |
| --- | --- |
| 查看 | `server_info`、`get_canvas`、`view_canvas`、`list_models`、`brand_kits`、`focus` |
| 生成 | `generate_image`、`generate_video`、`wait_generation` |
| 图片编辑 | `edit_image`、`replace_text`、`edit_region`、`erase_region`、`move_object`、`style_transfer`、`upscale_image`、`remove_background`、`expand_image`、`split_layers`、`change_angle`、`animate_image`、`vectorize_image` |
| 视频 | `edit_video`、`extend_video`、`upscale_video`、`remove_video_background`、`view_video` |
| 音频 / 3D | `generate_music`、`generate_sound_effect`、`text_to_speech`、`image_to_3d` |
| 元素与样机 | `edit_elements`、`create_mockup`、`place_design` |
| 排版 | `add_text`、`add_shape`、`create_frame`、`update_shapes`、`delete_shapes`、`place_html`、`create_slides` |
| 工作流 | `list_actions`、`run_action`、`custom_action`、`custom_workflow` |
| 其他 | `memory`、`skill` |

关键行为：

- **画布工具由打开着的 ComfyArt 页面执行**，页面关掉就超时失败；生成类工具不受此限，但结果要
  落到画布上仍然需要页面。
- `generate_image` 只强制 `prompt`，立即返回 id；`generate_video` 可带首帧 / 尾帧 / 最多 9 张
  `reference_images`。
- `wait_generation(ids=[...], timeout_s=N)`：`N` 上限 170（超过按 170 算）。`status=running`
  表示还没好，拿同样的 id 再调一次；`done` 时逐项检查，单项仍可能是 `error`。
- `view_canvas(max_px=1024)` 渲染真实像素（默认 1024 长边），用于确认排版和生成结果。
- `get_canvas(page=...)` 返回页面列表和当前页的 frame / shape（id、类型、坐标、尺寸、父级、
  图片或视频 URL、生成 prompt 等）。

## 5. 典型流程

1. `get_canvas` —— 先看清页面上已有什么，别重复造元素。
2. `list_models` —— 选模型（哪些接受参考图、支持的比例都写在里面），只能用这里列出的
   本地已有模型，不要碰没装的模型。
3. `generate_image` / `generate_video` —— 拿到 id。
4. `wait_generation(ids=[...])` —— 轮询到 `done`。
5. `view_canvas` —— 看真实像素，再决定下一步（重生成 / 局部编辑 / 排版）。
6. `add_text`、`create_frame`、`update_shapes` 等 —— 做可编辑的排版，而不是把文字烤进图里。

## 6. 排错

| 现象 | 原因 / 处理 |
| --- | --- |
| `ComfyArt MCP is off` | `enable-mcp` 没开，按第 2 节打开（新镜像页面直接勾选；旧镜像走容器回环） |
| 改设置报 `can only be changed from the machine running ComfyUI` | 旧镜像没打补丁，见第 2 节：重建镜像，或从容器回环改 |
| 工具调用超时 | 页面没开、开的是别的项目，或等生成超过了客户端超时；把客户端工具超时调到 5~10 分钟 |
| `wait_generation` 一直 `running` | 每次都返回它当时的进度，继续用同样 id 调；`timeout_s` 最大 170 |
| 报需要指定项目 | 同时打开了多个项目，URL 里补 `?project=<id>` |
| 连上但没有工具 | 客户端不认 `?project=` 之外的路径写法，或 `enable-mcp` 被关掉了；先用第 3 节的 `tools/list` 探一下 |
| 换了项目后画布不对 | URL 里的 `project` 是写死的，换项目要改客户端配置里的 URL |

## 7. 复制给 agent 用的说明

把下面整段贴给任意支持 MCP 的 agent（记得替换 `<主机>` 和 `<项目 id>`）：

```text
你通过 MCP 服务器 comfyart 操作 ComfyArt 设计画布，地址：
http://<主机>:8188/comfyart/mcp?project=<项目 id>

背景：ComfyArt 是跑在本机 ComfyUI 上的设计画布，所有生成都在本地完成。
画布操作类工具由浏览器里打开着的 ComfyArt 标签页执行，所以不要假设后端能脱离页面工作。

工作规则：
1. 动手前先调 get_canvas，看清页面、已有 frame 和 shape 的 id / 坐标 / 尺寸；已有元素上改，不要重复建。
2. 模型只用 list_models 返回的本地已有模型，不要挑没装的模型，也不要试图下载或安装模型；
   需要新模型先在服务器上装好。
3. 生成类工具（generate_image / generate_video / edit_* / upscale_* / animate_*）都立即返回 id，
   必须紧接着用 wait_generation(ids=[...]) 轮询：返回 status=running 就再调一次，直到 done；
   done 后逐项检查，单项可能仍是 error，要把错误原因说出来而不是当作成功。
4. 生成完成用 view_canvas 看真实像素再判断；不要凭坐标猜效果。
5. 排版优先用可编辑元素：add_text / add_shape / create_frame / update_shapes；
   不要把「文字」直接画进生成的图片像素里。
6. 改已有元素用 update_shapes 并传 id；delete_shapes 只删你自己加的元素，别动用户原有内容。
7. 尺寸单位是页面坐标像素。画板/画框用 create_frame 定义，元素用 frame 参数挂到对应画框内。
8. 生成图片的 prompt 用详细英文描述，需要画面里出现的确切文字用引号括起来。
9. 工具报超时：先确认那个项目的 ComfyArt 页面还开着、且不是别的项目；再看是否是等待时间超过客户端超时。
10. 每次改动后简短汇报：改了哪些元素 id、用了什么模型、结果在哪个画框里。
```

## 8. 和镜像的关系

- ComfyArt 在镜像的 `custom_nodes/ComfyArt` 里，随镜像版本走；网页前端、API、MCP 服务器都在这个目录。
  容器里通过 UI 新装的节点随容器重建丢失，要升级 ComfyArt 就改 Dockerfile 里那行 `git clone` 后重建镜像。
- MCP 端点就是 ComfyUI 的 8188 端口，不需要额外映射端口；`8000` 那个 online-explorer 与本文无关。
- 接入端不依赖本仓库文件，本文档只是给人看的说明；它和两个脚本一起随镜像打包在容器的
  `/home/ubuntu/ComfyUI/box/` 下（平铺），`docker exec` 进去可直接
  `cat /home/ubuntu/ComfyUI/box/COMFYART-MCP.md`。
