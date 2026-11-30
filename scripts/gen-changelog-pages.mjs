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
  for (const key of ['service', 'frontend', 'site']) {
    if (!rel.repos?.[key]) {
      problems.push(`${rel.version} 缺少 repos.${key}`)
    }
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
    ['官网与部署清单', rel.repos.site, 'https://github.com/yi-nology/kubuddy-site'],
  ]
    .map(([name, v, url]) => `| ${name} | [${v}](${url}/releases/tag/${v}) |`)
    .join('\n')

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

## 亮点

${rel.highlights.map((h) => `- ${h}`).join('\n')}

## 详细变更

逐仓的完整变更记录在各自仓的 CHANGELOG 里：

- [服务端 ${rel.repos.service}](https://github.com/yi-nology/kubuddy-service/releases/tag/${rel.repos.service})
- [控制台 ${rel.repos.frontend}](https://github.com/yi-nology/kubuddy-frontend/releases/tag/${rel.repos.frontend})
- [官网与部署清单 ${rel.repos.site}](https://github.com/yi-nology/kubuddy-site/releases/tag/${rel.repos.site})

> 部署清单里的镜像 tag 请与上表的**服务端版本**对齐。
`
}

function indexPage(releases) {
  const rows = releases
    .map(
      (rel) =>
        `| [${rel.version}](/kubuddy-site/changelog/${rel.version}.html) | ${rel.date} | ${rel.repos.service} · ${rel.repos.frontend} | ${rel.summary} |`,
    )
    .join('\n')

  return `---
title: 版本发布记录
---

# 版本发布记录

KuBuddy 的三个仓（服务端 / 控制台 / 官网）**版本同轨**：一次发布打同样的版本号。

本页是**跨仓版本矩阵**的索引 —— 每一行给出一次发布的三仓版本号，
据此可以确定部署清单该用哪个镜像 tag。

逐仓的完整变更记录在各自仓的 CHANGELOG 里，本页不复制，避免两处漂移。

| 版本 | 日期 | 服务端 / 控制台 | 说明 |
| --- | --- | --- | --- |
${rows}

## 版本号语义

KuBuddy 有两个版本号，**语义不同、互不混淆**：

| 名称 | 含义 | 出现在哪 |
| --- | --- | --- |
| **产品版本**（如 **v0.1.0**） | KuBuddy 自己的发布版本 | 登录页、关于页、镜像 tag、本站版本页 |
| **上游基线**（如 **v4.3.3.0**） | 本版对齐的 Kuboard v4 基线版本 | 服务端 platform.version、metadata.kuboardVersion |

对打（与原版 Kuboard 并跑比对）以**上游基线**为准；产品版本只用于标识 KuBuddy 自身迭代。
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
