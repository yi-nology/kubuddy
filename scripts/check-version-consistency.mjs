#!/usr/bin/env node
/**
 * 版本号一致性门禁（站点仓）。
 *
 * 站点是「跨仓版本矩阵」的**渲染方**，所以它的版本号必须与
 * data/releases.json 里最新一条的 repos.site 对齐 ——
 * 否则版本页会显示一个站点自己都不认的版本号。
 *
 * 校验四件事：
 *   1. package.json 的 version == data/releases.json 最新一条的 repos.site；
 *   2. 当前 HEAD 若落在某个 tag 上，该 tag 与 version 相同；
 *   3. --tag <tag> 显式指定时，该 tag 与 version 相同；
 *   4. **跨仓对账**：data/releases.json 最新一条的 upstreamBaseline ==
 *      服务端 pkg/version/version.go 的 UpstreamVersion 常量。
 *
 * 第 4 条说明：上游基线是「本版对齐上游 Kuboard 的哪个发布」，
 * 真相源在服务端常量（pkg/version.UpstreamVersion），站点这一份是**展示用副本**。
 * 两个仓都在本地时对账（改了一边忘了另一边 ⇒ 立刻红）；CI 单仓时跳过并说明原因。
 *
 * 用法：
 *   node scripts/check-version-consistency.mjs
 *   node scripts/check-version-consistency.mjs --tag v0.1.0
 */
import { execSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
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

  // --- 4. 跨仓对账：上游基线 vs 服务端常量 ---------------------------------
  //
  // 真相源是服务端 pkg/version/version.go 的 UpstreamVersion；站点这一份是副本。
  // 找不到服务端仓时**跳过并说明**（CI 只克隆本站仓 ⇒ 这条不参与 CI 判定）。
  const serviceCandidates = [
    process.env.KUBUDDY_SERVICE_DIR,
    join(SITE, '..', 'kubuddy-service'),
    join(SITE, '..', 'kuboard-go'),
  ].filter(Boolean);
  const serviceVersionFile = serviceCandidates
    .map((dir) => join(dir, 'pkg', 'version', 'version.go'))
    .find((f) => existsSync(f));

  if (!serviceVersionFile) {
    console.log(
      '· 未找到服务端仓（kubuddy-service / kuboard-go）⇒ 跳过上游基线跨仓对账',
    );
  } else {
    const txt = readFileSync(serviceVersionFile, 'utf8');
    const m = txt.match(/UpstreamVersion\s*=\s*"([^"]+)"/);
    if (!m) {
      fail(
        `服务端 ${serviceVersionFile} 里解析不到 UpstreamVersion 常量（上游基线对账判据跑不起来，按红处理）`,
      );
    } else if (m[1] !== latest.upstreamBaseline) {
      fail(
        `上游基线不一致：服务端 UpstreamVersion = ${m[1]}，版本清单 upstreamBaseline = ${latest.upstreamBaseline}`,
      );
    } else {
      console.log(`✅ 上游基线与服务端常量一致（${m[1]}）`);
    }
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
