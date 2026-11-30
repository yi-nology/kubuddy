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

WEB_TGZ=/tmp/kuboard-web.tgz
rm -f "$WEB_TGZ"
tar -czf "$WEB_TGZ" -C "$FRONTEND_DIR/apps/web-ele/dist" .
echo "==> 前端包 $(du -h "$WEB_TGZ" | cut -f1)"
bash "$(dirname "$0")/push_bundle.sh" "$WEB_TGZ" kb-seed /app/public
