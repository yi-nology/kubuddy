#!/usr/bin/env bash
# 把本机 docker 镜像离线导入 43 集群节点的 containerd。
#
# 43 集群无镜像仓库（docker.io 不可达、无 registries.yaml 镜像加速），
# 且本机到节点的 ssh 通道时断时续 ⇒ 走 API 通道：
#   docker save | gzip  →  kubectl cp 进导入 Pod  →  节点内 k3s ctr images import
#
# 导入 Pod（deploy/k3s43/20-image-import.yaml）挂宿主 /run/k3s/containerd 与
# /usr/local/bin/k3s（k3s 内置 ctr），因此不依赖 ssh。
#
# 用法：
#   bash deploy/k3s43/import_image.sh kuboard-browser:chromium
#   bash deploy/k3s43/import_image.sh kuboard-browser:chromium --keep   # 保留包不删
set -euo pipefail

CTX="${CTX:-k3s43}"
NS=kuboard
POD=kb-image-import
IMAGE="${1:-}"
KEEP=0
[ "${2:-}" = "--keep" ] && KEEP=1
[ -n "$IMAGE" ] || { echo "用法: $0 <本机镜像名:标签> [--keep]" >&2; exit 2; }

TGZ="/tmp/$(echo "$IMAGE" | tr '/:' '__').tar.gz"

k() { kubectl --context "$CTX" -n "$NS" "$@"; }

echo "==> [1/4] 本机导出镜像：$IMAGE"
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "!! 本机没有镜像 $IMAGE" >&2; exit 1; }
docker save "$IMAGE" | gzip -1 > "$TGZ"
ls -lh "$TGZ"

echo "==> [2/4] 起导入 Pod（宿主 containerd socket + k3s ctr）"
kubectl --context "$CTX" apply -f "$(dirname "$0")/20-image-import.yaml" >/dev/null
k wait --for=condition=Ready "pod/$POD" --timeout=90s >/dev/null

echo "==> [3/4] 传输镜像包并导入 containerd"
k cp "$TGZ" "$POD:/tmp/imgs/$(basename "$TGZ")" >/dev/null
k exec "$POD" -- sh -c "/usr/local/bin/k3s ctr images import /tmp/imgs/$(basename "$TGZ")"

echo "==> [4/4] 核对导入结果"
k exec "$POD" -- sh -c "/usr/local/bin/k3s ctr images ls -q | grep -F '$IMAGE' | head -5"
[ "$KEEP" = 1 ] || { k exec "$POD" -- rm -f "/tmp/imgs/$(basename "$TGZ")"; rm -f "$TGZ"; }
echo "完成：$IMAGE 已导入 $CTX 节点 containerd（该镜像仅在 master01 可用，Pod 需钉死节点）"
