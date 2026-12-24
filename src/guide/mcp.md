---
title: MCP 与 Agent
---

# MCP 与 Agent

KuBuddy 内置 MCP 服务端。Agent 既能读集群，也能**提议**变更 ——
但写操作默认对它不可见：每次变更都要走「提议 → 审批 → 执行 → 审计 → 回滚」。

这不是另做一套接口，而是加在完整管理台之上的一层门禁 ——
底层仍是同一套 K8s 资源模型、同一套 RBAC、同一套审计。

## 一、端点与协议

| 项 | 值 |
| --- | --- |
| 端点 | `POST /mcp`（Streamable HTTP） |
| 协议版本 | `2025-03-26` |
| serverInfo | `kubuddy` / `1.0.0` |
| 鉴权 | `Authorization: Bearer <AK>.<SK>`，或 `Kb-Access-Key: <AK>.<SK>` |
| 默认状态 | **关闭** —— 返回 404 + `MCP endpoint is disabled`（JSON-RPC `-32001`） |

`Bearer ` 前缀**大小写敏感**；凭据缺失时返回 401 并给出
`Authentication required: provide Authorization: Bearer <AK>.<SK> or Kb-Access-Key header`。

## 二、三步打开

### 1. 打开开关

控制台「系统管理 → 系统配置 → MCP Server」页签，把开关打开并保存。

关闭状态下 `/mcp` 是 404，不是 403 —— 端点对未启用它的部署**不存在**。

### 2. 签发访问密钥

「个人中心 → 访问密钥 → 新增访问密钥」。创建后得到一对 `<AK>.<SK>`，
**secret 只在创建时可见**，之后不再回显。

Agent 的每次调用都以这把密钥的身份执行，因此它看到什么、能改什么，
与这把密钥所属用户的 RBAC 完全一致 —— 不存在「Agent 专用超管通道」。

### 3. 配置客户端

```json
{
  "mcpServers": {
    "kubuddy": {
      "type": "http",
      "url": "http://<服务端地址>:9090/mcp",
      "headers": {
        "Authorization": "Bearer <AK>.<SK>"
      }
    }
  }
}
```

::: tip 先用只读工具验通
连上后先调 `list_clusters`：返回集群列表即说明鉴权与网络都通了。
调不通时先看 401（凭据）还是 404（开关没开），这两类问题都不用看日志。
:::

## 三、工具面

共 **41 个工具定义**，分三类：

| 类别 | 数量 | 举例 |
| --- | --- | --- |
| 只读 | 21 | `list_clusters`、`list_workloads`、`get_pod_logs`、`list_events`、`diagnose_workload`、`prometheus_query` |
| 计划 | 10 | `create_plan`、`append_step_to_plan`、`finalize_plan`、`apply_plan`、`await_plan_result` |
| 写 | 10 | `apply_k8s`、`patch_k8s`、`scale_workload`、`restart_workload`、`drain_node`、`delete_k8s` |

`tools/list` **不返回全量**，而是按三道门依次裁剪：

1. **白名单** `toolsWhiteList`（非空时只留名单内的工具）；
2. **RBAC** —— 工具声明了 `scopeType` / `group` / `resource` / `verb`，按当前密钥所属用户的授权求值；
3. **审批门** `requireApprovalForAgentWrites`（默认 `true`）——
   开启时**写工具不可见**，换成 10 个计划工具；关闭时计划工具隐藏、写工具直接可见。

所以「我能看到哪些工具」本身就是权限的投影，而不是一份固定清单。

## 四、可治理闭环

```
提议 ──► 审批 ──► 执行 ──► 审计 ──► 回滚
 │        │        │         │
 │        │        │         └─ 按会话 / 密钥归因
 │        │        └─ 一次性令牌：限时、仅本人、只能消费一次
 │        └─ 控制台「Agent 变更审批」：全部批准或部分批准
 └─ 每步先 dry-run，计划逐步追加
```

### 1. 提议

