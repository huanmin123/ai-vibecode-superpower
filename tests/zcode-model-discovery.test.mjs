import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { promisify } from 'node:util';

const repository = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const posixInstaller = path.join(repository, 'install.sh');
const run = promisify(execFile);

async function runResult(command, args, options) {
  try {
    const result = await run(command, args, { windowsHide: true, maxBuffer: 8 * 1024 * 1024, ...options });
    return { code: 0, stdout: result.stdout ?? '', stderr: result.stderr ?? '' };
  } catch (error) {
    return { code: typeof error.code === 'number' ? error.code : 1, stdout: error.stdout ?? '', stderr: error.stderr ?? '', error };
  }
}

async function findPosixShell() {
  const candidates = process.platform === 'win32'
    ? ['E:\\Git\\bin\\bash.exe', 'E:\\tools\\w64devkit-2.8.0\\w64devkit\\bin\\bash.exe', 'bash']
    : ['sh', 'bash'];
  for (const candidate of candidates) {
    const result = await runResult(candidate, ['-c', 'exit 0'], {});
    if (result.code === 0) return candidate;
  }
  return null;
}

function posixHome(zcodeHome) {
  return path.relative(repository, zcodeHome).split(path.sep).join('/');
}

function providerConfig(providers) {
  return JSON.stringify({
    schemaVersion: 1,
    config: {
      providerOrder: providers.map(provider => provider.id),
      providerConfigRules: {
        providerRules: providers.map(provider => ({
          providerId: provider.id,
          config: {
            personalModelIds: provider.personalModelIds ?? [],
            modelOrder: provider.modelOrder ?? [],
          },
        })),
      },
      modelConfigRules: {
        providerModelRules: [],
        manualProviderModelRules: [],
      },
    },
  }, null, 2);
}

