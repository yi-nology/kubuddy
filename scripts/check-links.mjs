#!/usr/bin/env node
/**
 * 站点内部链接门禁。
 *
 * 为什么必须有这条门禁：站点部署在**子路径**（base = '/kubuddy-site/'），
 * 而 markdown 里的链接会被 markdown-it 输出成**原生 <a href>** ——
 * 框架不加工它 ⇒ 写 '/guide/x.html' 时浏览器解析成
 * https://yi-nology.github.io/guide/x.html（少一层前缀）⇒ **404**。
 *
 * 两条判据（两类链接的语义不同，不能同判）：
 *   A. 正文链接（markdown ](...) 与 HTML href="..."）：
 *      内部链接必须**自带 base 前缀**，且目标页面必须存在。
 *   B. 路由链接（frontmatter 的 link: 与 config.ts 的 nav/sidebar link:）：
 *      必须是**路由路径**（以 '/' 开头且**不含** base）——框架运行时会给它加 base；
 *      写成带 base 的会被加两次（/kubuddy-site/kubuddy-site/...）。
 *      目标页面同样必须存在。
 *
 * 失败形态是**变红**：解析不到 base、找不到页面、链接形态不对，一律非零退出。
 */
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const SITE = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const SRC = join(SITE, 'src')
const CONFIG = join(SRC, '.vuepress', 'config.ts')

function fail(msg) {
  console.error('❌ ' + msg)
  process.exit(1)
}

function readBase() {
  let txt
  try {
    txt = readFileSync(CONFIG, 'utf8')
  } catch (e) {
    fail('读不到 ' + CONFIG + '：' + e.message)
  }
  const m = txt.match(/^\s*base:\s*['"`]([^'"`]+)['"`]/m)
  if (!m) fail('config.ts 里解析不到 base —— 门禁判据跑不起来，按红处理（不猜）')
  const base = m[1]
  if (!base.startsWith('/') || !base.endsWith('/')) fail('base 必须以 / 开头并以 / 结尾：' + base)
  return base
}

const base = readBase()

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    if (name === '.vuepress' || name === 'node_modules' || name === 'dist') continue
    const p = join(dir, name)
    if (statSync(p).isDirectory()) walk(p, out)
    else if (name.endsWith('.md')) out.push(p)
  }
  return out
}

function isExternal(u) {
  return /^(https?:|mailto:|tel:|data:|javascript:|\/\/|#)/i.test(u)
}

/** 路由路径 → 源文件是否存在 */
function routeExists(routePath) {
  const rel = routePath.replace(/^\/+/, '').replace(/\.html$/, '')
  const cands = []
  if (rel === '') cands.push('README.md')
  else cands.push(rel + '.md', rel + '/README.md')
  return cands.some((c) => existsSync(join(SRC, c)))
}

/** base 之后的路径 → 源文件是否存在 */
function bodyExists(bodyPath) {
  const rel = bodyPath.replace(/^\/+/, '').replace(/\.html$/, '')
  const cands = []
  if (rel === '') cands.push('README.md')
  else cands.push(rel + '.md', rel + '/README.md')
  return cands.some((c) => existsSync(join(SRC, c)))
}

const violations = []
const report = (file, line, url, why) => {
  violations.push({ file: relative(SITE, file), line, url, why })
}

const mdFiles = walk(SRC)

// --- 判据 A：正文链接必须自带 base ----------------------------------------
for (const file of mdFiles) {
  const text = readFileSync(file, 'utf8')
  const lines = text.split('\n')
  lines.forEach((line, idx) => {
    const urls = []
    // markdown ](url)
    for (const m of line.matchAll(/\]\(([^)\s]+)(?:\s+["'][^"']*["'])?\)/g)) urls.push(m[1])
    // HTML href="url"
    for (const m of line.matchAll(/href=["']([^"']+)["']/g)) urls.push(m[1])

    for (const url of urls) {
      if (isExternal(url)) continue
      const clean = url.split('#')[0]
      if (clean === '') continue
      if (!clean.startsWith('/')) {
        report(file, idx + 1, url, '正文内部链接必须以 / 开头（避免相对路径随页面层级漂移）')
        continue
      }
      if (!clean.startsWith(base)) {
        report(file, idx + 1, url, `正文内部链接必须自带 base 前缀（${base}）`)
        continue
      }
      const after = clean.slice(base.length)
      if (!bodyExists(after)) {
        report(file, idx + 1, url, '正文链接指向的页面不存在')
      }
    }
  })
}

// --- 判据 B：路由链接必须不含 base ----------------------------------------
const configText = readFileSync(CONFIG, 'utf8')
for (const m of configText.matchAll(/\blink:\s*['"`]([^'"`]+)['"`]/g)) {
  const url = m[1]
  if (isExternal(url)) continue
  if (!url.startsWith('/')) {
    violations.push({ file: relative(SITE, CONFIG), line: 0, url, why: '路由链接必须以 / 开头' })
    continue
  }
  if (url.startsWith(base)) {
    violations.push({
      file: relative(SITE, CONFIG),
      line: 0,
      url,
      why: `路由链接不能自带 base（框架运行时会再加一次）`,
    })
    continue
  }
  if (!routeExists(url)) {
    violations.push({ file: relative(SITE, CONFIG), line: 0, url, why: '路由链接指向的页面不存在' })
  }
}

// md frontmatter 里的 link:（例如 action 的 link）
for (const file of mdFiles) {
  const text = readFileSync(file, 'utf8')
  const fm = text.match(/^---\n([\s\S]*?)\n---/)
  if (!fm) continue
  for (const m of fm[1].matchAll(/\blink:\s*['"`]([^'"`]+)['"`]/g)) {
    const url = m[1]
    if (isExternal(url)) continue
    if (!url.startsWith('/')) {
      report(file, 0, url, '路由链接必须以 / 开头')
      continue
    }
    if (url.startsWith(base)) {
      report(file, 0, url, '路由链接不能自带 base（框架运行时会再加一次）')
      continue
    }
    if (!routeExists(url)) {
      report(file, 0, url, '路由链接指向的页面不存在')
    }
  }
}

if (violations.length > 0) {
  console.error(`❌ 站点链接门禁未通过：${violations.length} 处问题`)
  for (const v of violations) {
    console.error(`   ${v.file}${v.line ? ':' + v.line : ''}  ${v.url}`)
    console.error(`      ↳ ${v.why}`)
  }
  process.exit(1)
}

console.log(`✅ 链接门禁通过（${mdFiles.length} 个页面，base = ${base}）`)
