import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
const exec = promisify(execFile);
const root = fileURLToPath(new URL('../', import.meta.url));
test('history-reconnect-route regression in production Swift', {skip: process.platform !== 'darwin'}, async t => {
 const dir = await mkdtemp(join(tmpdir(), 'poki-history-reconnect-route-'));
 t.after(() => rm(dir, {recursive:true, force:true}));
 let source = await readFile(join(root, 'native/ios-app/Poki/History/HistoryReconnect.swift'), 'utf8');
 const begin = source.indexOf('let route = HistoryReconnectRoute');
 const end = source.indexOf('let asks =', begin);
 const helper = source.indexOf('enum HistoryReconnectRoute');
 let reader;
 if (source.includes('final class HistoryReconnectRequest')) {
   reader = 'HistoryReconnectRequest.read(from: connection, completion: completion)';
 } else {
   const receive = source.indexOf('connection.receive(');
   reader = source.slice(receive, source.indexOf('let route =', receive)) + 'completion(String(first))\n }';
 }
 source = 'import Foundation\n' + source.slice(helper) + '\nfunc routeFlags(_ first:String)->(Bool,Bool) {\n' + source.slice(begin,end) + '\nreturn (reconnects,readies)\n}\nfunc readRequest(from connection:NWConnection,completion:@escaping(String)->Void) {\n' + reader + '\n}';
 await writeFile(join(dir, 'Source.swift'), source);
 const bin = join(dir, 'check');
 await exec('swiftc', ['-parse-as-library', join(dir, 'Source.swift'), join(root, 'test/fixtures/history-reconnect-route/Support.swift'), join(root, 'test/fixtures/history-reconnect-route/main.swift'), '-o', bin], {timeout:180000});
 const {stdout} = await exec(bin, [dir], {timeout:10000});
 assert.match(stdout, /PASS: history-reconnect-route/);
});
