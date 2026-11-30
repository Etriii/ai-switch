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
  for (const [args, status] of [[['--help'], 0], [['--version'], 0], [['unknown'], 2], [['--help', 'extra'], 2], [['x & echo UNSAFE'], 2], [['update', '--source'], 2], [['update', '--bad'], 2], [['update', '--source', ''], 2], [['update'], 1], [[], 2]]) {
    const result = run(args);
    assert.equal(result.status, status, result.stderr + result.stdout);
    assert.equal(result.stderr, '');
    assert.ok(!result.stdout.includes('UNSAFE\r\n'));
  }
  const version = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version;
  assert.equal(run(['--version']).stdout.trim(), `ai-switch ${version}`);
});

test('installed npm command refreshes its own runtime from local source', { skip: process.platform !== 'win32' }, () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-switch-update-test-'));
  const source = path.join(temp, 'source with spaces & symbols');
  const prefix = path.join(temp, 'npm prefix');
  const env = { ...process.env, npm_config_prefix: prefix, npm_config_cache: path.join(temp, 'cache'), npm_config_offline: 'true', npm_config_audit: 'false', npm_config_fund: 'false' };
  const npm = spawnSync(process.env.ComSpec || 'cmd.exe', ['/d', '/s', '/c', 'where npm.cmd'], { encoding: 'utf8' });
  assert.equal(npm.status, 0, npm.stderr);
  const cli = path.join(path.dirname(npm.stdout.trim().split(/\r?\n/)[0]), 'node_modules/npm/bin/npm-cli.js');
  const invoke = (args) => spawnSync(process.execPath, [cli, ...args], { cwd: temp, encoding: 'utf8', env, timeout: 60000 });
  try {
    fs.mkdirSync(source);
    const assets = [...fs.readFileSync(path.join(root, 'runtime.psd1'), 'utf8').matchAll(/'([^']+\.(?:ps1|psm1|psd1|cmd|md))'/g)].map((m) => m[1]);
    for (const asset of [...assets, 'package.json', 'bin/ai-switch.cjs']) {
      const destination = path.join(source, asset);
      fs.mkdirSync(path.dirname(destination), { recursive: true });
      fs.copyFileSync(path.join(root, asset), destination);
    }
    const install = invoke(['install', '--global', '--ignore-scripts', '--install-links', '--', source]);
    assert.equal(install.status, 0, install.stderr + install.stdout);
    const installed = path.join(prefix, 'node_modules/ai-switch');
    assert.ok(!fs.lstatSync(installed).isSymbolicLink(), 'runtime must be a copy');
    fs.appendFileSync(path.join(source, 'README.md'), '\nLocal update proof.\n');
    const updated = spawnSync(process.execPath, [path.join(installed, 'bin/ai-switch.cjs'), 'update', '--source', source], { cwd: temp, encoding: 'utf8', env, timeout: 60000 });
    assert.equal(updated.status, 0, updated.stderr + updated.stdout);
    assert.match(updated.stdout, /AI Switch updated/);
    assert.match(fs.readFileSync(path.join(installed, 'README.md'), 'utf8'), /Local update proof/);
    assert.ok(!fs.lstatSync(installed).isSymbolicLink());
    const version = spawnSync(process.execPath, [path.join(installed, 'bin/ai-switch.cjs'), '--version'], { encoding: 'utf8', env });
    assert.equal(version.status, 0, version.stderr);
    assert.equal(version.stdout.trim(), `ai-switch ${JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version}`);
  } finally {
    assert.equal(path.dirname(temp), os.tmpdir());
    assert.match(path.basename(temp), /^ai-switch-update-test-/);
    fs.rmSync(temp, { recursive: true, force: true });
  }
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
