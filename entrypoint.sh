#!/bin/sh
# 容器入口：EXPLORER_ENABLE=true 时在后台附带 online-explorer（只读浏览整个 ComfyUI 目录），
# 然后 exec CMD，让 ComfyUI 保持 PID 1 —— docker stop 的 SIGTERM 直达主进程。
# explorer 挂了不影响主服务。
#
# 容器以镜像自带的 ubuntu 用户（uid/gid 1000）运行；全新的命名卷默认就可写，
# bind mount 的宿主目录属主由使用者自己保证。
#
# 环境变量（开关大小写不敏感：true / yes / on / 1 为开，其余均为关，默认关）：
#   EXPLORER_ENABLE    开=后台启动 explorer
#   EXPLORER_PORT      explorer 监听端口，默认 8000；只影响容器内部，
#                      compose 里的 EXPLORER_PORT 只改宿主映射，容器内始终是 8000
#   EXPLORER_PASSWORD  设置后要求访问密码；留空不设
#   EXPLORER_EDIT      开=允许在线编辑 / 上传 / 改名 / 删除；默认关（只读）
#   EXPLORER_PUBLIC_FILES
#                      开=设了密码也保留 /raw/<root>/<file> 免密直链，方便第三方
#                      工具按 URL 取文件；目录浏览与 API 仍要密码；默认关
#
# 注意：本文件必须是 LF 行尾，CRLF 会让容器内 /bin/sh 报 "bad interpreter"。

# 布尔取值跟 Python strtobool / pydantic 一类主流实现一致：
# true / yes / on / 1 视为开启（大小写不敏感），其余值（含拼写错误）一律关闭。
is_true() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    true | yes | on | 1) return 0 ;;
    *) return 1 ;;
  esac
}

if is_true "${EXPLORER_ENABLE:-false}"; then
  (
    set -- /home/ubuntu/ComfyUI -p "${EXPLORER_PORT:-8000}"
    if [ -n "$EXPLORER_PASSWORD" ]; then set -- "$@" -P "$EXPLORER_PASSWORD"; fi
    if is_true "${EXPLORER_EDIT:-false}"; then set -- "$@" -E; fi
    if is_true "${EXPLORER_PUBLIC_FILES:-false}"; then set -- "$@" --public-files; fi
    exec online-explorer "$@"
  ) &
fi

exec "$@"