Agent 调 `create_plan` 建计划，再用 `append_step_to_plan` 逐步追加。
每一步先做 dry-run —— 进不了 dry-run 的变更，进不了计划。

### 2. 审批

计划出现在控制台的「**Agent 变更审批**」页：按任务分组，可看每一步要改什么，
按全部或部分批准。人没点批准，就没有令牌。

### 3. 执行

`apply_plan` 需要 `approvalToken`。令牌**限时、绑定本人、只能消费一次** ——
重放拿不到第二次执行。

### 4. 审计

每次写操作落审计事件：`app_name=kuboard-server`、`client_kind=mcp`、
`request_uri=/mcp/tools/<工具名>`，并带 `accessKeyId` ⇒ 可以按「哪把密钥、
哪个会话」回查 Agent 到底做了什么。

### 5. 回滚

已执行（`APPLIED` / `PARTIAL_APPLIED`）的计划可以一键回滚：

```
POST /api/mcp.kuboard.cn/v4/change-plans/{planId}/rollback
```

只有计划所有者能回滚。`apply_k8s` 类型的步骤按**执行前快照**写回集群；
其它类型的步骤跳过并在结果里标注 `skipped` —— 不会假装回滚过。

## 五、关键配置项

都在「系统配置 → MCP Server」里：

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | `false` | 端点总开关 |
| `requireApprovalForAgentWrites` | `true` | 写操作是否必须走计划与审批 |
| `autoContinueAfterApproval` | `true` | 审批通过后是否把 approvalToken 回传给 Agent 自动续跑 |
| `toolsWhiteList` | 空 | 非空时只放行名单内的工具 |
| `rateLimitPerUser` / `rateLimitWindowSeconds` | `50` / `60` | 单用户限流窗口 |
| `maxRequestBodyBytes` | `10485760` | 单请求体积上限 |
| `planBatchWaitMaxPlans` / `planBatchWaitMaxSeconds` | `20` / `300` | 批量等待的上限 |
| `planEventRetentionDays` | `7` | 计划事件保留天数 |
| `podExec.policy` | `APPROVAL` | `APPROVAL`（只读直通，变更审批）/ `READONLY` / `DISABLED` |
| `prometheus.queryTimeoutSeconds` | `30` | Prometheus 查询超时 |

## 六、当前状态

对打测试（与原版 Kuboard 同一套调用、同一个真实集群）的结论：

- **协议层一致**：`initialize` / `tools/list` / `tools/call`、API Key 鉴权、开关语义、
  强制审批门禁与变更计划审批链路均可用；`tools/list` 的工具名、description、
  inputSchema 与原版逐字节一致。
- **只读可用**：21 个只读工具全部跑通（含 `prometheus_query`、`exec_pod` 白名单）。
- **写路径可用**：2026-12-10 已修复 ISSUE-140 的五类写路径缺陷（`apply_k8s` 新建对象、
  `patch_k8s` 等 PATCH 内容类型、`delete_collection` 的传播策略、`evict_pod` / `drain_node`
  的 force/grace/dryRun 透传、`restart_workload` 的注解键），单测钉住请求形态并在 k3s43
  真实集群活体验证 8 项；修复明细见服务端仓
  [docs/ISSUES.md](https://github.com/yi-nology/kubuddy-service/blob/main/docs/ISSUES.md)。
- **审批门禁不变**：写路径可用不等于可绕过审批 —— `requireApprovalForAgentWrites` 默认仍为
  `true`，开启时写工具对 Agent 不可见，所有变更仍须走「提议 → 审批 → 执行 → 审计 → 回滚」；
  只有显式关闭该开关，写工具才直接可见（仍受 RBAC 与审计约束）。
- **控制台缺一个便利项**：「访问密钥」页还没有原版那个「复制 MCP 配置」对话框，
  客户端配置需按上面的片段手填。

建议保持 `requireApprovalForAgentWrites` 为 `true`，并只给 Agent 授予它实际需要的工具与资源权限。
