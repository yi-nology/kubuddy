#!/usr/bin/env node
/**
 * 从 data/releases.json 生成版本页。
 *
 * 产出三样东西：
 *   src/changelog/README.md            —— 版本索引
 *   src/changelog/vX.Y.Z.md             —— 每个版本的详情页
 *   src/.vuepress/changelog-manifest.json —— 侧栏清单（config.ts 读它）
 *
 * 为什么要生成而不是手写：版本页是**跨仓版本矩阵**（服务端/前端/官网各是什么号），
 * 手写三处（索引、详情、侧栏）必然漂移 —— 而版本矩阵漂移的后果是
 * 「部署清单里的镜像 tag 与文档说的不是一个版本」，线上排查时极难定位。
 *
 * 用法：
 *   node scripts/gen-changelog-pages.mjs            # 写入
 *   node scripts/gen-changelog-pages.mjs --check    # 只校验（CI 用）
 */
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const SITE = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const SRC = join(SITE, 'src')
const CHANGELOG_DIR = join(SRC, 'changelog')
const MANIFEST = join(SRC, '.vuepress', 'changelog-manifest.json')

// --- 读清单 ---------------------------------------------------------------
const manifestPath = join(SITE, 'data', 'releases.json')
const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
const releases = manifest.releases

if (!Array.isArray(releases) || releases.length === 0) {
  console.error('❌ data/releases.json 里没有 releases')
  process.exit(1)
}

// --- 校验清单 -------------------------------------------------------------
const problems = []
const seen = new Set()
for (const rel of releases) {
  if (!/^v\d+\.\d+\.\d+$/.test(rel.version ?? '')) {
    problems.push(`版本号格式不对：${rel.version}（期望 vX.Y.Z）`)
  }
  if (seen.has(rel.version)) {
    problems.push(`版本号重复：${rel.version}`)
  }
  seen.add(rel.version)
  if (!/^\d{4}-\d{2}-\d{2}$/.test(rel.date ?? '')) {
    problems.push(`${rel.version} 的日期格式不对：${rel.date}（期望 YYYY-MM-DD）`)
  }
  // 上游基线：本版对齐的 Kuboard v4 版本（4 段）。
  // ⚠️ 它是服务端 pkg/version.UpstreamVersion 的**副本** —— 服务端那一份是真相源，
  //    这里是站点要展示的值。改了一边忘了另一边 ⇒ 由 check-version-consistency.mjs
  //    的跨仓对账判红（两个仓都在本地时）。
  if (!/^v\d+\.\d+\.\d+\.\d+$/.test(rel.upstreamBaseline ?? '')) {
    problems.push(
      `${rel.version} 缺少合法的 upstreamBaseline（期望 4 段形态 vX.Y.Z.W），实际：${rel.upstreamBaseline}`,
    )
  }
  for (const key of ['service', 'frontend', 'site']) {
    if (!rel.repos?.[key]) {
      problems.push(`${rel.version} 缺少 repos.${key}`)
    }
  }
  if (rel.repos?.go && !/^go\/v\d+\.\d+\.\d+$/.test(rel.repos.go)) {
    problems.push(`${rel.version} 的 Go SDK 标签格式不对`)
  }
  if (!Array.isArray(rel.highlights) || rel.highlights.length === 0) {
    problems.push(`${rel.version} 没有 highlights`)
  }
}
if (problems.length > 0) {
  console.error('❌ data/releases.json 校验未通过：')
  for (const p of problems) console.error('   ' + p)
  process.exit(1)
}

// --- 渲染 -----------------------------------------------------------------
function detailPage(rel) {
  const repoRows = [
    ['服务端', rel.repos.service, 'https://github.com/yi-nology/kubuddy-service'],
    ['控制台前端', rel.repos.frontend, 'https://github.com/yi-nology/kubuddy-frontend'],
    ['官网与部署清单', rel.repos.site, 'https://github.com/yi-nology/kubuddy'],
    ...(rel.repos.go ? [['Go SDK', rel.repos.go, 'https://github.com/yi-nology/kubuddy-sdk']] : []),
  ]
    .map(([name, v, url]) => `| ${name} | [${v}](${url}/releases/tag/${v}) |`)
    .join('\n')

  const sdkReleaseLink = rel.repos.go
    ? `\n- [Go SDK ${rel.repos.go}](https://github.com/yi-nology/kubuddy-sdk/releases/tag/${rel.repos.go})`
    : ''
  return `---
title: ${rel.version}
date: ${rel.date}
---

# ${rel.version}

${rel.summary}

## 本次发布的仓版本

| 组件 | 版本 |
| --- | --- |
${repoRows}

## 上游基线

本版对齐的 Kuboard v4 上游版本：**${rel.upstreamBaseline}**。

服务端对外只报 KuBuddy 自己的**产品版本**（\`platform.version\`、\`metadata.kubuddyVersion\`），
上游基线属**发布元数据**，不进接口响应。详见[对打契约](/kubuddy/guide/contract.html)。

## 亮点

${rel.highlights.map((h) => `- ${h}`).join('\n')}

## 详细变更

逐仓的完整变更记录在各自仓的 CHANGELOG 里：

- [服务端 ${rel.repos.service}](https://github.com/yi-nology/kubuddy-service/releases/tag/${rel.repos.service})
- [控制台 ${rel.repos.frontend}](https://github.com/yi-nology/kubuddy-frontend/releases/tag/${rel.repos.frontend})
- [官网与部署清单 ${rel.repos.site}](https://github.com/yi-nology/kubuddy/releases/tag/${rel.repos.site})${sdkReleaseLink}

> 部署清单里的镜像 tag 请与上表的**服务端版本**对齐。
`
}

