import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, symlink, unlink, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const scripts = fileURLToPath(new URL('../shared/skills/agent-toolchain/scripts/', import.meta.url));
const psDriver = path.join(scripts, 'agent-toolchain.ps1');
const shSource = (await readFile(path.join(scripts, 'agent-toolchain.sh'), 'utf8')).replaceAll('\r\n', '\n');
const shFunctions = shSource.replace(/\nmain "\$@"\s*$/, '');
assert.notEqual(shFunctions, shSource, 'isolate the driver before supplying test doubles');

async function sandbox(t, parent = os.tmpdir()) {
  const root = await mkdtemp(path.join(parent, 'agent-toolchain-guards-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  return root;
}

function run(root, command, args, input, env) {
  const result = spawnSync(command, args, {
    input, cwd: root, windowsHide: true, encoding: 'utf8', timeout: 15000,
    env: {
      ...process.env, HOME: root, SHELL: '/bin/bash', DRIVER_DIR: scripts.replaceAll('\\', '/'),
      AGENT_TOOLCHAIN_HOME: path.join(root, 'tools').replaceAll('\\', '/'),
      AGENT_TOOLCHAIN_BIN: path.join(root, 'bin').replaceAll('\\', '/'), ...env,
    },
  });
  assert.ifError(result.error);
  return { code: result.status, output: result.stdout + result.stderr };
}

function shell(root, body, args = [], env = {}) {
  // Feed the source on stdin to avoid the Windows command-line length limit.
  return run(root, 'sh', ['-s', '--', ...args], shFunctions + '\n' + body + '\n', env);
}

const drivers = {
  POSIX: (root, args, env) => shell(root, `
SCRIPT_DIR=$DRIVER_DIR
${process.platform === 'win32' ? 'python3() { python -X utf8 "$@"; }' : ''}
detect_platform() { PLATFORM_OS=linux; PLATFORM=linux-x64; }
main "$@"`, args, env),
};
if (process.platform === 'win32') {
  drivers.PowerShell = (root, args, env) => run(root, 'pwsh.exe', ['-NoProfile', '-File', psDriver, ...args], undefined, env);
}

for (const [platform, driver] of Object.entries(drivers)) {

  test(platform + ' checks effective Git rules for the selected targets before configuring', async t => {
    // A temporary project beneath this checkout exercises real Git rules without editing the index.
    const parent = fileURLToPath(new URL('.', import.meta.url));
    if (!(await readdir(path.dirname(parent))).includes('.git')) return t.skip('no checkout');
    const root = await sandbox(t, parent);
    const ignore = path.join(root, '.gitignore');
    const args = ['configure', '--client', 'zcode', '--project', '.'];
    for (const rules of ['/.codegraph/\n!/.codegraph/\n', '!/.zcode/config.json\n', '!/.zcode\n', '/.zcode/\n!/.zcode\n']) {
      await writeFile(ignore, rules);
      const result = driver(root, args);
      assert.notEqual(result.code, 0, result.output);
      assert.match(result.output, /Git/);
      assert.deepEqual(await readdir(root), ['.gitignore']);
      assert.equal(await readFile(ignore, 'utf8'), rules);
    }
    const broken = driver(root, args, { GIT_DIR: path.join(root, 'invalid') });
    assert.notEqual(broken.code, 0, broken.output);
    assert.match(broken.output, /fatal:/);
    assert.deepEqual(await readdir(root), ['.gitignore']);
    // The later directory rule wins even before the directory exists. The unselected client is irrelevant.
    await writeFile(ignore, '!/.codex/\n!/.zcode\n/.zcode/\n!/.codegraph\n/.codegraph/\n');
    const result = driver(root, args);
    assert.equal(result.code, 0, result.output);
    const ignored = run(root, 'git', ['check-ignore', '--', '.codegraph/', '.zcode/config.json']);
    assert.equal(ignored.code, 0, ignored.output);
    assert.deepEqual(ignored.output.trim().split(/\r?\n/), ['.codegraph/', '.zcode/config.json']);
  });

  test(platform + ' refuses tracked project targets before writes', async t => {
    const root = await sandbox(t);
    const args = ['configure', '--client', 'codex', '--project', '.'];
    const env = { GIT_DIR: 'fixture' };
    const result = platform === 'POSIX'
      ? shell(root, `
SCRIPT_DIR=$DRIVER_DIR
detect_platform() { :; }
git() { echo '.codex/config.toml'; }
main "$@"`, args, env)
      : run(root, 'pwsh.exe', ['-NoProfile', '-Command', `
function git { $global:LASTEXITCODE = 0; '.codex/config.toml' }
& (Join-Path $env:DRIVER_DIR 'agent-toolchain.ps1') configure --client codex --project .
`], undefined, env);
    assert.notEqual(result.code, 0, result.output);
    assert.match(result.output, /Git.*\.codex\/config\.toml/);
    assert.deepEqual(await readdir(root), []);
  });

  test(platform + ' rejects installation flags before dispatching writers', async t => {
    const root = await sandbox(t);
    for (const args of [
      ['configure', '--client', 'both', '--dry-run'],
      ['configure', '--client', 'both', '--apply'],
      ['maintain', '--sync', '--dry-run'],
    ]) {
      const result = driver(root, [...args, '--project', '.']);
      assert.notEqual(result.code, 0, result.output);
      assert.match(result.output, /--dry-run|--apply/);
      assert.deepEqual(await readdir(root), []);
    }
  });


  test(platform + ' checks only selected clients and ignores fenced AGENTS examples', async t => {
    const root = await sandbox(t);
    await mkdir(path.join(root, '.zcode/config.json'), { recursive: true });
    const sample = ['```markdown', '## CodeGraph 与 RTK', '<!-- agent-toolchain-managed:v4 -->',
      '```', '  ~~~~', '## AI 工具', '  ~~~~', ''].join('\n');
    const agents = path.join(root, 'AGENTS.md');
    await writeFile(agents, sample);
    const configure = () => driver(root, ['configure', '--client', 'codex', '--project', '.']);
    const first = configure();
    assert.equal(first.code, 0, first.output);
    const after = await readFile(agents, 'utf8');
    assert.ok(after.startsWith(sample));
    assert.match(after.slice(sample.length), /^## CodeGraph 与 RTK$/m);
    const again = configure();
    assert.equal(again.code, 0, again.output);
    assert.equal(await readFile(agents, 'utf8'), after);
  });

  test(platform + ' validates the ZCode transport and argument array without coercion', async t => {
    const root = await sandbox(t);
    const config = path.join(root, '.zcode/config.json');
    await mkdir(path.dirname(config), { recursive: true });
    await mkdir(path.join(root, '.codex/config.toml'), { recursive: true });
    const expected = { command: 'codegraph', args: ['serve', '--mcp'],
      env: { CODEGRAPH_TELEMETRY: '0', CODEGRAPH_NO_UPDATE_CHECK: '1', DO_NOT_TRACK: '1' } };
    for (const invalid of [{ args: ['serve,--mcp'] }, { args: { serve: 1, '--mcp': 2 } }, { type: 'http' }, null]) {
      const data = JSON.stringify({ mcp: { servers: { codegraph: { ...expected, ...invalid } } } });
      await writeFile(config, data);
      const result = driver(root, ['configure', '--client', 'zcode', '--project', '.']);
      assert.equal(result.code === 0, !invalid, result.output);
      if (invalid) {
        assert.match(result.output, /CodeGraph/);
        assert.deepEqual((await readdir(root)).sort(), ['.codex', '.zcode']);
      }
      assert.equal(await readFile(config, 'utf8'), data);
    }
  });

  test(platform + ' rejects overlapping TOML keys and checks the actual ordered args', async t => {
    const root = await sandbox(t);
    const config = path.join(root, '.codex/config.toml');
    await mkdir(path.dirname(config));
    const configure = () => driver(root, ['configure', '--client', 'both', '--project', '.']);
    const table = args => '[mcp_servers.codegraph]\ncommand = "codegraph"\n' + args +
      '\n[mcp_servers.codegraph.env]\nCODEGRAPH_TELEMETRY = "0"\nCODEGRAPH_NO_UPDATE_CHECK = "1"\nDO_NOT_TRACK = "1"\n';
    for (const bad of [
      '[mcp_servers]\ncodegraph = { command = "other" }',
      '"mcp_servers" . "codegraph".command = "other"',
      'matrix = [\n  [1, 2],\n]\nmcp_servers.codegraph.command = "other"',
      '[mcp_servers]\nmatrix = [\n  [1]\n]\ncodegraph = {command = "other"}',
      'mcp_servers = { codegraph = {command = "other"} }',
      '[mcp_servers]\n"codegr\\u0061ph".command = "other"',
      table('args = [\n"--mcp",\n"serve",\n]'),
      table('args = [\n"serve",\n"--mcp",\n"extra",\n]'),
      table('args = [\n"serve",\n"""extra\n""",\n"--mcp",\n]'),
      table('args = []\nother = [\n"serve",\n"--mcp",\n]'),
    ]) {
      await writeFile(config, bad);
      const result = configure();
      assert.notEqual(result.code, 0, bad);
      assert.match(result.output, /CodeGraph|codegraph/);
      assert.deepEqual(await readdir(root), ['.codex']);
      assert.equal(await readFile(config, 'utf8'), bad);
    }
    const valid = 'matrix = [ # ]\n  [["mcp_servers"]],\n  ["]", "["],\n]\n' +
      '[mcp_servers]\nother = { command = "other" }\n' + table('args = ["serve", "--mcp"]');
    await writeFile(config, valid);
    const result = configure();
    assert.equal(result.code, 0, result.output);
    assert.equal(await readFile(config, 'utf8'), valid);
  });

  test(platform + ' recognizes equivalent CodeGraph headers and rejects conflicting tables before writes', async t => {
    const root = await sandbox(t);
    const config = path.join(root, '.codex', 'config.toml');
    await mkdir(path.dirname(config));
    const other = '[mcp_servers."other.#1"]\ncommand = "keep"\n';
    const main = `  [ "mcp_servers" . 'codegraph' ] # main
command = "codegraph"
args = [
    "serve",
    "--mcp",
]
`;
    const env = `[mcp_servers."codegraph".'env'] # environment
CODEGRAPH_TELEMETRY = "0"
CODEGRAPH_NO_UPDATE_CHECK = "1"
DO_NOT_TRACK = "1"
`;
    const configure = () => driver(root, ['configure', '--client', 'codex', '--project', '.']);
    for (const conflict of [main, env, main + env + '[mcp_servers.codegraph]\n',
      main + env.replace('"1"', '"0"'), '[mcp_servers."codegr\\u0061ph"]\ncommand = "other"\n']) {
      await writeFile(config, other + conflict);
      const result = configure();
      assert.notEqual(result.code, 0, result.output);
      assert.match(result.output, /CodeGraph|codegraph/);
      assert.equal(await readFile(config, 'utf8'), other + conflict);
      assert.deepEqual(await readdir(root), ['.codex']);
    }
    const compatible = (other + main + env).replaceAll('\n', '\r\n');
    await writeFile(config, compatible);
    const existing = configure();
    assert.equal(existing.code, 0, existing.output);
    assert.equal(await readFile(config, 'utf8'), compatible);
    for (const prefix of [other, ...["'''", '"""'].map(delimiter =>
      `[mcp_servers.other.env]\nEXAMPLE = ${delimiter}\n${main}${env}${delimiter}\n`)]) {
      await writeFile(config, prefix);
      const added = configure();
      assert.equal(added.code, 0, added.output);
      const merged = await readFile(config, 'utf8');
      assert.ok(merged.startsWith(prefix));
      assert.equal(merged.slice(prefix.length).match(/^\[mcp_servers\.codegraph\]$/gm)?.length, 1);
      const again = configure();
      assert.equal(again.code, 0, again.output);
      assert.equal(await readFile(config, 'utf8'), merged);
    }
  });
}

test('PowerShell preserves nested ZCode settings or stops before creating any project files',
  { skip: !drivers.PowerShell }, async t => {
    const root = await sandbox(t);
    const config = path.join(root, '.zcode', 'config.json');
    await mkdir(path.dirname(config));
    for (const depth of [110, 16]) {
      let options = { sentinel: 'unchanged' };
      for (let i = 0; i < depth; i++) options = { child: [options] };
      const original = JSON.stringify({ mcp: { servers: { other: { options } } } });
      await writeFile(config, original);
      const result = drivers.PowerShell(root, ['configure', '--client', 'both', '--project', '.']);
      const after = await readFile(config, 'utf8');
      if (depth === 110) {
        assert.notEqual(result.code, 0, result.output);
        assert.deepEqual(await readdir(root), ['.zcode']);
        assert.equal(after, original);
      } else {
        assert.equal(result.code, 0, result.output);
        const servers = JSON.parse(after).mcp.servers;
        assert.deepEqual(servers.other.options, options);
        assert.equal(servers.codegraph.command, 'codegraph');
      }
    }
  });

const start = '# >>> agent-toolchain command path >>>';
const end = '# <<< agent-toolchain command path <<<';
const legacy = '# agent-toolchain command path';
const shellPath = 'export PATH="/managed/bin:$PATH"';
const linuxPath = 'PATH=/managed/bin:${PATH}';
const environment = '.config/environment.d/90-agent-toolchain.conf';

function updatePaths(root, preview = false) {
  return shell(root, `
PLATFORM=linux-x64
PLATFORM_OS=linux
load_trusted_manifest
write_codegraph_launcher() { echo called > launcher; }
atomic_replace() { mv -f "$1" "$2"; }
network_preflight() { :; }
codegraph_npm_root() { echo "$TOOLCHAIN_HOME/npm"; }
codegraph_npm_ready() { return 0; }
install_tool() { :; }
is_ready() { return 1; }
npm() { die 'unexpected npm command'; }
parse_args bootstrap ${preview ? '--dry-run' : '--apply'}
bootstrap`, [], { HOME: '.', AGENT_TOOLCHAIN_BIN: '/managed/bin' });
}

test('POSIX preflights every PATH file before touching the launcher or earlier profiles', async t => {
  const root = await sandbox(t);
  await mkdir(path.join(root, path.dirname(environment)), { recursive: true });
  const files = ['.bash_profile', '.bashrc', environment];
  for (const [file, bad] of [
    ['.bashrc', start + '\n' + shellPath],
    ['.bashrc', end + '\n' + start],
    ['.bashrc', legacy + '\nexport KEEP=yes'],
    ['.bashrc', [start, shellPath, end, start, shellPath, end].join('\n')],
    [environment, [start, linuxPath, 'KEEP=yes', end].join('\n')],
    [environment, legacy + '\nKEEP=yes'],
    [environment, end],
  ]) {
    const before = files.map(name => name === file ? `keep_top\n${bad}\nkeep_bottom\n` : 'keep\n');
    for (const [i, name] of files.entries()) await writeFile(path.join(root, name), before[i]);
    const result = updatePaths(root);
    assert.notEqual(result.code, 0, result.output);
    assert.ok(result.output.includes(path.basename(file)), result.output);
    assert.deepEqual(await Promise.all(files.map(name => readFile(path.join(root, name), 'utf8'))), before);
    assert.ok(!(await readdir(root)).includes('launcher'));
  }
});

test('POSIX previews PATH for a ready tool and migrates only managed lines idempotently', async t => {
  const root = await sandbox(t);
  await mkdir(path.join(root, path.dirname(environment)), { recursive: true });
  const targets = [['.bash_profile', shellPath], ['.bashrc', shellPath], [environment, linuxPath]];
  for (const [file, line] of targets) await writeFile(path.join(root, file), `before\n${legacy}\n${line}\nafter\n`);
  const preview = updatePaths(root, true);
  assert.equal(preview.code, 0, preview.output);
  for (const [file, line] of targets) {
    assert.ok(preview.output.includes(file), preview.output);
    assert.equal(await readFile(path.join(root, file), 'utf8'), `before\n${legacy}\n${line}\nafter\n`);
  }
  assert.ok(!(await readdir(root)).includes('launcher'));
  for (let attempt = 0; attempt < 2; attempt++) {
    const result = updatePaths(root);
    assert.equal(result.code, 0, result.output);
    for (const [file, line] of targets) {
      const text = await readFile(path.join(root, file), 'utf8');
      const block = `${start}\n${line}\n${end}\n`;
      assert.ok(text.includes(block), text);
      assert.equal(text.replace(block, ''), 'before\nafter\n');
    }
  }
});

test('POSIX updates only the active Bash login file and .bashrc', async t => {
  const profiles = ['.bash_profile', '.bash_login', '.profile'];
  for (let i = 0; i <= profiles.length; i++) {
    const root = await sandbox(t);
    const selected = profiles[i] ?? '.bash_profile';
    for (const name of profiles.slice(i)) await writeFile(path.join(root, name), 'keep\n');
    const preview = updatePaths(root, true);
    assert.equal(preview.code, 0, preview.output);
    assert.deepEqual((await readdir(root)).sort(), profiles.slice(i).sort());
    for (const name of profiles) assert.equal(preview.output.includes(name), name === selected, preview.output);
    if (profiles[i]) {
      await writeFile(path.join(root, selected), start + '\n');
      const conflict = updatePaths(root);
      assert.notEqual(conflict.code, 0, conflict.output);
      assert.deepEqual((await readdir(root)).sort(), profiles.slice(i).sort());
      assert.equal(await readFile(path.join(root, selected), 'utf8'), start + '\n');
      await writeFile(path.join(root, selected), 'keep\n');
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      const result = updatePaths(root);
      assert.equal(result.code, 0, result.output);
      const block = [start, shellPath, end, ''].join('\n');
      assert.equal(await readFile(path.join(root, selected), 'utf8'), (profiles[i] ? 'keep\n' : '') + block);
      assert.equal(await readFile(path.join(root, '.bashrc'), 'utf8'), block);
      for (const name of profiles.slice(i + 1)) assert.equal(await readFile(path.join(root, name), 'utf8'), 'keep\n');
      assert.deepEqual((await readdir(root)).filter(name => profiles.includes(name)).sort(),
        (profiles[i] ? profiles.slice(i) : [selected]).sort());
    }
  }
});

const rtkPlatform = process.platform === 'darwin' ? 'darwin' : 'linux';
const rtkFixture = `
PLATFORM_OS=${rtkPlatform}
PLATFORM=${rtkPlatform}-x64
load_trusted_manifest
file() { echo '${rtkPlatform === 'darwin' ? 'Mach-O x86_64' : 'ELF x86-64'}'; }
${process.platform === 'win32' ? `
# MSYS may copy directories for ln -s and read links in /c/... notation.
if command -v cygpath >/dev/null; then
  ln() { node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$2" "$3"; }
  readlink() { cygpath -m "$(command readlink "$1")"; }
fi
# Windows cannot rename a directory symlink over another directory symlink.
mv() {
  if [ "$2" = -T ] && [ -L "$3" ] && [ -L "$4" ]; then
    node -e 'require("fs").unlinkSync(process.argv[1])' "$4" || return 1
  fi
  command mv "$@"
}` : ''}
run_tool_version() {
  if [ "$FAIL_CHECK" = yes ] && [ -f "$TOOLCHAIN_BIN/rtk" ] &&
      [ "$(readlink "$TOOLCHAIN_HOME/rtk/current")" = "$TOOLCHAIN_HOME/rtk/$RTK_VERSION" ]; then return 1; fi
  sh "$2" --version
}
`;

test('POSIX installs a new RTK version and cleans up only its own files on failure', async t => {
  const root = await sandbox(t);
  const dir = path.join(root, 'tools/rtk');
  const install = mode => shell(root, `${rtkFixture}
parse_args bootstrap --apply
TMPDIR=.
mkdir -p source
printf '#!/bin/sh\\necho "rtk %s"\\n' "$RTK_VERSION" > source/rtk
chmod 755 source/rtk
tar -czf fixture.tar.gz -C source rtk
RTK_SHA256=$(sha256_file fixture.tar.gz)
download_archive() { cp fixture.tar.gz "$2"; }
case "$MODE" in
  collision)
    existing="$TOOLCHAIN_HOME/rtk/.install-$RTK_VERSION-$$"
    mkdir -p "$existing"
    echo keep > "$existing/marker" ;;
  staging) install() { echo 'staging failed' >&2; return 81; } ;;
esac
install_tool rtk
is_ready rtk`, [], { MODE: mode, FAIL_CHECK: mode === 'publication' ? 'yes' : 'no' });

  const collision = install('collision');
  assert.notEqual(collision.code, 0, collision.output);
  assert.match(collision.output, /安装暂存目录已存在/);
  const [existing] = await readdir(dir);
  assert.match(existing ?? '', /^\.install-/);
  const marker = path.join(dir, existing, 'marker');
  assert.equal(await readFile(marker, 'utf8'), 'keep\n');
  for (const [mode, error] of [['staging', /staging failed/], ['publication', /发布后验证失败/]]) {
    const failed = install(mode);
    assert.notEqual(failed.code, 0, failed.output);
    assert.match(failed.output, error);
    assert.deepEqual(await readdir(dir), [existing]);
    await assert.rejects(readFile(path.join(root, 'bin/rtk')), { code: 'ENOENT' });
  }
  const success = install('success');
  assert.equal(success.code, 0, success.output);
  assert.match(success.output, /已安装/);
  assert.equal(await readFile(marker, 'utf8'), 'keep\n');
  await unlink(path.join(dir, 'current'));
});

test('POSIX republishes only verified RTK versions and rolls back failed publication', async t => {
  const root = await sandbox(t);
  const dir = path.join(root, 'tools/rtk');
  const current = path.join(dir, 'current');
  const launcher = path.join(root, 'bin/rtk');
  const setup = shell(root, `${rtkFixture}
dest="$TOOLCHAIN_HOME/rtk/$RTK_VERSION"
mkdir -p "$dest" "$TOOLCHAIN_HOME/rtk/0.1.0"
printf '#!/bin/sh\\necho "rtk %s"\\n' "$RTK_VERSION" > "$dest/rtk"
chmod 755 "$dest/rtk"
printf 'tool=rtk\\nversion=%s\\narchive_sha256=%s\\nbinary_sha256=%s\\n' "$RTK_VERSION" "$RTK_SHA256" "$(sha256_file "$dest/rtk")" > "$dest/receipt"
echo "$RTK_VERSION"`);
  assert.equal(setup.code, 0, setup.output);
  const version = setup.output.trim();
  const receipt = path.join(dir, version, 'receipt');
  const original = await readFile(receipt, 'utf8');
  const publish = (preview = false, fail = false) => shell(root, `${rtkFixture}
parse_args bootstrap ${preview ? '--dry-run' : '--apply'}
download_archive() { die 'unexpected download'; }
install_tool rtk`, [], { FAIL_CHECK: fail ? 'yes' : 'no' });

  const preview = publish(true);
  assert.equal(preview.code, 0, preview.output);
  assert.match(preview.output, /dry-run: .*rtk/i);
  assert.doesNotMatch(preview.output, /下载/);
  assert.deepEqual(await readdir(root), ['tools']);
  assert.deepEqual((await readdir(dir)).sort(), ['0.1.0', version].sort());

  await writeFile(receipt, original.replace('binary_sha256=', 'binary_sha256=bad'));
  for (const dryRun of [true, false]) {
    const bad = publish(dryRun);
    assert.notEqual(bad.code, 0, bad.output);
    assert.match(bad.output, /receipt binary SHA-256/);
    assert.equal(await readFile(receipt, 'utf8'), original.replace('binary_sha256=', 'binary_sha256=bad'));
    assert.deepEqual(await readdir(root), ['tools']);
  }
  await writeFile(receipt, original);
  await symlink(path.join(dir, '0.1.0'), current, process.platform === 'win32' ? 'junction' : 'dir');
  const failed = publish(false, true);
  assert.notEqual(failed.code, 0, failed.output);
  assert.match(failed.output, /发布后验证失败/);
  assert.equal(await realpath(current), await realpath(path.join(dir, '0.1.0')));
  assert.deepEqual(await readdir(path.dirname(launcher)), []);
  assert.equal(await readFile(receipt, 'utf8'), original);
  await unlink(current);

  const first = publish();
  assert.equal(first.code, 0, first.output);
  const content = await readFile(launcher, 'utf8');
  const target = await realpath(path.join(dir, version));
  assert.equal(await realpath(current), target);
  await unlink(launcher);
  const failedRepair = publish(false, true);
  assert.notEqual(failedRepair.code, 0, failedRepair.output);
  assert.match(failedRepair.output, /发布后验证失败/);
  assert.equal(await realpath(current), target);
  assert.deepEqual(await readdir(path.dirname(launcher)), []);
  const repaired = publish();
  assert.equal(repaired.code, 0, repaired.output);
  assert.equal(await readFile(launcher, 'utf8'), content);
  const ready = publish();
  assert.equal(ready.code, 0, ready.output);
  assert.match(ready.output, /已就绪/);

  await unlink(current);
  const failedAgain = publish(false, true);
  assert.notEqual(failedAgain.code, 0, failedAgain.output);
  assert.match(failedAgain.output, /发布后验证失败/);
  assert.equal(await readFile(launcher, 'utf8'), content);
  assert.equal(await readFile(receipt, 'utf8'), original);
  assert.deepEqual((await readdir(dir)).sort(), ['0.1.0', version].sort());
  await writeFile(launcher, 'unmanaged');
  for (const dryRun of [true, false]) {
    const occupied = publish(dryRun);
    assert.notEqual(occupied.code, 0, occupied.output);
    assert.match(occupied.output, /非受管理目标占用/);
    assert.equal(await readFile(launcher, 'utf8'), 'unmanaged');
    assert.equal(await readFile(receipt, 'utf8'), original);
    assert.deepEqual((await readdir(dir)).sort(), ['0.1.0', version].sort());
  }
});

const psFunctions = String.raw`
[Console]::OutputEncoding = [Text.UTF8Encoding]::new()
$source = Get-Content -Raw -LiteralPath (Join-Path $env:DRIVER_DIR 'agent-toolchain.ps1')
$parts = $source -split '(?m)^Parse-Arguments\r?$'
if ($parts.Count -ne 2) { throw 'cannot isolate driver dispatch' }
. ([scriptblock]::Create($parts[0]))
`;

// Exercise the actual RTK publication and receipt checks without executing a binary or changing PATH.
function publishWindows(root, failure = '') {
  return run(root, 'pwsh.exe', ['-NoProfile', '-Command', psFunctions + String.raw`
Load-TrustedManifest
$script:PlatformName = 'win32-x64'
$version = Get-ToolValue rtk version
$dir = Get-VersionDirectory rtk $version
$current = Get-CurrentFile rtk
$public = Get-PublicToolBinary rtk
function Assert-PeX64 {}
function Invoke-ToolVersion {
  if ($env:FAIL_AT -eq 'verify' -and (Get-CurrentVersion rtk) -eq $version) { return 'invalid' }
  "rtk $($script:Manifest.RTK_VERSION)"
}
function Ensure-UserPath {
  if ($env:FAIL_AT -eq 'restore') {
    $script:lock = [IO.File]::OpenRead($public)
    throw 'injected PATH failure'
  }
}
function Download-Archive { throw 'unexpected download' }
if (-not (Test-Path -LiteralPath $dir)) {
  New-Item -ItemType Directory -Path $dir, $ToolchainBin -Force | Out-Null
  $binary = Get-Binary rtk $dir
  [IO.File]::WriteAllText($binary, 'target')
  [IO.File]::WriteAllLines((Join-Path $dir receipt), @(
    'tool=rtk', "version=$version", "archive_sha256=$(Get-ToolValue rtk sha)", "binary_sha256=$(Get-Sha256 $binary)"
  ))
  if (Test-Path -LiteralPath $current) {
    [IO.File]::WriteAllText((Join-Path $ToolchainBin rtk.cmd), (Get-LegacyRtkLauncher))
  }
}
$script:lock = $null
try {
  if ($env:FAIL_AT -eq 'current') { $script:lock = [IO.File]::OpenRead($current) }
  if ($env:FAIL_AT -eq 'rollback') {
    $script:RollbackTool = 'rtk'
    $script:RollbackVersion = $version
    Invoke-Rollback
  } else { Install-Tool rtk }
} finally {
  if ($script:lock) { $script:lock.Dispose() }
}
`], undefined, { FAIL_AT: failure });
}

async function oldWindowsVersion(t) {
  const root = await sandbox(t);
  await mkdir(path.join(root, 'tools/rtk/0.9.0'), { recursive: true });
  await mkdir(path.join(root, 'bin'));
  await writeFile(path.join(root, 'tools/rtk/current.txt'), '0.9.0\r\n');
  await writeFile(path.join(root, 'tools/rtk/0.9.0/rtk.exe'), 'old');
  await writeFile(path.join(root, 'bin/rtk.exe'), 'old');
  return root;
}

if (process.platform === 'win32') {
  test('PowerShell restores RTK entry points when the current file is locked or verification fails', async t => {
    const root = await oldWindowsVersion(t);
    const bin = path.join(root, 'bin');
    const dir = path.join(root, 'tools/rtk');
    for (const failure of ['current', 'verify']) {
      const result = publishWindows(root, failure);
      assert.notEqual(result.code, 0, result.output);
      assert.match(result.output, failure === 'current' ? /Replace|current\.txt/ : /发布后验证失败/);
      assert.equal(await readFile(path.join(dir, 'current.txt'), 'utf8'), '0.9.0\r\n');
      assert.equal(await readFile(path.join(bin, 'rtk.exe'), 'utf8'), 'old');
      assert.match(await readFile(path.join(bin, 'rtk.cmd'), 'utf8'), /current\.txt/);
      assert.deepEqual((await readdir(bin)).sort(), ['rtk.cmd', 'rtk.exe']);
      assert.equal((await readdir(dir)).length, 3);
    }
    const success = publishWindows(root);
    assert.equal(success.code, 0, success.output);
    assert.deepEqual(await readdir(bin), ['rtk.exe']);
    assert.equal(await readFile(path.join(bin, 'rtk.exe'), 'utf8'), 'target');
    const ready = publishWindows(root);
    assert.equal(ready.code, 0, ready.output);
    assert.match(ready.output, /已就绪/);
  });

  test('PowerShell keeps verified RTK files for retry without overwriting a foreign launcher', async t => {
    const root = await sandbox(t);
    const failed = publishWindows(root, 'verify');
    assert.notEqual(failed.code, 0, failed.output);
    assert.match(failed.output, /发布后验证失败/);
    const bin = path.join(root, 'bin');
    const dir = path.join(root, 'tools/rtk');
    assert.deepEqual(await readdir(bin), []);
    const versions = await readdir(dir);
    assert.equal(versions.length, 1);
    const rollback = publishWindows(root, 'rollback');
    assert.equal(rollback.code, 0, rollback.output);
    assert.equal((await readFile(path.join(dir, 'current.txt'), 'utf8')).trim(), versions[0]);
    const launcher = path.join(bin, 'rtk.exe');
    await unlink(launcher); // unlink the managed hard link before simulating a different file
    await writeFile(launcher, 'foreign');
    const occupied = publishWindows(root);
    assert.notEqual(occupied.code, 0, occupied.output);
    assert.match(occupied.output, /非受管理目标占用/);
    assert.equal(await readFile(launcher, 'utf8'), 'foreign');
  });

  test('PowerShell reports a failed RTK restore and retains the backup and original error', async t => {
    const root = await oldWindowsVersion(t);
    const failed = publishWindows(root, 'restore');
    assert.notEqual(failed.code, 0, failed.output);
    assert.match(failed.output, /injected PATH failure/);
    assert.match(failed.output, /\.bak/);
    const bin = path.join(root, 'bin');
    const backup = (await readdir(bin)).find(name => name.endsWith('.bak'));
    assert.ok(backup, failed.output);
    assert.equal(await readFile(path.join(bin, backup), 'utf8'), 'old');
    assert.equal(await readFile(path.join(root, 'tools/rtk/current.txt'), 'utf8'), '0.9.0\r\n');
    assert.match(await readFile(path.join(bin, 'rtk.cmd'), 'utf8'), /current\.txt/);
  });
}

test('POSIX preserves npm root errors in mandatory preflight before any write', async t => {
  const root = await sandbox(t);
  for (const action of ['bootstrap', 'upgrade']) {
    for (const mode of ['--dry-run', '--apply']) {
      const result = lifecycle(root, 'POSIX', action, mode, '', 'npm');
      assert.notEqual(result.code, 0, result.output);
      assert.match(result.output, /npm fixture diagnostic/);
      assert.doesNotMatch(result.output, /install:|index:rebuild|doctor:full/);
      assert.deepEqual(await readdir(root), []);
    }
  }
});

// Keep version discovery and the real bootstrap/upgrade decisions. Substitute the
// network, tool installation, telemetry, index and health-check boundaries.
function lifecycle(root, platform, action, mode, ready = '', failure = '', project = '.') {
  if (platform === 'POSIX') return shell(root, `
PLATFORM=linux-x64
PLATFORM_OS=linux
load_trusted_manifest
CODEGRAPH_VERSION=2.0.0
npm() {
  if [ "$FAIL_AT" = npm ]; then echo 'npm fixture diagnostic' >&2; return 71; fi
  echo "$TOOLCHAIN_HOME/npm"
}
is_ready() { [ "$READY" = both ] || [ "$1" = "$READY" ]; }
network_preflight() { :; }
install_codegraph_npm() { echo 'install:cg'; }
install_tool() { [ "$FAIL_AT" != rtk ] || die 'rtk failed'; echo 'install:rtk'; }
run_codegraph() { :; }
rebuild_codegraph_index() { [ "$FAIL_AT" != index ] || die 'index failed'; echo 'index:rebuild'; }
doctor() { echo 'doctor:full'; }
parse_args "$@"
check_project
"$ACTION"`, [action, mode, '--project', project], { READY: ready, FAIL_AT: failure });

  return run(root, 'pwsh.exe', ['-NoProfile', '-Command', psFunctions + String.raw`
function Get-CodeGraphNpmRoot { Join-Path $ToolchainHome 'npm' }
function Test-Ready($tool) { $env:READY -eq 'both' -or $tool -eq $env:READY }
function Network-Preflight {}
function Install-CodeGraphNpm { 'install:cg' }
function Install-Tool { if ($env:FAIL_AT -eq 'rtk') { throw 'rtk failed' }; 'install:rtk' }
function Invoke-WithCodeGraphEnvironment {}
function Invoke-RebuildCodeGraphIndex { if ($env:FAIL_AT -eq 'index') { throw 'index failed' }; 'index:rebuild' }
function Invoke-Doctor { 'doctor:full' }
Load-TrustedManifest
$script:Manifest.CODEGRAPH_VERSION = '2.0.0'
$Action = $env:TEST_ACTION
$DriverArgs = @($env:TEST_FLAG, '--project', $env:TEST_PROJECT)
Parse-Arguments
Check-Project
if ($Action -eq 'upgrade') { Invoke-Upgrade } else { Invoke-Bootstrap }
`], undefined, { TEST_ACTION: action, TEST_FLAG: mode, TEST_PROJECT: project, READY: ready, FAIL_AT: failure });
}

for (const platform of Object.keys(drivers)) {
  test(platform + ' rejects a missing CodeGraph manifest before any install or index write', async t => {
    const root = await sandbox(t);
    const dir = path.join(root, 'tools/npm/@colbymchenry/codegraph');
    await mkdir(dir, { recursive: true });
    for (const action of ['bootstrap', 'upgrade']) {
      for (const mode of ['--dry-run', '--apply']) {
        const result = lifecycle(root, platform, action, mode);
        assert.notEqual(result.code, 0, result.output);
        assert.match(result.output, /package\.json/);
        assert.doesNotMatch(result.output, /install:|index:rebuild|doctor:full/);
        assert.deepEqual(await readdir(path.join(root, 'tools')), ['npm']);
        assert.deepEqual(await readdir(dir), []);
      }
    }
  });

  test(platform + ' separates version transitions from repairs during bootstrap and upgrade', async t => {
    const root = await sandbox(t);
    const manifest = path.join(root, 'tools/npm/@colbymchenry/codegraph/package.json');
    const invoke = (action, mode, ready) => lifecycle(root, platform, action, mode, ready);
    for (const [version, rebuild] of [[null, true], ['1.0.0', true], ['2.0.0', false]]) {
      if (version) {
        await mkdir(path.dirname(manifest), { recursive: true });
        await writeFile(manifest, JSON.stringify({ version }));
      }
      const bootstrap = invoke('bootstrap', '--apply');
      if (version === '1.0.0') {
        assert.notEqual(bootstrap.code, 0, bootstrap.output);
        assert.match(bootstrap.output, /upgrade/);
        assert.doesNotMatch(bootstrap.output, /install:/);
      } else {
        assert.equal(bootstrap.code, 0, bootstrap.output);
        assert.match(bootstrap.output, /install:cg/);
      }
      const preview = invoke('upgrade', '--dry-run');
      assert.equal(preview.code, 0, preview.output);
      assert.equal(/codegraph index|全量重建/.test(preview.output), rebuild, preview.output);
      assert.doesNotMatch(preview.output, /index:rebuild|doctor:full/);
      const apply = invoke('upgrade', '--apply');
      assert.equal(apply.code, 0, apply.output);
      assert.match(apply.output, /install:cg[\s\S]*doctor:full/);
      assert.equal(apply.output.includes('index:rebuild'), rebuild, apply.output);
    }
    const rtkOnly = invoke('upgrade', '--apply', 'codegraph');
    assert.equal(rtkOnly.code, 0, rtkOnly.output);
    assert.match(rtkOnly.output, /doctor:full/);
    assert.doesNotMatch(rtkOnly.output, /index:rebuild/);

    await writeFile(manifest, '{');
    const corrupt = invoke('bootstrap', '--apply');
    assert.notEqual(corrupt.code, 0, corrupt.output);
    assert.doesNotMatch(corrupt.output, /install:/);
    await writeFile(manifest, '{"version":"2.0.0"}');
    const rtk = path.join(root, 'tools/rtk');
    await mkdir(path.join(rtk, '0.1.0'), { recursive: true });
    if (platform === 'PowerShell') {
      await writeFile(path.join(rtk, 'current.txt'), '0.1.0\n');
    } else {
      const current = path.join(rtk, 'current');
      await symlink(path.join(rtk, '0.1.0'), current, process.platform === 'win32' ? 'junction' : 'dir');
    }
    const blocked = invoke('bootstrap', '--apply');
    if (platform === 'POSIX') await unlink(path.join(rtk, 'current'));
    assert.notEqual(blocked.code, 0, blocked.output);
    assert.match(blocked.output, /upgrade/);
    assert.doesNotMatch(blocked.output, /install:/);
  });
}

test('POSIX stops on traversal and ignore-file search failures', async t => {
  const root = await sandbox(t);
  await mkdir(path.join(root, '.codegraph'));
  const check = shell(root, `
PROJECT=.
find() { echo 'scan failed' >&2; return 2; }
assert_codegraph_index_safe`);
  assert.notEqual(check.code, 0, check.output);
  assert.match(check.output, /scan failed/);
  await writeFile(path.join(root, '.gitignore'), '# keep\n');
  const conflict = shell(root, `
SCRIPT_DIR=$DRIVER_DIR
PROJECT=.
CLIENT=codex
rg() { echo 'search failed' >&2; return 2; }
configure_project`);
  assert.notEqual(conflict.code, 0, conflict.output);
  assert.match(conflict.output, /search failed/);
  assert.deepEqual((await readdir(root)).sort(), ['.codegraph', '.gitignore']);
  assert.equal(await readFile(path.join(root, '.gitignore'), 'utf8'), '# keep\n');
});

for (const platform of Object.keys(drivers)) {
  test(platform + ' retries interrupted index work for the original project only', async t => {
    const root = await sandbox(t);
    await mkdir(path.join(root, 'other'));
    const manifest = path.join(root, 'tools/npm/@colbymchenry/codegraph/package.json');
    await mkdir(path.dirname(manifest), { recursive: true });
    await writeFile(manifest, '{"version":"1.0.0"}');
    const upgrade = (ready, failure = '', project = '.', mode = '--apply') =>
      lifecycle(root, platform, 'upgrade', mode, ready, failure, project);
    const interrupted = upgrade('', 'rtk');
    assert.notEqual(interrupted.code, 0, interrupted.output);
    assert.match(interrupted.output, /rtk failed/);
    await writeFile(manifest, '{"version":"2.0.0"}');
    const other = upgrade('both', '', 'other');
    assert.equal(other.code, 0, other.output);
    assert.doesNotMatch(other.output, /index:rebuild/);
    const preview = upgrade('codegraph', '', '.', '--dry-run');
    assert.equal(preview.code, 0, preview.output);
    assert.match(preview.output, /codegraph index|全量重建/);
    assert.doesNotMatch(preview.output, /index:rebuild|doctor:full/);
    const failed = upgrade('codegraph', 'index');
    assert.notEqual(failed.code, 0, failed.output);
    assert.match(failed.output, /index failed/);
    assert.doesNotMatch(failed.output, /doctor:full/);
    const retry = upgrade('both');
    assert.equal(retry.code, 0, retry.output);
    assert.match(retry.output, /index:rebuild[\s\S]*doctor:full/);
    assert.doesNotMatch(retry.output, /install:/);
    const done = upgrade('both');
    assert.equal(done.code, 0, done.output);
    assert.match(done.output, /doctor:full/);
    assert.doesNotMatch(done.output, /install:|index:rebuild/);
  });
}
