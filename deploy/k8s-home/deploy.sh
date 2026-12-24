#!/usr/bin/env bash
# 把 KuBuddy（kubuddy-service 后端 + kubuddy-frontend 控制台）部署到 home-k8s 集群（10.10.10.20）。
#
# 交付通道说明：本地镜像仓库 10.10.10.253:50080 需要认证、节点 SSH 不通 ⇒ 不用镜像，
# 改为「静态二进制 + 前端 dist 打包成 tgz → kubectl cp 进 PVC → alpine 容器里执行」。
#
# 用法：
#   bash deploy.sh bundle     # 组包（bin/public/etc/certs → /tmp/kuboard-bundle.tgz）
#   bash deploy.sh apply      # 部署 + 播种文件 + 等待就绪 + 自检
#   bash deploy.sh status     # 查看状态
set -euo pipefail

CTX="${CTX:-prod-home}"
NS=kuboard
TARGET_SVC=kuboard        # 本清单里的 Service 名（端口守卫用）
MANIFEST_DIR_OR_SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# 不再钉 nodeSelector：调度位置由 local-path PV 的 nodeAffinity 决定
# （钉死 hostname 会与 PV 亲和冲突 ⇒ Pod 永远 Pending，见 docs/incident-rpi5-022-pvc-2026-12-14.md）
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
# 部署期口令注入（公开仓不落真口令）：清单里是占位符，真值从本机取。
# shellcheck source=../secret-render.sh
. "$(cd "$(dirname "$0")/.." && pwd)/secret-render.sh"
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
FE_DIST="${KUBUDDY_FRONTEND_DIST:-${FRONTEND_DIR}/apps/web-ele/dist}"
STAGE=/tmp/kuboard-bundle
TGZ=/tmp/kuboard-bundle.tgz
# rpi5-022（10.10.10.22）已于 2026-12-14 整机失联 ⇒ 入口改用存活节点；NodePort 在任一 Ready 节点上都可达
URL="http://10.10.10.21:${NODEPORT}"

k() { kubectl --context "$CTX" "$@"; }

