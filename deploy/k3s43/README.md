# 部署到 43 环境（k3s43 = 10.60.226.43）

## 目标

把 kubuddy-service **最新后端**（含本轮全部修复）+ kubuddy-frontend 控制台 dist 部署进
43 集群：ubuntu-2404-k3s 三台 aarch64（master01/worker01/worker02，v1.32.5，
**节点无 taint**），kubectl 上下文 `k3s43`，ssh 别名 `k3s43`。

## 与 deploy/k8s-home 的差异

| | k8s-home（prod-home） | k3s43（本套件） |
|---|---|---|
| 上下文 | prod-home | **k3s43** |
| 节点钉死 | rpi5-022 / rpi5-023 | **不钉死**（三台等价、无 taint；local-path 随调度绑定） |
| NodePort | 30893/30894 | 同（43 集群实测空闲） |
| 入口 | http://10.10.10.22:30893 | **http://10.60.226.43:30893** |
| MySQL | 集群内 mysql:8.0（口令部署期注入，见下） | 同（全新库，应用首启自跑 DDL+种子） |

投递通道与 home 相同：静态二进制（-tags timetzdata，alpine 无 tzdata）+ dist
→ tgz → kubectl cp 进 PVC。43 是局域网（RTT 5ms），整包 cp 可直连；若断流用
`CTX=k3s43 bash deploy/k8s-home/push_bundle.sh`（分块+sha256）兜底。

## 部署期口令注入（公开仓改造后必读）

本仓已转公开，**清单里不落真口令**：

| 占位符 | 含义 | 出现在 |
|---|---|---|
| `__KB_MYSQL_ROOT_PASSWORD__` | MySQL root 口令 | `00-mysql.yaml` |
| `__KB_MYSQL_APP_PASSWORD__` | 应用库口令（DB_PASSWORD / MYSQL_PASSWORD） | `00-mysql.yaml`、`10-kuboard.yaml` |

真值只在本机，取值顺序：**环境变量 → 本机文件** `~/.kb-local/mysql.env`：

```bash
KB_MYSQL_ROOT_PASSWORD=...
KB_MYSQL_APP_PASSWORD=...
```

`deploy.sh apply` 会调 `deploy/secret-render.sh` 把占位符渲染成真值后再 apply；
**取不到口令就直接中止**，绝不把占位符原样下发（那会让应用拿
"<SET-AT-DEPLOY-TIME>" 当口令连库 ⇒ MySQL 1045，而 rollout 仍是绿的，
报错现场与故障完全不搭 —— 2026-12-12 实测踩到）。

⚠️ `kb-orig`（原版 Kuboard）与 KuBuddy **共用同一 MySQL 与同一个 `kuboard` 账号**
（库名不同：`kuboard` / `kuboard_orig`）⇒ 轮换口令时两边必须同步改，
否则原版会一起断。轮换步骤见
`kubuddy-service/deploy/k8s-home/README.md`（2026-12-12 已整组轮换过一次：
旧口令出现在公开 git 历史里，现已作废）。

## 运行态命名（两次改名，第二次**尚未下发**）

应用对象经历过两次改名，每次都是**删旧建新**（Service 换名有 1–2 秒空窗），不是原地 update：

| 标识 | 最初 | 2026-12-02 起 | 现在清单里的值 | 说明 |
| --- | --- | --- | --- | --- |
| Deployment | `kuboard-go` | `kubuddy` | `kubuddy-service` | 先建新对象、切 Service 选择器、再删旧对象 |
| Pod 标签 / selector | `app: kuboard-go` | `app: kubuddy` | `app: kubuddy-service` | Service 选择器同步 |
| Service | `kuboard` | `kubuddy` | `kubuddy-service` | NodePort 30893/30894 原样带过来（改选择器 → 删旧 → 建新） |
| 容器名 | `kuboard` | `kubuddy` | `kubuddy-service` | |
| 命名空间 | `kuboard` | **不动** | **不动** | 动命名空间等于新建对象，旧对象残留会抢 NodePort |
| PVC / 卷内文件名 | `kuboard-app` / `/app/bin/<二进制>` | 同左 | `kuboard-app` / `/app/bin/kubuddy-service` | PVC 不动（动它要迁数据）；二进制文件名由组包步骤书写 |
| 数据库名 / 表前缀 | `kuboard` / `kb_` | **不动** | **不动** | 表前缀是对打契约的一部分 |

