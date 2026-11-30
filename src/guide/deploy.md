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

## 部署模型：不走镜像仓库

本地镜像仓库需要认证、节点 SSH 不通 ⇒ **不用镜像**，改为：

> 静态二进制 + 前端 dist → 打成 tgz → `kubectl cp` 进 PVC → alpine 容器里解包执行

```
┌──────────────┐  交叉编译   ┌────────────┐  kubectl cp  ┌─────────────┐
│ kubuddy-     │ ─────────► │ bin/kubuddy│ ───────────► │ PVC /app    │
│ service      │            │ + dist/    │              │ (alpine)    │
└──────────────┘            └────────────┘              └─────────────┘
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
| `KUBUDDY_BIN` | 交叉编译出的后端二进制 | `/tmp/kubuddy-linux-arm64` |

脚本会**先按规范名找、再按候选别名找**（`kuboard-go` / `kuboard-web-vben` 是历史遗留的本地目录名），
所以老布局不设任何变量也能跑；新布局直接按 GitHub 仓名放即可。

## 标准流程

```bash
# 1. 交叉编译后端（在服务端仓里）
cd ../kubuddy-service
GOOS=linux GOARCH=arm64 CGO_ENABLED=0 \
  go build -tags timetzdata -ldflags='-s -w' \
  -o /tmp/kubuddy-linux-arm64 .

# 2. 构建控制台（在控制台仓里）
cd ../kubuddy-frontend
pnpm install && pnpm build:ele

# 3. 部署（本仓）
cd ../kubuddy-site
bash deploy/k3s43/deploy.sh apply
```

`deploy.sh` 有三个子命令：

| 子命令 | 做什么 |
| --- | --- |
| `bundle` | 只组包（bin + public + conf + certs → `/tmp/kuboard-bundle.tgz`），并打印 sha256 |
| `apply` | 组包 + 部署 + 播种 + 等就绪 + 自检 |
| `status` | 看 Pod / Service / Deployment / PVC 与最近日志 |

## 环境差异

| | k3s43 | k8s-home |
| --- | --- | --- |
| 上下文 | `k3s43` | `prod-home` |
| 节点 | 三台 aarch64 | rpi5-022（应用）/ rpi5-023（数据库） |
| NodePort | 30893 / 30894 | 30893 / 30894 |
| 投递通道 | `kubectl cp` | `kubectl cp` + 分块 + 跳板机 HTTP 直投兜底 |

两个环境跑的是**同一份清单语义**，差异只在上下文与投递通道。

## 几个必须注意的点

::: warning 重发必须整目录替换前端
两套前端产物的目录布局不同（`js/ + css/ + jse/` 与 `assets/`），
不可混搭、不可只换 `index.html`（引用路径会失配 ⇒ 404）。
重发时脚本会先 `rm -rf public` 再解包。
:::

::: warning 重发后要显式重启
重发时新包是在**已运行的 Pod 里**被替换的：Linux 上运行中进程仍持有旧 inode，
只做 `rollout status` 会立刻返回绿、实际还在跑旧二进制。
脚本因此显式执行一次 `rollout restart`。
:::

::: warning 自检用 /ping，不要用带鉴权的接口
`/ping` 免鉴权；用带鉴权的接口探活会返回 401，被误判成「部署失败」。
:::

::: danger 清单里的凭据是明文
`deploy/*/00-mysql.yaml` 里的数据库口令是明文，**仅适用于开发/测试集群**。
生产部署请用 Secret 引用或外部密钥管理，不要把真实口令提交进仓库。
:::

## 运行态命名为什么没跟着改名

清单里的这些标识**故意保持原样**：

| 标识 | 值 | 为什么不动 |
| --- | --- | --- |
| 命名空间 | `kuboard` | 改名会新建对象而非就地更新，旧对象残留会与 NodePort 抢端口 |
| Deployment / Service | `kuboard-go` / `kuboard` | 同上；改名需要先删旧对象，是一次真实的部署变更 |
| 容器内二进制路径 | `/app/bin/kuboard-go` | 同上；产物本身已改名（`kubuddy`），由组包步骤落成旧名 |
| 数据库名 / 表前缀 | `kuboard` / `kb_` | **表前缀是对打契约的一部分**（见[对打契约](/kubuddy-site/guide/contract.html)），改了就静默搬空数据 |

换句话说：**产品面改名，运行态标识不动**。这既保住在跑的部署，也保住对打能力。
