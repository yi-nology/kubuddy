#!/usr/bin/env bash
# 把 KuBuddy（kubuddy-service 后端 + kubuddy-frontend 控制台）部署到 home-k8s 集群（10.10.10.20）。
#
# 交付通道说明：本地镜像仓库 10.10.10.253:50080 需要认证、节点 SSH 不通 ⇒ 不用镜像，
# 改为「静态二进制 + 前端 dist 打包成 tgz → kubectl cp 进 PVC → alpine 容器里执行」。
#
# 用法：
#   bash deploy.sh bundle     # 组包（bin/public/conf/certs → /tmp/kuboard-bundle.tgz）
#   bash deploy.sh apply      # 部署 + 播种文件 + 等待就绪 + 自检
#   bash deploy.sh status     # 查看状态
set -euo pipefail

CTX="${CTX:-prod-home}"
NS=kuboard
NODE_APP=rpi5-022
NODE_DB=rpi5-023
NODEPORT=30893
# ── 三仓路径解析（拆仓后不再写死本机路径）──────────────────────────────
#
# 布局约定：工作区根目录下并排放三个仓
#   $WORKSPACE/kubuddy-service   服务端（GitHub: yi-nology/kubuddy-service）
#   $WORKSPACE/kubuddy-frontend  控制台（GitHub: yi-nology/kubuddy-frontend）
#   $WORKSPACE/kubuddy      本仓（官网 · 文档 · 部署清单）
#
# 本地目录名可能与仓名不同（历史遗留），故先按规范名找、再按候选别名找。
# 全部可用环境变量覆盖：KUBUDDY_WORKSPACE / KUBUDDY_SERVICE_DIR / KUBUDDY_FRONTEND_DIR。
MANIFEST_DIR="$(cd "$(dirname "$0")" && pwd)"   # 本清单目录（不依赖本机绝对路径）
WORKSPACE="${KUBUDDY_WORKSPACE:-$(cd "$(dirname "$0")/../../.." && pwd)}"

resolve_repo_dir() {           # resolve_repo_dir <规范名> [别名...]
  local canonical="$1"; shift
  if [ -d "${WORKSPACE}/${canonical}" ]; then
    echo "${WORKSPACE}/${canonical}"; return
  fi
  local alias_name
  for alias_name in "$@"; do
    if [ -d "${WORKSPACE}/${alias_name}" ]; then
      echo "${WORKSPACE}/${alias_name}"; return
    fi
  done
  echo "${WORKSPACE}/${canonical}"
}

SERVICE_DIR="${KUBUDDY_SERVICE_DIR:-$(resolve_repo_dir kubuddy-service)}"
FRONTEND_DIR="${KUBUDDY_FRONTEND_DIR:-$(resolve_repo_dir kubuddy-frontend kuboard-web-vben)}"

BIN="${KUBUDDY_BIN:-/tmp/kubuddy-service-linux-arm64}"
STAGE=/tmp/kuboard-bundle
TGZ=/tmp/kuboard-bundle.tgz
URL="http://10.10.10.22:${NODEPORT}"

k() { kubectl --context "$CTX" "$@"; }

bundle() {
  echo "==> 组包"
  [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN（先跑 GOOS=linux GOARCH=arm64 go build -tags timetzdata）" >&2; exit 1; }
  [ -f "$FRONTEND_DIR/apps/web-ele/dist/index.html" ] || { echo "!! 缺少前端 dist/index.html" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,conf,certs}
  cp "$BIN" "$STAGE/bin/kubuddy-service"
  cp -R "$FRONTEND_DIR/apps/web-ele/dist" "$STAGE/public"
  cp "$SERVICE_DIR/conf/config.yaml" "$STAGE/conf/config.yaml"
  cp /etc/ssl/cert.pem "$STAGE/certs/ca-certificates.crt"
  chmod +x "$STAGE/bin/kubuddy-service"
  tar -czf "$TGZ" -C "$STAGE" .
  echo "    $(du -h "$TGZ" | cut -f1)  $TGZ"
  shasum -a 256 "$TGZ"
}

preflight_legacy_deploy() {
  # 改名守卫（2026-12-06）：Deployment 名换过两轮 kuboard-go → kubuddy → kubuddy-service，
  # 新旧名字**共用同一个 RWO PVC（kuboard-app）与容器端口 9090（NodePort 30893）** ⇒
  # 旧名 Deployment 还在就 apply 新清单，新 Pod 会卡在挂载/端口上，或者反过来把 PVC 抢走。
  # 这里不猜，检测到旧名就中止，并打印处置顺序。
  local legacy found=""
  for legacy in kuboard-go kubuddy; do
    if k -n "$NS" get deploy "$legacy" --ignore-not-found -o name 2>/dev/null | grep -q .; then
      found="${found} ${legacy}"
    fi
  done
  if [ -n "$found" ]; then
    {
      echo "!! 检测到旧的 Deployment:${found}"
      echo "   它与本清单的 kubuddy-service 共用 RWO PVC kuboard-app 与 NodePort 30893，"
      echo "   直接下发会让新 Pod 起不来（或两者互相抢挂载）。请先删旧、确认 Pod 消失，再重跑："
      echo "       kubectl --context ${CTX} -n ${NS} delete deploy <上面列出的旧名>"
      echo "   卷上的旧二进制 /app/bin/kuboard-go 保留，可回滚。"
    } >&2
    exit 3
  fi
}

apply() {
  preflight_legacy_deploy
  echo "==> [1/6] 建命名空间 + MySQL"
  k apply -f "$MANIFEST_DIR/00-mysql.yaml"
  k -n "$NS" rollout status deploy/mysql --timeout=300s
  echo "==> [2/6] 建应用 PVC / 播种 Pod / Deployment"
  k apply -f "$MANIFEST_DIR/10-kuboard.yaml"
  k apply -f "$MANIFEST_DIR/05-seed.yaml"
  k -n "$NS" wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [3/6] 投递应用包到 PVC"
  k -n "$NS" cp "$TGZ" kb-seed:/tmp/kuboard-bundle.tgz
  k -n "$NS" exec kb-seed -- sh -c 'cd /app && tar -xzf /tmp/kuboard-bundle.tgz && chmod +x /app/bin/kubuddy-service && ls -l /app/bin /app/public/index.html'
  k -n "$NS" delete pod kb-seed --wait=false
  echo "==> [4/6] 等后端就绪"
  k -n "$NS" rollout status deploy/kubuddy-service --timeout=300s
  echo "==> [5/6] 节点侧自检（/ping 免鉴权；用带鉴权的接口会返回 401 误判为失败）"
  k -n "$NS" exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping; echo'
  echo "==> [6/6] 本机可达性"
  curl -s -o /dev/null -w "    http://10.10.10.22:${NODEPORT}/ping → %{http_code}\n" "http://10.10.10.22:${NODEPORT}/ping"
  curl -s -o /dev/null -w "    http://10.10.10.22:${NODEPORT}/ (首页) → %{http_code}\n" "http://10.10.10.22:${NODEPORT}/"
  echo "完成：$URL"
}

status() {
  k -n "$NS" get pods,svc,deploy,pvc 2>&1
  k -n "$NS" logs deploy/kubuddy-service --tail=30 2>&1
}

case "${1:-apply}" in
  bundle) bundle ;;
  apply) bundle; apply ;;
  status) status ;;
  *) echo "用法: $0 {bundle|apply|status}" >&2; exit 2 ;;
esac