⚠️ **第三次改名（`kubuddy` → `kubuddy-service`）只在清单里落地，尚未在 43 下发**——
2026-12-06 从本机探测 43（`kubectl --context k3s43`）连不上（TLS 前就 context deadline exceeded），
所以线上实际处于哪一档**未核验**。下发前必须先删旧对象：新 Deployment 与旧对象共用 RWO PVC
`kuboard-app` 与 NodePort 30893，并存会互相抢；`deploy.sh` 已内置预检，
检测到旧名 Deployment 仍在运行会直接中止（退出码 3）并打印处置顺序。

## 用法

```bash
# 1) 交叉编译（在 kubuddy-service 仓）
#    两套版本变量都要注入：pkg/version（版本/诊断）与 oekit/core/version
#    （/metrics 的 app_build_info{commit,branch,build_time}，不注入恒为 unknown）。
MOD=github.com/yi-nology/kubuddy-service
COMMIT=$(git rev-parse --short HEAD); BRANCH=$(git rev-parse --abbrev-ref HEAD)
BT=$(date -u +%Y-%m-%dT%H:%M:%SZ); VER=$(git describe --tags --always 2>/dev/null || echo v0.3.16)
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -tags timetzdata \
  -ldflags "-s -w \
    -X $MOD/pkg/version.version=$VER -X $MOD/pkg/version.commit=$COMMIT -X $MOD/pkg/version.buildTime=$BT \
    -X github.com/oekit/core/version.Version=$VER -X github.com/oekit/core/version.BuildCommit=$COMMIT \
    -X github.com/oekit/core/version.BuildBranch=$BRANCH -X github.com/oekit/core/version.BuildTime=$BT" \
  -o /tmp/kubuddy-service-linux-arm64 .

# 2) 部署（组包+播种+等就绪+自检）
bash deploy/k3s43/deploy.sh apply

# 3) 状态
bash deploy/k3s43/deploy.sh status
```

访问：`http://10.60.226.43:30893`（`admin` / 口令已按本环境策略改为自定义口令，DDL 默认的 `Kuboard123` 已失效且不再写入仓内）。

> ⚠️ **2026-12-06 状态：改名后的下发未完成 —— 卡在环境侧，不在代码侧。**
> 当时旧 `Deployment/kubuddy` 与旧 `Service/kubuddy` 已按守卫要求删除，新
> `Deployment/kubuddy-service` 已创建，但应用包还没送进 PVC（`kubectl cp` 断在 TLS 层），
> Pod 处于 CrashLoopBackOff；**随后 43 站点上联整段不可达**：`10.60.226.43` 从本机与内网办公侧
> （`node31`，网关 `10.10.30.254`/`10.10.30.250` 均在线）实测都是 100% 丢包、6443 closed。
> 站点恢复后一条命令即可收口：
>
> ```bash
> bash deploy/k3s43/deploy.sh apply     # 打包 → 分块续传（断链可重跑续传）→ 重启 → 自检
> ```
>
> 卷上的旧二进制 `/app/bin/kuboard-go` 与 `public/index.html.bak-*` 保留，可回滚。
## 集群自导入（kubuddy 管理 43 集群自身）——已做（2026-11-23）

导入结果：**uid `a1nexfdjki68`** / 名称 `k3s43` / apiServer `https://10.60.226.43:6443`
/ 导入状态 `success` / 健康状态 `ready`。

凭据走**专用 SA + 长期 token**（不共用 k3s admin 证书）：

```bash
# 1) SA + 长期 token secret（legacy service-account-token ⇒ 不过期、可吊销）
kubectl --context k3s43 -n kuboard apply -f - <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: kuboard-admin, namespace: kuboard}
---
apiVersion: v1
kind: Secret
metadata:
  name: kuboard-admin-token
  namespace: kuboard
  annotations:
    kubernetes.io/service-account.name: kuboard-admin
type: kubernetes.io/service-account-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: kuboard-admin}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: kuboard-admin, namespace: kuboard}]
YAML

# 2) 登录拿 accessToken，再 POST /api/cluster.kuboard.cn/v4/cluster
#    importType=kubeconfig ⇒ importSecretInfo = {"certificateAuthorityData":"<CA b64>","token":"<SA token>"}
#    apiServerUrl=https://10.60.226.43:6443（apiserver 证书 SAN 含该 IP ⇒ 可严格校验 CA）
```

CA 从 master01 的 `/etc/rancher/k3s/k3s.yaml` 取（用 hostPath 挂载的临时 Pod 读，**不依赖 ssh**）。

## 集群内浏览器测试台——已做（2026-11-23）

`20-browser.yaml`：chromium 149 + ChromeDriver 149 的镜像 `kuboard-browser:chromium`，
NodePort **30222** 暴露 CDP。集群内**没有 DNS 出网**（`mirrors.aliyun.com` 直接
`bad address`）⇒ 镜像只能本地构建后离线灌进节点 containerd。

