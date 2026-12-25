---
title: 版本与升级
---

# 版本与升级

## 升级到 v0.5.3

服务端、控制台和官网使用 `v0.5.3`，Go SDK 使用 `go/v0.7.0`。本版升级 oekit 依赖并清理 kitexotel 弃用接口，观察凭据可选用 `resources` 放开目标 Deployment 名下的 ReplicaSet、Pod、Event，以及按 Pod 选择器归属的 Service。旧策略不写 `resources` 时保持原有的 Deployment 核对行为。详见 [Go SDK 服务接入](/kubuddy/guide/sdk.html)。

## 升级到 v0.5.0

升级前请备份数据库、密钥、现有配置与部署清单。将旧启动参数 `-conf` 和 `conf/config.yaml` 迁至 `-config etc/config.yaml`。PVC 部署要同时更新挂载文件和容器命令。单独替换二进制会导致旧启动参数失效。

请按[迁移清单](https://github.com/yi-nology/kubuddy-service/blob/v0.5.0/docs/upgrade-v0.5.0.md)逐项核对 OIDC、Webhook 响应签名、数据库列和其他客户端调用。使用[多服务观察授权](/kubuddy/guide/sdk.html)前先升级所有服务端副本。

## 两个版本号

KuBuddy 有两个版本号，**语义不同、互不冒充**：

| 名称 | 示例 | 含义 | 出现在哪 |
| --- | --- | --- | --- |
| **产品版本** | `vX.Y.Z`（当前号见[版本页](/kubuddy/changelog/)） | KuBuddy 自己的发布版本 | 服务端 `platform.version`、备份导出 `metadata.kubuddyVersion`、登录页右上角、「关于」页、镜像 tag、站点版本页 |
| **上游基线** | `v4.3.3.0` | 本版对齐的 Kuboard v4 版本 | 版本页「上游基线」字段、版本清单 `data/releases.json` 的 `upstreamBaseline` |

**为什么必须分开**：上游基线是**对打基线** —— 它回答「本版对齐原版的哪个发布」，
它一动，对打结论就失去参照。产品版本是 KuBuddy 自己的迭代号，随发布变。

服务端对外**只报产品版本**：诊断接口的 `platform.version`、备份导出的
`metadata.kubuddyVersion` 都是 KuBuddy 自己的版本号；原版对应位置是上游基线
（`v4.3.3.0`）与 `metadata.kuboardVersion` ⇒ 差分台对这两处做**刻意豁免**
（路径级 / 存在性），不算差异，对打能力零损失。

分开之后，KuBuddy 发自己的新版本**不需要**同步发新版 Kuboard，
也不会因为「版本号不一样」而让差分台误判。

## 版本号唯一真相源：git tag

三个仓都是同一套规则：

```bash
# 1. 把所有 package.json（前端）/ 版本常量（服务端）改成同一个值
# 2. 校验
make version-check        # 服务端
pnpm run check:version    # 前端
# 3. 生成 CHANGELOG（从 tag + Conventional Commits 推导）
make changelog            # 服务端
pnpm run gen:changelog    # 前端
# 4. 打 tag 触发发布
git tag v0.2.0 && git push origin v0.2.0
```

### 门禁查什么

`check-version-consistency` 校验三处对账：

1. 工作区所有 `package.json` 的 `version` 与根 `package.json` 相同；
2. 当前 HEAD 若落在某个 tag 上，该 tag 与版本号相同；
3. 该版本号已有 tag 时，`CHANGELOG.md` 里有对应条目。

第 3 条只在「已经有 tag」时才检查 —— 因为 CHANGELOG 是从 tag 推导出来的，
没打 tag 时它当然还没有该版本的条目，那时检查会变成死循环。

## 三仓版本怎么对齐

服务端、控制台和官网的产品标签均为 `v0.5.3`。Go SDK 位于模块子目录，Git 标签为 `go/v0.7.0`，安装时使用 `go get github.com/yi-nology/kubuddy-sdk/go@v0.7.0`。

一次发布 = 三个仓各打一个**同名**的 tag。站点的
[版本页](/kubuddy/changelog/) 由 `data/releases.json` 生成，
是**跨仓版本矩阵**的单一真相源。

本页**不复制**那张矩阵 —— 手工维护的副本必然与清单漂移（这正是
「版本页」要生成的原因）。要查某次发布的三仓版本号，直接看版本页。

**部署时该用哪个 tag**：看版本页表格里的**服务端版本**那一列 ——
镜像 tag 必须与它对齐。

## 升级路径

KuBuddy 的数据库变更走「按版本目录的升级脚本」：

```
pkg/ddl/mysql/upgrade/<版本>/...
pkg/ddl/postgre/upgrade/<版本>/...
```

新增一条升级脚本时，还要在 `script-list.yaml` 里登记 ——
登记与落地必须同时进行，否则脚本不会被执行。

::: warning 升级脚本要幂等
升级脚本会被重复执行（重试、回滚再升级）。例如品牌配置的写入用
`UPDATE ... WHERE` 形式，第二次执行影响 0 行 —— 这是**预期行为**，不是缺陷。
:::

## 站点版本页

站点的版本页是**生成物**，不要手工编辑：

```bash
# 改 data/releases.json，然后
npm run gen:changelog     # 重新生成 src/changelog/*
npm run check:changelog    # CI 校验生成物与清单一致
```

逐仓的完整变更记录在各自仓的 CHANGELOG 里，站点不复制 —— 两处维护同一份内容必然漂移。
