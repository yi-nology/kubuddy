#!/usr/bin/env bash
# 经「跳板机 HTTP 直投」把最新版本落到 home-k8s 集群的 PVC（绕开 apiserver 流式传输）。
#
# 为什么不用 kubectl cp：实测 3MB 分块在抖动的通道上会挂死（无超时 ⇒ 永久挂起）；
# 而「Pod 从跳板机 wget」是集群内出网下载，一次到位（实测 23MB 数秒完成）。
#
# 前置（两条都要满足，缺一即第 2 步失败）：
#   1. 跳板机已放好 /tmp/kuboard-bundle-vben.tgz 并起了 HTTP 服务（:8899）；
#   2. **集群侧能连到跳板**：2026-12-14 实测节点 rpi5-023 到 10.10.30.1 的 22/80/443/8899
#      全部不通（路由存在但被丢弃），而同集群 NodePort / apiserver / 公网均通 ⇒
#      网络恢复前本脚本第 2 步必然失败。此时请改用 `deploy_vben.sh`（kubectl cp 分块投递，
#      已实测可用），不要在这里反复重试。
#
# ⚠️ 本脚本是「会改现网」的脚本，三条硬纪律（2026-12-12 审计后收紧）：
#   1. **任何一步失败立即退出**（set -euo pipefail + 每步显式判返回码）。
#      旧实现把 tar 的返回码丢掉 ⇒ 半截产物被当成成功并把线上 Pod 重启起来。
#   2. **先解到 staging、自证落地完整，再换装**；换装失败不影响现网正在服务的旧文件。
#   3. **验收必须比对「实际生效的指纹」**，不能只看 /ping 有没有响应
#      （旧 Pod 也会 pong ⇒ 探到旧进程也算成功）。
set -euo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
K="${K:-$SELF_DIR/k.sh}"
NS=kuboard
BRIDGE="${BRIDGE:-10.10.30.1}"
PORT="${PORT:-8899}"
FILE=kuboard-bundle-vben.tgz
EXPECT="${EXPECT:?必须给出期望 sha256}"
STAMP=$(date +%Y%m%d-%H%M%S)
STAGE="/app/.stage-$STAMP"
MANIFEST=/app/.release-manifest.json
# 期望值（可选，但一旦给出就是硬判据）
EXPECT_VERSION="${EXPECT_VERSION:-}"
EXPECT_COMMIT="${EXPECT_COMMIT:-}"
EXPECT_BINARY_SHA256="${EXPECT_BINARY_SHA256:-}"
# 旧版残留保留份数：只盘点、只提示，**不自动删**（删现网制品需人工确认）
KEEP_LEGACY="${KEEP_LEGACY:-2}"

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

