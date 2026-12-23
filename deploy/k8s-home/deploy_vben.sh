#!/usr/bin/env bash
# 把**最新版本**（kubuddy-service 后端 + kuboard-web-vben 重写前端）部署到 home-k8s 集群（10.10.10.20）。
#
# 与 deploy.sh 的差异：
#   1. 前端产物源 = kuboard-web-vben/apps/web-ele/dist（vben 重写版；旧脚本打的是 legacy kuboard-web/dist）；
#   2. 走 ssh 隧道 context（prod-home-tunnel）——本机 VPN 直连 10.10.10.x 已断；
#   3. 所有 kubectl 调用带重试（隧道首握手常 TLS handshake timeout）；
#   4. 分块投递 + 逐块 sha256 对账（整包 cp 在抖动的隧道上会断流）；
#   5. 换前端**整目录替换**（legacy assets/ 布局与 vben js/+css/+jse/ 布局不可混搭）。
#
# 用法：bash deploy_vben.sh [bundle|apply|status]
set -euo pipefail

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

K="$MANIFEST_DIR/k.sh"
NS=kuboard
CTX="${CTX:-prod-home-tunnel}"
BIN="${KUBUDDY_BIN:-/tmp/kubuddy-service-linux-arm64}"
FE_DIST="${KUBUDDY_FRONTEND_DIST:-${FRONTEND_DIR}/apps/web-ele/dist}"
STAGE=/tmp/kuboard-bundle-vben
TGZ=/tmp/kuboard-bundle-vben.tgz
CHUNK_DIR=/tmp/kb-bundle-parts-vben
CHUNK_SIZE=3m
RETRIES=6
STAMP=$(date +%Y%m%d-%H%M%S)

k()  { bash "$K" -n "$NS" "$@"; }
kc() { bash "$K" "$@"; }

# 增量投递只重启现有 Deployment。使用旧参数的集群须先升级清单。
check_start_command() {
  local startup
  startup=$(k get deploy kubuddy-service -o 'jsonpath={range .spec.template.spec.containers[?(@.name=="kubuddy-service")]}{.command[*]}{" "}{.args[*]}{end}')
  if [[ "$startup" =~ (^|[[:space:]])--?conf([[:space:]=]|$) || "$startup" == *"/app/conf/config.yaml"* ]]; then
    echo "!! 仍在使用旧启动配置。请先用 deploy.sh 升级清单至 -config /app/etc/config.yaml。" >&2
    exit 1
  fi
}

