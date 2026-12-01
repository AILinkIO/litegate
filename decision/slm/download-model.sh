#!/bin/sh
# 下载本地小模型（GGUF，Q4_K_M）到指定目录并校验 SHA-256：
#   decision/slm/download-model.sh <目录> [2b|0.8b]      缺省 2b（LiteGate 的缺省模型）
# 源是 ModelScope（unsloth 的量化版，Apache-2.0）；连不上时设 SLM_MIRROR=<镜像前缀>，
# 文件 URL = $SLM_MIRROR/unsloth/<仓库>/resolve/master/<文件>
set -eu

DIR=${1:?usage: download-model.sh <dir> [2b|0.8b]}
VARIANT=${2:-2b}
MIRROR=${SLM_MIRROR:-https://modelscope.cn/models}

case "$VARIANT" in
  0.8b) REPO=Qwen3.5-0.8B-GGUF; FILE=Qwen3.5-0.8B-Q4_K_M.gguf
        SHA=bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517 ;;
  2b)   REPO=Qwen3.5-2B-GGUF; FILE=Qwen3.5-2B-Q4_K_M.gguf
        SHA=aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223 ;;
  *) echo "unknown variant: $VARIANT (2b | 0.8b)" >&2; exit 2 ;;
esac

mkdir -p "$DIR"
OUT="$DIR/$FILE"
if [ -f "$OUT" ] && echo "$SHA  $OUT" | sha256sum -c --status; then
  echo "already present: $OUT"
  exit 0
fi
# 断点续传；下完校验，不对就删掉（不留半个文件被当成模型加载）
curl -fL --retry 5 -C - -o "$OUT.part" "$MIRROR/unsloth/$REPO/resolve/master/$FILE"
if echo "$SHA  $OUT.part" | sha256sum -c --status; then
  mv "$OUT.part" "$OUT"
  echo "ok: $OUT"
else
  rm -f "$OUT.part"
  echo "SHA-256 mismatch for $FILE" >&2
  exit 1
fi
[ "$VARIANT" = 2b ] || echo "note: set SLM_MODEL=/models/$FILE for the container (SLM_MODEL_FILE=$FILE in compose), and slm_min_prob=0.4"
