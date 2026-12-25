---
title: 五分钟上手
---

# 五分钟上手

本文带你从零跑起一套 KuBuddy，并把第一个 Kubernetes 集群接进来。

## 0. 前置

| 依赖 | 版本 | 说明 |
| --- | --- | --- |
| Go | 1.27.4 或更高版本 | v0.5.3 服务端构建，具体工具链见服务端 go.mod |
| Node.js | 22.x（见前端仓 `.node-version`） | 前端构建 |
| pnpm | 前端仓 `packageManager` 声明的版本 | 前端依赖管理 |
| MySQL / PostgreSQL | 5.7+ / 13+ | 元数据存储 |
| kubectl | 与目标集群版本匹配 | 集群接入 |

## 1. 拉起服务端

```bash
git clone --branch v0.5.3 https://github.com/yi-nology/kubuddy-service.git
cd kubuddy-service
make build
```

`make build` 会用 `git describe` 派生版本号并注入二进制：

```makefile
VERSION ?= $(shell git describe --tags --always --dirty)
LDFLAGS := -s -w -X github.com/yi-nology/kubuddy-service/pkg/version.version=$(VERSION)
```

产物是 `bin/kubuddy`（`BINARY ?= kubuddy`）。

### 配置

以 [etc/config.yaml](https://github.com/yi-nology/kubuddy-service/blob/v0.5.3/etc/config.yaml) 为模板，在本机配置数据库连接。数据库需要提前创建，并授予应用用户建表和升级所需的权限。环境变量可覆盖文件中的值。数字和布尔值请使用原生 YAML 类型。

```yaml
server:
  port: 9090
database:
  driver: mysql
  url: "jdbc:mysql://127.0.0.1:3306/kubuddy"
  user: kubuddy
```

### 启动与首启

通过环境变量 `DB_PASSWORD` 提供数据库密码。在首次启动前设置 `KUBOARD_ADMIN_DEFAULT_PASSWORD`，登录后请更改管理员密码并移除该环境变量。

```bash
./bin/kubuddy -config etc/config.yaml
```

首次启动会自动执行 DDL 与种子数据，并创建默认管理员账号。
数据库连不上时日志里会明确指出是哪一个配置项。

## 2. 安装控制台前端

从[控制台 v0.5.3 发布页](https://github.com/yi-nology/kubuddy-frontend/releases/tag/v0.5.3)下载 [ZIP](https://github.com/yi-nology/kubuddy-frontend/releases/download/v0.5.3/kubuddy-frontend-v0.5.3.zip) 和 [SHA-256 校验文件](https://github.com/yi-nology/kubuddy-frontend/releases/download/v0.5.3/kubuddy-frontend-v0.5.3.zip.sha256)。首次安装时在服务端仓库的根目录执行以下命令，确保 `public/` 为空。升级已有部署时先备份旧目录，验证新版本后再切换。

```bash
shasum -a 256 -c kubuddy-frontend-v0.5.3.zip.sha256 &&
  unzip kubuddy-frontend-v0.5.3.zip -d public
```

### 从源码构建

也可以在工作区根目录重新构建同版本控制台。

```bash
git clone --branch v0.5.3 https://github.com/yi-nology/kubuddy-frontend.git
cd kubuddy-frontend
pnpm install --frozen-lockfile
pnpm build:ele
```

产物在 `apps/web-ele/dist`。把它拷进服务端托管的静态目录：

```bash
mkdir -p ../kubuddy-service/public
cp -R apps/web-ele/dist/. ../kubuddy-service/public/
```

服务端会同时提供 API 与控制台静态资源。

::: tip 前端仓提供了一键脚本
`tools/deploy_fe.sh` 会跑完类型门、静态门、图标注册门再构建并投递，
路径用环境变量配置（`KUBUDDY_WORKSPACE` / `KUBUDDY_SERVICE_DIR` / `KUBUDDY_PUBLIC`），
不再写死本机路径。
:::

## 3. 接第一个集群

1. 浏览器打开 `http://<服务端地址>:9090`，用首次启动时设置的管理员密码登录。
2. 进入「集群管理 → 新建集群」，粘贴目标集群的 kubeconfig。
3. 保存后 KuBuddy 会连接集群、拉取资源模型（含 CRD），并生成该集群的菜单。
4. 回到首页，集群卡片、节点与 Pod 分布、资源计数会陆续出现。

::: warning kubeconfig 敏感
kubeconfig 含集群凭据，等同于集群管理员权限。请勿提交进版本库，
生产环境请改用最小权限账号 + 独立命名空间。
:::

## 4. 常用命令

```bash
# 服务端
make build                # 构建（注入版本号）
make test                 # 单元测试
make vet                  # go vet
make fmt                  # gofmt
make version-check        # 版本号一致性门禁
make changelog            # 重新生成 CHANGELOG.md
make docker               # 打镜像

# 前端
pnpm lint                 # oxlint + oxfmt + stylelint
pnpm check:type           # vue-tsc 类型检查
pnpm run build:ele        # 生产构建
pnpm run check:version    # 版本号一致性门禁
```

## 下一步

- [Go SDK 服务接入](/kubuddy/guide/sdk.html)
- 部署到 Kubernetes： [部署指南](/kubuddy/guide/deploy.html)
- 理解两套版本号： [版本与升级](/kubuddy/guide/versions.html)
- 兼容边界： [对打契约](/kubuddy/guide/contract.html)
