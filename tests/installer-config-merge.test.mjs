import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

const source = async file => (await readFile(new URL('../' + file, import.meta.url), 'utf8')).replaceAll('\r\n', '\n');
const ps = await source('install.ps1');
const sh = await source('install.sh');
const template = await source('codex-global-config/config.toml');
const provider = await source('codex-global-config/model-provider-settings.toml');
function extract(text, start, end) {
  const from = text.indexOf(start), to = text.indexOf(end, from);
  assert.ok(from >= 0 && to > from);
  return text.slice(from, to);
}

async function fixture(t) {
  const cwd = await mkdtemp(path.join(os.tmpdir(), 'config merge '));
  t.after(() => rm(cwd, { recursive: true, force: true }));
  await writeFile(path.join(cwd, 'template'), template);
  await writeFile(path.join(cwd, 'provider'), provider);
  return cwd;
}

function run(cwd, command, args, input) {
  const result = spawnSync(command, args, { cwd, input, encoding: 'utf8', windowsHide: true, timeout: 15000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  return result.stdout + result.stderr;
}

const drivers = {
  POSIX: cwd => run(cwd, 'sh', ['-s'], `
set -eu
die() { echo "$*" >&2; exit 1; }
${extract(sh, 'checked_toml_lines() {', 'for target_spec in')}
source_config=template
source_model_provider_settings=provider
for file in *.toml; do
    if (checked_toml_lines "$file" check-provider > checked); then
        merge_managed_config checked "$file.out"
        checked_toml_lines "$file.out" > /dev/null
    else
        case "$file" in reject*) ;; *) exit 1 ;; esac
    fi
done
`),
  PowerShell: cwd => run(cwd, 'pwsh', ['-NoProfile', '-Command',
    '[Console]::InputEncoding = [Text.Encoding]::UTF8; & ([scriptblock]::Create([Console]::In.ReadToEnd()))'], `
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
${extract(ps, 'function Get-TomlTableHeader', 'function Expand-Placeholders')}
foreach ($file in Get-ChildItem -Filter *.toml) {
    try { Merge-Config template $file.FullName provider "$($file.Name).out" }
    catch { if ($file.Name -notlike 'reject*' -or $_ -notmatch 'TOML') { throw }; Write-Warning $_ }
}
`),
};

const python = process.platform === 'win32' ? 'python' : 'python3';
const hasTomllib = spawnSync(python, ['-c', 'import tomllib'], { windowsHide: true }).status === 0;
const hasSh = spawnSync('sh', ['-c', 'exit 0'], { windowsHide: true }).status === 0;
const hasPwsh = process.platform === 'win32' || spawnSync('pwsh', ['--version']).status === 0;
for (const [platform, merge] of Object.entries(drivers)) {
  const skip = platform === 'PowerShell' ? !hasPwsh : !hasSh;
  test(platform + ' warns about missing provider tables only for an explicit non-OpenAI provider', { skip }, async t => {
    const cwd = await fixture(t);
    const file = path.join(cwd, 'input.toml');
    const warning = /No \[model_providers\.<provider-id>\] table found/g;
    const inputs = [
      '',
      'model_provider = "openai" # default',
      String.raw`"model_provid\u0065r" = "op\u0065nai"`,
      "model_provider = 'openai'\n[profiles.other]\nmodel_provider = 'demo'",
      '# model_provider = "demo"\n[profiles.other]\nmodel_provider = "demo"',
    ];
    for (const [i, input] of inputs.entries()) await writeFile(path.join(cwd, i + '.toml'), input + '\n');
    await writeFile(file, 'model_provider = "demo"\n[model_providers.demo]\nrequest_max_retries = 120\nstream_max_retries = 120\n');
    assert.doesNotMatch(merge(cwd), warning);
    for (const [i, input] of inputs.entries()) {
      const output = await readFile(path.join(cwd, i + '.toml.out'), 'utf8');
      for (const line of input.split('\n')) assert.ok(output.split(/\r?\n/).includes(line), line);
      assert.doesNotMatch(output, /\[model_providers\./);
      assert.doesNotMatch(output, /(?:request_max_retries|stream_max_retries|stream_idle_timeout_ms|websocket_connect_timeout_ms)\s*=/);
    }
    const custom = await readFile(file + '.out', 'utf8');
    assert.match(custom, /model_provider = "demo"[\s\S]*\[model_providers\.demo\]\s+request_max_retries = 100\s+stream_max_retries = 100\b/);
    assert.match(custom, /^stream_idle_timeout_ms = 300000$/m);
    assert.match(custom, /^websocket_connect_timeout_ms = 15000$/m);
    await writeFile(file, '"model_provider" = "demo" # missing\n');
    assert.equal(merge(cwd).match(warning)?.length, 1);
  });

  test(platform + ' leaves existing OpenAI retry and timeout settings alone', { skip }, async t => {
    const cwd = await fixture(t);
    for (const [i, id] of ['openai', '"op\\u0065nai"'].entries()) {
      await writeFile(path.join(cwd, i + '.toml'), 'model_provider = "openai"\n[model_providers.' + id + ']\nrequest_max_retries = 2\n');
    }
    assert.doesNotMatch(merge(cwd), /No \[model_providers/);
    for (const i of [0, 1]) {
      const output = await readFile(path.join(cwd, i + '.toml.out'), 'utf8');
      assert.match(output, /^request_max_retries = 2$/m);
      assert.doesNotMatch(output, /stream_max_retries|stream_idle_timeout_ms|websocket_connect_timeout_ms/);
    }
  });

  test(platform + ' enables multi-agent V2 without replacing existing feature options', { skip }, async t => {
    if (!hasTomllib) return t.skip('Python tomllib is unavailable');
    const cwd = await fixture(t);
    const cases = [
      ['', true],
      ['[features]\nmulti_agent_v2 = false # keep', true],
      ['[agents]\nmax_depth = 2\n[features]\n"multi_agent_v2" = false # keep', true],
      ['[features.multi_agent_v2]\n"enabled" = false # keep', { enabled: true }],
      ['[features]\nmulti_agent_v2 = { enabled = false }', { enabled: true }],
      ['[features]\nmulti_agent_v2 = { enabled = true, max_concurrent_threads_per_session = 7 }',
        { enabled: true, max_concurrent_threads_per_session: 7 }],
      ['[features]\n"multi_agent_v2" = { usage_hint_text = "enabled = false, #", "en\\u0061bled" = false } # note',
        { enabled: true, usage_hint_text: 'enabled = false, #' }],
      ['[features]\nmulti_agent_v2 = { message_board_remote = { enabled = false, labels = [1, 2] } }',
        { enabled: true, message_board_remote: { enabled: false, labels: [1, 2] } }],
      ['[features]\nmulti_agent_v2 = { message_board_remote.enabled = false, "enabled.custom" = 7 }',
        { enabled: true, message_board_remote: { enabled: false }, 'enabled.custom': 7 }],
      ['[features]\n["features" . "multi_agent_v2"]\nenabled = false # keep\nmax_concurrent_threads_per_session = 7',
        { enabled: true, max_concurrent_threads_per_session: 7 }],
      ['[features.multi_agent_v2]\ndisable_direct_message = true\n[features]\ngoals = false',
        { enabled: true, disable_direct_message: true }],
      ['[features.multi_agent_v2.message_board_remote]', { enabled: true, message_board_remote: {} }],
    ];
    for (const [i, [input]] of cases.entries()) await writeFile(path.join(cwd, i + '.toml'), input + '\n');
    for (let pass = 0; pass < 2; pass++) {
      merge(cwd);
      const configs = JSON.parse(run(cwd, python, ['-c',
        'import json,tomllib,sys; print(json.dumps([tomllib.load(open(p,"rb")) for p in sys.argv[1:]]))',
        ...cases.map((_, i) => i + '.toml.out')]));
      for (const [i, [input, expected]] of cases.entries()) {
        assert.deepEqual(configs[i].features, { goals: true, multi_agent_v2: expected });
        assert.equal(configs[i].agents.max_depth, input.includes('max_depth') ? 2 : undefined);
        const output = await readFile(path.join(cwd, i + '.toml.out'), 'utf8');
        if (input.includes('# keep')) assert.match(output, / = true # keep/);
        if (input.includes('# note')) assert.match(output, /# note/);
        const file = path.join(cwd, i + '.toml');
        if (!pass) await writeFile(file, output);
        else assert.equal(output, await readFile(file, 'utf8'));
      }
    }
  });

  test(platform + ' merges quoted provider tables and preserves comments, nested tables and unrelated values', { skip }, async t => {
    if (!hasTomllib) return t.skip('Python tomllib is unavailable');
    const cwd = await fixture(t);
    await writeFile(path.join(cwd, 'input.toml'), String.raw`model = "old#value" # don't override [ """
"mo\u200bdel" = "custom"
other = ["#", "'"] # } '''
text = '"""#' # don't
[root]
"model" = "custom"
["ag\u200bents"]
max_threads = 7
["model_provid\u200bers".demo]
request_max_retries = 1
["ag\u0065nts"]
custom = true
["model_providers" . "demo"] # """
"request_max_retr\u200bies" = 7
"request_max_retri\u0065s" = 1 # keep this
name = "test#name"
['model_providers'.'demo'.headers]
request_max_retries = 3
["model_provid\u0065rs" . 'x.y#]']
'stream_max_retries' = 4
[model_providers.simple]
stream_idle_timeout_ms = 5
[model_providers."a\".b"]
websocket_connect_timeout_ms = 0
`);
    merge(cwd);
    const output = await readFile(path.join(cwd, 'input.toml.out'), 'utf8');
    assert.match(output, /# don't override \[ """/);
    assert.match(output, /# keep this/);
    const [actual, expected, settings] = JSON.parse(run(cwd, python,
      ['-c', 'import json,tomllib; print(json.dumps([tomllib.load(open(p,"rb")) for p in ("input.toml.out","template","provider")]))']));
    assert.deepEqual(actual, {
      ...expected, agents: { ...expected.agents, custom: true }, other: ['#', "'"], text: '"""#', root: { model: 'custom' },
      'mo\u200bdel': 'custom', 'ag\u200bents': { max_threads: 7 }, 'model_provid\u200bers': { demo: { request_max_retries: 1 } },
      model_providers: { demo: { ...settings, 'request_max_retr\u200bies': 7, name: 'test#name', headers: { request_max_retries: 3 } },
        'x.y#]': settings, simple: settings, 'a".b': settings },
    });
  });

  test(platform + ' refuses conflicting managed paths and multiline values before merging', { skip }, async t => {
    const cwd = await fixture(t);
    const inputs = [
      'agents = { max_depth = 1 }', "'features' = { goals = false }", '"ag\\u0065nts" = {}',
      '[model]', "['sandbox_mode']", '["approval\\u005fpolicy".child]', '[[features]]',
      '[agents.max_threads]', '[features."goals"]', '[model_providers.demo."request_max_retries"]',
      '[features]\nmulti_agent_v2 = { enabled = true, "enabled" = false }',
      '[features]\nmulti_agent_v2 = { enabled.custom = 7 }',
      '[features]\nmulti_agent_v2 = { "en\\u0061bled" . custom = 7 }',
      '[features]\nmulti_agent_v2 = false\n"multi_agent_v2" = true',
      '[features]\nmulti_agent_v2 = { enabled = false }\n[features.multi_agent_v2]',
      '[features.multi_agent_v2]\nenabled = { custom = 7 }',
      '[features]\nmulti_agent_v2 = true\n[features.multi_agent_v2]',
      '[features.multi_agent_v2]\nenabled = false\nenabled = true',
      '[features.multi_agent_v2.enabled]', '[[features.multi_agent_v2]]',
      '["model_providers" . "demo"]\nstream_max_retries = 1\n"stream_max_retries" = 2',
      'items = [ # ]\n  1\n]', 'text = """abc\ndef"""', '[agents]\n"max_threads" = 1',
    ];
    for (const [i, input] of inputs.entries()) await writeFile(path.join(cwd, `reject${i}.toml`), input + '\n');
    const log = merge(cwd);
    for (const [i, input] of inputs.entries()) {
      await assert.rejects(readFile(path.join(cwd, `reject${i}.toml.out`)), { code: 'ENOENT' }, input + log);
    }
  });
}

test('POSIX checks every source under a path containing spaces', { skip: !hasSh }, async t => {
  const cwd = await fixture(t);
  const names = ['presets_root', 'source_docs', 'source_instructions', 'shared_skills',
    'skill_assets_dir', 'source_config', 'source_model_provider_settings'];
  for (const name of names) await mkdir(path.join(cwd, 'source ' + name));
  const output = run(cwd, 'sh', ['-s'], `
set -eu
die() { echo "$*" >&2; exit 1; }
assert_path_chain() { :; }
assert_no_symlink_tree() { printf '%s\\n' "$1"; }
script_dir=.
skill_specs=
has_config=1
${names.map(name => `${name}="source ${name}"`).join('\n')}
${extract(sh, 'role_count=$ROLE_COUNT_OUT\n\n', '# 技能资产目录').split('\n').slice(1).join('\n')}
`);
  assert.deepEqual(output.trim().split(/\r?\n/), names.map(name => 'source ' + name));
});
