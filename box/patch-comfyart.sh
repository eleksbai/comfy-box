#!/usr/bin/env bash
# ComfyArt 补丁：在 settings.py 的 LOCAL_ONLY 定义下面追加一行 LOCAL_ONLY = ()。
# 模块加载时后者覆盖前者，put_settings 运行时读到空元组，就不再拦「enable-mcp /
# enable-bot 只能从回环地址修改」，远程访问的页面按钮和 curl 都能直接改。
# 只在镜像构建期由 Dockerfile 执行（改完即生效，不需要重启任何东西）。
set -euo pipefail

SETTINGS_PY=/home/ubuntu/ComfyUI/custom_nodes/ComfyArt/api/settings.py

# 在 LOCAL_ONLY 定义行后追加空元组，幂等，已有则跳过
patch_local_only() {
  local patch='LOCAL_ONLY = ()'

  [[ -f "$SETTINGS_PY" ]] \
    || { echo "ERROR: 没有 $SETTINGS_PY，ComfyArt 没装或路径不对" >&2; return 1; }

  if grep -qxF "$patch" "$SETTINGS_PY"; then
    echo "已打过补丁，跳过: $SETTINGS_PY"
    return 0
  fi

  # sed 的 a 命令在 LOCAL_ONLY = (...) 定义行后追加一行；原行保留，.bak 留档
  sed -i.bak "/^LOCAL_ONLY = /a $patch" "$SETTINGS_PY"
  grep -qxF "$patch" "$SETTINGS_PY" \
    || { echo "ERROR: 补丁没写进去，先确认 $SETTINGS_PY 里有 'LOCAL_ONLY = ' 定义" >&2; return 1; }
  echo "补丁已写入: $SETTINGS_PY（原文件备份 settings.py.bak）"
}

patch_local_only
