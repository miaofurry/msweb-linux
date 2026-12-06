#!/usr/bin/env node
/**
 * Build the Linux release tarball.
 *
 *   node package_linux.mjs --source ../MSweb [--arch x64|arm64|arm32] [--version 1.0.3]
 *
 * 面板代码（app/web/plugins/docs 等）取自 --source 指向的主仓库 checkout；
 * linux/ 安装脚本取自本仓库。输出：
 *
 *   dist/MSweb-Linux-<version>-<arch>.tar.gz
 *   dist/MSweb-Linux-<version>-<arch>.tar.gz.sha256
 */
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));

const argv = process.argv.slice(2);
const argOf = name => {
  const i = argv.indexOf(name);
  return i >= 0 ? argv[i + 1] : null;
};
const SOURCE = path.resolve(argOf('--source') || process.env.MSWEB_SOURCE || path.join(HERE, '..', 'MSweb'));
const ARCH = (argOf('--arch') || process.env.MSWEB_ARCH || 'x64').toLowerCase();
if (!['x64', 'arm64', 'arm32'].includes(ARCH)) {
  console.error(`未知架构：${ARCH}（支持 x64 / arm64 / arm32）`);
  process.exit(1);
}

const versionFile = path.join(SOURCE, 'app', 'version.mjs');
if (!fs.existsSync(versionFile)) {
  console.error(`主仓库源码没找到：${SOURCE}（请用 --source <主仓库目录> 指定）`);
  process.exit(1);
}
const SRC_VERSION = fs.readFileSync(versionFile, 'utf8').match(/export const VERSION = '([^']+)'/)?.[1];
const VERSION = argOf('--version') || SRC_VERSION;
if (!VERSION) {
  console.error('读不到版本号：' + versionFile);
  process.exit(1);
}

const DIST = path.join(HERE, 'dist');
const STAGE_NAME = `MSweb-Linux-${VERSION}-${ARCH}`;
const STAGE = path.join(DIST, STAGE_NAME);

const C = process.stdout.isTTY
  ? { r: '\x1b[0m', b: '\x1b[1m', g: '\x1b[38;5;114m', d: '\x1b[2m', o: '\x1b[38;5;209m', y: '\x1b[38;5;221m' }
  : { r: '', b: '', g: '', d: '', o: '', y: '' };
const say = (...a) => console.log(...a);

const DIRS = ['app', 'web', 'plugins', 'docs'];
const FILES = ['package.json', 'README.md', 'LICENSE', 'CHANGELOG.md'];

function copyTree(from, to) {
  let n = 0;
  for (const item of fs.readdirSync(from, { withFileTypes: true })) {
    const s = path.join(from, item.name);
    const d = path.join(to, item.name);
    if (item.isDirectory()) {
      fs.mkdirSync(d, { recursive: true });
      n += copyTree(s, d);
    } else if (item.isFile()) {
      fs.mkdirSync(path.dirname(d), { recursive: true });
      fs.copyFileSync(s, d);
      n++;
    }
  }
  return n;
}

function sha256(file) {
  return crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

function main() {
  const started = Date.now();
  say(`\n${C.o}MSweb-Linux${C.r} ${C.d}package ${VERSION} (${ARCH})${C.r}${C.d}  source=${SOURCE}${C.r}\n`);

  fs.rmSync(STAGE, { recursive: true, force: true });
  fs.mkdirSync(STAGE, { recursive: true });

  for (const dir of DIRS) {
    const src = path.join(SOURCE, dir);
    if (!fs.existsSync(src)) { say(`  ${C.y}!${C.r} ${dir} missing`); continue; }
    const n = copyTree(src, path.join(STAGE, dir));
    say(`  ${C.g}✔${C.r} ${dir.padEnd(10)} ${C.d}${n} files${C.r}`);
  }
  for (const file of FILES) {
    const src = path.join(SOURCE, file);
    if (fs.existsSync(src)) { fs.copyFileSync(src, path.join(STAGE, file)); say(`  ${C.g}✔${C.r} ${file}`); }
  }

  // Linux 发行版可以独立于主仓推进版本号（--version），面板里显示的就是这个值
  if (VERSION !== SRC_VERSION) {
    const vf = path.join(STAGE, 'app', 'version.mjs');
    if (fs.existsSync(vf)) {
      fs.writeFileSync(vf, fs.readFileSync(vf, 'utf8').replace(/export const VERSION = '[^']+'/, `export const VERSION = '${VERSION}'`), 'utf8');
      say(`  ${C.g}✔${C.r} version    ${C.d}${SRC_VERSION} → ${VERSION}${C.r}`);
    }
  }

  // linux/ 脚本来自本仓库（仓库根目录，保证 raw 链接 main/install.sh 可用）
  fs.mkdirSync(path.join(STAGE, 'linux'), { recursive: true });
  for (const f of ['install.sh', 'msweb.sh', 'uninstall.sh', 'mariadb.apparmor']) {
    const src = path.join(HERE, f);
    if (fs.existsSync(src)) fs.copyFileSync(src, path.join(STAGE, 'linux', f));
  }
  say(`  ${C.g}✔${C.r} linux      ${C.d}本仓库脚本${C.r}`);

  // Shell scripts must keep LF and be executable inside the tar.
  for (const file of ['linux/install.sh', 'linux/msweb.sh']) {
    const full = path.join(STAGE, file);
    if (!fs.existsSync(full)) continue;
    const text = fs.readFileSync(full, 'utf8').replace(/\r\n/g, '\n');
    fs.writeFileSync(full, text, 'utf8');
    fs.chmodSync(full, 0o755);
  }

  fs.mkdirSync(path.join(STAGE, 'components'), { recursive: true });
  const compReadme = path.join(SOURCE, 'components', 'README.md');
  if (fs.existsSync(compReadme)) fs.copyFileSync(compReadme, path.join(STAGE, 'components', 'README.md'));
  fs.mkdirSync(path.join(STAGE, 'data'), { recursive: true });

  fs.mkdirSync(DIST, { recursive: true });
  const out = path.join(DIST, `${STAGE_NAME}.tar.gz`);
  fs.rmSync(out, { force: true });
  execFileSync('tar', ['-czf', out, '-C', DIST, STAGE_NAME], { stdio: 'inherit' });
  const digest = sha256(out);
  fs.writeFileSync(`${out}.sha256`, `${digest}  ${path.basename(out)}\n`);

  const mb = (fs.statSync(out).size / 1024 / 1024).toFixed(2);
  say('');
  say(`  ${C.b}release${C.r}   dist/${path.basename(out)}`);
  say(`  ${C.d}size    ${mb} MB${C.r}`);
  say(`  ${C.d}sha256  ${digest}${C.r}`);
  say(`  ${C.d}done in ${((Date.now() - started) / 1000).toFixed(1)}s${C.r}\n`);
}

try { main(); } catch (err) {
  console.error(`\n  ${C.y}package failed:${C.r} ${err.stack || err.message}\n`);
  process.exit(1);
}