bundle() {
  echo "==> 组包"
  [ -x "$BIN" ] || { echo "!! 缺少后端二进制 $BIN（先跑 GOOS=linux GOARCH=arm64 go build -tags timetzdata）" >&2; exit 1; }
  [ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端 dist/index.html" >&2; exit 1; }
  [ -s "$SERVICE_DIR/etc/config.yaml" ] || { echo "!! 缺少 etc/config.yaml" >&2; exit 1; }
  rm -rf "$STAGE"; mkdir -p "$STAGE"/{bin,etc,certs}
  cp "$BIN" "$STAGE/bin/kubuddy-service"
  cp -R "$FE_DIST" "$STAGE/public"
  # ISSUE-144（2026-12-14 定位）：伴生文件进包的路径是**字面文件被 cp -R 复制**
  # ——构建产物目录里一旦存在 ._* （macOS 把目录复制到不支持 xattr 的卷时逐个生成，
  # 故伴生数与文件数接近 1:1），cp -R 会原样搬进 stage；而 bsdtar 默认把 ._* 当
  # AppleDouble 元数据**跳过**，所以只有「显式加 COPYFILE_DISABLE=1」时才会真打进包
  #（实测：不带 flag 包内 0 条，带上则出现 ./public/._b.css）。
  # 历史事故：2026-12-14 两轮发版各带进 4172 / 592 个，把 prune_public.sh 卡在
  # 「待删里有非内容哈希命名条目」。仓内产物本机复测为 0 个 ⇒ 属**环境侧产物目录**
  # 的偶发污染，不是打包脚本自己生成的。
  # ⇒ 处置：组包前在 stage 里剔干净（源头不外带），解包后那步仍留作兜底；
  #   并且**不要**加 COPYFILE_DISABLE=1（见下方 tar 前的说明）。
  _adl=$(find "$STAGE" -name '._*' | wc -l | tr -d ' ')
  if [ "$_adl" != "0" ]; then
    find "$STAGE" -name '._*' -delete
    find "$STAGE" -type d -name '__MACOSX' -prune -exec rm -rf {} + 2>/dev/null || true
  fi
  echo "    组包剔除 AppleDouble 伴生文件：$_adl 个"
  cp "$SERVICE_DIR/etc/config.yaml" "$STAGE/etc/config.yaml" || exit 1
  cp /etc/ssl/cert.pem "$STAGE/certs/ca-certificates.crt"
  chmod +x "$STAGE/bin/kubuddy-service"
  # ⚠️ 不要加 COPYFILE_DISABLE=1（2026-12-14 实测，方向相反）：
  #   · 不带它时 bsdtar 把 ._* 当 AppleDouble 元数据 ⇒ **自动跳过**，包内 0 条；
  #   · 带它时 bsdtar 把 ._* 当**普通文件** ⇒ 照打进去（实测包内出现 ./public/._b.css）。
  # 伴生条目进包的真正路径是字面文件被 cp -R 复制进 stage（见下方剔除逻辑），
  # 加 flag 只会让剔除失效。
  tar -czf "$TGZ" -C "$STAGE" .
  echo "    $(du -h "$TGZ" | cut -f1)  $TGZ"
  shasum -a 256 "$TGZ"
}

copy_bundle() {
  # 投递 24MB 应用包：先试整包并校验 sha，失败退到「2MB 分块 + 逐块远端 sha 校验 + 重试」。
  # 两套环境的链路都会抽风（kubectl cp 传一半断、TLS handshake timeout）；分块可判重续传，
  # 断链只是等下一次窗口。与 deploy/k3s43/deploy.sh 同一份实现。
  local want got part base pw ok i tmpd
  want=$(shasum -a 256 "$TGZ" | awk '{print $1}')
  if k -n "$NS" cp "$TGZ" kb-seed:/tmp/kuboard-bundle.tgz >/dev/null 2>&1; then
    got=$(k -n "$NS" exec kb-seed -- sha256sum /tmp/kuboard-bundle.tgz 2>/dev/null | awk '{print $1}')
    if [ "$got" = "$want" ]; then echo "    整包投递成功（sha 一致）"; return 0; fi
    echo "    整包 cp 后 sha 不符，转分块投递"
  else
    echo "    kubectl cp 失败（链路抖动），转分块投递"
  fi
  tmpd=$(mktemp -d)
  split -b 2m -a 3 "$TGZ" "$tmpd/p"
  for part in "$tmpd"/p*; do
    base=$(basename "$part"); pw=$(shasum -a 256 "$part" | awk '{print $1}'); ok=0
    for i in $(seq 1 "${KUBUDDY_DELIVER_RETRIES:-40}"); do
      got=$(k -n "$NS" exec kb-seed -- sha256sum "/tmp/$base" 2>/dev/null | awk '{print $1}')
      [ "$got" = "$pw" ] && { ok=1; break; }
      if k -n "$NS" cp "$part" "kb-seed:/tmp/$base" >/dev/null 2>&1; then
        got=$(k -n "$NS" exec kb-seed -- sha256sum "/tmp/$base" 2>/dev/null | awk '{print $1}')
        [ "$got" = "$pw" ] && { ok=1; break; }
      fi
      sleep 5
    done
    rm -f "$part"
    if [ "$ok" != 1 ]; then
      rm -rf "$tmpd"
      echo "!! 分块 $base 投递失败（重试 ${KUBUDDY_DELIVER_RETRIES:-40} 次）" >&2
      return 1
    fi
    echo "    $base ok"
  done
  rm -rf "$tmpd"
  got=$(k -n "$NS" exec kb-seed -- sh -c 'cd /tmp && cat p??? > kuboard-bundle.tgz && sha256sum kuboard-bundle.tgz' 2>/dev/null | awk '{print $1}')
  if [ "$got" != "$want" ]; then echo "!! 分块拼回后 sha 不一致（$got != $want）" >&2; return 1; fi
  echo "    分块投递完成，拼回 sha 一致"
}
preflight_legacy_deploy() {
  # 改名守卫（2026-12-06）：Deployment 名换过两轮 kuboard-go → kubuddy → kubuddy-service，
  # 新旧名字**共用同一个 RWO PVC（kuboard-app-v3）与容器端口 9090（NodePort 30893）** ⇒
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
      echo "   它与本清单的 kubuddy-service 共用 RWO PVC kuboard-app-v3 与 NodePort 30893，"
      echo "   直接下发会让新 Pod 起不来（或两者互相抢挂载）。请先删旧、确认 Pod 消失，再重跑："
      echo "       kubectl --context ${CTX} -n ${NS} delete deploy <上面列出的旧名>"
      echo "   卷上的旧二进制 /app/bin/kuboard-go 保留，可回滚。"
    } >&2
    exit 3
  fi
}

