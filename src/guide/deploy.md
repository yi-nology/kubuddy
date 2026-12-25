---
title: 部署指南
---

# 部署指南

KuBuddy 的 K8s 部署清单在**本仓**的 `deploy/` 目录下，版本与官网同轨。

## 目录

| 路径 | 面向 | 内容 |
| --- | --- | --- |
| `deploy/k3s43/` | k3s 集群（10.60.226.43） | MySQL · 应用 PVC/Deployment · 播种 Pod · 浏览器（Playwright） |
| `deploy/k8s-home/` | home-k8s 集群（10.10.10.20） | 同上，另含分块投递与跳板机直投两套兜底通道 |

## 选择部署方式

- **二进制**。[服务端 v0.5.3 发布页](https://github.com/yi-nology/kubuddy-service/releases/tag/v0.5.3)提供 Linux AMD64、Linux ARM64 和 macOS ARM64 产物。下载后使用同页的 [SHA-256 校验文件](https://github.com/yi-nology/kubuddy-service/releases/download/v0.5.3/kubuddy-checksums.txt)核对所选文件。
- **容器**。多架构镜像为 `ghcr.io/yi-nology/kubuddy-service:v0.5.3`。可在镜像构建记录的附件中查看镜像清单和固定摘要的部署样例；Actions 附件有保留期限。过期后可用[渲染脚本](https://github.com/yi-nology/kubuddy-service/blob/v0.5.3/scripts/render-deploy-manifest.sh)和对应版本的镜像摘要重新生成样例。
- **控制台**。可从[控制台 v0.5.3 发布页](https://github.com/yi-nology/kubuddy-frontend/releases/tag/v0.5.3)下载 ZIP 与 SHA-256 校验文件，也可按[安装指南](/kubuddy/guide/quickstart.html)构建与服务端匹配的前端静态文件。

::: warning 使用部署样例前
样例包含环境相关的存储卷、命名空间和口令占位符。先按目标环境调整，配置数据库与服务发现，并使用 Secret 注入凭据。不要直接应用原始样例。
:::

从 v0.5.0 起使用 `-config /app/etc/config.yaml`。从旧版升级时同步更换 Deployment 命令并在 PVC 准备好新配置，详见[版本与升级](/kubuddy/guide/versions.html)。以下脚本适用于静态二进制和 PVC 部署。

## PVC 部署

本地镜像仓库需要认证、节点 SSH 不通 ⇒ **不用镜像**，改为：

> 静态二进制 + 前端 dist → 打成 tgz → `kubectl cp` 进 PVC → alpine 容器里解包执行

```
┌──────────────────┐  交叉编译   ┌─────────────────────┐  kubectl cp  ┌─────────────┐
│ kubuddy-service  │ ─────────► │ bin/kubuddy-service │ ───────────► │ PVC /app    │
│                  │            │ + public/           │              │ (alpine)    │
└──────────────────┘            └─────────────────────┘              └─────────────┘
                                                               │
                                                        Deployment 起 Pod 跑
```

## 路径不再写死

拆成三个仓之后，部署脚本不能再写死本机目录。脚本统一用环境变量解析三仓位置：

| 变量 | 含义 | 默认 |
| --- | --- | --- |
| `KUBUDDY_WORKSPACE` | 工作区根目录 | 脚本所在仓的上一级目录 |
| `KUBUDDY_SERVICE_DIR` | 服务端仓目录 | `${WORKSPACE}/kubuddy-service` |
| `KUBUDDY_FRONTEND_DIR` | 控制台仓目录 | `${WORKSPACE}/kubuddy-frontend` |
| `KUBUDDY_FRONTEND_DIST` | 控制台构建产物 | `${FRONTEND_DIR}/apps/web-ele/dist` |
| `KUBUDDY_BIN` | 交叉编译出的后端二进制 | `/tmp/kubuddy-service-linux-arm64` |

脚本会**先按规范名找、再按候选别名找**（`kuboard-web-vben` 是历史遗留的本地目录名），
所以老布局不设任何变量也能跑；新布局直接按 GitHub 仓名放即可。

## 标准流程

```bash
# 1. 交叉编译后端（在服务端仓里）
cd ../kubuddy-service
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 \
  go build -tags timetzdata -ldflags="-s -w -X github.com/yi-nology/kubuddy-service/pkg/version.version=$(git describe --tags --always --dirty)" \
  -o /tmp/kubuddy-service-linux-arm64 .

# 2. 构建控制台（在控制台仓里）
cd ../kubuddy-frontend
pnpm install && pnpm build:ele

# 3. 部署（本仓）
cd ../kubuddy
bash deploy/k3s43/deploy.sh apply
```

`deploy.sh` 有三个子命令：

| 子命令 | 做什么 |
| --- | --- |
| `bundle` | 只组包（bin + public + etc + certs → `/tmp/kuboard-bundle.tgz`），并打印 sha256 |
| `apply` | 组包 + 部署 + 播种 + 等就绪 + 自检 |
| `status` | 看 Pod / Service / Deployment / PVC 与最近日志 |

## 环境差异

| | k3s43 | k8s-home |
| --- | --- | --- |
| 上下文 | `k3s43` | `prod-home` |
| 节点 | 三台 aarch64 | 调度由 local-path PV 亲和决定，无钉死（现役应用卷 PV 在 rpi5-023；MySQL 钉 rpi5-023） |
| NodePort | 30893 / 30894 | 30893 / 30894 |
| 投递通道 | `kubectl cp` | `kubectl cp` + 分块 + 跳板机 HTTP 直投兜底 |

两个环境跑的是**同一份清单语义**，差异只在上下文与投递通道。

## 几个必须注意的点

::: warning 重发是覆盖式只增不删，不删旧文件
前端产物整包覆盖解压到 `/app/public`（只增不删）：整目录替换会删掉旧的哈希分包，
已加载过旧 `index.html` 的浏览器在动态导入时立刻 404（43 环境实测踩过）。旧哈希分包
留在原地不影响新版（新 `index.html` 只引用自己那批哈希），需要时按引用图清理：

```bash
bash deploy/k8s-home/prune_public.sh           # 只出清单（dry-run）
bash deploy/k8s-home/prune_public.sh --apply   # 备份 + 删除 + 复核
```
:::

::: warning 重发后要显式重启
重发时新包是在**已运行的 Pod 里**被替换的：Linux 上运行中进程仍持有旧 inode，
只做 `rollout status` 会立刻返回绿、实际还在跑旧二进制。
脚本因此显式执行一次 `rollout restart`。
:::

::: warning 自检用 /ping，不要用带鉴权的接口
`/ping` 免鉴权；用带鉴权的接口探活会返回 401，被误判成「部署失败」。
:::

::: warning 凭据管理
使用 Secret 引用或外部密钥管理。清单中的口令占位符需要在部署时注入，请勿把真实口令提交进仓库。
:::

## 运行态命名：哪些跟着改了、哪些没动

改名分两步：`kuboard-go` → `kubuddy`（2026-12-02，43 环境）→ `kubuddy-service`（2026-12-06，随服务端仓名统一）。

| 标识 | 值 | 状态 |
| --- | --- | --- |
| Deployment / Pod 标签 / Service | `kubuddy-service` / `app: kubuddy-service` / `kubuddy-service` | **已改**（每一步都是删旧建新：起新 Pod → 切 Service 选择器 → 删旧 Service 建新 Service → 删旧 Deployment；Service 换名有 1–2 秒空窗，不是原地 update） |
| 容器名 | `kubuddy-service` | **已改**（两个环境的清单都改；容器名只是 Pod 内的本地标识，不影响 Service 路由） |
| 命名空间 | `kuboard` | **不动**：改名是新建对象而非就地更新，旧对象残留会与 NodePort 抢端口 |
| 容器内二进制路径 | `/app/bin/kubuddy-service` | **已改**（2026-12-06 换装）：动它要连 PVC 里的文件一起换，旧 `/app/bin/kuboard-go` 留在卷上可回滚 |
| 数据库名 / 表前缀 | `kuboard` / `kb_` | **不动**：表前缀是对打契约的一部分（见[对打契约](/kubuddy/guide/contract.html)），改了就静默搬空数据 |

两个环境的落地状态不同：

| 环境 | 清单 | 线上 |
| --- | --- | --- |
| `deploy/k8s-home/`（prod-home） | `kubuddy-service` | **已下发**（2026-12-06，Pod 进程与卷内二进制均为 `kubuddy-service`） |
| `deploy/k3s43/`（k3s43） | `kubuddy-service` | **未下发**：2026-12-06 从本机用 `kubectl --context k3s43` 探测连不上（TLS 前即超时），线上实际档位未核验。下发前必须先删旧 Deployment，否则与旧对象抢同一个 RWO PVC 与 NodePort 30893 |

换句话说：**应用对象改名，命名空间、卷内路径与库表口径不动**——既拿到新名字，也不动数据与对打能力。