```bash
# 本机构建（含 chromium）
docker build -t kuboard-browser:chromium /tmp/kb-browser-build

# 离线导入节点 containerd（ssh 不通时的唯一通道）
bash deploy/k3s43/import_image.sh kuboard-browser:chromium

# 起测试台
kubectl --context k3s43 apply -f deploy/k3s43/20-browser.yaml
```

`import_image.sh` 的通道：`docker save | gzip` → `kubectl cp` 进导入 Pod → 节点内
`k3s ctr images import`（导入 Pod 挂宿主 `/run/k3s/containerd` + `/usr/local/bin/k3s`）。
352MB 包 **7 秒**传完，导入 15 秒。

从 Mac 用 playwright 驱动集群内 chromium（验证 UI 用）：

```bash
NODE_PATH=/opt/homebrew/lib/node_modules node your-script.js   # connectOverCDP('http://10.60.226.43:30222')
```

## 本轮修掉的两个 UI 口径缺陷（2026-11-23）

1. **集群列表时间偏 8 小时**：后端 `clusterFormatTime` 先取 `t.UTC()`（把 DB 读出的
   本地字段换成 UTC 字段）再贴 +08 标签 ⇒ 14:35 显示成「8 小时前」。仓库里
   `diagnostics.dbInstant` / `auth.authDBTime` 已有正确口径（直接用本地字段重贴时区），
   `clusterFormatTime` 没跟上。已按同口径修正 + 回归测试
   (`biz/service/cluster_time_test.go`，变异验证：旧实现下必红)。
2. **集群状态恒显示「未知」**：后端按原版 `status.setStatus(cacheHealthStatus)` 把健康
   状态放在 `status.status`，前端却读 `row.status.healthStatus` ⇒ 取不到值。
   已改为 `status.status`（保留 `healthStatus` 兜底）。

## 多端登录（已开，2026-11-23）

排查 UI 时若用另一个客户端登录，会把**用户自己的会话踢掉**（单会话登录 ⇒
401 `[StaleLogin]`）。已把系统配置 `ConfigLogin.allowMultipleLogins` 置 true：

```bash
# 口令从本机注入文件取，不落命令行历史
source ~/.kb-local/mysql.env
MYSQL_POD=$(kubectl --context k3s43 -n kuboard get pod -l app=mysql \
  -o jsonpath='{.items[0].metadata.name}')
kubectl --context k3s43 -n kuboard exec "$MYSQL_POD" -- \
  mysql -ukuboard -p"$KB_MYSQL_APP_PASSWORD" kuboard -e \
  "UPDATE kb_system_config SET value = JSON_SET(value, '$.allowMultipleLogins', true) WHERE name='ConfigLogin'"
```

⚠️ 该值有**进程内读缓存**（`pkg/sysconf` 的 `Store.raw`）⇒ 改库后必须
`kubectl rollout restart deploy/kubuddy-service` 才生效。
⚠️ 会话有效期 `sessionTimeoutInMinutes=30` ⇒ 排查超过 30 分钟或 pod 重启后，
自己的会话会失效，需重新登录（**不会**影响用户那边的会话）。

## 踩坑（43 环境特有）

1. **集群 Pod 无 DNS 出网** ⇒ 任何 `apk add` / 拉镜像的方案都不成立，只能离线灌镜像。
2. **新版 chromium headless 不认 `--remote-debugging-address`** ⇒ DevTools 只绑
   `127.0.0.1` ⇒ 用容器内 python3 做一层 TCP 中继（0.0.0.0:9223 → 127.0.0.1:9222）。
3. **hostPath 挂宿主文件不能用 `subPath`** ⇒ kubelet 报
   `failed to prepare subPath for volumeMount`；直接挂文件（type: File）+ readOnly 即可。
4. **kubuddy 是单会话登录**：用别的客户端（curl）再登录一次，会把浏览器里的会话踢掉
   （前端报 500 `[StaleLogin]`）。排查 UI 时别同时用 curl 登录。
5. **ssh 到节点时通时不通**（ProxyJump 10.44.129.215）⇒ 一切通道走 kubectl API 更稳。

## 尚未做（下一步候选）

- 浏览器测试台只跑通了 CDP + 集群内 UI 校验，**还没接 Playwright 用例集**（可把
  home 环境的用例迁过来）。
- `20-browser.yaml` 的 chromium 镜像只灌到 master01（无镜像仓库）⇒ 其他节点要用得
  逐节点导入。