preflight_nodeports() {
  # 端口守卫（2026-12-06 补）：清单要的 NodePort 若已被**别的** Service 占着，
  # apply 会在建 Service 那一步中途失败 —— 而 Deployment 已经建好了，留下半截状态。
  # 改名时正是这种形态：旧 Service 名字变了（kubuddy / kuboard-go），端口没变（30893/30894），
  # 只查旧 Deployment 名的守卫放过去了。这里按**端口归属**判，不按名字猜。
  local want ref rest p bad=""
  want=$(grep -oE 'nodePort: *[0-9]+' "${MANIFEST_DIR_OR_SCRIPT_DIR}/10-kuboard.yaml" 2>/dev/null | awk '{print $2}' | tr '\n' ' ')
  [ -n "${want// /}" ] || return 0
  while read -r ref rest; do
    [ -n "$ref" ] || continue
    [ "$ref" = "${NS}/${TARGET_SVC}" ] && continue
    for p in $rest; do
      case " $want " in
        *" $p "*) bad="${bad} $ref:$p" ;;
      esac
    done
  done <<EOF_NODEPORTS
$(k get svc -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{range .spec.ports[*]}{.nodePort}{" "}{end}{"\n"}{end}' 2>/dev/null)
EOF_NODEPORTS
  if [ -n "$bad" ]; then
    {
      echo "!! 以下 Service 已占用本清单要的 NodePort："
      printf '%s\n' $bad | sed 's/^/     /' | sort -u
      echo "   清单要的是 ${NS}/${TARGET_SVC}（端口:${want}）。改名后 Service 名变了但端口沿用，"
      echo "   旧 Service 不删就抢不到端口，且 Deployment 已被建出半截。请先删旧 Service 与旧 Deployment："
      printf '%s\n' $bad | sed 's/:.*//' | sort -u | while read -r legacy_ref; do
        echo "       kubectl --context ${CTX} -n ${legacy_ref%%/*} delete svc ${legacy_ref##*/}"
      done
    } >&2
    exit 3
  fi
}

