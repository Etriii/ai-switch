'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');
const root = path.resolve(__dirname, '..');
const run = (args) => spawnSync(process.execPath, [path.join(root, 'bin/ai-switch.cjs'), ...args], { cwd: root, encoding: 'utf8' });
test('npm launcher forwards arguments and runtime exit codes', { skip: process.platform !== 'win32' }, () => {
  for (const [args, status] of [[['--help'], 0], [['--version'], 0], [['unknown'], 2], [['--help', 'extra'], 2], [['x & echo UNSAFE'], 2], [[], 2]]) {
    const result = run(args);
    assert.equal(result.status, status, result.stderr + result.stdout);
    assert.equal(result.stderr, '');
    assert.ok(!result.stdout.includes('UNSAFE\r\n'));
  }
  const version = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version;
  assert.equal(run(['--version']).stdout.trim(), `ai-switch ${version}`);
});
test('npm package contains exactly the owned runtime and launcher', { skip: process.platform !== 'win32' }, () => {
  // Fixed command; no user or repository strings are interpolated into a shell.
  const result = spawnSync(process.env.ComSpec || 'cmd.exe', ['/d', '/s', '/c', 'npm.cmd pack --dry-run --json --ignore-scripts'], { cwd: root, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  const actual = JSON.parse(result.stdout)[0].files.map((f) => f.path).sort();
  const manifest = fs.readFileSync(path.join(root, 'runtime.psd1'), 'utf8');
  const assets = [...manifest.matchAll(/'([^']+\.(?:ps1|psm1|psd1|cmd|md))'/g)].map((m) => m[1]);
  assert.deepEqual(actual, [...assets, 'bin/ai-switch.cjs', 'package.json'].sort());
});
test('release ZIP includes exactly the runtime and a matching checksum', { skip: process.platform !== 'win32' }, () => {
  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-switch-release-test-'));
  const powershell = path.join(process.env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe');
  try {
    const build = spawnSync(powershell, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(root, 'tools/build-release.ps1'), '-Output', output], { cwd: root, encoding: 'utf8' });
    assert.equal(build.status, 0, build.stderr + build.stdout);
    const zipName = fs.readdirSync(output).find((name) => name.endsWith('.zip'));
    const zipPath = path.join(output, zipName);
    const sum = crypto.createHash('sha256').update(fs.readFileSync(zipPath)).digest('hex');
    assert.equal(fs.readFileSync(`${zipPath}.sha256`, 'utf8'), `${sum}  ${zipName}\n`);
    const inspect = spawnSync(powershell, ['-NoProfile', '-Command', 'Add-Type -AssemblyName System.IO.Compression.FileSystem; $archive=[IO.Compression.ZipFile]::OpenRead($env:AI_SWITCH_TEST_ARCHIVE); try { ConvertTo-Json -InputObject @($archive.Entries.FullName | Sort-Object) -Compress } finally { $archive.Dispose() }'], {
      encoding: 'utf8', env: { ...process.env, AI_SWITCH_TEST_ARCHIVE: zipPath },
    });
    assert.equal(inspect.status, 0, inspect.stderr);
    const assets = [...fs.readFileSync(path.join(root, 'runtime.psd1'), 'utf8').matchAll(/'([^']+\.(?:ps1|psm1|psd1|cmd|md))'/g)].map((m) => m[1]);
    assert.deepEqual(JSON.parse(inspect.stdout).sort(), assets.sort());
  } finally {
    assert.equal(path.dirname(output), os.tmpdir());
    assert.match(path.basename(output), /^ai-switch-release-test-/);
    fs.rmSync(output, { recursive: true, force: true });
  }
});
