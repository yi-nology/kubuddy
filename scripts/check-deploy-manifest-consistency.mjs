#!/usr/bin/env node
/**
 * home-k8s 清单跨仓一致性门禁（站点仓 ↔ 服务端仓）。
 *
 * 为什么必须有这条门禁：本仓 deploy/k8s-home/ 是「部署清单/文档」的对外分发面，
 * 与服务端仓 kubuddy-service/deploy/k8s-home/ 的同名清单是同一套运维面。
 * 2026-12 的事故复盘（rpi5-022 失联、旧 PVC kuboard-app、无探针/无 RPC 端口）说明两仓
 * 同名清单没有同步机制 ⇒ 官网发布的是不可用的部署样例。
 *
 * 判据：deploy/k8s-home/10-kuboard.yaml 与 05-seed.yaml 必须与服务端仓同名文件
 *       逐字节一致（两仓现役清单同源，不做注释级豁免）。
 * 跨仓对账约定与 check-version-consistency.mjs 相同：找不到服务端仓时跳过并说明原因
 * （CI 只克隆本站仓 ⇒ 该门禁不参与单仓 CI 判定）。
 */
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const SITE = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const FILES = ['deploy/k8s-home/10-kuboard.yaml', 'deploy/k8s-home/05-seed.yaml'];

const serviceCandidates = [
  process.env.KUBUDDY_SERVICE_DIR,
  join(SITE, '..', 'kubuddy-service'),
].filter(Boolean);

const serviceDir = serviceCandidates.find((dir) => existsSync(join(dir, 'deploy', 'k8s-home')));
if (!serviceDir) {
  console.log('· 未找到服务端仓（kubuddy-service）⇒ 跳过 home-k8s 清单跨仓一致性对账');
  process.exit(0);
}

let failed = false;
for (const rel of FILES) {
  const mine = join(SITE, rel);
  const theirs = join(serviceDir, rel);
  if (!existsSync(theirs)) {
    console.error(`❌ 服务端仓缺少 ${rel}（${theirs}）`);
    failed = true;
    continue;
  }
  const a = readFileSync(mine);
  const b = readFileSync(theirs);
  if (!a.equals(b)) {
    console.error(`❌ ${rel} 与服务端仓不一致（${theirs}）—— 以服务端仓为运维面真相源同步本仓`);
    failed = true;
  } else {
    console.log(`✅ ${rel} 与服务端仓一致`);
  }
}

if (failed) {
  console.error('');
  console.error('home-k8s 清单跨仓一致性门禁未通过。');
  process.exit(1);
}
console.log('');
console.log('home-k8s 清单跨仓一致性门禁通过。');