apply() {
  preflight_legacy_deploy
  preflight_nodeports
  echo "==> [1/6] 建命名空间 + MySQL"
  # 口令占位符 → 本机真值：缺口令就直接中止，别把占位符发下去（应用会 1045）。
  kb_load_secrets
  KB_RENDER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kb-render.XXXXXX")"
  trap 'rm -rf "$KB_RENDER_DIR"' EXIT
  kb_render_dir "$MANIFEST_DIR" "$KB_RENDER_DIR"
  k apply --validate=false -f "$KB_RENDER_DIR/00-mysql.yaml"
  k -n "$NS" rollout status deploy/mysql --timeout=300s
  echo "==> [2/6] 建应用 PVC / 播种 Pod / Deployment"
  k apply --validate=false -f "$KB_RENDER_DIR/10-kuboard.yaml"
  k apply --validate=false -f "$MANIFEST_DIR/05-seed.yaml"
  k -n "$NS" wait --for=condition=Ready pod/kb-seed --timeout=180s
  echo "==> [3/6] 投递应用包到 PVC"
  copy_bundle
  # 落地自证（2026-12-12 收紧）：解包失败必须立刻停。
  # 旧实现只 ls 一下就往下走 ⇒ 半截产物会被「自检通过 + 报告完成」掩盖。
  k -n "$NS" exec kb-seed -- sh -c 'cd /app && tar -xzf /tmp/kuboard-bundle.tgz && test -f /app/public/index.html && test -s /app/bin/kubuddy-service && test -s /app/etc/config.yaml && find /app/public -type f -name "._*" -delete && echo LANDED_OK'
  # 指纹：解包后与重启后各取一次，用来证明「跑着的确实是刚投的那份」
  LANDED_HTML_SHA=$(k -n "$NS" exec kb-seed -- sha256sum /app/public/index.html | awk '{print $1}')
  LANDED_BIN_SHA=$(k -n "$NS" exec kb-seed -- sha256sum /app/bin/kubuddy-service | awk '{print $1}')
  echo "    落地 index.html sha256 = $LANDED_HTML_SHA"
  echo "    落地二进制 sha256      = $LANDED_BIN_SHA"
  k -n "$NS" delete pod kb-seed --wait=false
  echo "==> [4/6] 重启应用并等就绪"
  # 重发时清单可能未变化，必须让新进程读取本次投递的二进制及配置。
  # ⚠️ 必须显式 rollout restart：只换文件不重启 = 静默空操作（进程仍持旧 inode）。
  k -n "$NS" rollout restart deploy/kubuddy-service
  k -n "$NS" rollout status deploy/kubuddy-service --timeout=300s || { echo "!! rollout 失败：新版本未上线（旧 Pod 可能仍在服务）" >&2; exit 1; }
  echo "==> [5/6] 节点侧自检（/ping 免鉴权；比对实际生效的文件指纹）"
  # 验收判据：**比对实际生效的文件指纹**，不能只看 /ping（旧 Pod 也会 pong）。
  local i out ok=0 live_html live_bin
  for i in $(seq 1 15); do
    out=$(k -n "$NS" exec deploy/kubuddy-service -- sh -c 'wget -qO- http://127.0.0.1:9090/ping 2>/dev/null' 2>/dev/null || true)
    case "$out" in
      *pong*)
        live_html=$(k -n "$NS" exec deploy/kubuddy-service -- sha256sum /app/public/index.html 2>/dev/null | awk '{print $1}' || true)
        if [ "$live_html" != "$LANDED_HTML_SHA" ]; then
          echo "    第 $i 次：/ping 已 pong，但线上 index.html 指纹不符（线上 $live_html / 落地 $LANDED_HTML_SHA）"
          sleep 4; continue
        fi
        live_bin=$(k -n "$NS" exec deploy/kubuddy-service -- sha256sum /app/bin/kubuddy-service 2>/dev/null | awk '{print $1}' || true)
        if [ "$live_bin" != "$LANDED_BIN_SHA" ]; then
          echo "    第 $i 次：后端二进制指纹不符（线上 $live_bin / 落地 $LANDED_BIN_SHA）"
          sleep 4; continue
        fi
        echo "    /ping → pong 且指纹一致（前端 $live_html / 后端 $live_bin，第 $i 次探测）"
        ok=1; break ;;
    esac
    sleep 4
  done
  [ "$ok" = "1" ] || { echo "!! 节点侧自检失败（/ping 或指纹不匹配）" >&2; exit 1; }
  echo "==> [6/6] 本机可达性"
  curl -s -o /dev/null -w "    ${URL}/ping → %{http_code}\n" "${URL}/ping"
  curl -s -o /dev/null -w "    ${URL}/ (首页) → %{http_code}\n" "${URL}/"
  echo "完成：$URL"
}

status() {
  k -n "$NS" get pods,svc,deploy,pvc 2>&1
  k -n "$NS" logs deploy/kubuddy-service --tail=30 2>&1
}

case "${1:-apply}" in
  bundle) bundle ;;
  # KUBUDDY_SKIP_BUNDLE=1：复用已有的 $TGZ 直接下发。重试链路时要这个 ——
  #   每次重打 tar 的 mtime 变，sha 就变，分块投递的「已传即跳过」判定会全部失配，
  #   续传退化成每次从头传 12 块。
  apply) [ "${KUBUDDY_SKIP_BUNDLE:-0}" = "1" ] || bundle; apply ;;
  status) status ;;
  *) echo "用法: $0 {bundle|apply|status}" >&2; exit 2 ;;
esac
