#!/usr/bin/env bash
# 换装逻辑（可独立测试）—— deploy_vben.sh / deliver_vben.sh 共用。
#
# 背景（2026-12-12 实测事故）：原换装段判据是「**目录**存在就换」
#   for d in bin etc certs; do if [ -d "$STAGE/$d" ]; then mv ...; fi; done
# 而 SKIP_BACKEND=1 时包里**确实有空的 ./bin/ 目录** ⇒ 空 bin/ 被 rename 过去
#   ⇒ 现网后端二进制被覆盖删除 ⇒ 重启后 `/app/bin/kubuddy-service: not found`
#   ⇒ 现网下线。该脚本第 4 步的落地自检用的却是「**文件**存在」（-f bin/kubuddy-service），
#   两处判据不一致 —— 注释里写着这个坑，第 5 步却没照做。
#
# 本文件把换装逻辑抽成函数：
#   · 判据统一为「**文件**存在」（bin 要有 kubuddy-service 才换）；
#   · 去掉 /app 硬编码（改成入参），才能在临时目录里做行为测试。

# kb_swap_dirs <app_dir> <stage_dir> <stamp>
#   app_dir   现网根目录（形如 /app）
#   stage_dir 解包暂存目录
#   stamp     备份后缀
# 返回：0 成功；非 0 时 stderr 有原因。
kb_swap_dirs() {
  local app="$1"
  local stage="$2"
  local stamp="$3"

  # ① 前端：覆盖式铺开（不整目录替换）—— 旧哈希分包留在原地，
  #    已加载过旧 index.html 的浏览器仍能取到旧分包（避免动态导入 404）。
  if [ -d "$stage/public" ]; then
    mkdir -p "$app/public"
    cp -a "$stage/public/." "$app/public/"
  fi

  # ② 后端/配置/证书：**确有对应文件才换**，rename 原子替换（旧件留备份，可人工回滚）。
  local d
  for d in bin etc certs; do
    [ -d "$stage/$d" ] || continue
    if [ "$d" = 'bin' ] && [ ! -f "$stage/bin/kubuddy-service" ]; then
      echo "    跳过 bin：包内无 kubuddy-service 文件（SKIP_BACKEND 场景），保留现网后端"
      continue
    fi
    if [ -d "$app/$d" ]; then
      mv "$app/$d" "$app/$d.legacy.bak-$stamp"
    fi
    mv "$stage/$d" "$app/$d"
  done

  chmod +x "$app/bin/kubuddy-service" 2>/dev/null || true
  return 0
}
