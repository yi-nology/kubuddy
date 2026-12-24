#!/usr/bin/env bash
# 把**最新版本**（kubuddy-service 后端 + kuboard-web-vben 重写前端）部署到 home-k8s 集群（10.10.10.20）。
#
# 与 deploy.sh 的差异：
#   1. 前端产物源 = kuboard-web-vben/apps/web-ele/dist（vben 重写版；旧脚本打的是 legacy kuboard-web/dist）；
#   2. 默认走直连 context（prod-home，指向活节点 10.10.10.20:6443）；隧道 context
#      prod-home-tunnel 仅在隧道已拉起时用 CTX= 显式指定（见 k.sh）；
#   3. 所有 kubectl 调用带重试（隧道首握手常 TLS handshake timeout）；
#   4. 分块投递 + 逐块 sha256 对账（整包 cp 在抖动的隧道上会断流）；
#   5. 前端换装**覆盖式只增不删**（整目录替换会删掉旧哈希分包 ⇒ 动态导入 404）。
#
# ⚠️ 本脚本会改现网，2026-12-12 审计后收紧为三条硬纪律：
#   1. 任何一步失败立即退出（set -euo pipefail；旧实现把 tar / rollout status 的返回码丢掉）。
#   2. 先解到 staging、自证落地完整，再换装 ⇒ 解包失败不会把现网搞成半截产物。
#   3. 验收必须比对「实际生效的指纹」：/ping 只证明有东西在应答，旧 Pod 也会 pong。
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
# export：k.sh 读的是环境变量里的 CTX，不导出则本脚本的取值传不到 k.sh
export CTX="${CTX:-prod-home}"
BIN="${KUBUDDY_BIN:-/tmp/kubuddy-service-linux-arm64}"
# FE_DIST 可用环境变量覆盖：默认取主 worktree，但主 worktree 可能停在别的提交/未构建，
# 要发指定版本时显式指过去（例：KUBUDDY_FRONTEND_DIST=.../.worktrees/r16/apps/web-ele/dist）。
FE_DIST="${KUBUDDY_FRONTEND_DIST:-${FRONTEND_DIR}/apps/web-ele/dist}"
STAGE=/tmp/kuboard-bundle-vben
TGZ=/tmp/kuboard-bundle-vben.tgz
CHUNK_DIR=/tmp/kb-bundle-parts-vben
# 分块大小：**必须 ≤1m**（实测 3m 分块会被通道截断——本地 3145728 字节到 Pod 只剩
# 1671168 字节，kubectl cp 却返回成功 ⇒ 必须逐块 sha256 对账 + 小块重传）。
CHUNK_SIZE="${CHUNK_SIZE:-1m}"
RETRIES=6
STAMP=$(date +%Y%m%d-%H%M%S)
# PVC 内的解包暂存目录（与 /app 同盘 ⇒ rename 原子）
POD_STAGE="/app/.stage-$STAMP"
MANIFEST=/app/.release-manifest.json
EXPECT_VERSION="${EXPECT_VERSION:-}"
EXPECT_COMMIT="${EXPECT_COMMIT:-}"
EXPECT_BINARY_SHA256="${EXPECT_BINARY_SHA256:-}"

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
  # SKIP_BACKEND=1：只发前端（后端二进制未变时用）。
  # 依据：本机→集群通道实测只有 ~28KB/s（1MB 分块一次 36s），76MB 后端二进制要 ~45min；
  # 后端源码未变时重发纯属浪费 ⇒ 只投前端产物。
  if [ "${SKIP_BACKEND:-0}" != "1" ]; then
    [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN" >&2; exit 1; }
  fi
  [ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端产物 $FE_DIST/index.html" >&2; exit 1; }
  [ -s "$SERVICE_DIR/etc/config.yaml" ] || { echo "!! 缺少 etc/config.yaml" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,etc,certs}
  if [ "${SKIP_BACKEND:-0}" != "1" ]; then
    cp "$BIN" "$STAGE/bin/kubuddy-service"
    chmod +x "$STAGE/bin/kubuddy-service"
  fi
  cp -R "$FE_DIST" "$STAGE/public"
  # ISSUE-144（2026-12-14 已定位）：cp -R 会**忠实复制**构建产物目录里字面存在的 ._* AppleDouble
  # 伴生文件 ⇒ 随包进 PVC 的 /app/public，把 prune_public.sh 卡在「待删里有非内容哈希命名条目」。
  # 与 deploy.sh 同口径：组包前在 stage 里剔干净（源头不外带），解包后那步仍留作兜底。
  _adl=$(find "$STAGE" \( -name '._*' -o -name '.DS_Store' \) | wc -l | tr -d ' ')
  if [ "$_adl" != "0" ]; then
    find "$STAGE" \( -name '._*' -o -name '.DS_Store' \) -delete
    find "$STAGE" -type d -name '__MACOSX' -prune -exec rm -rf {} + 2>/dev/null || true
  fi
  echo "    组包剔除 AppleDouble 伴生文件：$_adl 个"
  cp "$SERVICE_DIR/etc/config.yaml" "$STAGE/etc/config.yaml" || exit 1
  cp /etc/ssl/cert.pem "$STAGE/certs/ca-certificates.crt"
  # ⚠️ 不要加 COPYFILE_DISABLE=1（2026-12-14 实测，方向相反）：带上它 bsdtar 反而把 ._* 当
  # 普通文件打进包；字面 ._* 已被上面剔净，打包后再校验包内 0 条目（fail-closed）。
  tar -czf "$TGZ" -C "$STAGE" .
  if tar tzf "$TGZ" | grep -qE '(^|/)\._|(^|/)\.DS_Store'; then
    echo "!! 包内含 macOS 元数据文件（._*/.DS_Store），拒绝投递" >&2
    exit 1
  fi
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
      # 必须带超时：kubectl cp 在抖动的通道上会**永久挂起**（不报错、也不传数据），
      # 无超时的重试循环等于死锁 ⇒ 每块给 120s 硬上限，超时后进入下一次重试。
      # ⚠ 不能写成 timeout 120 k cp ...：k 是 shell 函数，timeout 只能执行外部程序
      #    ⇒ 每次都秒失败（failed to run command 'k'）。必须显式展开成 bash k.sh。
      if timeout 120 bash "$K" -n "$NS" cp "$f" "kb-seed:/tmp/kbparts/$base" >/dev/null 2>&1; then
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

  echo "==> 解包到 staging + 落地自证（失败不动现网）"
  # 为什么不再「整目录替换」：公开的 index.html 是 no-cache，但已经加载过站点的浏览器
  # 仍持有旧 index.html，它按旧哈希去取懒加载分包（jse/xxx-<hash>.js）。整目录替换会把这些
  # 旧分包一起删掉 ⇒ 客户端动态导入 404（43 环境实测踩过）。换装阶段做「覆盖式铺开」，
  # 旧哈希分包留在原地，两种 index.html 都能取到各自的分包。
  # 代价是 public 会缓慢累积历史分包，需要时按引用图清理（见 prune_public.sh）。
  #
  # ⚠️ bin/etc/certs 只在**包里确实带对应文件**时才换：SKIP_BACKEND=1 时包里的 bin/ 是空目录，
  #    无条件 rm -rf bin 会把现网后端二进制删掉 ⇒ 重启后 not found ⇒ 现网下线（2026-12-11 实测）。
  INNER=$(cat <<EOF
set -e
rm -rf '$POD_STAGE'
mkdir -p '$POD_STAGE'
tar -xzf /tmp/kb-bundle.tgz -C '$POD_STAGE'
[ -f '$POD_STAGE/public/index.html' ] || { echo 'FAIL: 包内缺 public/index.html' >&2; exit 11; }
if [ -f '$POD_STAGE/bin/kubuddy-service' ]; then
  sz=\$(wc -c < '$POD_STAGE/bin/kubuddy-service')
  [ "\$sz" -gt 1000000 ] || { echo "FAIL: 包内后端二进制过小（\$sz 字节）" >&2; exit 12; }
fi
echo STAGE_OK
EOF
)
  k exec kb-seed -- sh -c "$INNER" || { echo "!! 解包/落地自证失败，现网未被改动" >&2; exit 1; }

  STAGED_HTML_SHA=$(k exec kb-seed -- sha256sum "$POD_STAGE/public/index.html" | awk '{print $1}')
  STAGED_BIN_SHA=$(k exec kb-seed -- sha256sum "$POD_STAGE/bin/kubuddy-service" 2>/dev/null | awk '{print $1}' | tr -d '\r' || true)
  echo "    staging index.html sha256 = $STAGED_HTML_SHA"
  [ -n "$STAGED_BIN_SHA" ] && echo "    staging 二进制 sha256   = $STAGED_BIN_SHA"
  if [ -n "$EXPECT_BINARY_SHA256" ] && [ -n "$STAGED_BIN_SHA" ] && [ "$STAGED_BIN_SHA" != "$EXPECT_BINARY_SHA256" ]; then
    echo "!! 包内二进制 sha256 与期望不符（期望 $EXPECT_BINARY_SHA256 / 实得 $STAGED_BIN_SHA）" >&2
    exit 1
  fi

  echo "==> 换装（前端覆盖式铺开 + 后端/配置/证书 rename 原子替换）"
  # 换装逻辑共用 swap-lib.sh（判据统一为「文件存在」，见 swap-lib.sh 顶部）。
  # ⚠️ 不要改回「目录存在就换」：SKIP_BACKEND=1 时包里有**空的** ./bin/ 目录，目录判据会把现网后端二进制整个 rename 走 ⇒ 重启 not found ⇒ 现网下线（2026-12-11 实测）。
  # swap-lib.sh 是本机路径 ⇒ 把函数体注入到 Pod 的 shell 里执行。
  INNER=$(cat <<EOF
set -e
$(cat "$MANIFEST_DIR/swap-lib.sh")
kb_swap_dirs /app '$POD_STAGE' '$STAMP'
if [ -f /app/public/index.html ]; then
  cp /app/public/index.html /app/public/index.html.bak-$STAMP
fi
rm -rf '$POD_STAGE'
echo SWAP_OK
EOF
)
  k exec kb-seed -- sh -c "$INNER" || { echo "!! 换装失败" >&2; exit 1; }

  DELIVERED_AT=$(date -u +%FT%TZ)
MANIFEST_JSON=$(printf '{"version":"%s","commit":"%s","bundleSha256":"%s","frontendIndexSha256":"%s","backendBinarySha256":"%s","deliveredAt":"%s","deliveryScript":"deploy_vben.sh"}' \
  "$EXPECT_VERSION" "$EXPECT_COMMIT" "$LOCAL_SHA" "$STAGED_HTML_SHA" "$STAGED_BIN_SHA" "$DELIVERED_AT")
  k exec kb-seed -- sh -c "printf '%s' '$MANIFEST_JSON' > $MANIFEST" || { echo "!! 写发布清单失败" >&2; exit 1; }
  echo "==> 投递完成（清单已写入 $MANIFEST）"
}

apply() {
  echo "==> [1/6] 起播种 Pod（节点由 PV 亲和决定，不写 nodeSelector）"
  k delete pod kb-seed --ignore-not-found --wait=true
  k apply -f "$MANIFEST_DIR/05-seed.yaml"
  k wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [2/6] 投递应用包"
  push
  echo "==> [3/6] 删播种 Pod + 重启应用"
  k delete pod kb-seed --wait=false
  k rollout restart deploy/kubuddy-service
  k rollout status deploy/kubuddy-service --timeout=300s || { echo "!! rollout 失败：新版本未上线（旧 Pod 可能仍在服务）" >&2; exit 1; }
  echo "==> [4/6] 节点侧自检（/ping + 实际生效指纹比对）"
  local i out ok=0 live_html live_bin
  for i in $(seq 1 15); do
    out=$(k exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
    case "$out" in
      *pong*)
        live_html=$(k exec deploy/kubuddy-service -- sha256sum /app/public/index.html 2>/dev/null | awk '{print $1}' || true)
        if [ "$live_html" != "$STAGED_HTML_SHA" ]; then
          echo "    第 $i 次：/ping 已 pong，但线上 index.html 指纹不符（线上 $live_html / 期望 $STAGED_HTML_SHA）"
          sleep 4; continue
        fi
        if [ -n "$STAGED_BIN_SHA" ]; then
          live_bin=$(k exec deploy/kubuddy-service -- sha256sum /app/bin/kubuddy-service 2>/dev/null | awk '{print $1}' || true)
          if [ "$live_bin" != "$STAGED_BIN_SHA" ]; then
            echo "    第 $i 次：后端二进制指纹不符（线上 $live_bin / 期望 $STAGED_BIN_SHA）"
            sleep 4; continue
          fi
        fi
        echo "    /ping → pong 且指纹一致（第 $i 次探测）"
        ok=1; break ;;
    esac
    sleep 4
  done
  [ "$ok" = "1" ] || { echo "!! 节点侧自检失败（/ping 或指纹不匹配）" >&2; exit 1; }
  echo "==> [5/6] 前端指纹（确认 vben 布局已生效）"
  k exec deploy/kubuddy-service -- sh -c 'ls /app/public | head; grep -o "js/[A-Za-z0-9_-]*\.js" /app/public/index.html | head -3'
  echo "==> [6/6] Pod 状态"
  k get pods,svc -o wide
  echo "完成。访问入口：NodePort http://10.10.10.21:30893（任一 Ready 节点均可）"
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
