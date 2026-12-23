---
home: true
title: 首页
heroText: KuBuddy
heroImage: /logo.svg
tagline: Kubernetes 多集群管控平台 —— 资源、权限、审计一处收敛，Agent 变更必经审批
actions:
  - text: 五分钟上手
    link: /guide/quickstart.html
    type: primary
  - text: 部署指南
    link: /guide/deploy.html
    type: secondary
  - text: 版本发布记录
    link: /changelog/
    type: secondary
features:
  - title: 多集群统一视图
    details: 集群列表、节点与 Pod 分布、工作负载与服务拓扑集中在一屏；集群接入后资源模型自动展开，含自定义资源（CRD）。
  - title: 资源全生命周期
    details: 工作负载、配置、存储、服务、CRD 的查看 / 编辑 / 创建 / 删除，以及跨集群的 YAML 导入导出。
  - title: Helm 一体化
    details: 仓库管理、Chart 市场、在线安装、Release 视图、回滚与升级，事件流与 Helm 原生事件对齐。
  - title: 权限与审计
    details: 用户、用户组、角色三级模型；集群与命名空间维度授权；MFA 自助绑定；操作审计按资源 / 集群 / 命名空间检索，容器日志流同样落审计。
  - title: 运维健康度
    details: 集群健康检查、系统配置、许可证、备份恢复与异常工作负载聚合，首页直接给出需要处理的事。
  - title: Agent 可治理
    details: 内置 MCP 服务端，41 个工具；写操作默认对 Agent 隐藏，只能走「提议 → 审批 → 执行 → 审计 → 回滚」。
---

<div class="home-punch"><strong>「KuBuddy 是 Kuboard v4 的 Go 复刻与演进版」</strong>—— 对打契约与上游完全一致，路由、菜单、资源模型逐条对齐；品牌、版本体系与发布链路全部独立。</div>

<div class="home-install"><span class="prompt">▸</span>git clone --branch v0.5.0 https://github.com/yi-nology/kubuddy-service.git && cd kubuddy-service && make build</div>

<div class="home-links">
  <a class="chip" href="/kubuddy/guide/quickstart.html">五分钟上手</a>
  <a class="chip" href="/kubuddy/guide/architecture.html">系统架构</a>
  <a class="chip" href="/kubuddy/guide/deploy.html">部署指南</a>
  <a class="chip" href="/kubuddy/guide/versions.html">版本与升级</a>
  <a class="chip" href="/kubuddy/guide/sdk.html">Go SDK 服务接入</a>
  <a class="chip" href="/kubuddy/guide/mcp.html">MCP 与 Agent</a>
  <a class="chip" href="/kubuddy/guide/contract.html">对打契约</a>
  <a class="chip" href="/kubuddy/changelog/">版本发布记录</a>
  <a class="chip chip-ai" href="https://github.com/yi-nology/kubuddy-service">服务端 GitHub &#8599;</a>
</div>

## 代码与文档

服务端、控制台和官网使用同一产品版本号。Go SDK 的标签以 `go/` 开头。

| 仓 | 内容 | 技术栈 |
| --- | --- | --- |
| [yi-nology/kubuddy-service](https://github.com/yi-nology/kubuddy-service) | 服务端：路由与菜单下发、集群接入、资源模型、权限与审计 | Go · Hertz |
| [yi-nology/kubuddy-frontend](https://github.com/yi-nology/kubuddy-frontend) | 控制台前端 | Vue 3 · Vite · TypeScript · Element Plus |
| [yi-nology/kubuddy-sdk](https://github.com/yi-nology/kubuddy-sdk) | [只读查询与部署核对](/kubuddy/guide/sdk.html)、REST 和 MCP | Go · Kitex |
| [yi-nology/kubuddy](https://github.com/yi-nology/kubuddy)（本仓） | 官网 · 文档 · 版本页 · K8s 部署清单 | VuePress |

<div class="home-table-note">版本号唯一真相源是 <strong>git tag</strong>：打 tag 即发布，CHANGELOG 自动生成，一致性有门禁守。</div>

## 能力一览

| 能力域 | 覆盖内容 |
| --- | --- |
| 集群 | 集群列表 / 创建 / 编辑 / 详情、跨集群 YAML 导入导出、集群版本调整、Addon 市场 |
| 资源 | 工作负载、Pod、服务、配置、存储、命名空间、事件，以及任意 CRD 的列表 / 详情 / 编辑 / 创建 |
| 观测 | 集群概览、节点与 Pod 分布图、资源计数、异常工作负载、最近事件、Pod 日志与终端 |
| Helm | 仓库管理、Chart 市场、Release 安装 / 查看 / 回滚 / 升级、Helm 事件 |
| 权限 | 用户、用户组、角色；集群与命名空间授权；MFA 绑定与解绑 |
| 审计 | 审计事件检索、审计策略、容器日志流审计 |
| 运维 | 系统配置、健康检查、许可证、备份与恢复 |
| 服务接入 | 通过 NNS 发现只读 RPC，核对 Deployment、缓存与运行镜像，支持多服务独立授权 |
| Agent | MCP 端点与访问密钥、41 个工具、变更计划审批、一次性令牌、计划回滚、Prometheus 查询、Pod exec 策略 |

## Agent 能动手，也收得住

KuBuddy 内置 MCP 服务端（Streamable HTTP）。**读操作直接放行，写操作必须过闸** ——
Agent 对集群的每次变更，都落在这条闭环上：

```
提议 ──► 审批 ──► 执行 ──► 审计 ──► 回滚
```

1. **提议** —— Agent 建变更计划，逐步追加，每步先 dry-run；
2. **审批** —— 人在「Agent 变更审批」里看到要改什么，按全部或部分批准；
3. **执行** —— 只有一次性令牌（限时、仅本人、只能消费一次）能执行；
4. **审计** —— 每次写操作留痕，按会话 / 访问密钥归因；
5. **回滚** —— 已执行的计划可一键回滚，只回滚真正写过的步骤。

写工具在强制审批模式下**对 Agent 不可见**，`tools/list` 只返回只读与计划工具 ——
「能看到什么」本身就是权限的投影。

详见 [MCP 与 Agent](/kubuddy/guide/mcp.html)。

## 快速开始

```bash
# 1. 服务端
git clone --branch v0.5.0 https://github.com/yi-nology/kubuddy-service.git
cd kubuddy-service
make build                       # 产出 bin/kubuddy
# 配置数据库与初始管理员密码后启动，详见五分钟上手
./bin/kubuddy -config etc/config.yaml

# 2. 在另一个终端，回到工作区根目录构建控制台
git clone --branch v0.5.0 https://github.com/yi-nology/kubuddy-frontend.git
cd kubuddy-frontend
pnpm install && pnpm build:ele   # 产出 apps/web-ele/dist
```

前端产物拷进服务端的 `public/` 即可由服务端一并托管。完整步骤见
[五分钟上手](/kubuddy/guide/quickstart.html)。

## 为什么值得独立出来

- **对打能力零损失**：路径、表前缀、协议符号与上游 Kuboard v4 逐条对齐，
  差分台可以持续与原版并跑比对 —— 详见[对打契约](/kubuddy/guide/contract.html)。
- **版本语义分离**：KuBuddy 自己的产品版本与上游 Kuboard v4 基线版本**两个数字、两种语义**，
  不再互相冒充 —— 详见[版本与升级](/kubuddy/guide/versions.html)。
- **发布链路闭环**：tag 驱动、CHANGELOG 自动生成、版本一致性门禁、CI 全绿才可发。
