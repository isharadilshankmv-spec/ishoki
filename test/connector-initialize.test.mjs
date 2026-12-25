import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const exec = promisify(execFile);
const root = fileURLToPath(new URL('../', import.meta.url));
test('connector-initialize uses the production Swift implementation', { skip: process.platform !== 'darwin' }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-connector-initialize-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const executable = join(dir, 'check');
  await exec('swiftc', ['-parse-as-library',
    join(root, 'native/ios-app/Poki/Connectors/ConnectorProbe.swift'),
    join(root, 'test/fixtures/connector-initialize/Support.swift'),
    join(root, 'test/fixtures/connector-initialize/main.swift'), '-o', executable], { timeout: 180_000 });
  const { stdout } = await exec(executable, [], { timeout: 10_000 });
  assert.match(stdout, /PASS: connector-initialize/);
});
