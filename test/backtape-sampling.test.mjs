import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir, release } from 'node:os';
import { fileURLToPath } from 'node:url';

const exec = promisify(execFile);
const root = fileURLToPath(new URL('../', import.meta.url));
test('backtape-sampling uses the production Swift implementation', { skip: process.platform !== 'darwin' || Number(release().split('.')[0]) < 25 }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-backtape-sampling-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const executable = join(dir, 'check');
  await exec('swiftc', ['-parse-as-library', '-target', `${process.arch === 'arm64' ? 'arm64' : 'x86_64'}-apple-macos26.0`,
    join(root, 'native/ios-app/Poki/History/BacktapeWriter.swift'),
    join(root, 'test/fixtures/backtape-sampling/Support.swift'),
    join(root, 'test/fixtures/backtape-sampling/main.swift'), '-o', executable], { timeout: 180_000 });
  const { stdout } = await exec(executable, [], { timeout: 10_000 });
  assert.match(stdout, /PASS: backtape-sampling/);
});
