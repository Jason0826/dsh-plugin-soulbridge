// @tool name: sbp-install-hooks
// @tool desc: 给当前克隆设置 core.hooksPath，让产物检查成为提交门禁
// @tool when: 新克隆仓库后，或提交前确认钩子真的装上了
// @tool cmd: node scripts/install-hooks.mjs [--check]
// @tool kind: deploy
/**
 * Turn the artifact check into a commit gate for every repo we work in.
 *
 * `core.hooksPath` is local git config, so it has to be set once per clone. This script does
 * that and refuses to pretend it worked: it prints the resolved path and the hook command.
 *
 *   node scripts/install-hooks.mjs            # this repo
 *   node scripts/install-hooks.mjs --check    # exit 1 when hooks are not installed
 */
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync } from 'node:fs';
import { join } from 'node:path';

const check = process.argv.includes('--check');
const root = process.cwd();
const hooksDir = join(root, 'scripts', 'githooks');
const hookFile = join(hooksDir, 'pre-commit');

if (!existsSync(hookFile)) {
  console.error(`缺少 ${hookFile}`);
  process.exit(1);
}

const current = spawnSync('git', ['config', '--get', 'core.hooksPath'], { encoding: 'utf8' });
const configured = current.stdout.trim();

if (check) {
  if (configured !== hooksDir && configured !== 'scripts/githooks') {
    console.error(`pre-commit 钩子未安装（core.hooksPath=${configured || '未设置'}）`);
    process.exit(1);
  }
  console.log(`pre-commit 钩子已安装（${configured}）`);
  process.exit(0);
}

// Relative on purpose: git runs hooks with the working tree root as cwd, so a relative path
// survives the checkout moving drives. An absolute one does not -- 2026-11-26 the repo was
// copied from D: to E:, core.hooksPath still said D:..., and every commit silently skipped
// the artifact gate while `install-hooks.mjs --check` would have called it installed.
const set = spawnSync('git', ['config', 'core.hooksPath', 'scripts/githooks'], { encoding: 'utf8' });
if (set.status !== 0) {
  console.error(set.stderr.trim());
  process.exit(1);
}
try {
  chmodSync(hookFile, 0o755);
} catch {
  // Windows ignores the mode; git still runs the hook through sh.
}
console.log(`core.hooksPath -> ${hooksDir}`);
console.log('提交时会跑 scripts/check-diff-artifacts.mjs；命中替换/编码痕迹则拒绝提交。');
