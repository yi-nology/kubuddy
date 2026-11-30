#!/usr/bin/env node
/**
 * 版本号一致性门禁（站点仓）。
 *
 * 站点是「跨仓版本矩阵」的**渲染方**，所以它的版本号必须与
 * data/releases.json 里最新一条的 repos.site 对齐 ——
 * 否则版本页会显示一个站点自己都不认的版本号。
 *
 * 校验三件事：
 *   1. package.json 的 version == data/releases.json 最新一条的 repos.site；
 *   2. 当前 HEAD 若落在某个 tag 上，该 tag 与 version 相同；
 *   3. --tag <tag> 显式指定时，该 tag 与 version 相同。
 *
 * 用法：
 *   node scripts/check-version-consistency.mjs
 *   node scripts/check-version-consistency.mjs --tag v0.1.0
 */
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const SITE = resolve(dirname(fileURLToPath(import.meta.url)), '..');

/**
 * 调 git。参数逐个加引号 —— 不加会被 shell 展开。
 */
const git = (...args) =>
  execSync(
    `git ${args
      .map((a) => `'${String(a).replace(/'/g, "'\\''")}'`)
      .join(' ')}`,
    { cwd: SITE, encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'] },
  ).trim();

const fail = (msg) => {
  console.error(`❌ ${msg}`);
  process.exitCode = 1;
};

const pkg = JSON.parse(readFileSync(join(SITE, 'package.json'), 'utf8'));
const version = pkg.version;
const manifest = JSON.parse(
  readFileSync(join(SITE, 'data', 'releases.json'), 'utf8'),
);
const releases = manifest.releases ?? [];

if (releases.length === 0) {
  fail('data/releases.json 里没有 releases');
} else {
  const latest = releases[0];
  // package.json 用 npm 惯例（不带 v），版本清单用 tag 惯例（带 v）⇒ 比较前统一去前缀
  const siteVersion = String(latest.repos?.site ?? '').replace(/^v/, '');
  if (siteVersion !== version) {
    fail(
      `package.json version（${version}）与最新发布条目 ${latest.version} 的 repos.site（${latest.repos?.site}）不一致`,
    );
  } else {
    console.log(`✅ package.json version 与版本页一致（${version}）`);
  }
}

const argTag = (() => {
  const i = process.argv.indexOf('--tag');
  return i > -1 ? process.argv[i + 1] : undefined;
})();

let tag = argTag;
if (!tag) {
  try {
    tag = git('describe', '--tags', '--exact-match', 'HEAD');
  } catch {
    tag = '';
  }
}

if (tag) {
  const tagVersion = tag.replace(/^v/, '');
  if (tagVersion !== version) {
    fail(`tag ${tag} 与 package.json version ${version} 不一致`);
  } else {
    console.log(`✅ tag ${tag} 与版本号一致`);
  }
} else {
  console.log('· HEAD 未落在 tag 上（开发态），跳过 tag 对账');
}

if (process.exitCode) {
  console.error('');
  console.error('版本号门禁未通过。');
} else {
  console.log('');
  console.log(`版本号门禁通过：${version}`);
}
