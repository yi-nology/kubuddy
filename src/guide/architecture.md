---
title: 系统架构
---

# 系统架构

KuBuddy 控制台通过 HTTP 访问服务端，其他服务可以通过 Go SDK 访问只读 RPC。部署清单与文档在本仓。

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

## MCP 接入层（/mcp）

MCP 端点**不在 thrift IDL 里** —— 上游是 Spring AI 单独注册的，本仓同样在
路由装配阶段单独挂载（`router.go` 的 customizedRegister），因此它不参与
168 条 REST 路由的对打统计，单独有测试钉住。

| 层 | 位置 | 职责 |
| --- | --- | --- |
| 传输 | `biz/service/mcp.go` | Streamable HTTP：`initialize` / `tools/list` / `tools/call`，协议版本 `2025-03-26` |
| 鉴权 | 同上 | `Authorization: Bearer <AK>.<SK>` 或 `Kb-Access-Key`；密钥属于哪个用户，就以谁的身份执行 |
| 工具面 | `pkg/mcp/tools.go` | 41 个工具定义；按白名单 → RBAC → 审批门三道裁剪后才出现在 `tools/list` |
| 写路径 | `biz/service/mcp_tools_write.go` | 真正打 K8s apiserver 的写工具 |
| 变更计划 | `biz/service/change_plan.go` | 计划创建 / 追加 / 审批 / 一次性令牌 / 回滚，含崩溃恢复 |
| 限流 | `biz/service/mcp_ratelimit.go` | 单用户窗口限流 |

**为什么 MCP 要走同一套 RBAC**：Agent 的调用不是「系统身份」，而是「某个用户
用某把访问密钥调用」。授权、审计、回滚归属都挂在用户与密钥上 ——
不存在 Agent 专用超管通道，也不需要第二套权限模型。

细节见 [MCP 与 Agent](/kubuddy/guide/mcp.html)。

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

## Go SDK（kubuddy-sdk）

发布中心通过 NNS 发现 `kubuddy-rpc`，用限定范围的凭据请求 Deployment 缓存和运行中的 Pod 采样，再用自己的 Kubernetes 只读权限独立获取 Deployment。SDK 负责核对两份数据，调用方决定镜像准入规则。通用只读查询使用独立的机器账号。详见 [Go SDK 服务接入](/kubuddy/guide/sdk.html)。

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
