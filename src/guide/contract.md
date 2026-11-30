---
title: 对打契约
---

# 对打契约

KuBuddy 复刻自 Kuboard v4。为了能**与原版并跑比对**，一批标识符必须与上游逐字一致。
本文列出「哪些不许改、哪些已经改了、判据在哪」。

## 一、必须保持一致的（对打契约）

这些标识符一旦改写，差分台就失去参照系：

| 类别 | 标识 | 说明 |
| --- | --- | --- |
| 路径域名段 | `*.kuboard.cn` | 差分台直接用它打原版。品牌域名（`*.kubuddy.cn`）是**新增的别名**，不是替换 |
| 数据表前缀 | `kb_` | `kb_u_user`、`kb_system_config` 等。跨库搬数据与清库都按表名走 |
| 协议符号 | `KuboardResponse`、`cn.kuboard.*` | 响应包装与 Thrift 命名空间 |
| 授权范围标识 | `scopeType = 'kuboard'` | 权限判定的范围类型 |
| 通知前缀 | `[WelcomeKuboard]` | 邮件/通知的固定前缀 |
| 供应商标识 | `X-Supplier-Name: kuboard-v4` | 请求头 |

::: danger 表前缀是最容易被"顺手优化"破坏的一条
`tools/sync_test_data.py` 按**表名**在两个库之间搬数据，
`tools/diff.sh` 按**表名**清理探针残留。
表前缀一改，差分台不是"报错"，而是**静默搬空数据**或**清理不到残留** ⇒ 假绿。
:::

## 二、已经改掉的（品牌与版本体系）

| 维度 | 原版 | KuBuddy |
| --- | --- | --- |
| 产品名 | Kuboard | KuBuddy |
| 前端包命名空间 | `@vben/*`、`@vben-core/*` | `@kubuddy/*`、`@kubuddy-core/*` |
| 前端仓库 | 上游 vue-vben-admin | `yi-nology/kubuddy-frontend` |
| 静态资源 | logo / 头像走 unpkg CDN | 全部本地化，运行时零外部依赖 |
| 发布流水线 | changesets + release-drafter | tag 驱动 + 自研 CHANGELOG 生成 |

## 三、版本号：两个数字、两种语义

这是本次重构里最容易被误读的一处，单独说：

| 名称 | 含义 | 出现在哪 | 能不能变 |
| --- | --- | --- | --- |
| **产品版本** `vX.Y.Z`（当前号见[版本页](/kubuddy/changelog/)） | KuBuddy 自己的发布版本 | 服务端 `platform.version`、备份导出 `metadata.kubuddyVersion`、登录页、关于页、镜像 tag | 随发布变 |
| **上游基线** `v4.3.3.0` | 本版对齐的 Kuboard v4 版本 | 版本页「上游基线」字段、版本清单 `data/releases.json` 的 `upstreamBaseline` | 对打期间**不能变** |

**对外只说产品版本**：服务端响应里**不再**出现上游基线 ——
`platform.version` 报的是 KuBuddy 自己的版本；备份导出的版本键也从上游的
`metadata.kuboardVersion` 改为 `metadata.kubuddyVersion`。
「本版对齐上游的哪个发布」改由**发布元数据**承载（版本页的「上游基线」字段）。

差分台因此有两处**刻意豁免**（都在 `tools/diff_probe.py`）：

- `platform.version` 走**路径级豁免** —— 原版那里是上游基线 `v4.3.3.0`，值必然不同；
- `metadata.kuboardVersion` / `metadata.kubuddyVersion` 走**存在性豁免** —— 两侧各缺一个键。

豁免面**只覆盖这两处**：同一对象里的别的字段（如 `cacheProvider`）照常比对，
别处叫 `version` 的键也照常比对 ⇒ **对打能力零损失**。

实现见服务端 `pkg/version/`：
- `version.Version()` —— 产品版本，构建期 ldflags 注入，回退 `DefaultVersion`；
- `version.UpstreamVersion` —— 上游基线常量（**不进任何对外响应**）；
- `version.Get()` / `version.Info` —— 完整元信息。

## 四、判据在哪

| 判据 | 位置 |
| --- | --- |
| 路径级豁免 | `tools/diff_probe.py` 的 `PATH_EXEMPT_RE` |
| 环境变量字段豁免 | `tools/diff_probe.py` 的 `ENV_FIELDS` |
| 随机值字段 | `tools/diff_probe.py` 的 `RANDOM_FIELDS` |
| 存在性豁免（值不比） | `tools/diff_probe.py` 的 `PRESENCE_EXEMPT_KEYS` |
| 哈希类字段 | `tools/diff_probe.py` 的 `BCRYPT_FIELDS` |
| 路由路径来源 | `idl/routes.meta.json` 的 `hertz_path`（由 Java `@RequestMapping` 派生） |

::: tip 为什么路由路径不能改
`hertz_path` 是从上游 Java 的 `@RequestMapping` 派生的，
差分台直接用它去打原版。路径一改，差分台打的就是**不存在的接口**，
对打结果从"能力验证"退化成"404 计数"。
:::

## 五、品牌域名的并存策略

服务端同时服务两套路径：

- `*.kuboard.cn` —— 契约域名，**长期保留**，对打与存量集成都用它；
- `*.kubuddy.cn` —— 品牌域名，与契约域名路由到同一批 handler。

两者行为完全一致（65 组新旧域名对比逐条一致）。
品牌域名的存在**不构成**替换关系 —— 契约域名不会被下掉。
