#!/usr/bin/env bash
# 把 KuBuddy（kubuddy-service 后端 + kubuddy-frontend dist 控制台）部署到 43 环境
# （k3s43 上下文 = 10.60.226.43，ubuntu-2404-k3s 三台 aarch64）。
#
# 流程与 deploy/k8s-home 同源（静态二进制 + dist 打包 → kubectl cp 进 PVC →
# alpine 容器执行；不走镜像仓库），差异只有：CTX=k3s43、无 hostname 钉死、
# 端口沿用 30893/30894（43 集群实测空闲）。
#
# 用法：
#   bash deploy.sh bundle     # 组包（bin/public/conf/certs → /tmp/kuboard-bundle.tgz）
#   bash deploy.sh apply      # 组包 + 部署 + 播种 + 等就绪 + 自检
#   bash deploy.sh status     # 查看状态
set -euo pipefail

CTX="${CTX:-k3s43}"
NS=kuboard
# 清单必须取**本目录**的（Deployment/Service 已改名为 kubuddy-service）：
# 早先写成 "$WORKSPACE/deploy/k3s43/" 会去 apply 外层那份还叫 kuboard-go 的旧清单，
# 结果新建 kuboard-go + 抢 NodePort 30893（改名时漏改）。
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# ── 三仓路径解析（拆仓后不再写死本机路径）──────────────────────────────
#
# 布局约定：工作区根目录下并排放三个仓
#   $WORKSPACE/kubuddy-service   服务端（GitHub: yi-nology/kubuddy-service）
#   $WORKSPACE/kubuddy-frontend  控制台（GitHub: yi-nology/kubuddy-frontend）
#   $WORKSPACE/kubuddy      本仓（官网 · 文档 · 部署清单）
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

SERVICE_DIR="${KUBUDDY_SERVICE_DIR:-$(resolve_repo_dir kubuddy-service)}"
FRONTEND_DIR="${KUBUDDY_FRONTEND_DIR:-$(resolve_repo_dir kubuddy-frontend kuboard-web-vben)}"

BIN="${KUBUDDY_BIN:-/tmp/kubuddy-service-linux-arm64}"
STAGE=/tmp/kuboard-bundle
TGZ=/tmp/kuboard-bundle.tgz
# NodePort 任一节点 IP 均可达；43 主节点即 master01。
URL="${URL:-http://10.60.226.43:30893}"

# 前端产物：KuBuddy 控制台（kubuddy-frontend）的构建输出。
# 目录布局（js/ + css/ + jse/）由 vite 配置决定，与 index.html 自洽。
FE_DIST="${KUBUDDY_FRONTEND_DIST:-${FRONTEND_DIR}/apps/web-ele/dist}"


k() { kubectl --context "$CTX" "$@"; }

bundle() {
  echo "==> 组包（前端：$FE_DIST）"
  [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN（先跑 GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -tags timetzdata -ldflags='-s -w' -o /tmp/kubuddy-service-linux-arm64 .）" >&2; exit 1; }
  [ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端产物 $FE_DIST/index.html" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,conf,certs}
  cp "$BIN" "$STAGE/bin/kubuddy-service"
  cp -R "$FE_DIST" "$STAGE/public"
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
  k apply -f "$SCRIPT_DIR/00-mysql.yaml"
  k -n "$NS" rollout status deploy/mysql --timeout=300s
  echo "==> [2/6] 建应用 PVC / 播种 Pod / Deployment"
  k apply -f "$SCRIPT_DIR/10-kuboard.yaml"
  # 重发幂等：上一轮的 kb-seed 用 --wait=false 删除，可能仍在 terminating；
  # 直接 apply 会撞 "object is being deleted"。先等它真正消失。
  k -n "$NS" delete pod kb-seed --ignore-not-found --wait=true
  k apply -f "$SCRIPT_DIR/05-seed.yaml"
  k -n "$NS" wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [3/6] 投递应用包到 PVC"
  k -n "$NS" cp "$TGZ" kb-seed:/tmp/kuboard-bundle.tgz
  # 换前端必须**整目录替换**：旧 assets/ 布局与新 js/+css/+jse/ 布局不可混搭、
  # 不可只换 index.html（引用路径会失配 ⇒ 404）。先清旧目录再解包。
  k -n "$NS" exec kb-seed -- sh -c 'cd /app && rm -rf public && tar -xzf /tmp/kuboard-bundle.tgz && chmod +x /app/bin/kubuddy-service && ls -l /app/bin /app/public/index.html && ls /app/public'
  k -n "$NS" delete pod kb-seed --wait=false
  # 重发时新包是在**已运行的 pod 里**被替换的：Linux 上运行中进程仍持有旧 inode，
  # 只做 rollout status 会立刻返回绿、实际还在跑旧二进制（首启无此问题，重发会静默漏更）。
  # 显式触发一次重启，让新包真正生效。
  echo "==> [4/6] 重启应用并等就绪（首轮执行 DDL+种子数据，耐心等 rollout）"
  k -n "$NS" rollout restart deploy/kubuddy-service
  k -n "$NS" rollout status deploy/kubuddy-service --timeout=300s
  # 自检带重试：首启时 rollout 已绿但应用仍在跑 DDL/种子，端口尚未监听，
  # 一次性探针会把「还没起来」误报成「部署失败」（本次部署实测踩到）。
  echo "==> [5/6] 节点侧自检（/ping 免鉴权，最多 10 次 ×3s）"
  local i out code ok
  ok=0
  for i in $(seq 1 10); do
    out=$(k -n "$NS" exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
    case "$out" in
      *pong*) echo "    节点侧 /ping → pong（第 ${i} 次探测）"; ok=1; break ;;
    esac
    sleep 3
  done
  if [ "$ok" != 1 ]; then
    echo "!! 节点侧 /ping 自检失败：10 次探测仍未见 pong（最后一次输出：${out:-空}）" >&2
    exit 1
  fi
  echo "==> [6/6] 本机可达性（最多 10 次 ×3s）"
  ok=0
  for i in $(seq 1 10); do
    # curl 连不上时 -w 已经会写 000，再 || echo 000 会拼成 000000（实测），故只兜空值
    code=$(curl -s -o /dev/null -w "%{http_code}" "$URL/ping" || true)
    [ -n "$code" ] || code=000
    if [ "$code" = "200" ]; then
      echo "    $URL/ping → 200（第 ${i} 次探测）"; ok=1; break
    fi
    sleep 3
  done
  if [ "$ok" != 1 ]; then
    echo "!! 外部自检失败：$URL/ping → $code（10 次探测后仍非 200）" >&2
    exit 1
  fi
  curl -s -o /dev/null -w "    $URL/ （首页） → %{http_code}\n" "$URL/"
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
