import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const required = [
  'testFailedPasscodeDeletionKeepsAutomaticUnlockOnUntilRetrySucceeds',
  'testFailedPasscodeUpdateKeepsTheSavedPasscodeAndSwitchOn',
  'testSavingAndTurningOffAutomaticUnlockUpdatesThePrivateKeychain',
].map(name => `Test Case '-[AutoUnlockTests ${name}]' passed (0.001 seconds).`).join('\n');

async function runFixture(suitePassed) {
  const folder = await mkdtemp(join(tmpdir(), 'poki-unlock-runner-'));
  try {
    const bin = join(folder, 'bin');
    const app = join(folder, 'Poki.app');
    await mkdir(bin);
    await mkdir(app);
    await writeFile(join(app, 'Info.plist'), '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.poki.fixture</string></dict></plist>');
    const log = join(folder, 'fixture.log');
    await writeFile(log, `${required}\n${suitePassed ? '' : "Test Case '-[AutoUnlockTests anotherRegression]' failed.\n"}Test Suite 'AutoUnlockTests' ${suitePassed ? 'passed' : 'failed'}.\n`);
    for (const [name, body] of Object.entries({
      'xcode-select': 'echo /synthetic/Xcode',
      codesign: 'exit 0',
      xcrun: 'if [ "$1" = simctl ] && [ "$2" = launch ]; then cat "$POKI_FIXTURE_LOG"; exit "$POKI_FIXTURE_STATUS"; fi\nexit 0',
    })) {
      await writeFile(join(bin, name), `#!/bin/bash\n${body}\n`, { mode: 0o755 });
    }
    return spawnSync('bash', [join(root, 'native/ios-app/scripts/auto-unlock-deletion-tests.sh'),
      'synthetic-device', app, join(folder, 'out')], {
      encoding: 'utf8', timeout: 10_000,
      env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, POKI_FIXTURE_LOG: log,
        POKI_FIXTURE_STATUS: suitePassed ? '0' : '1' },
    });
  } finally {
    await rm(folder, { recursive: true, force: true });
  }
}

test('auto-unlock runner rejects a failed suite even when its named regressions pass', { skip: process.platform !== 'darwin' }, async () => {
  const result = await runFixture(false);
  assert.ifError(result.error);
  assert.notEqual(result.status, 0, result.stdout + result.stderr);
});

test('auto-unlock runner accepts a passed suite with all named regressions', { skip: process.platform !== 'darwin' }, async () => {
  const result = await runFixture(true);
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stdout + result.stderr);
});
