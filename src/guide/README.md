---
title: 指南
---

# 指南

KuBuddy 的使用与运维文档。

## 从这里开始

| 页面 | 解决什么问题 |
| --- | --- |
| [五分钟上手](/kubuddy/guide/quickstart.html) | 本地跑起一套 KuBuddy：构建服务端、构建前端、连上第一个集群 |
| [系统架构](/kubuddy/guide/architecture.html) | 控制台、服务端与 SDK 怎么协作，查询请求怎么走 |
| [部署指南](/kubuddy/guide/deploy.html) | K8s 部署清单怎么用、环境变量怎么配、常见问题 |
| [Go SDK 服务接入](/kubuddy/guide/sdk.html) | 通过 NNS 接入只读 RPC，核对部署与运行镜像 |
| [MCP 与 Agent](/kubuddy/guide/mcp.html) | 打开端点、签发访问密钥、工具面、变更计划审批与回滚 |
| [版本与升级](/kubuddy/guide/versions.html) | 两个版本号的语义、升级路径、三仓版本怎么对齐 |
| [对打契约](/kubuddy/guide/contract.html) | 与上游 Kuboard v4 的兼容边界：哪些必须一致，哪些已改 |

## 仓库

- [yi-nology/kubuddy-service](https://github.com/yi-nology/kubuddy-service) —— 服务端
- [yi-nology/kubuddy-frontend](https://github.com/yi-nology/kubuddy-frontend) —— 控制台前端
- [yi-nology/kubuddy-sdk](https://github.com/yi-nology/kubuddy-sdk) —— Go SDK、观察凭据工具与契约
- [yi-nology/kubuddy](https://github.com/yi-nology/kubuddy) —— 官网与部署清单（本仓）
