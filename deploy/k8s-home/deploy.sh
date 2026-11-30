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
#   $WORKSPACE/kubuddy-site      本仓（官网 · 文档 · 部署清单）
#
# 本地目录名可能与仓名不同（历史遗留），故先按规范名找、再按候选别名找。
# 全部可用环境变量覆盖：KUBUDDY_WORKSPACE / KUBUDDY_SERVICE_DIR / KUBUDDY_FRONTEND_DIR。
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

SERVICE_DIR="${KUBUDDY_SERVICE_DIR:-$(resolve_repo_dir kubuddy-service kuboard-go)}"
FRONTEND_DIR="${KUBUDDY_FRONTEND_DIR:-$(resolve_repo_dir kubuddy-frontend kuboard-web-vben)}"

BIN="${KUBUDDY_BIN:-/tmp/kubuddy-linux-arm64}"
STAGE=/tmp/kuboard-bundle
TGZ=/tmp/kuboard-bundle.tgz
URL="http://10.10.10.22:${NODEPORT}"

k() { kubectl --context "$CTX" "$@"; }

bundle() {
  echo "==> 组包"
  [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN（先跑 GOOS=linux GOARCH=arm64 go build -tags timetzdata）" >&2; exit 1; }
  [ -f "$FRONTEND_DIR/apps/web-ele/dist/index.html" ] || { echo "!! 缺少前端 dist/index.html" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,conf,certs}
  cp "$BIN" "$STAGE/bin/kuboard-go"
  cp -R "$FRONTEND_DIR/apps/web-ele/dist" "$STAGE/public"
  cp "$SERVICE_DIR/conf/config.yaml" "$STAGE/conf/config.yaml"
  cp /etc/ssl/cert.pem "$STAGE/certs/ca-certificates.crt"
  chmod +x "$STAGE/bin/kuboard-go"
  tar -czf "$TGZ" -C "$STAGE" .
  echo "    $(du -h "$TGZ" | cut -f1)  $TGZ"
  shasum -a 256 "$TGZ"
}

apply() {
  echo "==> [1/6] 建命名空间 + MySQL"
  k apply -f "$ROOT/deploy/k8s-home/00-mysql.yaml"
  k -n "$NS" rollout status deploy/mysql --timeout=300s
  echo "==> [2/6] 建应用 PVC / 播种 Pod / Deployment"
  k apply -f "$ROOT/deploy/k8s-home/10-kuboard.yaml"
  k apply -f "$ROOT/deploy/k8s-home/05-seed.yaml"
  k -n "$NS" wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [3/6] 投递应用包到 PVC"
  k -n "$NS" cp "$TGZ" kb-seed:/tmp/kuboard-bundle.tgz
  k -n "$NS" exec kb-seed -- sh -c 'cd /app && tar -xzf /tmp/kuboard-bundle.tgz && chmod +x /app/bin/kuboard-go && ls -l /app/bin /app/public/index.html'
  k -n "$NS" delete pod kb-seed --wait=false
  echo "==> [4/6] 等后端就绪"
  k -n "$NS" rollout status deploy/kuboard-go --timeout=300s
  echo "==> [5/6] 节点侧自检（/ping 免鉴权；用带鉴权的接口会返回 401 误判为失败）"
  k -n "$NS" exec deploy/kuboard-go -- sh -c 'wget -qO- http://127.0.0.1:9090/ping; echo'
  echo "==> [6/6] 本机可达性"
  curl -s -o /dev/null -w "    http://10.10.10.22:${NODEPORT}/ping → %{http_code}\n" "http://10.10.10.22:${NODEPORT}/ping"
  curl -s -o /dev/null -w "    http://10.10.10.22:${NODEPORT}/ (首页) → %{http_code}\n" "http://10.10.10.22:${NODEPORT}/"
  echo "完成：$URL"
}

status() {
  k -n "$NS" get pods,svc,deploy,pvc 2>&1
  k -n "$NS" logs deploy/kuboard-go --tail=30 2>&1
}

case "${1:-apply}" in
  bundle) bundle ;;
  apply) bundle; apply ;;
  status) status ;;
  *) echo "用法: $0 {bundle|apply|status}" >&2; exit 2 ;;
esac
