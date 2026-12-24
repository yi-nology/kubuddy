# kubuddy 部署到 home-k8s 集群（10.10.10.20）

> 从 v0.3.x 升级至 v0.5.0 时先阅读[升级清单](https://github.com/yi-nology/kubuddy-service/blob/v0.5.0/docs/upgrade-v0.5.0.md)。旧 Deployment 使用的 `-conf` 已移除。首次迁移请同步更新启动命令和配置文件，例如使用本目录的 `deploy.sh`。仅重启现有 Deployment 的两个增量脚本会在检测到旧参数时停止。

## 目标

把 Go 版 kubuddy（`kubuddy-service` 后端 + `kuboard-web` 前端复刻）部署进 home-k8s 集群（K3s v1.37.0，7 节点全 arm64），
并让它接管该集群本身，做页面功能测试。

## 交付通道（为什么不用镜像）

本地镜像仓库 `10.10.10.253:50080` 需要认证、节点 SSH 不通 ⇒ 不用镜像。
改为：**静态二进制 + 前端 dist → tar → `kubectl cp` 进 PVC → alpine 容器里执行**。

```
Mac                                     集群 (rpi5-023)
kubuddy-service (linux/arm64 静态)  ─┐
kuboard-web/dist                ─┼─► kuboard-bundle.tgz ─► kb-seed(alpine)
                                 │                              └─ tar -xzf → PVC(kuboard-app-v3)
/app/etc/config.yaml
/app/certs/ca-certificates.crt  ─┘
```

## 清单

| 文件 | 内容 |
|---|---|
| `00-mysql.yaml` | Namespace `kuboard` + MySQL 8.0（Deployment/Service/PVC，钉在 rpi5-023） |
| `10-kuboard.yaml` | 应用 PVC（`kuboard-app-v3`）+ Redis + kubuddy-service Deployment（三探针 / `rpc` 9091 / preStop / 滚动策略）+ NodePort Service（http 30893 / logstream 30894）+ HPA + PDB |
| `deploy.sh` | bundle → apply → 播种文件 → 等就绪 → 自检 |
| `prune_public.sh` | 按 `index.html` 引用图清理 `/app/public` 里不再被引用的历史分包（默认 dry-run，`--apply` 才删） |

## 部署期口令注入（公开仓改造后必读）

本仓已转公开，**清单里不落真口令**：`00-mysql.yaml` 用
`__KB_MYSQL_ROOT_PASSWORD__` / `__KB_MYSQL_APP_PASSWORD__`，
`10-kuboard.yaml` 的 `DB_PASSWORD` 用 `__KB_MYSQL_APP_PASSWORD__`、`NACOS_PASSWORD` 用 `__KB_NACOS_PASSWORD__`。

真值只在本机，取值顺序：**环境变量 → 本机文件** `~/.kb-local/mysql.env`
（`KB_MYSQL_ROOT_PASSWORD=...` / `KB_MYSQL_APP_PASSWORD=...`）；
Nacos 口令来自 `KB_NACOS_PASSWORD` 或 `~/.kb-local/nacos.env`（清单含 `__KB_NACOS_PASSWORD__` 时缺它直接中止）。

`deploy.sh apply` 会调 `../secret-render.sh` 渲染占位符后再 apply；
**取不到口令直接中止**，绝不把占位符原样下发（应用会拿占位符当口令连库 ⇒
MySQL 1045，而 rollout 仍是绿的，报错现场与故障完全不搭 —— 2026-12-12 实测踩到）。

### 前端换装与分包清理

换装走**覆盖式只增不删**（见 `deploy_vben.sh` 里换装处的注释）：旧哈希分包留在原地，
已加载过站点的浏览器才不会在动态导入时 404。代价是每发一版会多出约 200 个上一代分包，
需要按引用关系清理：

```bash
bash prune_public.sh           # 只出清单（dry-run）
bash prune_public.sh --apply   # 清单 + Pod 内 tar 备份 + 删除 + 复核
```

判定不靠时间、不靠猜测：先要求线上 `index.html` 与本地 `dist/index.html` 的 sha256 一致
（否则本地引用图代表不了线上，直接中止），再从 `index.html` 走引用图得到可达集合，
远端减去可达集合才是待删；待删项必须全部是内容哈希命名，且可达集合里每个文件都要与本地
产物 sha256 相符，任何一条不符就中止。

## 踩坑记录（都已固化进清单）

1. **K3s 控制平面节点的 taint 是 `CriticalAddonsOnly=true:NoExecute`**，
   不是 `node-role.kubernetes.io/control-plane` ⇒ 只加后者仍然调度不上，必须两个都容忍。
2. **JDBC 查询参数会被原样透传进 Go MySQL DSN**：
   `DB_URL=jdbc:mysql://host:3306/kuboard?serverTimezone=GMT%2B8&characterEncoding=UTF-8`
   ⇒ 驱动把它当系统变量下发 ⇒ `Error 1193 Unknown system variable 'characterEncoding'`。
   部署时 `DB_URL` **不带任何查询参数**（`parseTime`/`loc` 由程序自动补）。
3. **Go 交叉编译要带 `-tags timetzdata`**：alpine 没有 tzdata，`Asia/Shanghai` 会加载失败。
4. **应用包必须在 Pod 起来之前就位**：先建 Deployment 会 CrashLoop（`exec: not found`），
   正确顺序是「建 PVC → 起 seed Pod → cp/tar → 再起 Deployment」。
5. NodePort 要先查占用（本集群 30000-32767 已占 44 个）。

## 访问

- 入口：`http://10.10.10.21:30893`（NodePort，任意节点 IP 均可；rpi5-022 已失联）
- 账号：`admin`；口令**已按安全要求轮换**（2026-12-06），DDL 内置的 `Kuboard123` 在部署环境已失效
  （实测：旧口令 401 / 新口令 200）。凭据在部署机
  `~/kuboard/.credentials/kubuddy-admin-prod-home`（0600），探针与浏览器脚本从这里读，**不写回仓内**。
  再轮换一次：`python3 ../kubuddy-service/tools/rotate_admin_password.py --base http://10.10.10.21:30893`
- 已导入集群：`home-k8s`（uid `a1epkbpw0buo`，apiServer `https://10.10.10.20:6443`）

## 前端修复：集群 uid → 列表页 clusterId（2026-11-21）

根因：k8s 列表页各自维护 `const clusterId = ref('')` 且**无处赋值**（项目里没有 store），
K8sTable / 通用资源页的 loader 因此带空 clusterId ⇒ 表头渲染但「已加载 0 条」。
另一处：`api/namespaces` 拿集群 **name** 当 id，而后端 `/k8s-api/:clusterId` 只认 **uid** ⇒ 静默 0 行。

修法：

1. 新增 `src/stores/cluster.ts`（pinia）：`currentId` 是 uid，存 localStorage `kuboard-current-cluster`；
   选集群优先级＝上次选择 > importStatus=success > 第一个；`ensureClusterId()` 保证「拿不到就等集群列表」。
2. `src/api/cluster.ts` 加 `unwrapList()`：兼容「已解包 `{list}`」与「未解包 `{data:{list}}`」两种信封。
3. 接线页面：`views/k8s/resource/index.vue`（通用页）、`views/k8s/api/namespaces`、
   `views/k8s/api/nodes`（查缓存带 clusterId + 缓存空时直连 apiserver，因 nodes 默认不启用缓存）、
   以及 5 个旧版列表页（nodes/namespaces/pods/configmaps/secrets）。
4. 通用页加同键请求去重：watch(immediate) + clusterId 变化 + 兜底会连发三次，
   大列表时把首屏拖到 10s 以后。

效果：110 页复测中 **24 个 k8s 列表页出真实数据**（修复前 0 页），行数与集群实际对象数一致
（deployments 73、serviceaccounts 65、namespaces 16、nodes 7）。
## 前端修复（第二轮）：菜单分组节点 404 + 列表页走缓存（2026-11-21）

### 1. 分组节点访问即 404

两个根因（运行时 `router.resolve()` 实测 32 条路径只匹配 `NotFoundCatchAll`）：

1. `registerMenuRoutes()` 吃的是 **collapse 后的菜单**，而 `collapse()` 是侧边栏规则
   （单可见子项的分组被子项替换）⇒ 把分组里的**隐藏子节点丢掉** ⇒ 13 个 `isHide=true` 的
   资源页（runtimeclasses / resourceclaims / flowschemas / leases …）路由凭空消失。
2. 分组节点（无 component）被 `hasOrigView` 闸门直接跳过 ⇒ 压根没注册路由 ⇒ 404。

修法（`src/router/index.ts`）：

- **路由注册必须用 rawMenus（原始菜单）**，不能用 `collapse()` 后的 —— 两者语义不同，混用就会丢隐藏节点。
- 按 path 归并（有 component 的优先）⇒ 同一路径既是分组又是资源时（`/k8s/api/nodes`）取页面。
- 先注册资源页并记录 `registered`，再给**分组节点注册重定向**到子树里第一个已注册页面
  （`/k8s/workload` → `/k8s/apps/deployments`）。
- 落点选取要**跳过带路径参数的子页**（`/k8s/:clusterId/.../pods/:name/log` 直接跳过去参数无法解析 ⇒ 仍 404）。

### 2. 列表页取数：先查集群缓存，再直连 apiserver

通用资源页原先直连 `/k8s-api/<uid>/api/v1/<resource>`：pods 是 **2.17MB JSON**，
慢链路上 15 秒等待窗根本等不到 ⇒ 「页面 0 行」的假象。

改成：先查 `GET /api/cluster.kuboard.cn/v4/cluster-cache`（MySQL 缓存，31 类资源）
⇒ 缓存为空再回退直连 apiserver（**nodes 默认不启用缓存 ⇒ 兜底必须保留**）。
缓存接口缺 `apiGroup/resource/namespaced` 任一参数会 400；`namespaced` 不参与行过滤
（只用于授权范围推导），取值按菜单 `auth.scopeType`。

### 验收（集群内浏览器，110 页）

**PASS 51 / EMPTY 59 / FAIL 0 / SLOW 0 / infra 0**；49 页有数据行，行数与 kubectl 实测逐项一致：

| 资源 | 页面行数 | 集群实数 | 资源 | 页面行数 | 集群实数 |
|---|---|---|---|---|---|
| pods | 132 | 132 | clusterroles | 83 | 83 |
| services | 86 | 86 | deployments | 75 | 75 |
| configmaps | 86 | 86 | serviceaccounts | 66 | 66 |
| endpointslices | 85 | 85 | persistentvolumes | 59 | 59 |
| CRD | 57 | 57 | nodes / namespaces | 7 / 16 | 7 / 16 |

59 个 EMPTY 全部是**集群里该类资源 0 实例**（gateway.networking.k8s.io / apisix / traefik 的 CRD 已装
但无对象；snapshot / DRA / CSI 属内置 API 但 0 对象）⇒ 非缺陷。

## 页面功能测试（必须放在集群内跑）

⚠️ **本机到 10.10.10.x 走 VPN 隧道（utun13），RTT ~470ms、带宽只有 9~13KB/s**
（1MB 静态资源要 126 秒）⇒ 在本机跑浏览器会把「资源没下完」误判成「页面空表」。
集群内 wget 拉 1MB 是 0ms ⇒ **浏览器要放进集群**。

```bash
# 1) 起集群内浏览器 pod（node:20-alpine + chromium + chromedriver）
kubectl --context prod-home apply -f deploy/k8s-home/20-browser.yaml
kubectl --context prod-home -n kuboard logs kb-browser -f        # 看到 READY 即装好

# 2) 启动 chromedriver + 投递脚本
kubectl --context prod-home -n kuboard exec kb-browser -- \
  sh -c 'nohup chromedriver --port=9515 --allowed-ips= >/tmp/chromedriver.log 2>&1 & sleep 2'
kubectl --context prod-home -n kuboard cp kuboard-web/tools/k8s_page_test_wd.mjs \
  kb-browser:/tmp/kb_page_test.cjs

# 3) 跑 110 页巡检（WAIT_MS=8000 足够：集群内出数据是秒级）
kubectl --context prod-home -n kuboard exec kb-browser -- \
  sh -c 'nohup env WAIT_MS=8000 node /tmp/kb_page_test.cjs \
    http://kuboard.kuboard.svc.cluster.local:80 110 /tmp/kb-report.json >/tmp/kb-test.log 2>&1 &'
kubectl --context prod-home -n kuboard exec kb-browser -- tail -3 /tmp/kb-test.log
kubectl --context prod-home -n kuboard cp kb-browser:/tmp/kb-report.json \
  gui-test-screenshots/k8s-home/report-round3.json
```

脚本用**纯 Node fetch 调 WebDriver**（零 npm 依赖）；页面切换走**客户端路由** `router.push()`
⇒ 不重下 JS/CSS，只拉数据 API。

测试台硬规则（不做就会把结论做反）：

1. **别固定 sleep 等数据** ⇒ 轮询等「表里有行」。
2. **一次只开一个浏览器会话**：同一账号第二次登录会作废先前会话
   （单会话策略）⇒ 被踢的会话请求 `login-menu` 得 **500 [StaleLogin]**，会被误判成页面缺陷。
3. **浏览器会崩** ⇒ 崩了重启浏览器 + 重登 + 重试该页，别把后续页连带判成失败。
4. **0 行页要单独分档**：判定顺序写反会把 0 行页记成 PASS（`verdict` 此刻还是 null）。

判定分级：分组节点访问 404 **曾是缺陷（本轮已修）**；集群里该类资源 0 实例 ⇒ EMPTY，非缺陷。

产物：`${KUBUDDY_SHOTS_DIR:-$WORKSPACE/gui-test-screenshots/k8s-home/}`（本机截图目录，按需改）
（`report-round3.json` = 逐页 rows/verdict/重定向落点，`round3/` = 关键页截图）

## 第四轮：首页按原版逐项复核并补齐（2026-11-21）

**基准**：`app-extracted/public/assets/js/`（原版 Kuboard v4.3.3.0 前端构建产物）。
首页 5 个组件 chunk + route chunk 全部逐字节读出，原版 `home.*` i18n 中文文案从
`index-8E-ewyVQ.js` 的 `OVe={home:{...}}` 提取；后端契约以
`kuboard-v4-source/server/src/main/java/cn/kuboard/cluster/cache/ClusterCacheService.java` 为准。

### 后端缺陷修复：`cache-status` 的 items 恒为空

原版 `ClusterCacheService.cacheStatus(apiGroup, resource)` 的 items 来自
`selectSyncTaskByResourceName`（`ClusterSyncTaskMapper.java:31`）：

```sql
SELECT t.*, c.name AS cluster_name,
       c.cache_health_status AS health_status,
       c.cache_health_status_reason AS health_status_reason,
       c.cache_health_status_last_check_time AS health_status_last_check_time
FROM kb_cluster_sync_task t LEFT JOIN kb_cluster c ON c.id = t.cluster_id
WHERE k8s_api_group = ? AND k8s_resource_name = ? ORDER BY c.name
```

⇒ **每个集群一条**，带 `clusterId` + `healthStatus`。原版首页正是靠它聚合健康徽标。
复刻实现里 items 恒为 `[]` ⇒ 首页判不出集群健康状态。
已按原版 SQL 补齐（`biz/service/cluster_cache.go`，`LEFT JOIN kb_cluster` 取 `cache_health_status`）。

### 前端：首页重写（拆 5 个组件 + 主页面）

| 文件 | 对应原版 |
|---|---|
| `src/views/home/index.vue` | `index-BXK9-szx.js`（home/index route chunk） |
| `src/views/home/components/ClusterCard.vue` | `ClusterCard-DvMXUOM1.js` |
| `src/views/home/components/ResourceCountChart.vue` | `ResourceCountChart-qYZ6SbaV.js` |
| `src/views/home/components/NodePodChart.vue` | `NodePodChart-7heEnBKy.js` |
| `src/views/home/components/AbnormalWorkloadList.vue` | `AbnormalWorkloadList-C_p_q6rM.js` |
| `src/views/home/components/RecentEvents.vue` | `RecentEvents-IOS7GigA.js` |
| `src/views/home/constants.ts` | 原版 `home.*` i18n 中文文案（逐字） |
| `src/views/home/helpers.ts` | 原版 `az`/`lz`/`x()`/`h()`（Kind→资源、原因计算、tag 着色） |
| `src/views/home/theme.css` | 原版 `--kb-*` 设计令牌（浅色 + `html.dark`） |

补齐的差异：

1. **数据正确性**：
   - 资源对象计数改用 `cache-data-count` **一次取全**（原先前端对 14 类资源逐个查列表）。
   - 异常工作负载：6 类来源（apps/{deployments,statefulsets,daemonsets}、core/pods、batch/{jobs,cronjobs}）
     并行取 `onlyAbnormal=true&abnormalWorkloadFirst=true`，**round-robin 交错合并**、上限 50、超限显示「仅显示前 N 条」。
   - **「原因」列按 kind 真实计算**（原先硬编码 `'Failed · Error'`）：
     Pod=`phase · waiting/terminated 原因`、Deployment=`available/replicas`、StatefulSet=`ready/replicas`、
     DaemonSet=`numberReady/desired`、Job=`succeeded/completions`、CronJob=调度成功/失败。
   - 集群健康徽标改由 `cache-status` 聚合（error ⇒ 异常；全 ready ⇒ 健康；否则未知）。
2. **结构/交互**：两列 grid（`dashboard-grid`/`grid-col-left`/`grid-col-right`）、无集群时 `el-empty`「暂无可访问的集群」、
   「类型」列 el-tag 着色（Pod=danger / 工作负载=warning / Job·CronJob=info）、
   **两张表行点击跳对象详情页**（`/k8s/:clusterId/{apiGroup|api}/:version[/namespaces/:ns]/{resource}/:name`，
   路由不存在则不跳，对齐原版 `L_` 返回 null）、四态占位文案逐字对齐、
   `data-testid`（`dashboard-abnormal-list`/`dashboard-recent-events`/`dashboard-node-pod-chart`/`dashboard-resource-count-chart`）。
3. **图表**：原版用 Chart.js，复刻改用已在依赖里的 echarts，语义对齐（legend 隐藏、y 轴从 0 起整数刻度、
   柱色 `rgba(64,158,255,.6)` / `rgba(15,190,143,.6)`、圆角 4、tooltip「N objects」/「N pods」、x 轴 45°）。
   图表数据同时以 `data-labels` / `data-values` 暴露在 DOM 上 ⇒ 自检可直接读数核对。

### 验收（集群内浏览器，两次独立复跑）

`kuboard-web/tools/k8s_home_test_wd.mjs`：结构断言 + 图表数值核对 + 行点击跳详情。
**失败 0 / 告警 0**，数据与接口逐项一致：

| 判据 | 实测 |
|---|---|
| 集群卡片 | home-k8s / 健康徽标 `health-badge--ready` / v1.37.0+k3s1 / 选中态 |
| 资源对象计数 | 21 类，`131,26,75,3,9,86,86,85,86,50,41,2,8,3,6,2,12,14,66,0,0`（= `cache-data-count`） |
| 节点 Pod 分布 | 7 节点，`19,25,30,25,14,10,8`（= `pod-count-on-nodes`） |
| 异常工作负载 | 2 行（`node-debugger-rpi4-011-42f5l` / `-vmbqq`，namespace=default），原因列 `Failed · Error`（按 kind 算出） |
| 最近事件 | 10 行（缓存共 27 条） |
| 行点击 | → `/k8s/a1epkbpw0buo/api/v1/namespaces/default/pods/node-debugger-rpi4-011-42f5l`，非 404 |
| 4xx/5xx | 无 5xx、无 404 文案 |

产物：`gui-test-screenshots/k8s-home/home/`（`home-full.png` / `home-detail.png` / `report.json`）。

## 投递通道：分块 kubectl cp（整包 cp 在 VPN 隧道上会断流）

整包 `kubectl cp` 40MB 经 apiserver 的 websocket/tar 流传输，
在 VPN 隧道（~100KB/s 且会抖）上 **i/o timeout 断流**，整包重来。

```bash
# 组包（后端必须带 -ldflags '-s -w'，否则二进制 97MB ⇒ 包体翻倍）
cd kubuddy-service && GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -tags timetzdata \
  -ldflags='-s -w' -o /tmp/kubuddy-service-linux-arm64 .
cd ../deploy/k8s-home && bash deploy.sh bundle

# 分块投递（3MB/块，逐块 sha256 对账，断了只重传那块）
bash push_bundle.sh                      # 整包 → /app
bash push_web.sh                         # 只推前端 dist → /app/public

kubectl --context prod-home -n kuboard delete pod kb-seed --wait=false
kubectl --context prod-home -n kuboard rollout restart deploy/kubuddy-service
kubectl --context prod-home -n kuboard rollout status deploy/kubuddy-service --timeout=300s
```

踩坑：

1. **`kubectl exec -i ... < file` 不会把 stdin 转发进容器**（写进去的是 0 字节）⇒ 只能用 `kubectl cp`（tar 流）。
2. **不要在脚本运行期间改它** —— bash 按字节偏移读脚本，改动会让后半段错位报
   `syntax error near unexpected token`。要改先备好补丁版、跑完再替换。
3. 块传输用 `kubectl cp` 时每次都要对 **远端 sha256** 再校验一遍（断流可能只传了一半）。

## 登录接口（curl 自检用）

```bash
# 口令从本机凭据文件读（0600），仓内不再保留任何真实口令
PW=$(sed -n 's/^KUBUDDY_ADMIN_PASSWORD=//p' ~/kuboard/.credentials/kubuddy-admin-prod-home | tr -d '\n' | base64 | tr -d '\n')
TOKEN=$(curl -s -X POST http://10.10.10.22:30893/api/login.kuboard.cn/v4/login \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"admin\",\"password\":\"$PW\",\"userSource\":\"dao\"}" \
  | sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p')
```

⚠️ `userSource` 必填（`dao`/`webhook`），漏了直接 400。

## 集群内浏览器的可读截图

无头 chromium 默认**没有 CJK 字体** ⇒ 截图里中文是方框（DOM 断言仍正确）。
装一次即可：

```bash
kubectl --context prod-home -n kuboard exec kb-browser -- sh -c 'apk add --no-cache font-noto-cjk'
# 装完必须重启浏览器进程才生效（新字体在进程启动时缓存）
kubectl --context prod-home -n kuboard exec kb-browser -- \
  sh -c 'pkill -9 -x chromium; pkill -9 -x chrome_crashpad; nohup chromedriver --port=9515 --allowed-ips= >/tmp/chromedriver.log 2>&1 &'
```

⚠️ 用 `pkill -x <精确进程名>`，**不要 `pkill -f chromedriver`** —— 后者会连执行它的 shell 一起杀掉。

## 已知非缺陷

- 页面内容不满一屏时，截图下半部是黑的 —— 复刻版布局的既有特征（`round3/pods.png` 同样如此），非首页改动引入。

## 第五轮：首页行点击的落地页 —— 54 个占位详情页 → 通用详情页（2026-11-22）

**问题**：首页（及各列表页）行点击会跳到 `/k8s/:clusterId/.../:name`，
而 `src/views/k8s/**/view/index.vue` 共 **55 个**，其中 **54 个是「建设中」占位页**，
点进去看不到任何数据（上一轮已如实标注为「首页范围之外的既有边界」）。

### 改造前提（先核实再动手）

1. **这 54 个占位文件没有任何地方 import** —— 只被 `routes.gen.ts` 里的 component 字符串引用；
2. `hasOrigView()` 查的是 `orig-modules.json`（55 条 view 页条目都在），**不看文件是否存在**
   ⇒ 删掉文件后路由**仍然会注册**；
3. `resolveMenuComponent()` 对 `/k8s/**/:name` 路径在**直接模块不存在时**会 fallback 到
   `GENERIC_K8S_DETAIL`（`views/k8s/resource/detail.vue`）—— 这正是它的设计意图。

⇒ 所以做法是：**删掉 54 个占位 + 把 generic detail 做成真页面**（helm 那个非占位的保留）。

### 通用详情页（对齐原版 objectView 三页签）

原版对象视图页是共享组件（`index-B2288723.js`，60KB）：从 URL 解析 clusterId/namespace/name，
页签 **详情 / YAML / 关联资源**（原版 i18n `layout.objectViewTabs`）。

复刻实现 `src/views/k8s/resource/detail.vue`：

| 能力 | 实现 |
|---|---|
| 路径解析 | `/k8s/:cid/{apiGroup\|api}/:version[/namespaces/:ns]/{resource}/:name`，core 组的 `api` 段还原成空串 |
| 取数 | 优先集群缓存（`cluster-cache?name=`），没有再直连 `cluster-cache/direct` |
| 详情页签 | 名称/命名空间/UID/创建时间/资源版本/API 版本/Kind/标签/注解 + Spec + Status（只铺平标量，数组显示「N 项」） |
| YAML 页签 | `js-yaml` dump（新增依赖 `js-yaml@4.1.0` + `@types/js-yaml`） |
| 关联资源页签 | `ownerReferences` → 可点击跳到 owner 详情；没有则提示「顶层对象或独立创建」 |
| 数据来源标注 | 「来自集群缓存」/「直连 apiserver」 |

### 这一轮修掉的 2 个真 bug

1. **namespace 对象路径解析**：`/k8s/:cid/api/:version/namespaces/:name` 只有 **2 段**，
   而 namespaced 资源是 4 段（`/namespaces/:ns/:resource/:name`）。
   原实现按 4 段解析 ⇒ namespace 详情页报「无法解析对象路径」。
   （menu.go 的构造规则：`resource='namespaces'` 时 `namespaced=false`，不加 namespace 段。）
2. **直连结果字段路径**：直连接口与缓存接口**同构**，元素是 `{id, clusterId, data:{metadata,...}}`
   （Go 侧 `toClusterCacheItem` 统一包装），对象在 `.data` 里。
   原实现按 `it.metadata.name` 匹配 ⇒ 永远落空 ⇒ clusterroles/nodes 这类**缓存里没有**的资源
   全部误报「对象不存在或已被删除」。

### 验收（集群内浏览器）

**① 7 种 kind 详情路由全通过**（`tools/k8s_multi_detail` 口径）：

| kind | 取数路径 | 结果 |
|---|---|---|
| deployments | 集群缓存 | OK（三页签 + 真实字段） |
| configmaps | 集群缓存 | OK |
| services | 集群缓存 | OK |
| serviceaccounts | 集群缓存 | OK |
| namespaces | 集群缓存 | OK（修 bug① 后） |
| nodes | **直连 apiserver** | OK（缓存默认不缓存 nodes） |
| clusterroles | **直连 apiserver** | OK（修 bug② 后） |

**② 详情页专项 17 项断言 0 失败 0 告警**（`tools/k8s_detail_test_wd.mjs`）：
不再显示「建设中」、三页签、数据来源、UID/Kind 非空、YAML 含 kind/apiVersion/metadata、关联资源页签有内容、无 5xx/404。

DOM 实查（`node-debugger-rpi4-011-42f5l`）：
- 标签 `app.kubernetes.io/managed-by=kubectl-debug`、Spec 16 字段、Status 6 字段（phase=Failed）全部真实；
- YAML 页签渲染出完整对象（含 managedFields）。

**③ 首页回归 0 失败 0 告警**（stripe 改动无副作用）；
**④ 40 页抽样回归 PASS 31 / EMPTY 9 / FAIL 0**（与上轮完全一致，无回归）。

### 判据踩坑（写给后来者）

1. **截图会骗人**：1600px 截图里把 `hostIPC/true` 看成 `hasDualstack/undefined`、
   把标签行看成空白 —— **必须回 DOM 实查**才能下结论。本轮两处「疑似缺陷」都是截图误读。
2. **验证脚本要等终态**：只等「详情容器出现」会撞上初始空窗（三个分支都没渲染）和
   「加载中...」，把未完成态记成 OK/BUG。正确判据 = **三页签渲染出来 或 出现明确错误文案**。
3. **先确认目标对象在集群里存在**：本轮 configmaps「对象不存在」查下来是
   `k3s-serving` 这个 configmap 压根没有（kubectl 同样 NotFound）—— 是**测试目标选错**，不是缺陷。

### 隧道抖动下的投递手法

`kubectl cp` 在 VPN 隧道上频繁 `TLS handshake timeout` / `context deadline exceeded`。可靠做法：

```bash
# 小文件（脚本）走 base64 内联，完全绕开 cp 通道
B64=$(base64 < local.mjs | tr -d '\n')
kubectl exec pod -- sh -c "echo $B64 | base64 -d > /tmp/x.mjs"
```

大文件仍走 `push_bundle.sh`（分块 + 逐块 sha256），但**解包那步可能单独失败** ——
包已在容器且校验一致时，直接补跑解包即可，不用重传。

⚠️ 不要在脚本运行期间改脚本（bash 按字节偏移读），也不要 `pkill -f <自身参数>`。

## 第六轮：修「直连拉全量」的技术债 —— events / namespaces 改缓存优先（2026-11-22）

### 怎么发现的

第三轮全量 167 页回归：**PASS 78 / EMPTY 89 / FAIL 0 / WARN 0**，
但对比第二轮（PASS 79 / EMPTY 88）发现 **`/k8s/api/events` 从 PASS(20行) 掉成 EMPTY(0行)**。
逐层排查：

1. 集群 apiserver events = **537** 条、缓存 events = **537** 条、同步任务 success ⇒ **数据没丢**；
2. 缓存接口 HTTP 200 有数据 ⇒ **接口正常**；
3. 单页实测 3 次全部 **1.34~1.36s 出 20 行** ⇒ **功能正常**，回归那次是长跑会话偶发。

⇒ 不是「坏了」，但暴露出真实技术债：

### 技术债：列表页直连 apiserver 拉全量

`events/index.vue` 原本走 `k8sList()` **直连 apiserver 拉全量再前端分页**：

| | 直连（原实现） | 集群缓存（改后） |
|---|---|---|
| 耗时 | **6.9s** | **1.5s** |
| 体积 | **555KB** | **25KB**（21 倍） |
| 分页 | 前端切片 | **服务端分页** |
| 排序 | 前端排序 | **服务端 `orderBy`** |
| 数据量大时 | 慢 + 被 catch 静默吞掉 ⇒ **0 行诱因** | 稳定 |

**依据**：原版对「被缓存的资源」走 `kbCachedList`，只有未缓存的才走 `k8sList`
（原版 `index-DDJmL92w.js`：`r.isCached ? kbCachedList : k8sList`）。
events / namespaces 在本集群**都是被缓存的 polling 资源**（`kb_cluster_sync_task` 里有）
⇒ 原版走缓存，复刻走直连 = 与原版不一致 + 技术债。

### 改动

两个页面都是「**先集群缓存，缓存未就绪再直连兜底**」（与列表页既有纪律一致）：

- `src/views/k8s/api/events/index.vue`：`listClusterCache({resource:'events', pageSize, orderBy:'lastTimestamp,desc'})`
  —— **不传 clusterId 即可跨集群一次查**，服务端分页排序；命中即返回，空且 total=0 才落直连。
- `src/views/k8s/api/namespaces/index.vue`：`listClusterCache({resource:'namespaces', pageSize:500, orderBy:'name,asc'})`，同上。
- 直连兜底逻辑**原样保留**（缓存不可用时回退）。

### 验证

用页面 `performance.getEntriesByType('resource')` 抓真实请求走向（比 WebDriver 的
`/session/:id/log` 可靠 —— W3C 标准端点是 `/se/log`，旧的 `/log` 会报 unknown command，
而回归脚本的 `fetchHttpErrors()` 把它 try/catch 静默吞了）：

```
events     rows=20  →  cluster-cache?resource=events&pageSize=20&orderBy=lastTimestamp,desc
            （无任何 /k8s-api/ 直连）
namespaces rows=16  →  cluster-cache?resource=namespaces&pageSize=500&orderBy=name,asc
            （无任何 /k8s-api/ 直连）
```

单页复测：events **1.36s / 20 行**、namespaces **16 行**。

⚠️ 第三轮全量回归**启动后因 VPN 隧道断开未跑完**（`network is unreachable` 持续 20+ 分钟），
**全量结论待隧道恢复后补跑**。改动前第二轮为 PASS 78/EMPTY 89/FAIL 0。

### 顺带盘点：假按钮与占位页（未修，需决策）

全站 **32 个无 `@click` 的 `el-button`**，按「页面是否有真实数据」分两类：

**A. 有真数据 + 假按钮（真问题）**

| 位置 | 按钮 | 风险 |
|---|---|---|
| `cluster/clusters/view/index.vue:64-65` | 集群详情「编辑」「删除」 | 删除集群 = 危险操作 |
| `k8s/api/nodes/index.vue:110` | 节点列表行「删除」 | 删节点 = 危险操作 |

**B. 静态 chrome 复刻（有意为之，非缺陷）**

`k8s/helm/releases/index.vue` 里带 `<div class="empty-chrome">无数据</div>`、
`<ClusterPickerChrome />` —— 整页是 DOM 外壳占位；`k8s/resourceMap` 的 12 个按钮同理。

**占位页盘点**：全站 261 个含「建设中」的文件；其中 k8s 的 `edit`(45)/`create`(46)
占位页 **全站 0 处跳转入口**（菜单里是 `isHide` 子节点、页面无按钮）⇒ **不可达死路由**，
优先级低。第五轮已删的 54 个 `view` 占位页是**用户路径上**的，已修。

### 测试台运维踩坑

1. **chromium 进程累积会 OOM**：`kb-browser` exit code **137**（81 个 chromium 进程）。
   ⇒ 每次脚本跑完 `pkill -9 -x chromium; pkill -9 -x chrome_crashpad` 回收。
2. **WebDriver session 卡死**会令 `exec` 90s 超时 ⇒ 重启 chromedriver
   （`pkill -9 -x chromedriver` 后重新 nohup）。
3. ⚠️ **`pkill -f` 会杀掉执行它的 shell**（命令行里含该串）⇒ 一律用 `pkill -x <精确名>`。

## 第七轮：断链与死代码修复（2026-11-22）

⚠️ **本轮全程 VPN 隧道断开**（`network is unreachable` 从 09:53 持续到 12:00+），
**改动只过了 `vue-tsc` + `vite build`，未部署到集群验证** —— 待隧道恢复后推送复测。

### 修的 4 处

**① 集群列表「查看 / 编辑」断链**（`views/cluster/clusters/index.vue`）

- 路由 `/cluster/clusters/:uid` → `view/index.vue`（存在，有真实数据）
- 路由 `/cluster/clusters/:uid/edit` → `edit/index.vue`（存在）
- 但列表页**0 处 `router.push`**，操作列与展开面板的「编辑/查看」是纯 `<span class="link">`
  无 handler ⇒ 点了没反应。
- 已接 `goDetail(row)` / `goEdit(row)`（取 `row.metadata.uid`）。

**② 通用资源页「查看」断链**（`views/k8s/resource/index.vue`）

这是**最高频**的一处：所有落到通用页的 K8s 资源列表，操作列「查看」都是纯 span。
而详情页（第五轮做的 `resource/detail.vue`）与 `/k8s/:cid/.../:name` 路由都已就位。
已接 `goDetail(row)` → `objectDetailPath({clusterId, kind, apiVersion, name, namespace})`。

**③ `columnsOf()` 重复 case（死代码）**

`switch (resource)` 里 `events` 与 `namespaces` **各出现两次**：

- `events` 两份完全相同（纯冗余）；
- `namespaces` 两份**不同** —— 生效的是第一份 3 列版（缺「集群」「标签」），
  第二份 5 列版（与专属页 `k8s/api/namespaces` 一致）**永远不执行**。

已删重复 `events`，`namespaces` 只留与专属页一致的 5 列版。

**④ 通用页行数据丢 `clusterName` ⇒「集群」列会空**

缓存接口返回元素是 `{clusterId, clusterName, data:{...}}`（服务端 DTO），
而行数据只 push 了 `it?.data` ⇒ `cluster` 字段丢失，凡是带「集群」列的资源该列全空。
已改为 `{...obj, cluster: it?.clusterName || clusterNameOf(id)}`，直连分支用集群列表兜底。

### 顺带查明的事实（未改）

1. **孤儿页面**：`k8s/{nodes,pods,namespaces,configmaps,secrets}/index.vue`（**不带 `api/`**）
   **全仓 0 引用** —— menu.go 生成的 component 是 `/k8s/{apiGroup}/{resource}/index`，
   core 组 apiGroup 写作 `api` ⇒ 真正被引用的是 `k8s/api/...` 那一套。
   这 5 个是历史遗留（未删，避免误伤）。
2. **通用页的 case 大多是死代码**：nodes/pods/events/namespaces/deployments/services
   等**都有专属页** ⇒ `resolveMenuComponent` 直接命中专属页，通用页实际只承接
   **没有专属页的资源**（CRD 实例等），走 `default` 分支。
3. **helm releases 页面数据源没接**：`releases.value = []` 是写死的空
   （注释「真实 releases 待 helm API 接入」）⇒ 永远 0 行，操作列按钮根本点不到。
   后端**有**接口 `GET /api/helm.kuboard.cn/v4/:clusterId/namespaces/:ns/releases`
   （`helmListReleases`，返回 `{name,namespace,revision,status,chart,chartName,chartVersion,appVersion,updated}`），
   前端未封装。**需集群验证，本轮未做。**
4. **auth 的「编辑」按钮**：目标是 `RolePage`/`UserPage`（**详情页**），文案是「编辑」，
   语义不匹配 ⇒ 未改，需先确认原版行为。
5. **危险操作未做**：集群详情「删除」、节点列表行「删除」—— 需用户授权。

### 本轮方法论（可复用）

排查「按钮点了没反应」时，**先分清三类**，别一概当 bug 修：

| 类别 | 判据 | 处置 |
|---|---|---|
| **断链** | 目标页/路由**存在**，只是没接跳转 | 修（低风险，纯导航） |
| **静态 chrome** | 页面本身是 DOM 外壳（如 `<div class="empty-chrome">`、`ClusterPickerChrome`） | 不修（有意为之，为 DOM 对齐） |
| **数据源未接** | 页面取数是写死的空（如 `releases.value = []`） | 接数据源（需集群验证） |

区分关键：**看页面有没有真实取数 + 表格有没有数据**。

## 第八轮：网络恢复 → 部署积压修复 + 全量回归 + 0 行判据改进（2026-11-22）

### 1. 网络恢复，积压的 4 处修复已部署并验证

VPN 隧道从 09:53 断到 17:37（**7.5 小时**），恢复后重建测试台（`kb-browser` 已挂 0/1 Unknown），
推送前端（指纹 `index-DxT8FUby.js`），**验证 0 失败**：

| 修复 | 实测结果 |
|---|---|
| ① 集群列表「查看」断链 | 点击 → `/cluster/clusters/a1epkbpw0buo`，详情页渲染真实内容 |
| ② 通用列表「查看」断链 | 点击 → `/k8s/a1epkbpw0buo/networking.k8s.io/v1/namespaces/zeus/ingresses/zeus-fe`，非 404/建设中 |
| ③ `columnsOf` 重复 case | 死代码清理（`events`×2 冗余、`namespaces`×2 生效的是缺列那份） |
| ④ 行数据丢 `clusterName` | 防御性修复 —— 通用页承接的资源当前全走 `default` 分支（无集群列），暂无页面可直接验证 |

**顺带纠正一个中途误判**：我一度以为 `k8s/resource/index.vue` 是死代码（菜单 component 全有专属页），
实际它是**被 54 个专属页薄包装引用**的（`<script>import GenericList from '@/views/k8s/resource/index.vue'</script>` + `<template><GenericList /></template>`）
⇒ 承接大部分资源，修复确实生效。
菜单实测：k8s component 274 个，**缺失文件的 54 个全是 `view/index`（详情页）**，列表页 130 个全有专属页。

### 2. 第四轮全量回归（167 页）

**PASS 73 / EMPTY 94 / FAIL 0 / WARN 0 / SLOW 0 / infra 0**

⚠️ **与上轮 PASS 78 不能直接比**：菜单可访问路径从 167 变 175（集群里 cert-manager CR 出现），
取前 167 个时**两批页面交集只有 159**。逐页对比交集：

- **PASS → EMPTY：0 个**（无回归）
- EMPTY → PASS：3 个（admissionregistration 三页，集群里这些资源现在有数据了）

### 3. 排查 `/k8s/api/events` 的偶发 EMPTY

现象：**单页测试 3 次全 PASS（1.34~1.36s 出 20 行）**，但全量回归里连续两轮 EMPTY。

排查过程：

1. 数据没丢（apiserver 与缓存都是 537 条）、接口正常（curl 1.5s 有数据）
2. **序列复现**（模拟回归顺序，`resource-map → events → audit/event → …`）：**events 三次全 20 行**
3. 无 StaleLogin 痕迹（0 次）；`ProTable` 的 `pageNum` 默认 1（不会 undefined）
4. ⇒ **复现不了，判定为偶发**

**根因候选（与偶发吻合）**：产品代码取数失败被 `catch` **静默吞掉**就返回空表 ——
`loadEvents` 有两层 catch（缓存失败→直连；直连失败→`{list:[],total:0}`），
`ProTable.load()` 还有一层 `catch { rows=[] }`。
任何一层失败，页面都是 0 行，**与「集群里真没有 events」在 UI 上无法区分**。

### 4. 两处改进（已部署）

**① 回归脚本：0 行时短窗口重试**（`tools/k8s_page_test_wd.mjs`）

原判据：`rows === 0` 立即定 `EMPTY`，而循环条件是 `verdict === null` ⇒ **不重试**，偶发被固化成结论。
改为：还有重试机会时 `continue`（第二次起用 5 秒短窗口，避免真无数据页每次等满 20 秒），
最后一次才定 `EMPTY`。这样「偶发」能恢复、「真无数据」只多花 5~10 秒。

**② 产品代码：取数失败留痕**（events / namespaces 的 `loadEvents`）

- 缓存失败 → `console.warn('[events] 集群缓存查询失败，落直连兜底', e)`
- 缓存与直连都失败 → `console.error('[events] 缓存与直连均失败，返回空表', e)`

⇒ 以后看到 0 行页，先看 console：**有 error = 取数失败；没有 = 集群里真没有**。

部署后复验：events **20 行**、namespaces **17 行**、audit/event **20 行**（留痕改动无副作用）。

### 5. 测试工具现状：4xx/5xx 判据仍失效（已知，有留痕）

chromedriver 149 **移除**了 performance log 端点（`/log` 与 `/se/log` 都报 `unknown command`）。
上轮把端点改成 `/se/log` 无效，但**自证留痕生效** —— 每轮回归会打印一次
`[WARN] performance log 不可用，4xx/5xx 判据失效`，不再是静默假绿。

替代方案（未做）：用页面内 `performance.getEntriesByType('resource')` 的
`responseStatus` 字段（Chrome 109+ 支持）拿状态码 —— 已探测脚本就位（`/tmp/kb_rs.mjs`），
待下轮接进 `fetchHttpErrors()`。

⚠️ 注意 grep 统计时要排除自证行（`grep -E '^\[(PASS|EMPTY|WARN|FAIL|SLOW)\] /'`），
否则 `[WARN] performance log…` 会被误计成页面 WARN。

## 第十六轮：部署 vben 重写版到 10.10.10.20 ＋ 新交付通道（2026-11-30）

本轮把**最新版本**（`kubuddy-service` 最新后端 ＋ `kuboard-web-vben` 重写前端）部署进本环境，
并把「VPN 断了也能部署」这件事做成可复跑脚本。

### 1. 本轮新增/改动的脚本

| 文件 | 作用 |
|---|---|
| `deploy_vben.sh` | 组包（后端 arm64 ＋ **vben** dist）＋ 播种 ＋ 投递 ＋ rollout ＋ 自检（走 kubectl cp 分块） |
| `deliver_vben.sh` | **推荐入口**：跳板机 HTTP 直投 → Pod 内 wget → sha256 对账 → 解包 → rollout → 自检 |
| `kb-net.sh` | 到 10.10.10.x 的**多跳板隧道守护**（aTrust/Tailscale/办公网三条候选，带 TLS 探测验收） |
| `k.sh` | 经隧道的 kubectl 助手（所有调用带重试，因为首握手常 `TLS handshake timeout`） |
| `pf-mysql.sh` | 到集群内 MySQL 的 port-forward 守护（本地端口 13316，避开并发会话占用的 13306） |

### 2. 为什么不用 `kubectl cp`

本轮实测：整包 cp（23MB）在抖动通道上断流；**分块 cp（3MB × 8）卡在第一块永久挂起**
（`kubectl cp` 没有超时，进程挂着也不报错，看起来像在传其实不动）。

⇒ 改为**跳板机 HTTP 直投**：

```
Mac ──scp──► bridge-studio(10.10.30.1) ──http.server:8899──► 集群内 kb-seed Pod (wget)
```

- Pod 从跳板机拉 23MB 实测数秒完成；
- sha256 逐字节对账（本地 / 远端两次）；
- 前端**整目录替换**（legacy `assets/` 与 vben `js/+css/+jse/` 不可混搭），
  旧目录留备份 `public.legacy.bak-<时间戳>`。

### 3. 到 10.10.10.x 的通道会周期性断（三种都断过）

| 通道 | 跳板 | 断时表现 |
|---|---|---|
| aTrust VPN（utun4 / 100.64.0.200） | 100.64.0.1（tnode10） | banner exchange 超时 |
| Tailscale（100.64.0.x） | 100.64.0.1 / .2 / .3 | 同上（伴随 `MagicSock ReceiveIPv4 is not running`） |
| 办公网直连 | 10.10.30.1（bridge-studio） | banner exchange 超时（一度） |

**关键判据：建好 ssh 进程 ≠ 隧道可用。**
实测出现过「跳板自身到 apiserver TLS 正常（19ms），但 `ssh -L` 转发数据卡死（本地 curl 12s 超时返回 000）」，
所以 `kb-net.sh` 用**本地 TLS 探测**（curl `https://127.0.0.1:16444/version`）验收隧道，而不是 `nc -z`。

本地端口占用（避开同机并发会话）：

| 端口 | 目标 |
|---|---|
| 16444 | 集群 apiserver `10.10.10.20:6443` |
| 30893 | 应用 NodePort `10.10.10.22:30893` |
| 31306 | MySQL NodePort（新增的 `mysql-np` Service）`10.10.10.21:31306` |

### 4. 导入真实集群的两个必踩点

1. **CA**：kubeconfig 里的 `certificate-authority-data` 是 **client-CA**，而 apiserver 证书由
   **k3s-server-ca** 签发 ⇒ 用它会报 `PKIX path building failed`。
   真 CA 取 **`GET https://<apiserver>/cacerts`**（sha `bbc7b24c…`）。
2. **客户端证书**：必须按**用户名**取（`{.users[?(@.name=="prod-home")].user.client-certificate-data}`）——
   取 `users[0]` 会拿到别的 context 的证书 ⇒ apiserver 回 **401**（TLS 过了、鉴权没过）。

另外：隧道地址是 `127.0.0.1`（证书 SAN 是 `10.10.10.20`）⇒ 导入必须带
`apiServerSkipVerifyHostname=true`。

### 5. 起原版（Java）做对照时的两个坑

- **静态资源是相对路径**：`spring.web.resources.static-locations: ${STATIC_LOCATIONS:file:./kuboard-server/public}`
  ⇒ 必须把 `STATIC_LOCATIONS` 指向前端产物目录（例如 `${KUBUDDY_FRONTEND_DIR}/apps/web-ele/dist`；否则首页 404，而 API 正常）。
- **admin 口令 4 天过期**：DDL 种子是 `CURDATE() + INTERVAL 4 DAY`（**原版同样如此**，不是复刻的锅）
  ⇒ 空闲超过 4 天的环境，admin 必然登录失败（报错「密码已过期」）。

### 6. 同一 MySQL 服务端上的 DDL 咨询锁会互相阻塞

复刻后端的建表走 MySQL 咨询锁（`pkg/ddl/ddl.go`），锁键实现是 `kuboard-ddl-<sqlMode>`（**不含库名**）
⇒ 同服务端不同库的两个实例会互卡（实测部署实例的建表被本地测试实例卡了 4 分钟以上，
`processlist` 里显示 `User lock`）。
且进程被杀后若 TCP 假死，`GET_LOCK` 随会话存活 ⇒ 锁不释放，需在服务端 `KILL <id>`。
详见台账 ISSUE-101。
