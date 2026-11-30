#!/usr/bin/env bash
# 保持 kubectl port-forward 到集群内 MySQL（本地端口 13316，避开并发会话的 13306）。
# 隧道抖动会让 port-forward 死掉 ⇒ 这里循环守护。
set -uo pipefail
CTX="${CTX:-prod-home-tunnel}"
NS="${NS:-kuboard}"
LOCAL="${LOCAL:-13316}"
while true; do
  kubectl --context "$CTX" -n "$NS" port-forward svc/mysql "$LOCAL:3306" >>/tmp/pf-mysql.log 2>&1
  echo "[pf-mysql] forward exited, restart in 3s" >>/tmp/pf-mysql.log
  sleep 3
done
