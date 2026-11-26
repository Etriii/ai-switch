#!/usr/bin/env node
'use strict';
const { spawnSync } = require('node:child_process');
const path = require('node:path');
if (process.platform !== 'win32') {
  process.stderr.write('AI Switch requires Windows PowerShell 5.1.\n');
  process.exit(2);
}
// Direct argv forwarding avoids cmd.exe interpolation of user arguments.
const shell = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
const result = spawnSync(shell, ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, '..', 'ai-switch.ps1'), ...process.argv.slice(2)], {
  stdio: 'inherit', windowsHide: true,
});
if (result.error) {
  process.stderr.write('Could not start Windows PowerShell.\n');
  process.exit(1);
}
process.exit(result.status === null ? 130 : result.status);
