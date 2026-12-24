#!/usr/bin/env bash
# 第十六轮临时产物收尾脚本（**默认只打印计划，不执行**，除非传 --apply）
#
# 背景：本轮为了「部署 + 深度测试」在本机和集群里搭了一批临时东西：
#   本机  : 隧道守护(kb-net.sh) / MySQL port-forward 守护(pf-mysql.sh) / 对照台 19090+19080 / /tmp 临时脚本
#   跳板机: /tmp/kuboard-bundle-vben.tgz + python3 http.server:8899
#   集群  : ns=kuboard 的 mysql-np Service（NodePort 31306）
#
# ⚠ 本脚本**不碰**部署面 kubuddy-service（Deployment/Pod/Service/public 资产全部保留）。
# ⚠ 默认 dry-run；确认后用 --apply 真执行。
#
# 用法：
#   bash deploy/k8s-home/cleanup_vben.sh            # 只看计划
#   bash deploy/k8s-home/cleanup_vben.sh --apply     # 真执行
set -uo pipefail

APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

JUMP="10.10.30.1"          # bridge-studio 跳板
NS="kuboard"
CTX="prod-home"   # 原为 prod-home-tunnel；隧道未拉起时该 context 必然失败
LOCAL_PORTS="16444 30893 31306 13316"

say() { printf '%s\n' "$*"; }
run() {
  if [ "$APPLY" = "1" ]; then
    say "  => 执行: $*"
    eval "$@" 2>&1 | sed 's/^/     /'
  else
    say "  (dry-run) $*"
  fi
}

say "=== 1. 本机：停对照台与守护进程 ==="
run "pkill -f 'kubuddy-service-local' || true"
run "pkill -f 'kuboard-server.jar' || true"
run "pkill -f 'deploy/k8s-home/pf-mysql.sh' || true"
run "pkill -f 'deploy/k8s-home/kb-net.sh' || true"
run "pkill -f 'L 16444:10.10.10.20:6443' || true"

say ""
say "=== 2. 集群：删临时 mysql-np Service（NodePort 31306） ==="
run "kubectl --context '$CTX' -n '$NS' delete svc mysql-np --ignore-not-found"

say ""
say "=== 3. 跳板机：停 HTTP 直投服务 + 删临时包 ==="
run "ssh -o BatchMode=yes -o ConnectTimeout=8 '$JUMP' 'pkill -f \"http.server 8899\" || true; rm -f /tmp/kuboard-bundle-vben.tgz'"

say ""
say "=== 4. 本机：清 /tmp 临时脚本（保留日志） ==="
run "rm -f /tmp/kb-*.py /tmp/kb_classify*.py /tmp/kb_menu_cmp*.py /tmp/kb_probe_*.mjs"
run "rm -rf /tmp/kb-bin /tmp/kb-crud /tmp/kb-seed"

say ""
if [ "$APPLY" = "1" ]; then
  say "已执行。部署面 kubuddy-service 保持不动（Pod/Service/public 资产不变）。"
  say "如需复测，重新跑：bash deploy/k8s-home/kb-net.sh tunnel && bash deploy/k8s-home/pf-mysql.sh &"
else
  say "dry-run 结束（未做任何改动）。确认后加 --apply 真执行。"
fi