function indexPage(releases) {
  const rows = releases
    .map(
      (rel) =>
        `| [${rel.version}](/kubuddy/changelog/${rel.version}.html) | ${rel.date} | ${rel.repos.service} · ${rel.repos.frontend} | ${rel.upstreamBaseline} | ${rel.summary} |`,
    )
    .join('\n')

  // 示例版本号取**最新一次发布**的真实值，不写死 —— 写死就会与 releases.json 漂移。
  const latest = releases[0]

  return `---
title: 版本发布记录
---

# 版本发布记录

KuBuddy 的服务端、控制台和官网使用相同的产品版本号。各版本详情页也会列出对应的 [Go SDK](/kubuddy/guide/sdk.html) 版本（如有）。

本页是**跨仓版本矩阵**的索引 —— 每一行给出一次发布的三仓版本号，
据此可以确定部署清单该用哪个镜像 tag。

逐仓的完整变更记录在各自仓的 CHANGELOG 里，本页不复制，避免两处漂移。

| 版本 | 日期 | 服务端 / 控制台 | 上游基线 | 说明 |
| --- | --- | --- | --- | --- |
${rows}

## 版本号语义

KuBuddy 有两个版本号，**语义不同、互不混淆**：

| 名称 | 含义 | 出现在哪 |
| --- | --- | --- |
| **产品版本**（如 **${latest.version}**） | KuBuddy 自己的发布版本 | 服务端 \`platform.version\`、备份导出 \`metadata.kubuddyVersion\`、登录页、关于页、镜像 tag、本站版本页 |
| **上游基线**（如 **${latest.upstreamBaseline}**） | 本版对齐的 Kuboard v4 基线版本 | 版本页「上游基线」字段、版本清单 \`data/releases.json\` 的 \`upstreamBaseline\` |

**上游基线**是对打基线：它决定本版对齐上游的哪个发布，属**发布元数据**。
服务端对外**只报产品版本**（原版对应位置是上游基线 ⇒ 差分台按路径级 / 存在性豁免，
不算差异）。产品版本只用于标识 KuBuddy 自身迭代。
`
}

const generated = new Map()
generated.set(join(CHANGELOG_DIR, 'README.md'), indexPage(releases))
for (const rel of releases) {
  generated.set(join(CHANGELOG_DIR, `${rel.version}.md`), detailPage(rel))
}
generated.set(
  MANIFEST,
  JSON.stringify(
    releases.map((r) => ({ link: `/changelog/${r.version}.html`, text: r.version })),
    null,
    2,
  ) + '\n',
)

// --- 写入 / 校验 ----------------------------------------------------------
const check = process.argv.includes('--check')
const drift = []

for (const [path, content] of generated) {
  const exists = existsSync(path)
  const current = exists ? readFileSync(path, 'utf8') : ''
  if (current.trimEnd() !== content.trimEnd()) {
    drift.push(path)
    if (!check) {
      mkdirSync(dirname(path), { recursive: true })
      writeFileSync(path, content)
    }
  }
}

// 清单里已删除的版本，对应的详情页也要清掉（否则侧栏没有、页面还在 ⇒ 孤儿页）
if (!check && existsSync(CHANGELOG_DIR)) {
  const wanted = new Set(releases.map((r) => `${r.version}.md`))
  for (const name of readdirSync(CHANGELOG_DIR)) {
    if (name === 'README.md') continue
    if (!wanted.has(name)) {
      rmSync(join(CHANGELOG_DIR, name))
      console.log(`   清理孤儿版本页：changelog/${name}`)
    }
  }
}

if (check) {
  if (drift.length > 0) {
    console.error('❌ 版本页与 data/releases.json 不一致，请跑 npm run gen:changelog：')
    for (const p of drift) console.error('   ' + p.replace(SITE + '/', ''))
    process.exit(1)
  }
  console.log(`✅ 版本页与 data/releases.json 一致（${releases.length} 个版本）`)
} else {
  console.log(`✅ 已生成版本页（${releases.length} 个版本）`)
}
