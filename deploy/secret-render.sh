#!/usr/bin/env bash
# 部署期口令注入 —— 清单里的口令一律是占位符，真值只留在本机。
#
# 背景：2026-12-12 起本仓转为公开仓，MySQL 口令不能留在仓库里
#       （86e2130 把 00-mysql.yaml / 10-kuboard.yaml 里的真口令换成占位符）。
#       但「换成占位符」不等于「部署链路还能跑」：占位符原样下发时，应用拿
#       "<SET-AT-DEPLOY-TIME>" 当口令去连库 ⇒ MySQL 1045 access denied，
#       而部署脚本的 rollout 仍然是绿的，故障现场与报错完全不搭（2026-12-12 实测）。
#       同理 2026-12-22 起 Nacos 鉴权口令（NACOS_PASSWORD）也走占位符。
#
# 取值顺序（先环境变量，后本机文件）：
#   KB_MYSQL_ROOT_PASSWORD / KB_MYSQL_APP_PASSWORD
#   ~/.kb-local/mysql.env（KB_MYSQL_ROOT_PASSWORD=... / KB_MYSQL_APP_PASSWORD=...）
#   KB_NACOS_PASSWORD
#   ~/.kb-local/nacos.env（KB_NACOS_PASSWORD=...，取自 fuxi-secrets 的 NACOS_PASSWORD）
#
# 取不到、或取到的仍是占位符 ⇒ 直接中止，绝不把占位符原样下发。
# NACOS 口令只在被渲染清单确实含 __KB_NACOS_PASSWORD__ 占位符时才强制要求
# （k3s43 等不接 Nacos 的清单保持原流程，不因缺该变量而中止）。

KB_SECRET_FILE="${KB_SECRET_FILE:-$HOME/.kb-local/mysql.env}"
KB_NACOS_SECRET_FILE="${KB_NACOS_SECRET_FILE:-$HOME/.kb-local/nacos.env}"

kb_load_secrets() {
  if [ -z "${KB_MYSQL_ROOT_PASSWORD:-}" ] && [ -f "$KB_SECRET_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$KB_SECRET_FILE"
    set +a
  fi
  if [ -z "${KB_NACOS_PASSWORD:-}" ] && [ -f "$KB_NACOS_SECRET_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$KB_NACOS_SECRET_FILE"
    set +a
  fi

  local missing=""
  [ -n "${KB_MYSQL_ROOT_PASSWORD:-}" ] || missing="$missing KB_MYSQL_ROOT_PASSWORD"
  [ -n "${KB_MYSQL_APP_PASSWORD:-}" ] || missing="$missing KB_MYSQL_APP_PASSWORD"
  if [ -n "$missing" ]; then
    {
      echo "!! 缺少部署期口令：$missing"
      echo "   取值来源：环境变量，或本机文件 $KB_SECRET_FILE"
      echo "   （公开仓不落真口令；占位符原样下发会让应用 1045 连不上库）"
    } >&2
    exit 1
  fi

  case "${KB_MYSQL_ROOT_PASSWORD}${KB_MYSQL_APP_PASSWORD}" in
    *SET-AT-DEPLOY-TIME*|*__KB_MYSQL_*)
      echo "!! 口令取值仍是占位符，拒绝下发" >&2
      exit 1
      ;;
  esac
  case "${KB_NACOS_PASSWORD:-}" in
    *SET-AT-DEPLOY-TIME*|*__KB_NACOS_*)
      echo "!! NACOS_PASSWORD 取值仍是占位符，拒绝下发" >&2
      exit 1
      ;;
  esac
}

# sed 替换值里的 \ / & 会改变语义 ⇒ 先转义（分隔符用 |）
kb_sed_escape() {
  printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'
}

# kb_render_manifest <src> <dst>
kb_render_manifest() {
  local esc_root esc_app
  esc_root=$(kb_sed_escape "$KB_MYSQL_ROOT_PASSWORD")
  esc_app=$(kb_sed_escape "$KB_MYSQL_APP_PASSWORD")
  if grep -q '__KB_NACOS_PASSWORD__' "$1"; then
    if [ -z "${KB_NACOS_PASSWORD:-}" ]; then
      {
        echo "!! 清单 $1 需要 NACOS_PASSWORD，但未提供 KB_NACOS_PASSWORD"
        echo "   取值来源：环境变量，或本机文件 $KB_NACOS_SECRET_FILE"
        echo "   （公开仓不落真口令；Nacos 开鉴权后缺失会导致注册/拉配置失败）"
      } >&2
      exit 1
    fi
    case "$KB_NACOS_PASSWORD" in
      *SET-AT-DEPLOY-TIME*|*__KB_NACOS_*)
        echo "!! NACOS_PASSWORD 取值仍是占位符，拒绝下发" >&2
        exit 1
        ;;
    esac
    local esc_nacos
    esc_nacos=$(kb_sed_escape "$KB_NACOS_PASSWORD")
    sed -e "s|__KB_MYSQL_ROOT_PASSWORD__|${esc_root}|g" \
        -e "s|__KB_MYSQL_APP_PASSWORD__|${esc_app}|g" \
        -e "s|__KB_NACOS_PASSWORD__|${esc_nacos}|g" "$1" > "$2"
  else
    sed -e "s|__KB_MYSQL_ROOT_PASSWORD__|${esc_root}|g" \
        -e "s|__KB_MYSQL_APP_PASSWORD__|${esc_app}|g" "$1" > "$2"
  fi
  if grep -qE '__KB_MYSQL_(ROOT_)?PASSWORD__|__KB_NACOS_PASSWORD__|SET-AT-DEPLOY-TIME' "$2"; then
    echo "!! 渲染后仍有未替换的占位符：$2" >&2
    exit 1
  fi
}

# kb_render_dir <manifest_dir> <out_dir> —— 渲染含口令的清单
kb_render_dir() {
  local src_dir="$1" out_dir="$2" f
  mkdir -p "$out_dir"
  for f in 00-mysql.yaml 10-kuboard.yaml 30-orig.yaml; do
    # 注意：这里必须用 if 而不是 [ -f ] && ... ——
    # 后者在文件不存在时返回 1，会被调用方的 set -e 当成失败直接静默退出。
    if [ -f "$src_dir/$f" ]; then
      kb_render_manifest "$src_dir/$f" "$out_dir/$f"
    fi
  done
}
