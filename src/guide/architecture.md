---
title: 系统架构
---

# 系统架构

KuBuddy 由三个独立仓组成，服务端与前端通过 HTTP 契约通信，部署清单与文档在本仓。

```
┌──────────────────┐        ┌─────────────────────┐
│  kubuddy-        │  HTTP  │  kubuddy-service    │
│  frontend        │ ─────► │  (Go / Hertz)       │
│  (Vue 3 控制台)  │ ◄───── │                     │
└──────────────────┘        └──────────┬──────────┘
                                        │ kubeconfig
                                        ▼
                               ┌─────────────────────┐
                               │  Kubernetes 集群     │
                               └─────────────────────┘
```

## 服务端（kubuddy-service）

Go 1.26 · Hertz。目录职责：

| 目录 | 职责 |
| --- | --- |
| `pkg/version/` | 版本真相源：产品版本（ldflags 注入）、上游基线、构建元信息 |
| `pkg/middleware/` | 请求中间件；品牌域名别名改写也在这里 |
| `pkg/route/` | Hertz 引擎装配与路由树 |
| `pkg/ddl/` | MySQL / PostgreSQL 的 DDL 与升级脚本（按版本目录） |
| `model/<域>/` | 数据模型与表结构（14 个域，316 个结构体） |
| `router/<域>/` | 路由注册（每个业务域一个文件，合计 168 条） |
| `biz/handler/<域>/` | HTTP handler（controller） |
| `biz/service/` | 业务服务：菜单、集群、K8s 资源、权限、审计、系统配置、备份 |
| `idl/<域>.thrift` | 接口契约（Thrift，14 个域级 IDL） |
| `idl/routes.meta.json` | 路由元数据：路径、权限、组件映射 |
| `tools/` | 差分台与契约探针脚本 |

### 菜单是后端下发的

控制台的**路由与菜单不写在前端**，而是服务端按「已接入集群的资源模型 + 权限」实时生成：

```
GET /api/login.kubuddy.cn/v4/login-menu
```

前端 `router/access.ts` 把它转成 vue-router 的动态路由。带来的直接后果：

- 接入新集群后，CRD 对应的菜单自动出现，不需要前端发版；
- 同一个账号在不同集群上看到的菜单可以不同（受权限约束）；
- 菜单里的资源类型是**数据**，不是代码分支。

### 品牌域名别名

服务端同时接受「契约域名」与「品牌域名」两套路径段：

| 形态 | 示例 |
| --- | --- |
| 契约域名（对打用，不变） | `/api/login.kuboard.cn/v4/login-menu` |
| 品牌域名（KuBuddy 自用） | `/api/login.kubuddy.cn/v4/login-menu` |

实现分两层：

- **路由层**（`biz/service/domain_alias.go`）：遍历 `h.Routes()` 补注册品牌域名的路由；
- **判定层**（`pkg/middleware/alias.go`）：中间件把品牌域名改写成契约域名。

为什么必须分两层：Hertz 在 `ServeHTTP` 入口用**原始路径**查路由树，
中间件里改写路径已经太晚 ⇒ 只做中间件会 404。

## 前端（kubuddy-frontend）

Vue 3 · Vite · TypeScript · Element Plus，pnpm workspace + turbo。

| 目录 | 职责 |
| --- | --- |
| `apps/web-ele/` | 唯一交付的控制台应用 |
| `packages/@core/` | 基础层：设计系统、UI 套件、偏好 |
| `packages/effects/` | 效果层：布局、请求、插件、通用 UI |
| `packages/` | 通用能力：stores / locales / types / utils |
| `internal/` | 构建与规范配置（vite / eslint / tsconfig / tailwind） |
| `scripts/` | 仓内工具与版本脚本 |

前端**不内置业务路由表**——它只消费后端下发的菜单（见上）。

## 站点与部署清单（kubuddy）

VuePress 2 静态站，承载官网、文档、版本页，以及 K8s 部署清单（`deploy/`）。

版本页由 `data/releases.json` 生成（`npm run gen:changelog`），
它是**跨仓版本矩阵**的单一真相源：每一行给出一次发布的三仓版本号，
据此可以确定部署清单该用哪个镜像 tag。

## 请求链路

```
浏览器
  → 服务端 /api/<domain>/v4/<path>
      → 中间件：品牌域名改写、鉴权、审计
      → handler：参数绑定与校验
      → service：业务逻辑 + K8s API 调用
      → 响应统一包装
```

响应体统一包装（`KuboardResponse`）是**对打契约的一部分**，
详见[对打契约](/kubuddy/guide/contract.html)。