bundle() {
  echo "==> 组包（前端：vben ⇒ $FE_DIST）"
  [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN" >&2; exit 1; }
  [ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端产物 $FE_DIST/index.html" >&2; exit 1; }
  [ -s "$SERVICE_DIR/etc/config.yaml" ] || { echo "!! 缺少 etc/config.yaml" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,etc,certs}
  cp "$BIN" "$STAGE/bin/kubuddy-service"
  cp -R "$FE_DIST" "$STAGE/public"
  # ISSUE-144 根因（2026-12-14 已定位）：cp -R 会**忠实复制**构建产物目录里字面存在的
  # ._* AppleDouble 伴生文件；bsdtar 的 COPYFILE_DISABLE=1 只控制 tar 自己吐不吐伴生
  # 条目，**不会剔除已存在的字面文件** ⇒ 伴生文件随包进 PVC 的 /app/public，把
  # prune_public.sh 卡在「待删里有非内容哈希命名条目」（2026-12-14 两轮实测带进
  # 4172 / 592 个）。伴生文件的来源是构建产物目录被复制到不支持 xattr 的卷时 macOS
  # 逐个生成（⇒ 文件总数与伴生数约 1:1）——仓内产物本机复测为 0 个，故这是**环境侧
  # 产物目录**的偶发污染，不是打包脚本自己生成的。
  # ⇒ 处置：组包前在 stage 目录里剔干净（源头不外带），解包后那步仍留作兜底。
  _adl=$(find "$STAGE" -name '._*' | wc -l | tr -d ' ')
  if [ "$_adl" != "0" ]; then
    find "$STAGE" -name '._*' -delete
    find "$STAGE" -type d -name '__MACOSX' -prune -exec rm -rf {} + 2>/dev/null || true
  fi
  echo "    组包剔除 AppleDouble 伴生文件：$_adl 个"
  cp "$SERVICE_DIR/etc/config.yaml" "$STAGE/etc/config.yaml" || exit 1
  cp /etc/ssl/cert.pem "$STAGE/certs/ca-certificates.crt"
  chmod +x "$STAGE/bin/kubuddy-service"
  # COPYFILE_DISABLE=1：不让 bsdtar 把自己那套 AppleDouble 元数据写进包（见 ISSUE-144）。
  COPYFILE_DISABLE=1 tar -czf "$TGZ" -C "$STAGE" .
  echo "    $(du -h "$TGZ" | cut -f1)  $TGZ"
  shasum -a 256 "$TGZ"
}

push() {
  local LOCAL_SHA f base part_sha remote_sha ok attempt i N
  LOCAL_SHA=$(shasum -a 256 "$TGZ" | awk '{print $1}')
  echo "==> 分块投递（本地 sha256=$LOCAL_SHA）"
  rm -rf "$CHUNK_DIR"; mkdir -p "$CHUNK_DIR"
  split -b "$CHUNK_SIZE" "$TGZ" "$CHUNK_DIR/part-"
  N=$(ls "$CHUNK_DIR" | wc -l | tr -d ' ')
  echo "    切成 $N 块（每块 $CHUNK_SIZE）"

  k exec kb-seed -- sh -c 'mkdir -p /tmp/kbparts && rm -f /tmp/kbparts/*' >/dev/null

  i=0
  for f in "$CHUNK_DIR"/part-*; do
    i=$((i+1))
    base=$(basename "$f")
    part_sha=$(shasum -a 256 "$f" | awk '{print $1}')
    ok=0
    for attempt in $(seq 1 "$RETRIES"); do
      if k cp "$f" "kb-seed:/tmp/kbparts/$base" >/dev/null 2>&1; then
        remote_sha=$(k exec kb-seed -- sha256sum "/tmp/kbparts/$base" 2>/dev/null | awk '{print $1}' || true)
        if [ "$remote_sha" = "$part_sha" ]; then ok=1; break; fi
        echo "    [$base] 校验不一致，重传…"
      else
        echo "    [$base] 第 $attempt 次传输失败，重试…"
      fi
      sleep 3
    done
    if [ "$ok" != "1" ]; then echo "!! $base 连续 $RETRIES 次失败" >&2; exit 1; fi
    echo "    [$i/$N] $base ok"
  done

  echo "==> 容器内拼包 + 整体校验"
  k exec kb-seed -- sh -c 'cat /tmp/kbparts/part-* > /tmp/kb-bundle.tgz && sha256sum /tmp/kb-bundle.tgz'
  remote_sha=$(k exec kb-seed -- sha256sum /tmp/kb-bundle.tgz | awk '{print $1}')
  [ "$remote_sha" = "$LOCAL_SHA" ] || { echo "!! 整包校验不一致（本地 $LOCAL_SHA / 远端 $remote_sha）" >&2; exit 1; }
  echo "==> 解包进 /app（覆盖式换装：只增不删 + 留存旧 index.html）"
  # 为什么不再「整目录替换」：公开的 index.html 是 no-cache，但已经加载过站点的浏览器
  # 仍持有旧 index.html，它按旧哈希去取懒加载分包（jse/xxx-<hash>.js）。整目录替换会把这些
  # 旧分包一起删掉 ⇒ 客户端动态导入 404（43 环境实测踩过）。覆盖式换装把新文件铺上去、
  # 旧哈希分包留在原地，两种 index.html 都能取到各自的分包。
  # 代价是 public 会缓慢累积历史分包，需要时按 mtime 清理（见 cleanup_vben.sh）。
  k exec kb-seed -- sh -c "cd /app && \
    ( [ -f public/index.html ] && cp public/index.html public/index.html.bak-$STAMP || true ) && \
    tar -xzf /tmp/kb-bundle.tgz && test -s /app/etc/config.yaml && chmod +x /app/bin/kubuddy-service && \
    ls -l /app && ls /app/public | head"
}

apply() {
  echo "==> [1/6] 起播种 Pod（RWO PVC 与应用同节点 rpi5-022）"
  k delete pod kb-seed --ignore-not-found --wait=true
  k apply -f "$MANIFEST_DIR/05-seed.yaml"
  k wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [2/6] 投递应用包"
  push
  echo "==> [3/6] 删播种 Pod + 重启应用"
  k delete pod kb-seed --wait=false
  k rollout restart deploy/kubuddy-service
  k rollout status deploy/kubuddy-service --timeout=300s
  echo "==> [4/6] 节点侧自检"
  local i out ok=0
  for i in $(seq 1 15); do
    out=$(k exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
    case "$out" in *pong*) echo "    /ping → pong（第 $i 次探测）"; ok=1; break ;; esac
    sleep 4
  done
  [ "$ok" = "1" ] || { echo "!! 节点侧 /ping 自检失败" >&2; exit 1; }
  echo "==> [5/6] 前端指纹（确认 vben 布局已生效）"
  k exec deploy/kubuddy-service -- sh -c 'ls /app/public; grep -o "js/[A-Za-z0-9_-]*\.js" /app/public/index.html | head -3'
  echo "==> [6/6] Pod 状态"
  k get pods,svc -o wide
  echo "完成。访问入口：集群内 NodePort http://10.10.10.22:30893"
}

status() {
  k get pods,svc,deploy,pvc
  k logs deploy/kubuddy-service --tail=30
}

case "${1:-apply}" in
  bundle) bundle ;;
  apply) check_start_command; bundle; apply ;;
  push) check_start_command; push ;;
  status) status ;;
  *) echo "用法: $0 {bundle|apply|push|status}" >&2; exit 2 ;;
esac
