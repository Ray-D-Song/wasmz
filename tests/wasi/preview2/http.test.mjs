import { request } from 'node:http';
import { spawn, execFileSync, execFile } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer as httpsServer } from 'node:https';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { expect, it } from 'vitest';

const wasm = process.env.WASMZ || 'wasmz';
const fixture = name => fileURLToPath(new URL(name + '.wasm', import.meta.url));
const client = (addr, mode, ...options) => promisify(execFile)(wasm, [
  fixture('client'), ...(mode === 'denied' ? [] : ['--allow-http']), ...options, '--args', mode + ' ' + addr,
], { timeout: 8000 });
async function listen(server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return '127.0.0.1:' + server.address().port;
}

it('streams a real proxy, handles multiple requests and denies outbound access by default', async () => {
  const reservation = createServer();
  const addr = await listen(reservation);
  await new Promise(resolve => reservation.close(resolve));
  const proxy = spawn(wasm, [fixture('proxy'), '--serve', addr]);
  let log = '';
  proxy.stderr.on('data', b => log += b);
  try {
    await Promise.race([once(proxy.stderr, 'data'), once(proxy, 'exit').then(() => {throw Error(log)})]);
    expect(log).toContain('Listening');
    await client(addr, 'denied');
    const results = await Promise.all([client(addr, 'ok'), client(addr, 'ok')]);
    for (const r of results) expect(r.stdout).toBe('echo:hello\n');
    const body = '0123456789'.repeat(20000);
    const reply = await fetch('http://' + addr + '/large?q=2', { method: 'POST', body, signal: AbortSignal.timeout(8000) });
    expect(reply.headers.get('x-path')).toBe('/large?q=2');
    expect(await reply.text()).toBe('echo:' + body);
    const trailers = await new Promise((resolve, reject) => {
      const req = request('http://' + addr + '/trailers', {
        method: 'POST', headers: { Trailer: 'x-check' }, signal: AbortSignal.timeout(5000),
      }, res => {
        res.on('error', reject);
        res.on('end', () => resolve(res.trailers));
        res.resume();
      });
      req.on('error', reject);
      req.write('body');
      req.addTrailers({ 'x-check': 'received' });
      req.end();
    });
    expect(trailers['x-echo']).toBe('received');
    expect(log).not.toContain('failed');
  } finally {
    if (proxy.exitCode == null && proxy.signalCode == null) {
      proxy.kill();
      await once(proxy, 'exit');
    }
  }
}, 20000);

it('times out stalled requests and cancels dropped futures', async () => {
  const sockets = new Set();
  const server = createServer(socket => { sockets.add(socket); socket.resume(); });
  try {
    const addr = await listen(server);
    await client(addr, 'timeout');
    await client(addr, 'cancel');
  } finally {
    for (const s of sockets) s.destroy();
    server.close();
  }
}, 20000);

it('checks the TLS chain and accepts an explicitly trusted local CA', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'wasmz-tls-'));
  const openssl = (...args) => execFileSync('openssl', args, { cwd: dir, stdio: 'pipe' });
  let server;
  try {
    openssl('req','-x509','-newkey','rsa:2048','-nodes','-keyout','ca.key','-out','ca.pem','-days','1','-subj','/CN=wasmz-test');
    openssl('req','-newkey','rsa:2048','-nodes','-keyout','server.key','-out','server.csr','-subj','/CN=localhost','-addext','subjectAltName=DNS:localhost,IP:127.0.0.1');
    openssl('x509','-req','-in','server.csr','-CA','ca.pem','-CAkey','ca.key','-CAcreateserial','-out','server.pem','-days','1','-copy_extensions','copy');
    server = httpsServer({key:readFileSync(join(dir,'server.key')),cert:readFileSync(join(dir,'server.pem'))}, (req,res) => {
      res.writeHead(201, { 'x-path':req.url });
      res.write('echo:');
      req.pipe(res);
    });
    const addr = (await listen(server)).replace('127.0.0.1','localhost');
    await client(addr,'tls-denied');
    const r = await client(addr,'tls','--http-ca-file',join(dir,'ca.pem'));
    expect(r.stdout).toBe('echo:hello\n');
  } finally {
    server?.closeAllConnections();
    server?.close();
    rmSync(dir,{recursive:true,force:true});
  }
}, 25000);
