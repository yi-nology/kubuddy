# KuBuddy 官网与文档

**KuBuddy** —— Kubernetes 多集群管控平台。

本仓是 KuBuddy 的官网 · 文档 · 版本页，以及 **K8s 部署清单**。

| 仓 | 内容 |
| --- | --- |
| [yi-nology/kubuddy-service](https://github.com/yi-nology/kubuddy-service) | Go 服务端 |
| [yi-nology/kubuddy-frontend](https://github.com/yi-nology/kubuddy-frontend) | 控制台前端 |
| [yi-nology/kubuddy-sdk](https://github.com/yi-nology/kubuddy-sdk) | Go SDK、观察授权工具与契约 |
| **yi-nology/kubuddy**（本仓） | 官网 · 文档 · 版本页 · 部署清单 |

线上地址：<https://yi-nology.github.io/kubuddy/>

## 本地开发

```bash
npm install
npm run dev            # http://localhost:8080/kubuddy/
```

## 门禁

```bash
npm run check:changelog   # 版本页与 data/releases.json 一致
npm run check:links       # 站点内部链接（正文链接自带 base / 路由链接不带）
npm run build             # 上面两项 + vuepress build
```

## 版本页是生成物

`data/releases.json` 是**跨仓版本矩阵**的单一真相源：

```bash
# 改 data/releases.json 后
npm run gen:changelog     # 重新生成 src/changelog/*
npm run check:changelog    # CI 校验
```

手改 `src/changelog/` 里的文件会在下一次生成时被覆盖 —— 这是有意的：
版本矩阵手写三处（索引、详情、侧栏）必然漂移。

## 链接纪律

站点部署在**子路径**（base = `/kubuddy/`），两类链接语义不同，不能同判：

- **正文链接**（markdown `](...)`、HTML `href`）：必须**自带 base**，如 `/kubuddy/guide/quickstart.html`；
- **路由链接**（frontmatter `link:`、config 的 nav/sidebar `link:`）：必须**不含 base**，如 `/guide/quickstart.html`。

`npm run check:links` 会把这两条都验一遍，外加「目标页面必须存在」。

## 部署清单

`deploy/` 下是 K8s 清单与脚本，路径不写死本机目录 ——
详见[部署指南](https://yi-nology.github.io/kubuddy/guide/deploy.html)。

## 许可

MIT，见 [LICENSE](./LICENSE)。
