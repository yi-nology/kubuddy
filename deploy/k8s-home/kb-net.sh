#!/usr/bin/env bash
# 10.10.10.x 网络通道守护（多跳板 + 真实 TLS 探测验收）。
#
# 背景（2026-11-30 实测）：本机到 10.10.10.x 有多条通道且**都会周期性断**：
#   ① 办公网直连 10.10.30.1（bridge-studio）
#   ② Tailscale 跳板 100.64.0.1（tnode10）/ 100.64.0.2 / 100.64.0.3
#   ③ aTrust VPN（utun4）
#
# ⚠️ 关键判据：**建好 ssh 进程 ≠ 隧道可用**。
#    实测出现过：跳板自身到 apiserver TLS 正常（19ms），但 ssh -L 转发数据卡死
#    （本地 curl 12s 超时返回 000）⇒ 必须用「本地 TLS 探测」验收隧道，
#    只用 nc -z 会选出不可用的跳板。
set -uo pipefail

JUMPS="${KB_JUMPS:-10.10.30.1 100.64.0.1 100.64.0.2 100.64.0.3}"
LOCAL_API="${KB_LOCAL_API:-16444}"
LOCAL_APP="${KB_LOCAL_APP:-30893}"
LOCAL_DB="${KB_LOCAL_DB:-31306}"
LOG=/tmp/kb-tunnel.log

API_DST=10.10.10.20:6443
APP_DST=10.10.10.21:30893   # rpi5-022(10.10.10.22) 2026-12-14 整机失联 ⇒ 改用存活节点
DB_DST=10.10.10.21:31306

api_ok() {
  local code
  code=$(curl -sk -m 8 -o /dev/null -w '%{http_code}' https://127.0.0.1:${LOCAL_API}/version 2>/dev/null)
  [ "$code" = "401" ] || [ "$code" = "200" ] || [ "$code" = "403" ]
}

kill_ports() {
  local p
  for p in "$LOCAL_API" "$LOCAL_APP" "$LOCAL_DB"; do
    lsof -nP -iTCP:$p -sTCP:LISTEN -t 2>/dev/null | xargs -r kill -9 2>/dev/null
  done
}

start_tunnel() {
  local jump="$1"
  ssh -N -o BatchMode=yes -o ConnectTimeout=12 -o ServerAliveInterval=10 \
      -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes -o TCPKeepAlive=yes \
      -o StrictHostKeyChecking=accept-new \
      -L "${LOCAL_API}:${API_DST}" -L "${LOCAL_APP}:${APP_DST}" -L "${LOCAL_DB}:${DB_DST}" \
      root@"$jump" >>"$LOG" 2>&1 &
  echo $!
}

run_tunnel() {
  echo "[kb-net] 守护启动（候选：$JUMPS）" >>"$LOG"
  local jump pid
  while true; do
    for jump in $JUMPS; do
      echo "[kb-net] 试跳板 $jump $(date '+%H:%M:%S')" >>"$LOG"
      kill_ports; sleep 1
      pid=$(start_tunnel "$jump")
      sleep 4
      if api_ok; then
        echo "[kb-net] 隧道可用（跳板 $jump，pid $pid）" >>"$LOG"
        while kill -0 "$pid" 2>/dev/null && api_ok; do sleep 10; done
        echo "[kb-net] 隧道失效（跳板 $jump），重选" >>"$LOG"
      else
        echo "[kb-net] 跳板 $jump 隧道不可用（TLS 探测失败），换下一个" >>"$LOG"
        kill "$pid" 2>/dev/null
      fi
      sleep 2
    done
    echo "[kb-net] 全部跳板不可用，5s 后重扫" >>"$LOG"
    sleep 5
  done
}

wait_api() {
  local i=0
  while [ $i -lt 60 ]; do
    if api_ok; then echo "apiserver 就绪（第 $((i+1)) 次探测）"; return 0; fi
    i=$((i+1)); sleep 3
  done
  echo "apiserver 仍不可达" >&2; return 1
}

case "${1:-tunnel}" in
  tunnel) run_tunnel ;;
  wait)   wait_api ;;
  *) echo "用法: $0 {tunnel|wait}" >&2; exit 2 ;;
esac
