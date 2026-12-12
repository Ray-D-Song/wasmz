import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';

it('fd_write writes each iovec exactly once on stdout and stderr', () => {
  const fixture = fileURLToPath(new URL('./fd_write.wasm', import.meta.url));
  const result = spawnSync(process.env.WASMZ || 'wasmz', [fixture], { encoding: 'utf8' });
  expect(result.status).toBe(0);
  // Profiling builds append diagnostics after the guest exits.
  const [guestStderr] = result.stderr.split('[wasi-diag]', 1);
  expect([result.stdout, guestStderr]).toEqual(['ABC', 'AB']);
});
