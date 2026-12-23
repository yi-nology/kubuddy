import { viteBundler } from '@vuepress/bundler-vite'
import { defaultTheme } from '@vuepress/theme-default'
import { readFileSync } from 'node:fs'
import { defineUserConfig } from 'vuepress'

// 侧栏版本清单由生成器产出（scripts/gen-changelog-pages.mjs）。
//
// 为什么不写死：每发一个版本就要手改一次侧栏配置，而那一次手改总会有人忘
// —— 侧栏与实际页数就此漂移，且没有任何东西会红。故清单从生成物读：
// 页数变了，配置自动跟着变；生成物缺失时直接报错（构建顺序错了，不是「没有版本」）。
let changelogManifest: { link: string; text: string }[] = []
try {
  changelogManifest = JSON.parse(
    readFileSync(new URL('./changelog-manifest.json', import.meta.url), 'utf8'),
  )
} catch (err) {
  console.error(
    'config.ts: 读不到 changelog-manifest.json —— 先跑 npm run gen:changelog（npm run build 会自动先跑）',
  )
  throw err
}

export default defineUserConfig({
  bundler: viteBundler({
    configureVite: (config, isServer) => {
      // @vuepress/theme-default rc.144 起客户端代码拆到 @vuepress/theme-helper，
      // 而 bundler-vite rc.33 的 ssr.noExternal 未收录它 ⇒ SSR 外部化后由 Node
      // 原生加载 @internal/* 虚拟模块报 ERR_MODULE_NOT_FOUND，这里显式内联。
      if (isServer) {
        config.ssr ??= {}
        const prev = config.ssr.noExternal
        config.ssr.noExternal = [
          ...(Array.isArray(prev) ? prev : prev ? [prev] : []),
          '@vuepress/theme-helper',
        ]
      }
    },
  }),
  base: '/kubuddy/',
  lang: 'zh-CN',
  title: 'KuBuddy',
  description:
    'KuBuddy —— Kubernetes 多集群管控平台：统一视图、资源管理、权限治理，Go 服务端 + Vue 控制台。',
  head: [
    ['meta', { name: 'theme-color', content: '#ffffff', media: '(prefers-color-scheme: light)' }],
    ['meta', { name: 'theme-color', content: '#0d1117', media: '(prefers-color-scheme: dark)' }],
    // 品牌图标：与 kubuddy-frontend 同字节，由 frontend 仓 tools/gen_brand_icons.py 生成。
    // 站点部署在子路径（base=/kubuddy/）⇒ head 里的 public 资源必须自带 base。
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/kubuddy/favicon.svg' }],
    ['link', { rel: 'icon', type: 'image/png', sizes: '32x32', href: '/kubuddy/favicon-32.png' }],
    ['link', { rel: 'apple-touch-icon', sizes: '180x180', href: '/kubuddy/apple-touch-icon.png' }],
    ['meta', { name: 'application-name', content: 'KuBuddy' }],
    ['meta', { property: 'og:type', content: 'website' }],
    ['meta', { property: 'og:site_name', content: 'KuBuddy' }],
    ['meta', { property: 'og:title', content: 'KuBuddy —— Kubernetes 多集群管控平台' }],
    [
      'meta',
      {
        property: 'og:description',
        content: '集群、资源、权限、审计一处收敛：Go 服务端 + Vue 控制台，对打契约与 Kuboard v4 逐条对齐。',
      },
    ],
    ['meta', { property: 'og:url', content: 'https://yi-nology.github.io/kubuddy/' }],
    ['meta', { property: 'og:image', content: 'https://yi-nology.github.io/kubuddy/icon-512.png' }],
    ['meta', { name: 'twitter:card', content: 'summary' }],
  ],
  theme: defaultTheme({
    logo: '/logo.svg',
    repo: 'yi-nology/kubuddy',
    docsDir: 'src',
    editLinkText: '在 GitHub 上编辑此页',
    lastUpdatedText: '最后更新',
    contributorsText: '贡献者',
    tip: '提示',
    warning: '注意',
    danger: '警告',
    notFound: ['页面不存在'],
    backToHome: '返回首页',
    navbar: [
      { text: '指南', link: '/guide/' },
      { text: '部署', link: '/guide/deploy.html' },
      { text: 'SDK', link: '/guide/sdk.html' },
      { text: 'MCP', link: '/guide/mcp.html' },
      { text: '版本', link: '/changelog/' },
      {
        text: '仓库',
        children: [
          { text: '服务端', link: 'https://github.com/yi-nology/kubuddy-service' },
          { text: 'SDK', link: 'https://github.com/yi-nology/kubuddy-sdk' },
          { text: '前端', link: 'https://github.com/yi-nology/kubuddy-frontend' },
          { text: '官网与文档（本仓）', link: 'https://github.com/yi-nology/kubuddy' },
        ],
      },
    ],
    sidebar: {
      '/guide/': [
        {
          title: '指南',
          children: [
            { text: '快速开始', link: '/guide/quickstart.html' },
            { text: '系统架构', link: '/guide/architecture.html' },
            { text: '部署指南', link: '/guide/deploy.html' },
            { text: 'Go SDK 服务接入', link: '/guide/sdk.html' },
            { text: 'MCP 与 Agent', link: '/guide/mcp.html' },
            { text: '版本与升级', link: '/guide/versions.html' },
            { text: '对打契约', link: '/guide/contract.html' },
          ],
        },
      ],
      '/changelog/': [
        {
          title: '版本发布记录',
          children: changelogManifest,
        },
      ],
    },
  }),
})
