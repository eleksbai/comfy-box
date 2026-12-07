#!/usr/bin/env bash
# 权重下载（手动执行，不随容器启动）
#
# 只适配本机显卡：RTX 4060 Ti 8G（Ada, sm_89）。下面各档位的精度都是照这张卡挑的，
# 换卡（尤其大显存卡 / Blackwell）要重新选文件，直接沿用只会白下几十 G。
#
#   ./download-4060ti.sh vae                     只补 VAE + 加速 LoRA（约 7.2G）
#   ./download-4060ti.sh smoke    [fl2va|ref2va] 链路验证最小集：Q2_K 量化，约 26G（质量差，验证完再换）
#   ./download-4060ti.sh official [fl2va|ref2va] 官方 ComfyUI 版：fp8 DiT + nvfp4 文本编码器（约 41G / 34G）——本机 fl2va 已下完
#   ./download-4060ti.sh gguf     [fl2va|ref2va] GGUF 量化版：Q4_K DiT + Q2_K_M 文本编码器（约 30G），需另装 ComfyUI-GGUF 节点
#   ./download-4060ti.sh upscale                 超分：RealESRGAN x2plus（~64M）+ x4plus 作 4× 兜底（~64M）
#   ./download-4060ti.sh image    [w4a8|int8]    H3 图片模型：DiT + image VAE（w4a8 约 13.7G / int8 约 22.1G）；文本编码器与视频支共用，不重复下
#   ./download-4060ti.sh zimage   [int8|bf16]    Z-Image Turbo：int8 DiT 5.78G + fp8 文本编码器 5.25G + VAE 0.31G
#
# 只下档位里的个别文件（按落盘路径做子串匹配，对任意档位生效）：
#   ./download-4060ti.sh zimage --only ae
#   ./download-4060ti.sh official ref2va --only qwen3vl
#
# 下载目录 = 仓库根的 models（指向 /opt/comfy/models 的符号链接），与 compose 的 ./models 一致。
# 已存在的文件自动跳过，中断后重跑会断点续传。
# 国内走 hf-mirror，可覆盖：HF_ENDPOINT=https://huggingface.co ./download-4060ti.sh ...
set -euo pipefail

HF_ENDPOINT="${HF_ENDPOINT:-https://hf-mirror.com}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 下载根目录，相对仓库根；换机器只改这一行（"models" 即 <仓库>/models）
MODELS_DIR="models"
DEST="$(cd "$HERE/.." && pwd)/$MODELS_DIR"
# Z-Image Turbo 文本编码器精度：fp8_mixed 适配 Ada；fp4_mixed 要 Blackwell，别在这台卡上用
ZIMAGE_TE="${ZIMAGE_TE:-fp8_mixed}"
mkdir -p "$DEST" 2>/dev/null || true

# models 目录归属宿主 ubuntu(1000)，与容器内运行用户一致；属主不对时容器也写不了
if [[ ! -d "$DEST" ]] || [[ ! -w "$DEST" ]]; then
  echo "ERROR: $DEST 不可写（当前属主 $(stat -c '%U:%G' "$DEST" 2>/dev/null || echo 不存在)）"
  echo "先执行： sudo chown -R $(id -u):$(id -g) '$DEST'"
  exit 1
fi

usage() {
  echo "用法: $0 [vae|upscale|image|smoke|official|gguf|zimage] [fl2va|ref2va|w4a8|int8|bf16|int8_convrot] [--only <落盘路径子串>]"
}

MODE="" VARIANT="" ONLY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --only)
      [[ -n "${2:-}" ]] || { echo "--only 需要一个子串，例如 --only ae"; exit 1; }
      ONLY="$2"; shift 2 ;;
    --only=*) ONLY="${1#*=}"; shift ;;
    *)
      if   [[ -z "$MODE" ]];    then MODE="$1"
      elif [[ -z "$VARIANT" ]]; then VARIANT="$1"
      else echo "多余参数: $1"; usage; exit 1
      fi
      shift ;;
  esac
done
MODE="${MODE:-official}"

