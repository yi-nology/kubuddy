#!/usr/bin/env bash
# 分块把应用包投进 PVC（替代整包 kubectl cp）。
#
# 为什么不用整包 kubectl cp：它把整个文件经 apiserver 的 websocket/tar 流传输，
# 单次 30~40MB 在 VPN 隧道（带宽 ~100KB/s 且会抖）上会 i/o timeout 断流，整包重来。
#
# 这里改成：本地切成 ≤1MB 小块 → 逐块 kubectl cp 进容器 → 容器内 cat 拼回
# → sha256 双向对账 → 再解包进 PVC。断流只需重传那一块。
#
# ⚠️ 实测：本机 kubectl 的 `exec -i ... < file` **不会**把 stdin 转发进容器
#    （写进去的文件是 0 字节）⇒ 只能用 kubectl cp（tar 流）传文件。
#
# 用法：bash push_bundle.sh [TGZ] [POD] [TARGET_DIR]   （默认 /app）
set -euo pipefail

CTX="${CTX:-prod-home}"
NS=kuboard
POD="${2:-kb-seed}"
TARGET="${3:-/app}"
TGZ="${1:-/tmp/kuboard-bundle.tgz}"
CHUNK_DIR=/tmp/kb-bundle-parts
# 分块大小必须 ≤1m：实测 3m 分块会被通道截断（本地 3145728 字节到 Pod 只剩 1671168 字节，
# kubectl cp 却返回成功）⇒ 逐块 sha256 对账会在截断后 6 次全失败。
CHUNK_SIZE="${CHUNK_SIZE:-1m}"
RETRIES=6

k() { kubectl --context "$CTX" -n "$NS" "$@"; }

[ -f "$TGZ" ] || { echo "!! 缺少 $TGZ" >&2; exit 1; }
LOCAL_SHA=$(shasum -a 256 "$TGZ" | awk '{print $1}')
echo "==> 本地包 $TGZ ($(du -h "$TGZ" | cut -f1)) sha256=$LOCAL_SHA"

rm -rf "$CHUNK_DIR"; mkdir -p "$CHUNK_DIR"
split -b "$CHUNK_SIZE" "$TGZ" "$CHUNK_DIR/part-"
N=$(ls "$CHUNK_DIR" | wc -l | tr -d ' ')
echo "==> 切成 $N 块（每块 $CHUNK_SIZE）"

k exec "$POD" -- sh -c 'mkdir -p /tmp/kbparts && rm -f /tmp/kbparts/*' >/dev/null

i=0
for f in "$CHUNK_DIR"/part-*; do
  i=$((i+1))
  base=$(basename "$f")
  LOCAL_PART_SHA=$(shasum -a 256 "$f" | awk '{print $1}')
  ok=0
  for attempt in $(seq 1 "$RETRIES"); do
    if k cp "$f" "$POD:/tmp/kbparts/$base" >/dev/null 2>&1; then
      REMOTE_PART_SHA=$(k exec "$POD" -- sha256sum "/tmp/kbparts/$base" 2>/dev/null | awk '{print $1}' || true)
      if [ "$REMOTE_PART_SHA" = "$LOCAL_PART_SHA" ]; then ok=1; break; fi
      echo "    [$base] 校验不一致，重传…"
    else
      echo "    [$base] 第 $attempt 次传输失败，重试…"
    fi
    sleep 3
  done
  if [ "$ok" != "1" ]; then
    echo "!! $base 连续 $RETRIES 次失败，终止" >&2
    exit 1
  fi
  printf '    [%d/%d] %s ok (%s)\n' "$i" "$N" "$base" "$(echo "$LOCAL_PART_SHA" | cut -c1-12)"
done

echo "==> 容器内拼包 + 整体校验"
k exec "$POD" -- sh -c 'cat /tmp/kbparts/part-* > /tmp/kuboard-bundle.tgz && sha256sum /tmp/kuboard-bundle.tgz && ls -l /tmp/kuboard-bundle.tgz'
REMOTE_SHA=$(k exec "$POD" -- sha256sum /tmp/kuboard-bundle.tgz | awk '{print $1}')
if [ "$REMOTE_SHA" != "$LOCAL_SHA" ]; then
  echo "!! 整包校验不一致（本地 $LOCAL_SHA / 远端 $REMOTE_SHA）" >&2
  exit 1
fi
echo "==> 解包进 $TARGET"
k exec "$POD" -- sh -c "cd $TARGET && tar -xzf /tmp/kuboard-bundle.tgz && chmod +x /app/bin/kubuddy-service 2>/dev/null; ls -l $TARGET | head"
echo "==> 完成"
