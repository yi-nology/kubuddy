#!/usr/bin/env bash
# 按 index.html 引用图清理 /app/public 里「已不再被引用」的历史分包。
#
# 为什么需要它：前端换装走「覆盖式只增不删」（见 deploy_vben.sh 换装处的注释）——
# 保留旧哈希分包是为了让已加载站点的浏览器动态导入不 404。代价是每发一版会多出
# 约 200 个上一代分包，需要按引用关系清理，而不是按时间盲删。
#
# 判定方式（不做猜测）：
#   1. 线上 index.html 的 sha256 必须与本地 dist/index.html 一致 —— 否则本地引用图
#      代表不了线上，直接中止；
#   2. 从 index.html 出发走引用图（本地 dist 上跑，等价），得到「可达集合」；
#   3. 远端 − 可达集合 = 待删；待删项必须**全部**是内容哈希命名，出现别的就中止；
#   4. 可达集合里每个文件，远端 sha256 必须与本地 dist 一致，否则中止；
#   5. apply 前先在 Pod 的 /tmp 打 tar 备份，删完复核文件数与 index.html 指纹。
#
# 用法：
#   bash prune_public.sh          # 只出清单（默认 dry-run）
#   bash prune_public.sh --apply  # 出清单 + 备份 + 删除 + 复核
set -uo pipefail

WORKSPACE="${KUBUDDY_WORKSPACE:-$(cd "$(dirname "$0")/../../.." && pwd)}"

resolve_repo_dir() {           # resolve_repo_dir <规范名> [别名...]
  local canonical="$1"; shift
  if [ -d "${WORKSPACE}/${canonical}" ]; then echo "${WORKSPACE}/${canonical}"; return; fi
  local alias_name
  for alias_name in "$@"; do
    if [ -d "${WORKSPACE}/${alias_name}" ]; then echo "${WORKSPACE}/${alias_name}"; return; fi
  done
  echo "${WORKSPACE}/${canonical}"
}

FRONTEND_DIR="${KUBUDDY_FRONTEND_DIR:-$(resolve_repo_dir kubuddy-frontend kuboard-web-vben)}"
FE_DIST="${KUBUDDY_FRONTEND_DIST:-$FRONTEND_DIR/apps/web-ele/dist}"
CTX="${CTX:-prod-home}"
NS=kuboard
APP_DIR=/app/public
MODE="${1:-dry-run}"

k() { kubectl --context "$CTX" -n "$NS" "$@"; }

[ -f "$FE_DIST/index.html" ] || { echo "!! 缺少前端产物 $FE_DIST/index.html" >&2; exit 1; }
command -v node >/dev/null || { echo "!! 需要 node 跑引用图遍历" >&2; exit 1; }