# 第二个参数的含义随档位变：视频档位是 fl2va/ref2va，image 档位是精度，
# zimage 档位是 DiT 精度，upscale 档位不接收
case "$MODE" in
  image)
    VARIANT="${VARIANT:-w4a8}"
    case "$VARIANT" in
      w4a8|int8) ;;
      *) echo "image 档位的第二参数只能是 w4a8（默认）或 int8"; exit 1 ;;
    esac
    ;;
  zimage)
    VARIANT="${VARIANT:-int8_convrot}"
    case "$VARIANT" in
      int8) VARIANT="int8_convrot" ;;
      int8_convrot|bf16) ;;
      nvfp4) echo "nvfp4 是 Blackwell(sm_120) 格式，4060 Ti(Ada) 加载不了"; exit 1 ;;
      *) echo "zimage 档位的第二参数只能是 int8_convrot（默认）或 bf16"; exit 1 ;;
    esac
    ;;
  upscale)
    [[ -z "$VARIANT" ]] || { echo "upscale 档位不接收第二参数"; exit 1; }
    ;;
  *)
    VARIANT="${VARIANT:-fl2va}"
    case "$VARIANT" in
      fl2va)  LORA="minimax_h3_fl2v_turbo_4step_v1.0_768p_comfyui_bf16.safetensors" ;;
      ref2va) LORA="minimax_h3_ref2v_turbo_4step_v0.1_comfyui_bf16.safetensors" ;;
      *) echo "变体只能是 fl2va 或 ref2va"; exit 1 ;;
    esac
    ;;
esac

dl() { # dl <repo> <repo 内相对路径> [落盘相对路径，默认与第 2 个参数相同]
  local repo="$1" path="$2" rel="${3:-$2}" url
  # 不能写成同一行 local ... out="$DEST/$rel"：set -u 下同一条 local 语句里引用刚声明的 rel 会报未绑定
  local out="$DEST/$rel"
  local remote_size local_size
  # --only：只下落盘路径里含该子串的文件，其余直接跳过（不碰网络）
  if [[ -n "$ONLY" && "$rel" != *"$ONLY"* ]]; then
    echo "  跳过（不匹配 --only $ONLY）: $rel"
    return 0
  fi
  url="$HF_ENDPOINT/$repo/resolve/main/$path"
  mkdir -p "$DEST/$(dirname "${rel}")"

  # 用远端 Content-Length 校验，避免半截文件被误判为"已存在"
  remote_size=$(curl -sIL --connect-timeout 20 --retry 3 "$url" 2>/dev/null \
    | tr -d '\r' | awk 'tolower($1)=="content-length:"{s=$2} END{print s+0}')
  if [[ -s "$out" && "$remote_size" -gt 0 ]]; then
    local_size=$(stat -c%s "$out" 2>/dev/null || echo 0)
    if [[ "$local_size" -eq "$remote_size" ]]; then
      echo "  已完整，跳过: $out"
      return
    fi
    echo "  本地 $local_size / 远端 $remote_size，续传"
  fi

  echo ">> [$repo] $path"
  curl -fL -C - --retry 5 --retry-delay 5 --connect-timeout 20 -o "$out" "$url"
}

vae_and_lora() {
  dl Comfy-Org/MiniMax-H3 "vae/minimax_h3_video_vae_fp16.safetensors"
  dl Comfy-Org/MiniMax-H3 "vae/minimax_h3_audio_vae_fp32.safetensors"
  dl Comfy-Org/MiniMax-H3 "loras/$LORA"
}

upscale_weights() {
  # Comfy-Org 只发了 x4plus，没有 x2plus；hlky 仓是 diffusers 目录布局（文件名叫
  # diffusion_pytorch_model.safetensors），已用 safetensors 头部核对为 basicsr
  # RRDBNet(23 block, scale=2)，spandrel 按张量结构识别，不看文件名，所以就地改名。
  dl hlky/RealESRGAN_x2plus "diffusion_pytorch_model.safetensors" \
    "upscale_models/RealESRGAN_x2plus.safetensors"
  # 兜底：万一 x2plus 被识别成 4×，直接切这张 + ImageScale 回落，不用等下载
  dl Comfy-Org/Real-ESRGAN "RealESRGAN_x4plus.safetensors" \
    "upscale_models/RealESRGAN_x4plus.safetensors"
}

