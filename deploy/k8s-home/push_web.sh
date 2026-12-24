#!/usr/bin/env bash
# 只推前端 dist（后端二进制不变时用，比整包快得多）。
#
# 用法：bash push_web.sh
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

FRONTEND_DIR="${KUBUDDY_FRONTEND_DIR:-$(resolve_repo_dir kubuddy-frontend kuboard-web-vben)}"
FE_DIST="${KUBUDDY_FRONTEND_DIST:-${FRONTEND_DIR}/apps/web-ele/dist}"

WEB_TGZ=/tmp/kuboard-web.tgz
WEB_STAGE=/tmp/kuboard-web-stage

[ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端产物 $FE_DIST/index.html" >&2; exit 1; }

# ISSUE-144（2026-12-14 定位）：构建产物目录偶发混入 macOS AppleDouble 伴生文件（._*），
# cp -R 会忠实复制 ⇒ 随包灌进现网 /app/public ⇒ prune_public.sh 卡在「待删里有非
# 内容哈希命名条目」。与 deploy.sh / deploy_vben.sh 同口径：组包前先剔净，打包后再
# 校验包内 0 条目（fail-closed）。
rm -rf "$WEB_STAGE" "$WEB_TGZ"; mkdir -p "$WEB_STAGE"
cp -R "$FE_DIST/." "$WEB_STAGE/"
_adl=$(find "$WEB_STAGE" \( -name '._*' -o -name '.DS_Store' \) | wc -l | tr -d ' ')
if [ "$_adl" != "0" ]; then
  find "$WEB_STAGE" \( -name '._*' -o -name '.DS_Store' \) -delete
  find "$WEB_STAGE" -type d -name '__MACOSX' -prune -exec rm -rf {} + 2>/dev/null || true
fi
echo "==> 组包剔除 AppleDouble 伴生文件：$_adl 个"

tar -czf "$WEB_TGZ" -C "$WEB_STAGE" .
rm -rf "$WEB_STAGE"
if tar tzf "$WEB_TGZ" | grep -qE '(^|/)\._|(^|/)\.DS_Store'; then
  echo "!! 包内含 macOS 元数据文件（._*/.DS_Store），拒绝投递" >&2
  exit 1
fi
echo "==> 前端包 $(du -h "$WEB_TGZ" | cut -f1)"
bash "$(dirname "$0")/push_bundle.sh" "$WEB_TGZ" kb-seed /app/public