echo "==> [1/5] 取线上 Pod 与 index.html 指纹"
POD=$(k get pods -l app=kubuddy-service -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
[ -n "${POD:-}" ] || { echo "!! 找不到 app=kubuddy-service 的 Pod" >&2; exit 1; }
LOCAL_HTML_SHA=$(shasum -a 256 "$FE_DIST/index.html" | awk '{print $1}')
REMOTE_HTML_SHA=$(k exec "$POD" -- sh -c "sha256sum $APP_DIR/index.html" 2>/dev/null | awk '{print $1}')
echo "    本地 $LOCAL_HTML_SHA"
echo "    线上 $REMOTE_HTML_SHA"
if [ "$LOCAL_HTML_SHA" != "$REMOTE_HTML_SHA" ]; then
  echo "!! 线上 index.html 与本地产物不一致 ⇒ 本地引用图代表不了线上，先换装或指定 KUBUDDY_FRONTEND_DIST" >&2
  exit 1
fi

echo "==> [2/5] 走 index.html 引用图"
REACH=$(mktemp); DEAD=$(mktemp); RSH=$(mktemp)
trap 'rm -f "$REACH" "$DEAD" "$RSH"' EXIT
KUBUDDY_DIST="$FE_DIST" node --input-type=module -e '
import fs from "node:fs"; import path from "node:path";
const ROOT = process.env.KUBUDDY_DIST;
const EXT = /[A-Za-z0-9_@%+./-]+\.(?:js|mjs|css|svg|png|jpe?g|gif|webp|ico|woff2?|ttf|eot|json|map)/g;
const R = new Set(), Q = [];
const ex = (r) => { try { return fs.statSync(path.join(ROOT, r)).isFile(); } catch { return false; } };
const cands = (f, ref) => {
  if (/^(?:https?:|data:|blob:|mailto:|#|javascript:)/i.test(ref)) return [];
  const p = ref.split("?")[0].split("#")[0]; if (!p) return [];
  const rel = path.posix.normalize(path.posix.join(path.posix.dirname(f), p));
  const abs = path.posix.normalize(p.replace(/^\/+/, ""));
  return [rel, abs].filter((x) => x && !x.startsWith(".."));
};
const push = (f, ref) => { for (const c of cands(f, ref)) { if (R.has(c)) return; if (!ex(c)) continue; R.add(c); if (/\.(js|mjs|css)$/.test(c)) Q.push(c); return; } };
const html = fs.readFileSync(path.join(ROOT, "index.html"), "utf8");
for (const m of html.matchAll(/(?:src|href)\s*=\s*"([^"]+)"/g)) push("index.html", m[1]);
for (const m of html.matchAll(EXT)) push("index.html", m[0]);
while (Q.length) { const f = Q.shift(); let t = ""; try { t = fs.readFileSync(path.join(ROOT, f), "utf8"); } catch { continue } for (const m of t.matchAll(EXT)) push(f, m[0]); }
process.stdout.write([...R].sort().join("\n") + "\n");
' > "$REACH"
echo "    可达 $(wc -l < "$REACH" | tr -d ' ') 个"

echo "==> [3/5] 取远端清单与 sha256"
k exec "$POD" -- sh -c "cd $APP_DIR && find . -type f -exec sha256sum {} +" 2>/dev/null \
  | sed 's|  \./|  |' | LC_ALL=C sort -k2 > "$RSH"
echo "    远端 $(wc -l < "$RSH" | tr -d ' ') 个文件"

echo "==> [4/5] 计算待删集合 + 校验"
python3 - "$REACH" "$RSH" "$DEAD" "$FE_DIST" <<'PY' || exit 1
import sys, re, hashlib, pathlib
reach = set(p for p in pathlib.Path(sys.argv[1]).read_text().splitlines() if p)
dist = pathlib.Path(sys.argv[4])
remote = {}
for line in pathlib.Path(sys.argv[2]).read_text().splitlines():
    m = re.match(r'^([0-9a-f]{64})  (.+)$', line)
    if m: remote[m.group(2)] = m.group(1)
backs = set(p for p in remote if p.startswith('index.html.bak-'))
keep = reach | set(['index.html']) | backs
dead = sorted(set(remote) - keep)
missing = [p for p in keep - backs if not (dist / p).exists()]
if missing: sys.exit('!! 保留集合里有本地产物缺文件：%s' % missing[:5])
bad = [p for p in keep - backs if remote.get(p) != hashlib.sha256((dist / p).read_bytes()).hexdigest()]
if bad: sys.exit('!! 保留集合与本地 dist 不一致（%d 项，例：%s）' % (len(bad), bad[:3]))
# 只删「内容哈希命名」的旧代分包（css/ js/ jse/ 下的 <name>-<hash>.js|css）。
# 引用图之外还可能挂着**常驻静态资源**（favicon-48.png / icon-192.png / swagger-ui/* 等），
# 它们不参与「代」的轮换、删了会 404 ⇒ 保留，不再因此中止整轮清理。
# （早前的中止规则让本脚本在现网每轮都跑不通：2026-12-14 实测两次 —— 先被 macOS
#   伴生文件 ._* 触发，再被图标类文件触发。）
def _is_hashed_chunk(path):
    name = path.rsplit('/', 1)[-1]
    for ext in ('.js', '.css'):
        if name.endswith(ext):
            stem = name[:-len(ext)]
            tail = stem.rsplit('-', 1)[-1] if '-' in stem else ''
            return len(tail) == 8 and all(c.isalnum() or c in '_-' for c in tail)
    return False

kept_static = [p for p in dead if not _is_hashed_chunk(p)]
if kept_static:
    print('    保留非哈希命名条目 %d 个（例：%s）' % (len(kept_static), kept_static[:4]))
dead = [p for p in dead if _is_hashed_chunk(p)]
pathlib.Path(sys.argv[3]).write_text('\n'.join(dead) + ('\n' if dead else ''))
print('    保留 %d ｜待删 %d' % (len(keep), len(dead)))
PY

TOTAL=$(wc -l < "$DEAD" | tr -d ' ')
if [ "$TOTAL" = "0" ]; then echo "==> 没有需要清理的文件，结束"; exit 0; fi
echo "    待删按目录：$(cut -d/ -f1 "$DEAD" | sort | uniq -c | tr '\n' ' ')"
echo "    待删样例：$(head -3 "$DEAD" | tr '\n' ' ')"

if [ "$MODE" != "--apply" ]; then
  echo "==> dry-run：清单已生成（未删除）。加 --apply 执行清理。"
  exit 0
fi

echo "==> [5/5] 备份 → 删除 → 复核"
k cp "$DEAD" "$POD:/tmp/prune-dead.txt" >/dev/null
k exec "$POD" -- sh -c '
set -e
cd /app/public
N=$(wc -l < /tmp/prune-dead.txt)
tar -czf /tmp/prune-$N-$(date +%Y%m%d-%H%M%S).tgz -T /tmp/prune-dead.txt
while read -r f; do rm -f "$f"; done < /tmp/prune-dead.txt
echo "    剩余 $(find . -type f | wc -l) 个文件 / $(du -sm . | cut -f1) MB"
sha256sum index.html
'
AFTER_SHA=$(k exec "$POD" -- sh -c "sha256sum $APP_DIR/index.html" 2>/dev/null | awk '{print $1}')
[ "$AFTER_SHA" = "$LOCAL_HTML_SHA" ] || { echo "!! 清理后 index.html 变了，用 /tmp/prune-*.tgz 回滚" >&2; exit 1; }
echo "完成：删了 $TOTAL 个未被引用的历史分包；index.html 指纹未变（$AFTER_SHA）"
