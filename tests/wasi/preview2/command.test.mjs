import { spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';

function run(name, args, status = 0) {
  const file = fileURLToPath(new URL(name + '.wasm', import.meta.url));
  const r = spawnSync(process.env.WASMZ || 'wasmz', [file, ...args], {
    encoding: 'utf8', timeout: 10000, input: 'hello 世界',
    env: { ...process.env, WASMZ_HOST_SECRET: 'hidden' },
  });
  expect(r.status, r.error?.message || r.stderr).toBe(status);
  return r.stdout;
}

it('executes native and adapted commands and preserves explicit exit codes', () => {
  for (const name of ['command', 'adapted'])
    expect(run(name, ['--args', 'abc'])).toBe('hello: abc\n');
  expect(run('command', ['--args', 'exit'], 1)).toBe('hello: exit\n');
  run('exit-code', [], 7);
});

it('isolates preopens, environment and streams', () => {
  const root = mkdtempSync(join(tmpdir(), 'wasmz-dir-'));
  try {
    const a = join(root, 'a'), b = join(root, 'b');
    mkdirSync(a);
    mkdirSync(b);
    writeFileSync(join(a, 'data'), 'one');
    writeFileSync(join(b, 'data'), 'two');
    writeFileSync(join(root, 'outside'), 'safe');
    symlinkSync('../outside', join(a, 'escape'));
    const fs = (mode, ...flags) => run('filesystem', [...flags, '--args', mode]);
    expect(fs('operations', '--dir', a + '::/sandbox')).toBe('operations passed\n');
    expect(fs('denied')).toBe('denied\n');
    expect(fs('read', '--dir-ro', a + '::/sandbox')).toBe('one\n');
    expect(fs('escape', '--dir', a + '::/sandbox')).toBe('contained\n');
    expect(readFileSync(join(root, 'outside'), 'utf8')).toBe('safe');
    expect(fs('write', '--dir', a + '::/sandbox')).toBe('hAllo!\n');
    expect(fs('two', '--dir-ro', a + '::/one', '--dir-ro', b + '::/two')).toBe('one:two\n');
    expect(fs('env', '--env', 'VISIBLE=yes', '--cwd', '/sandbox')).toBe('yes\n/sandbox\n');
    expect(fs('stdio')).toBe('hello 世界');
  } finally {
    rmSync(root, { recursive: true });
  }
}, 30000);

it('denies network by default and exchanges TCP and UDP on both loopback families', () => {
  expect(run('network', ['--args', 'denied'])).toBe('');
  for (const family of ['v4', 'v6']) {
    expect(run('network', ['--allow-dns', '--allow-listen', '--allow-connect', '--args', family])).toBe('ok\n');
  }
});
