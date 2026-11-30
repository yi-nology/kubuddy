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
  bundler: viteBundler(),
  base: '/kubuddy-site/',
  lang: 'zh-CN',
  title: 'KuBuddy',
  description:
    'KuBuddy —— Kubernetes 多集群管控平台：统一视图、资源管理、权限治理，Go 服务端 + Vue 控制台。',
  head: [
    ['meta', { name: 'theme-color', content: '#ffffff', media: '(prefers-color-scheme: light)' }],
    ['meta', { name: 'theme-color', content: '#0d1117', media: '(prefers-color-scheme: dark)' }],
  ],
  theme: defaultTheme({
    logo: '/logo.svg',
    repo: 'yi-nology/kubuddy-site',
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
      { text: '版本', link: '/changelog/' },
      {
        text: '仓库',
        children: [
          { text: '服务端', link: 'https://github.com/yi-nology/kubuddy-service' },
          { text: '前端', link: 'https://github.com/yi-nology/kubuddy-frontend' },
          { text: '官网与文档（本仓）', link: 'https://github.com/yi-nology/kubuddy-site' },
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