async function prepareHost(t, providers) {
  const root = await mkdtemp(path.join(repository, '.zcode-model-discovery-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  await mkdir(home, { recursive: true });
  await mkdir(path.join(zcodeHome, 'v2'), { recursive: true });
  if (providers) {
    await writeFile(path.join(zcodeHome, 'v2', 'provider_config.json'), providerConfig(providers));
  }
  const env = { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) };
  return { root, home, zcodeHome, env };
}

async function readAgentModel(zcodeHome, roleName) {
  const text = await readFile(path.join(zcodeHome, 'agents', `${roleName}.md`), 'utf8');
  return text.match(/^model: "(.+)"$/m)?.[1];
}

test('POSIX zcode installer auto-resolves ds_flash from unique ZCode provider', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'new-provider', personalModelIds: ['deepseek-v4.1-flash'], modelOrder: ['deepseek-v4.1-flash'] },
  ]);
  try {
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /Auto-resolved model bindings:/);
    assert.match(result.stdout, /ds_flash -> new-provider\/deepseek-v4\.1-flash/);
    assert.equal(await readAgentModel(host.zcodeHome, 'ds_4.1_flash_low'), 'new-provider/deepseek-v4.1-flash');
    assert.equal(await readAgentModel(host.zcodeHome, 'ds_4.1_flash_review_max'), 'new-provider/deepseek-v4.1-flash');
    assert.ok((await readdir(path.join(host.zcodeHome, 'agents'))).filter(name => name.endsWith('.md')).length >= 7);
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer reports multiple matching providers when non-interactive', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'provider-a', personalModelIds: ['deepseek-v4.1-flash'] },
    { id: 'provider-b', modelOrder: ['deepseek-v4.1-flash'] },
  ]);
  try {
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /Multiple ZCode providers match model binding 'ds_flash'/);
    assert.match(output, /provider-a\/deepseek-v4\.1-flash/);
    assert.match(output, /provider-b\/deepseek-v4\.1-flash/);
    assert.match(output, /model-bindings\.toml/);
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer keeps explicit binding over auto-discovery', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'provider-a', modelOrder: ['deepseek-v4.1-flash'] },
    { id: 'provider-b', modelOrder: ['deepseek-v4.1-flash'] },
  ]);
  try {
    await mkdir(path.join(host.home, '.ai-vibecode-superpower'), { recursive: true });
    await writeFile(path.join(host.home, '.ai-vibecode-superpower', 'model-bindings.toml'), '[zcode]\nds_flash = "provider-b/deepseek-v4.1-flash"\n');
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.doesNotMatch(result.stdout, /Auto-resolved model bindings:/);
    assert.equal(await readAgentModel(host.zcodeHome, 'ds_4.1_flash_low'), 'provider-b/deepseek-v4.1-flash');
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer auto-resolves glm bindings with ordered model fallback', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'account:plan', personalModelIds: [], modelOrder: ['GLM-5.3-Flash', 'GLM-5.3'] },
  ]);
  try {
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /glm_flash -> account:plan\/GLM-5\.3-Flash/);
    assert.match(result.stdout, /glm_main -> account:plan\/GLM-5\.3/);
    assert.equal(await readAgentModel(host.zcodeHome, 'glm_5.3_flash_low'), 'account:plan/GLM-5.3-Flash');
    assert.equal(await readAgentModel(host.zcodeHome, 'glm_5.4_high'), 'account:plan/GLM-5.3');
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer rejects malformed ZCode provider config without guessing', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, null);
  try {
    await writeFile(path.join(host.zcodeHome, 'v2', 'provider_config.json'), '{"config": {');
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /ZCode provider config/);
    assert.match(output, /provider_config\.json/);
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});
test('POSIX zcode installer falls back to ZCode config.json providers', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'unrelated-provider', modelOrder: ['GLM-5.3'] },
  ]);
  try {
    await writeFile(path.join(host.zcodeHome, 'v2', 'config.json'), JSON.stringify({
      provider: {
        'disabled-provider': {
          enabled: false,
          models: { 'deepseek-v4.1-flash': { enabled: true } },
        },
        'account:plan': {
          enabled: true,
          models: { 'deepseek-v4.1-flash': { enabled: true } },
        },
      },
    }, null, 2));
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /ds_flash -> account:plan\/deepseek-v4\.1-flash/);
    assert.match(result.stdout, /config\.json/);
    assert.equal(await readAgentModel(host.zcodeHome, 'ds_4.1_flash_low'), 'account:plan/deepseek-v4.1-flash');
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer resolves only missing keys while keeping explicit bindings', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'auto-plan', modelOrder: ['GLM-5.3-Flash', 'GLM-5.3'] },
  ]);
  try {
    await mkdir(path.join(host.home, '.ai-vibecode-superpower'), { recursive: true });
    await writeFile(path.join(host.home, '.ai-vibecode-superpower', 'model-bindings.toml'),
      '[zcode]\nglm_flash = "explicit-provider/GLM-5.3-Flash"\n');
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /glm_main -> auto-plan\/GLM-5\.3/);
    assert.doesNotMatch(result.stdout, /glm_flash -> auto-plan/);
    assert.equal(await readAgentModel(host.zcodeHome, 'glm_5.3_flash_low'), 'explicit-provider/GLM-5.3-Flash');
    assert.equal(await readAgentModel(host.zcodeHome, 'glm_5.4_high'), 'auto-plan/GLM-5.3');
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer resolves providerModelRules when a provider rule lists no models', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, null);
  try {
    await writeFile(path.join(host.zcodeHome, 'v2', 'provider_config.json'), JSON.stringify({
      schemaVersion: 1,
      config: {
        providerConfigRules: {
          providerRules: [
            { providerId: 'fallback-provider', config: { modelOrder: [], personalModelIds: [] } },
          ],
        },
        modelConfigRules: {
          providerModelRules: [
            { providerId: 'fallback-provider', modelId: 'disabled-model', config: { enabled: false } },
            { providerId: 'fallback-provider', modelId: 'deepseek-v4.1-flash', config: { enabled: true } },
          ],
        },
      },
    }, null, 2));
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /ds_flash -> fallback-provider\/deepseek-v4\.1-flash/);
    assert.equal(await readAgentModel(host.zcodeHome, 'ds_4.1_flash_low'), 'fallback-provider/deepseek-v4.1-flash');
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer reports target model when auto-discovery finds no provider', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const host = await prepareHost(t, [
    { id: 'unrelated-provider', modelOrder: ['GLM-5.3'] },
  ]);
  try {
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env: host.env });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /no configured ZCode provider matches: deepseek-v4\.1-flash/);
    assert.match(output, /model-bindings\.toml/);
  } finally {
    await rm(host.root, { recursive: true, force: true });
  }
});
