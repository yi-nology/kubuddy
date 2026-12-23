#!/usr/bin/env bash
# 经「跳板机 HTTP 直投」把最新版本落到 home-k8s 集群的 PVC（绕开 apiserver 流式传输）。
#
# 为什么不用 kubectl cp：实测 3MB 分块在抖动的通道上会挂死（无超时 ⇒ 永久挂起）；
# 而「Pod 从跳板机 wget」是集群内出网下载，一次到位（实测 23MB 数秒完成）。
#
# 前置：跳板机已放好 /tmp/kuboard-bundle-vben.tgz 并起了 HTTP 服务（:8899）。
set -euo pipefail
# k.sh 与本脚本同目录（拆仓后不再写死本机绝对路径）
K="$(cd "$(dirname "$0")" && pwd)/k.sh"
NS=kuboard
BRIDGE="${BRIDGE:-10.10.30.1}"
PORT="${PORT:-8899}"
FILE=kuboard-bundle-vben.tgz
EXPECT="${EXPECT:?必须给出期望 sha256}"
STAMP=$(date +%Y%m%d-%H%M%S)

k() { bash "$K" -n "$NS" "$@"; }

# 增量投递只重启现有 Deployment。使用旧参数的集群须先升级清单。
check_start_command() {
  local startup
  startup=$(k get deploy kubuddy-service -o 'jsonpath={range .spec.template.spec.containers[?(@.name=="kubuddy-service")]}{.command[*]}{" "}{.args[*]}{end}')
  if [[ "$startup" =~ (^|[[:space:]])--?conf([[:space:]=]|$) || "$startup" == *"/app/conf/config.yaml"* ]]; then
    echo "!! 仍在使用旧启动配置。请先用 deploy.sh 升级清单至 -config /app/etc/config.yaml。" >&2
    exit 1
  fi
}

check_start_command
echo "==> [1/4] Pod 下载应用包"
k exec kb-seed -- sh -c "wget -q -T 60 -O /tmp/$FILE http://$BRIDGE:$PORT/$FILE" || {
  echo "!! 下载失败" >&2; exit 1; }

echo "==> [2/4] 校验 sha256"
GOT=$(k exec kb-seed -- sha256sum "/tmp/$FILE" | awk '{print $1}')
echo "    远端 sha256 = $GOT"
[ "$GOT" = "$EXPECT" ] || { echo "!! sha256 不一致（期望 $EXPECT）" >&2; exit 1; }

echo "==> [3/4] 解包进 PVC（前端整目录替换，旧目录留备份）"
k exec kb-seed -- sh -c "cd /app && \
  ( [ -d public ] && mv public public.legacy.bak-$STAMP || true ) && \
  tar -xzf /tmp/$FILE && test -s /app/etc/config.yaml && chmod +x /app/bin/kubuddy-service && \
  ls -l /app && echo '--- public ---' && ls /app/public && \
  echo '--- 前端指纹 ---' && grep -o 'js/[A-Za-z0-9_-]*\.js' /app/public/index.html | head -3"

echo "==> [4/4] 重启应用并等就绪"
k delete pod kb-seed --wait=false
k rollout restart deploy/kubuddy-service
k rollout status deploy/kubuddy-service --timeout=300s

echo "==> 节点侧自检"
ok=0
for i in $(seq 1 20); do
  out=$(k exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
  case "$out" in *pong*) echo "    /ping → pong（第 $i 次探测）"; ok=1; break ;; esac
  sleep 4
done
[ "$ok" = "1" ] || { echo "!! 节点侧自检失败" >&2; exit 1; }

echo "==> 外部自检（经隧道 NodePort）"
for i in $(seq 1 15); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:30893/ping || true)
  if [ "$code" = "200" ]; then echo "    30893/ping → 200（第 $i 次探测）"; break; fi
  sleep 4
done
echo "==> Pod 状态"
k get pods,svc -o wide
echo "DEPLOY_VBEN_OK $(date '+%H:%M:%S')"