image_weights() {
  # H3-Image 与 H3 视频在 HF 上是两个独立仓，权重互不通用；
  # 文本编码器 text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq 与视频支是同一个文件，此处不再下。
  # 该仓只有 bf16 / int8_convrot / w4a8 三档，没有 fp8。
  if [[ "$VARIANT" == int8 ]]; then
    dl Comfy-Org/MiniMax-H3-Image "diffusion_models/minimax_h3_image_pruned_int8_convrot.safetensors"
  else
    dl Comfy-Org/MiniMax-H3-Image "diffusion_models/minimax_h3_image_pruned_w4a8.safetensors"
  fi
  dl Comfy-Org/MiniMax-H3-Image "vae/minimax_h3_image_vae_fp16.safetensors"
}

zimage_weights() {
  # 8G 卡能用的组合：int8_convrot DiT 5.78G + qwen3-4b fp8_mixed 5.25G + ae VAE 0.31G ≈ 11.3G。
  # 该仓没有 fp8 的 DiT，可选只有 bf16 11.46G / int8_convrot 5.78G / nvfp4 4.20G：
  # nvfp4 与 qwen_3_4b_fp4_mixed 是 Blackwell(sm_120) 格式，40 系 Ada 加载不了，不要下。
  # bf16 全套 19.27G 靠分块换入 8G 卡也能跑，但速度不可用，只在需要比对质量时手动选。
  dl Comfy-Org/Z-Image-Turbo "split_files/vae/ae.safetensors"
  dl Comfy-Org/Z-Image-Turbo "split_files/diffusion_models/z_image_turbo_${VARIANT}.safetensors"
  dl Comfy-Org/Z-Image-Turbo "split_files/text_encoders/qwen_3_4b_${ZIMAGE_TE}.safetensors"
}

case "$MODE" in
  vae)
    vae_and_lora
    ;;
  official)
    # 镜像 torch 是 cu130，int8_convrot 系列也能加载，但体积不比 fp8 小，本机仍选 fp8_scaled。
    # 文本编码器 nvfp4_awq 不要求 Blackwell。
    vae_and_lora
    dl Comfy-Org/MiniMax-H3 "diffusion_models/minimax_h3_${VARIANT}_pruned_fp8_scaled.safetensors"
    dl Comfy-Org/MiniMax-H3 "text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors"
    ;;
  smoke)
    # 只为把链路跑通：Q2 量化，画质明显劣化，验证通过后改用 official / gguf
    vae_and_lora
    dl unsloth/MiniMax-H3-GGUF "minimax_h3_${VARIANT}_pruned-Q2_K.gguf"
    dl unsloth/MiniMax-H3-GGUF "qwen3vl_32b_minimax_h3-Q2_K_M.gguf"
    ;;
  gguf)
    # 需要容器内安装 ComfyUI-GGUF 节点（见 README「GGUF 路线」）
    vae_and_lora
    dl unsloth/MiniMax-H3-GGUF "minimax_h3_${VARIANT}_pruned-Q4_K.gguf"
    dl unsloth/MiniMax-H3-GGUF "qwen3vl_32b_minimax_h3-Q2_K_M.gguf"
    ;;
  upscale)
    upscale_weights
    ;;
  image)
    image_weights
    ;;
  zimage)
    # 换成工作流里的 Load Diffusion Model / Load CLIP / Load VAE 后可直接跑
    zimage_weights
    ;;
  *)
    usage; exit 1 ;;
esac

echo "---- 完成，磁盘占用 ----"
# $DEST 可能是指向别处的符号链接，加 /. 让 du 跟进去算真实占用
du -sh "$DEST/." 2>/dev/null
df -h "$DEST" | tail -1
