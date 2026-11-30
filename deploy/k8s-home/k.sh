#!/usr/bin/env bash
# 经 ssh 隧道访问 home-k8s 集群的 kubectl 助手（VPN 直连已断）。
#
# 用法：
#   bash k.sh get nodes                    # 集群级
#   bash k.sh -n kuboard get pods          # 命名空间级
#   bash k.sh exec ... -- cmd              # exec（自带重试）
#
# 隧道首握手常失败（TLS handshake timeout）⇒ 调用带重试。
# ⚠️ 与同机并发会话隔离：本地端口用 13316（并发会话占 13306）。
set -uo pipefail
CTX="${CTX:-prod-home-tunnel}"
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
