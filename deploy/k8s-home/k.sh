#!/usr/bin/env bash
# 访问 home-k8s 集群的 kubectl 助手（自带重试）。
#
# 用法：
#   bash k.sh get nodes                    # 集群级
#   bash k.sh -n kuboard get pods          # 命名空间级
#   bash k.sh exec ... -- cmd              # exec（自带重试）
#
# 默认走**直连** context：2026-12-14 起本机到 10.10.10.20:6443 可直连（rpi5-022 宕机后
# kubeconfig 的 prod-home 已改指活节点 10.10.10.20）。历史背景：曾因 bridge-home 失联
# 改走 ssh 隧道 context prod-home-tunnel（127.0.0.1:16444）—— 隧道没起时该 context 必然失败，
# 故只作为显式备选：CTX=prod-home-tunnel bash k.sh ...
# 无论走哪条，通道抖动（TLS handshake timeout 等）都靠下面的重试兜住。
set -uo pipefail
CTX="${CTX:-prod-home}"
RETRY="${RETRY:-4}"

run_kubectl() {
  local i=1 out rc
  while [ $i -le $RETRY ]; do
    out=$(kubectl --context "$CTX" "$@" 2>&1); rc=$?
    if [ $rc -eq 0 ]; then printf '%s\n' "$out"; return 0; fi
    case "$out" in
      *"TLS handshake timeout"*|*"context deadline exceeded"*|*"connection reset"*|*"EOF"*|*"i/o timeout"*|*"Unable to connect to the server"*)
        sleep $((i*2)); i=$((i+1)); continue ;;
    esac
    printf '%s\n' "$out" >&2; return $rc
  done
  printf '%s\n' "$out" >&2; return 1
}

if [ $# -eq 0 ]; then
  echo "用法: bash k.sh [-n NS] <kubectl args...>" >&2; exit 2
fi
run_kubectl "$@"