cleanup() {
  # 无论成败都别把包和解包暂存留在 PVC 里（暂存目录在 /app 下，会被静态伺服看到）
  k exec kb-seed -- sh -c "rm -rf /tmp/$FILE $STAGE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() { echo "!! $*" >&2; exit 1; }

check_start_command
echo "==> [1/6] 播种 Pod 自检（不存在则创建）"
if ! k get pod kb-seed >/dev/null 2>&1; then
  echo "    kb-seed 不存在 → apply 05-seed.yaml"
  k apply -f "$SELF_DIR/05-seed.yaml"
  k wait --for=condition=Ready pod/kb-seed --timeout=180s
fi
k get pod kb-seed -o wide

echo "==> [2/6] Pod 下载应用包"
k exec kb-seed -- sh -c "wget -q -T 60 -O /tmp/$FILE http://$BRIDGE:$PORT/$FILE" \
  || fail "下载失败（跳板机 $BRIDGE:$PORT 上没有 $FILE？）"

echo "==> [3/6] 校验 sha256"
GOT=$(k exec kb-seed -- sha256sum "/tmp/$FILE" | awk '{print $1}')
echo "    远端 sha256 = $GOT"
[ "$GOT" = "$EXPECT" ] || fail "sha256 不一致（期望 $EXPECT）"

echo "==> [4/6] 解包到 staging + 落地自证"
# ⚠️ 只在**包里确实带后端二进制文件**时才动 bin/etc/certs。
#    2026-12-11 实测踩坑：SKIP_BACKEND=1（包里只有前端、bin/ 是空目录）时无条件
#    rm -rf bin ⇒ 把 PVC 里的后端二进制删了 ⇒ 应用重启后 not found ⇒ 现网下线。
#    旧实现用 grep -q '(^|/)bin/' 判断——POSIX BRE 里 | 是字面量 ⇒ 判据**永不命中**
#    （死代码，侥幸没出事）；一旦有人"顺手改成 -E"，因为包里**确实有空的 ./bin/ 目录**，
#    又会复现同一次下线事故。正确判据是「包内存在 ./bin/kubuddy-service **文件**」。
INNER=$(cat <<EOF
set -e
rm -rf '$STAGE'
mkdir -p '$STAGE'
tar -xzf /tmp/$FILE -C '$STAGE'
[ -f '$STAGE/public/index.html' ] || { echo 'FAIL: 包内缺 public/index.html' >&2; exit 11; }
if [ -f '$STAGE/bin/kubuddy-service' ]; then
  sz=\$(wc -c < '$STAGE/bin/kubuddy-service')
  [ "\$sz" -gt 1000000 ] || { echo "FAIL: 包内后端二进制过小（\$sz 字节）" >&2; exit 12; }
fi
echo STAGE_OK
EOF
)
k exec kb-seed -- sh -c "$INNER" || fail "解包或落地自证失败（现网未被改动）"

STAGED_HTML_SHA=$(k exec kb-seed -- sha256sum "$STAGE/public/index.html" | awk '{print $1}')
STAGED_BIN_SHA=$(k exec kb-seed -- sha256sum "$STAGE/bin/kubuddy-service" 2>/dev/null | awk '{print $1}' | tr -d '\r' || true)
echo "    staging index.html sha256 = $STAGED_HTML_SHA"
[ -n "$STAGED_BIN_SHA" ] && echo "    staging 二进制 sha256   = $STAGED_BIN_SHA"
if [ -n "$EXPECT_BINARY_SHA256" ] && [ -n "$STAGED_BIN_SHA" ] && [ "$STAGED_BIN_SHA" != "$EXPECT_BINARY_SHA256" ]; then
  fail "包内二进制 sha256 与期望不符（期望 $EXPECT_BINARY_SHA256 / 实得 $STAGED_BIN_SHA）"
fi

echo "==> [5/6] 换装（前端覆盖式铺开 + 后端/配置/证书 rename 原子替换）"
  # 换装逻辑共用 swap-lib.sh（判据统一为「文件存在」，见 swap-lib.sh 顶部）。
  # ⚠️ 不要改回「目录存在就换」：SKIP_BACKEND=1 时包里有**空的** ./bin/ 目录，目录判据会把现网后端二进制整个 rename 走 ⇒ 重启 not found ⇒ 现网下线（2026-12-11 实测）。
  # swap-lib.sh 是本机路径 ⇒ 把函数体注入到 Pod 的 shell 里执行。
  INNER=$(cat <<EOF
set -e
$(cat "$SELF_DIR/swap-lib.sh")
kb_swap_dirs /app '$STAGE' '$STAMP'
if [ -f /app/public/index.html ]; then
  cp /app/public/index.html /app/public/index.html.bak-$STAMP
fi
rm -rf '$STAGE'
echo SWAP_OK
EOF
)
k exec kb-seed -- sh -c "$INNER" || fail "换装失败"

echo "==> [6/6] 写发布清单 + 重启 + 验收"
DELIVERED_AT=$(date -u +%FT%TZ)
MANIFEST_JSON=$(printf '{"version":"%s","commit":"%s","bundleSha256":"%s","frontendIndexSha256":"%s","backendBinarySha256":"%s","deliveredAt":"%s","deliveryScript":"deliver_vben.sh"}' \
  "$EXPECT_VERSION" "$EXPECT_COMMIT" "$EXPECT" "$STAGED_HTML_SHA" "$STAGED_BIN_SHA" "$DELIVERED_AT")
k exec kb-seed -- sh -c "printf '%s' '$MANIFEST_JSON' > $MANIFEST" || fail "写发布清单失败"

k delete pod kb-seed --wait=false
k rollout restart deploy/kubuddy-service
k rollout status deploy/kubuddy-service --timeout=300s || fail "rollout 失败（新版本未上线；旧 Pod 可能仍在服务）"

echo "==> 节点侧自检（/ping + 实际生效指纹比对）"
ok=0
for i in $(seq 1 20); do
  out=$(k exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
  case "$out" in
    *pong*)
      # 只 pong 不算成功：必须比对「跑着的进程背后的文件」与「刚投下去的内容」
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
[ "$ok" = "1" ] || fail "节点侧自检失败（/ping 或指纹不匹配）"

echo "==> 外部自检（经隧道 NodePort）"
ext_ok=0
for i in $(seq 1 15); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 6 http://127.0.0.1:30893/ping || true)
  if [ "$code" = "200" ]; then echo "    30893/ping → 200（第 $i 次探测）"; ext_ok=1; break; fi
  sleep 4
done
if [ "$ext_ok" != "1" ]; then
  if [ "${SKIP_EXTERNAL_CHECK:-0}" = "1" ]; then
    echo "!! 外部自检未通过（隧道未起或 30893 不可达），已按 SKIP_EXTERNAL_CHECK=1 跳过" >&2
  else
    fail "外部自检未通过（隧道未起或 30893 不可达）——交付未闭环；确知原因可加 SKIP_EXTERNAL_CHECK=1 重跑"
  fi
fi

echo "==> Pod 状态"
k get pods,svc -o wide

echo "==> 残留盘点（只报告，不删除）"
k exec kb-seed -- sh -c 'ls -d /app/public.legacy.bak-* /app/*.legacy.bak-* 2>/dev/null | wc -l' 2>/dev/null \
  | awk -v keep="$KEEP_LEGACY" '{print "    现网 legacy 备份目录数 = " $1 "（建议保留最近 " keep " 份）"}' || true
k exec kb-seed -- sh -c 'du -sh /app 2>/dev/null' 2>/dev/null | sed 's/^/    /' || true
echo "    需要清理时：kubectl --context prod-home -n kuboard exec deploy/kubuddy-service -- sh -c 'ls -d /app/public.legacy.bak-*'"

echo "DEPLOY_VBEN_OK $(date '+%H:%M:%S')"
