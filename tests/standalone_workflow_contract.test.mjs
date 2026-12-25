import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { cp, mkdir, mkdtemp, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import { promisify } from 'node:util';

const repository = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const baseAgents = path.join(repository, 'shared', 'global-instructions.md');
const skillBase = path.join(repository, 'shared', 'skills', 'orchestrate-model-workflow', 'SKILL.md');
const skillInterface = path.join(repository, 'codex-global-config', 'skill-assets', 'orchestrate-model-workflow', 'agents', 'openai.yaml');
const presetsRoot = path.join(repository, 'shared', 'roles', 'presets');
const sharedBodiesRoot = path.join(repository, 'shared', 'roles', 'bodies');
const presetManifest = path.join(repository, 'shared', 'roles', 'presets.sha256');
const presetGptRoles = path.join(presetsRoot, 'gpt', 'roles');
const posixInstaller = path.join(repository, 'install.sh');
const powerInstaller = path.join(repository, 'install.ps1');
const ripgrepDoc = path.join(repository, 'shared', 'docs', 'system', 'rg.md');
const zcodeDocsReadme = path.join(repository, 'zcode-global-config', 'docs', 'README.md');
const zcodePosixInstaller = path.join(repository, 'install.sh');
const deepReviewerNames = {
  gpt: 'gpt_6.3_astra_requirements_review_xhigh',
  glm: 'glm_5.4_requirements_review_max',
  ds: 'ds_4.1_flash_requirements_review_max',
};
const requirementsReviewerNames = {
  gpt: 'gpt_6.3_astra_requirements_review_high',
  glm: 'glm_5.4_requirements_review_high',
  ds: 'ds_4.1_flash_requirements_review_high',
};
const reviewFixNames = {
  gpt: 'gpt_6.3_astra_review_fix',
  glm: 'glm_5.4_review_fix',
  ds: 'ds_4.1_flash_review_fix',
};
const reviewRoles = {
  gpt: { review_high: 'gpt_6.3_astra_review_high', review_xhigh: 'gpt_6.3_astra_review_xhigh', final_max: 'gpt_6.3_astra_final_max' },
  glm: { review_high: 'glm_5.4_high', review_max: 'glm_5.4_max' },
  ds: { review_high: 'ds_4.1_flash_review_high', review_max: 'ds_4.1_flash_review_max' },
};
const writeRoles = {
  gpt: ['low', 'medium', 'high'].map(level => `gpt_6.3_astra_write_${level}`),
  glm: ['glm_5.3_flash_write_high', 'glm_5.3_flash_write_max'],
  ds: ['ds_4.1_flash_write_high', 'ds_4.1_flash_write_max'],
};
const preReviewRoles = {
  gpt: { evidence_medium: 'gpt_6.2_sol_evidence_medium', forensics_high: 'gpt_6.2_sol_forensics_high' },
  glm: { flash_low: 'glm_5.3_flash_low', flash_high: 'glm_5.3_flash_high' },
  ds: { flash_low: 'ds_4.1_flash_low', flash_high: 'ds_4.1_flash_high' },
};
const dsRoleNames = [
  'ds_4.1_flash_low', 'ds_4.1_flash_high', ...writeRoles.ds, reviewFixNames.ds, ...Object.values(reviewRoles.ds), requirementsReviewerNames.ds, deepReviewerNames.ds,
];
const bracketedTables = [
  '[hooks.state."browser@openai-bundled:plugin.json#hooks[0]:stop:0:0"]',
  'enabled = true',
  '',
  '[[skills."configured[0]#example"]]',
  'path = "local"',
  '',
  '[model_providers."local[0]#example"]',
  'name = "local"',
  'request_max_retries = 1',
  'stream_max_retries = 2',
  'stream_idle_timeout_ms = 3',
  'websocket_connect_timeout_ms = 4',
  ''
].join('\n');
const run = promisify(execFile);

function normalizedHash(buffer) {
  return crypto.createHash('sha256').update(buffer.toString('utf8').replaceAll('\r\n', '\n')).digest('hex');
}

function markdownSection(text, heading) {
  const start = text.indexOf(`## ${heading}`);
  assert.notEqual(start, -1, `missing section: ${heading}`);
  const end = text.indexOf('\n## ', start + 3);
  return text.slice(start, end === -1 ? undefined : end);
}

// Keep each condition attached to its consequence, independent of list order or numbering.
function assertRule(text, ...patterns) {
  const sentences = text.split(/[。！？]/u);
  assert.ok(sentences.some(sentence => patterns.every(pattern => pattern.test(sentence))),
    'Missing rule: ' + patterns.join(', '));
}

function workflowStage(text, heading) {
  const stages = markdownSection(text, '阶段要求');
  const marker = `### ${heading}`;
  const start = stages.indexOf(marker);
  assert.notEqual(start, -1, `missing workflow stage: ${heading}`);
  const end = stages.indexOf('\n### ', start + marker.length);
  return stages.slice(start, end === -1 ? undefined : end);
}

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

function posixHome(codexHome) {
  return path.relative(repository, codexHome).split(path.sep).join('/');
}

async function assertInstalledGlobalInstructions(home) {
  const source = await readFile(baseAgents, 'utf8');
  const agents = await readFile(path.join(home, 'AGENTS.md'), 'utf8');
  const host = await readFile(path.join(home, 'docs', 'README.md'), 'utf8');
  const root = host.match(/`([^`\n]+)\/AGENTS\.md`/)?.[1];
  // Windows 下的 POSIX 安装器使用 Shell 的绝对路径，保留仓库内的临时目录后缀。
  if (process.platform === 'win32' && root?.startsWith('/')) {
    assert.ok(root.endsWith('/' + posixHome(home)), `wrong global home: ${root}`);
  } else {
    assert.equal(root, home);
  }
  assert.equal(agents, source.replaceAll('<GLOBAL_HOME>', () => root));
  assert.doesNotMatch(agents, /CODEX_HOME|ZCODE_HOME|GLOBAL_HOME|\{\{|<!-- @/);
  assert.match(agents, /orchestrate-model-workflow/);
  assert.match(host, /\(system\/README\.md\)/);
  assert.doesNotMatch(host, /首次[^。\n]*终端/);
  const system = await readFile(path.join(home, 'docs', 'system', 'README.md'), 'utf8');
  assert.match(system, /通用命令约定/);
  assert.match(system, /`rg`[^。]*`1`[^。]*无匹配[^。]*大于 `1`[^。]*错误/);
  assert.match(system, /`rg --version`[^。]*成功退出/);
}

const testModelBindings = {
  glm_flash: 'test-glm/GLM-5.3-Flash',
  glm_main: 'test-glm/GLM-5.4',
  ds_flash: 'test-deepseek/deepseek-v4.1-flash',
};
const glmModels = {
  'glm_5.3_flash_low': testModelBindings.glm_flash,
  'glm_5.3_flash_high': testModelBindings.glm_flash,
  'glm_5.3_flash_write_high': testModelBindings.glm_flash,
  'glm_5.3_flash_write_max': testModelBindings.glm_flash,
  [reviewFixNames.glm]: testModelBindings.glm_main,
  'glm_5.4_high': testModelBindings.glm_main,
  'glm_5.4_max': testModelBindings.glm_main,
  [deepReviewerNames.glm]: testModelBindings.glm_main,
  [requirementsReviewerNames.glm]: testModelBindings.glm_main,
};
const glmRoleNames = Object.keys(glmModels);

async function assertInstalledRequirementsReviewer(home, preset, model, { suffix = '', annotated = false } = {}) {
  const skill = await readFile(path.join(home, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
  assert.match(skill, /^description: .*主代理.*子代理按需/m, `workflow routing: ${preset}`);
  const workflow = await readFile(skillBase, 'utf8');
  for (const heading of ['适用范围', '协作边界', '阶段要求', '错误与恢复']) {
    const section = text => markdownSection(text, heading).replaceAll('\r\n', '\n').trimEnd();
    assert.equal(section(skill), section(workflow), `stale workflow ${heading}: ${preset}`);
  }
  assert.doesNotMatch(skill, /_design_|visual-aesthetics|界面设计角色|界面复审/);
  assert.match(skill, /需求评审默认选常规档/, preset);
  assert.match(skill, /每个范围只选一档[^。]*不逐档重复评审/, preset);
  for (const deep of [false, true]) {
    await assertReviewerTier(home, preset, model, suffix, annotated, skill, deep);
  }
}

async function assertReviewerTier(home, preset, model, suffix, annotated, skill, deep) {
  const name = (deep ? deepReviewerNames : requirementsReviewerNames)[preset] + suffix;
  const codex = preset === 'gpt';
  const file = codex ? path.join('ai-vibecode-superpower', `${name}.toml`) : `${name}.md`;
  const role = (await readFile(path.join(home, 'agents', file), 'utf8')).replaceAll('\r\n', '\n');
  const source = await readFile(path.join(sharedBodiesRoot, 'requirements_review_high.md'), 'utf8');
  const routes = skill.split(/\r?\n/).filter((line) => line.startsWith(`- \`${name}\`：`));
  assert.equal(routes.length, 1, `expected one workflow entry for ${name}`);
  const description = role.match(/^description(?: = |: )"(.+)"$/m)?.[1];
  for (const text of [description, routes[0]]) {
    assert.match(text, /需求评审/, `missing duty for ${name}`);
    assert.match(text, /分配范围/, `missing review scope for ${name}`);
    if (annotated) assert.ok(text.endsWith(`（model: ${model}）`), `wrong model annotation for ${name}`);
    else assert.doesNotMatch(text, /（(?:group|model):/, `unexpected annotation for ${name}`);
  }
  assert.doesNotMatch(description, /（group:/, `unexpected group in role description for ${name}`);
  if (annotated) {
    const group = suffix ? suffix.slice(1) : 'default';
    assert.ok(routes[0].endsWith(`（group: ${group}）（model: ${model}）`), `wrong workflow annotation: ${routes[0]}`);
  }
  let body;
  if (codex) {
    assert.equal(role.match(/^name = "(.+)"$/m)?.[1], name);
    assert.equal(role.match(/^model = "(.+)"$/m)?.[1], model);
    assert.match(role, deep ? /^model_reasoning_effort = "xhigh"$/m : /^model_reasoning_effort = "high"$/m);
    assert.match(role, /^sandbox_mode = "read-only"$/m);
    body = role.match(/^developer_instructions = """\n([\s\S]*?)\n"""$/m)?.[1];
  } else {
    assert.equal(role.match(/^name: (.+)$/m)?.[1], name);
    assert.equal(role.match(/^model: "(.+)"$/m)?.[1], model);
    assert.match(role, deep ? /^thoughtLevel: max$/m : /^thoughtLevel: high$/m);
    assert.deepEqual(role.match(/^tools: .*$/gm), ['tools: [Read, Glob, Grep, WebFetch, WebSearch]']);
    for (const peer of preset === 'glm' ? glmRoleNames : dsRoleNames) {
      if (peer.includes('_requirements_review_')) continue;
      const text = await readFile(path.join(home, 'agents', `${peer}${suffix}.md`), 'utf8');
      if (writeRoles[preset].includes(peer) || peer === reviewFixNames[preset]) assert.doesNotMatch(text, /^tools:/m, peer);
      else assert.deepEqual(text.match(/^tools: .*$/gm), ['tools: [Read, Bash, WebFetch, WebSearch, TodoWrite]'], peer);
    }
    body = role.match(/^---\n[\s\S]*?\n---\n\n([\s\S]*)$/)?.[1];
  }
  assert.equal(body?.trimEnd(), source.replaceAll('\r\n', '\n').trimEnd(), `stale role body: ${name}`);
  if (deep) return;
  const fixer = reviewFixNames[preset] + suffix;
  const fileName = fixer + (codex ? '.toml' : '.md');
  const renderedFixer = await readFile(path.join(home, 'agents', path.dirname(file), fileName), 'utf8');
  assert.ok(skill.split(/\r?\n/).some(line => line.startsWith('- `' + fixer + '`：实施后复审与修复')));
  assertWriteGate(renderedFixer, fixer);
  if (codex) assert.match(renderedFixer, /^sandbox_mode = "danger-full-access"$/m);
  else assert.ok(renderedFixer.includes('model: "' + model + '"'));
  for (const [id, base] of Object.entries({ ...reviewRoles[preset], ...preReviewRoles[preset] })) {
    const peer = `${base}${suffix}.${codex ? 'toml' : 'md'}`;
    const rendered = await readFile(path.join(home, 'agents', path.dirname(file), peer), 'utf8');
    if (id in preReviewRoles[preset]) assertPreReviewScope(rendered, peer);
    else assertReviewScope(rendered, id, peer);
  }
  for (const base of writeRoles[preset]) {
    const peer = `${base}${suffix}.${codex ? 'toml' : 'md'}`;
    const rendered = await readFile(path.join(home, 'agents', path.dirname(file), peer), 'utf8');
    assertWriteGate(rendered, peer);
    if (codex) {
      assert.equal(rendered.match(/^name = "(.+)"$/m)?.[1], base);
      assert.doesNotMatch(rendered, /\{\{role:/, peer);
      const [leaf, ...parents] = writeRoles.gpt;
      const references = [...rendered.matchAll(/`(gpt_[^`]+)`/g)].map(match => match[1]);
      assert.deepEqual([...new Set(references)].sort(), base === leaf ? parents.sort() : [leaf], peer);
    }
  }
}

async function assertInstalledGptRoles(home, skill) {
  const expected = ['gpt_6.2_sol_scan_low', ...Object.values(preReviewRoles.gpt), ...writeRoles.gpt, reviewFixNames.gpt,
    requirementsReviewerNames.gpt, deepReviewerNames.gpt, ...Object.values(reviewRoles.gpt)].sort();
  const roleDir = path.join(home, 'agents', 'ai-vibecode-superpower');
  const files = (await readdir(roleDir)).filter(name => name.endsWith('.toml')).sort();
  assert.deepEqual(files, expected.map(name => `${name}.toml`));
  const routes = [...skill.matchAll(/^- `(gpt_[^`]+)`：(.+)$/gm)];
  assert.deepEqual(routes.map(match => match[1]).sort(), expected);
  assert.match(skill, /- `gpt_6\.2_sol_evidence_medium`：.*常规搜索.*取证/);
  assert.match(skill, /- `gpt_6\.2_sol_forensics_high`：.*深入取证/);
  assert.match(skill, /- `gpt_6\.3_astra_write_low`：简单和常规写入叶节点。/);
  assert.match(skill, /- `gpt_6\.3_astra_write_medium`：复杂契约写入/);
  assert.match(skill, /- `gpt_6\.3_astra_write_high`：高难度与受保护写入.*执行监管.*集成/);
  await assertInstalledRequirementsReviewer(home, 'gpt', 'gpt-6.3-astra');
}

async function seedModelBindings(home, overrides = {}) {
  const dir = path.join(home, '.ai-vibecode-superpower');
  await mkdir(dir, { recursive: true });
  const values = { ...testModelBindings, ...overrides };
  const lines = ['[zcode]'];
  for (const [key, value] of Object.entries(values)) lines.push(`${key} = "${value}"`);
  await writeFile(path.join(dir, 'model-bindings.toml'), lines.join('\n') + '\n');
}

const sharedSkillNames = ['agent-toolchain', 'project-doc-planner', 'deep-dive-review', 'test-strategy', 'security-audit'];

async function assertTlcAssets(skillDir) {
  const assets = path.join(skillDir, 'assets');
  const jar = await readFile(path.join(assets, 'tla2tools.jar'));
  assert.equal(crypto.createHash('sha256').update(jar).digest('hex'),
    'b6cd3c359d6b9f5ee8af6699fb8e0e87606cbbff644954fbe79fd8f4b68da6f7', 'official TLA+ v1.8.0 release JAR');
  assert.equal((await readFile(path.join(assets, '.tlaplus', 'esc.txt'), 'utf8')).trimEnd(), 'NO_STATISTICS');
}

async function assertSharedSkillsDeployed(skillsDir, client) {
  for (const name of [...sharedSkillNames, 'orchestrate-model-workflow']) {
    assert.match(await readFile(path.join(skillsDir, name, 'SKILL.md'), 'utf8'), /^---/);
  }
  assert.ok(!(await readdir(skillsDir)).includes('visual-aesthetics'), 'unexpected visual skill in fresh home');
  const deepDiveDir = path.join(skillsDir, 'deep-dive-review');
  const sourceDeepDiveDir = path.join(repository, 'shared', 'skills', 'deep-dive-review');
  const deepDiveRefs = ['attack-matrix.md', 'attacker-brief.md', 'ledger-template.md', 'review-round.md', 'verifier-protocol.md'];
  const deepDiveSkill = await readFile(path.join(deepDiveDir, 'SKILL.md'), 'utf8');
  assert.equal(deepDiveSkill.replaceAll('\r\n', '\n'), (await readFile(path.join(sourceDeepDiveDir, 'SKILL.md'), 'utf8')).replaceAll('\r\n', '\n'));
  for (const ref of deepDiveRefs) {
    assert.ok(deepDiveSkill.includes(`](references/${ref})`), `deep-dive-review must link references/${ref}`);
    assert.equal((await readFile(path.join(deepDiveDir, 'references', ref), 'utf8')).replaceAll('\r\n', '\n'),
      (await readFile(path.join(sourceDeepDiveDir, 'references', ref), 'utf8')).replaceAll('\r\n', '\n'), `installed deep-dive reference: ${ref}`);
  }
  const strategySkill = await readFile(path.join(skillsDir, 'test-strategy', 'SKILL.md'), 'utf8');
  await assertTlcAssets(path.join(skillsDir, 'test-strategy'));
  const sourceStrategyDir = path.join(repository, 'shared', 'skills', 'test-strategy');
  assert.equal(strategySkill.replaceAll('\r\n', '\n'), (await readFile(path.join(sourceStrategyDir, 'SKILL.md'), 'utf8')).replaceAll('\r\n', '\n'));
  const expectedRefs = (await readdir(path.join(sourceStrategyDir, 'references')))
    .filter((name) => name.endsWith('.md')).sort();
  const installedRefs = (await readdir(path.join(skillsDir, 'test-strategy', 'references')))
    .filter((name) => name.endsWith('.md')).sort();
  assert.deepEqual(installedRefs, expectedRefs, 'test-strategy references must be installed exactly');
  for (const ref of expectedRefs) {
    const content = await readFile(path.join(skillsDir, 'test-strategy', 'references', ref), 'utf8');
    assert.equal(content.replaceAll('\r\n', '\n'), (await readFile(path.join(sourceStrategyDir, 'references', ref), 'utf8')).replaceAll('\r\n', '\n'), `installed test-strategy reference: ${ref}`);
  }

  const auditSkill = await readFile(path.join(skillsDir, 'security-audit', 'SKILL.md'), 'utf8');
  const auditRefs = (await readdir(path.join(repository, 'shared', 'skills', 'security-audit', 'references')))
    .filter((name) => name.endsWith('.md')).sort();
  const installedAuditRefs = (await readdir(path.join(skillsDir, 'security-audit', 'references')))
    .filter((name) => name.endsWith('.md')).sort();
  assert.deepEqual(installedAuditRefs, auditRefs, 'security-audit references must be installed exactly');
  for (const ref of auditRefs) {
    assert.match(auditSkill, new RegExp(ref.replace('.', '\\.')), `security-audit must link ${ref}`);
    const content = await readFile(path.join(skillsDir, 'security-audit', 'references', ref), 'utf8');
    assert.match(content, /^# /, `reference must have a heading: ${ref}`);
    assert.ok(content.length > 40, `reference must not be empty: ${ref}`);
    assert.doesNotMatch(content, /Codex|ZCode|CODEX_HOME|ZCODE_HOME/, `reference must stay host-agnostic: ${ref}`);
  }
  for (const name of ['test-strategy', 'security-audit']) {
    const assetPath = path.join(skillsDir, name, 'agents', 'openai.yaml');
    if (client === 'codex') {
      const asset = await readFile(assetPath, 'utf8');
      assert.match(asset, /display_name:/);
      assert.match(asset, new RegExp(`default_prompt:.*\\$${name}`));
      assert.match(asset, /allow_implicit_invocation:\s*true/);
    } else {
      await assert.rejects(readFile(assetPath), { code: 'ENOENT' });
    }
  }
}

async function seedZcodeSkills(zcodeHome) {
  for (const [name, content] of [['test-strategy', 'old managed skill\n'], ['private-sentinel', 'private skill\n']]) {
    const dir = path.join(zcodeHome, 'skills', name);
    await mkdir(dir, { recursive: true });
    await writeFile(path.join(dir, 'SKILL.md'), content);
  }
}

async function assertZcodeSkillsPreserved(zcodeHome) {
  assert.equal(await readFile(path.join(zcodeHome, 'skills', 'private-sentinel', 'SKILL.md'), 'utf8'), 'private skill\n');
  const backups = await readdir(path.join(zcodeHome, 'backups'));
  const contents = await Promise.all(backups.map(async (backup) => {
    try {
      return await readFile(path.join(zcodeHome, 'backups', backup, 'skills', 'test-strategy', 'SKILL.md'), 'utf8');
    } catch (error) {
      if (error.code === 'ENOENT') return null;
      throw error;
    }
  }));
  assert.ok(contents.includes('old managed skill\n'), 'previous managed skill must be backed up');
}

test('global behavior rules do not hard-code obsolete host tool protocols', async () => {
  const text = await readFile(baseAgents, 'utf8');
  assert.match(text, /命令行文本搜索必须使用 `rg`/);
  assert.match(text, /无命令权限的只读角色[^。]*只读工具[^。]*检索文本/);
  assert.doesNotMatch(text, /^## 工具调用契约$/m);
  for (const obsolete of [
    'functions.wait', 'functions.exec', 'collaboration.wait_agent',
    'collaboration.send_message', 'request_user_input', 'fallback_error', 'fallback_reason'
  ]) assert.doesNotMatch(text, new RegExp(obsolete.replaceAll('.', '\\.'), 'u'));
  assert.match(text, /保持正常语义/);
  assert.match(text, /不静默降级或改变业务行为/);
  assert.match(text, /按影响范围验证/);
  assert.match(text, /test-strategy/);
  assert.match(text, /test double/);
  assert.match(text, /project-doc-planner/);
});

test('global instructions route commands and reviews on demand without relaxing safeguards', async () => {
  const text = await readFile(baseAgents, 'utf8');
  assert.match(text, /常规本地命令[^。]*无需预读/);
  assert.match(text, /结构化配置[^。]*解析器/);
  assert.match(text, /写文件[^。]*编码[^。]*换行[^。]*文件权限/);
  assert.match(text, /退出码[^。]*区分[^。]*无匹配[^。]*失败/);
  assert.doesNotMatch(text, /首次[^。\n]*(?:执行系统命令|调用终端)/);
  assert.match(text, /远程操作[^。]*<GLOBAL_HOME>\/docs\/system\/README\.md/);
  assert.match(text, /终端[^。]*<GLOBAL_HOME>\/docs\/README\.md/);
  assert.match(text, /测试命令[^。]*test-strategy/);
  assert.match(text, /全量测试[^。]*用户单独明确安排[^。]*不主动建议或执行/);
  const reviews = markdownSection(text, '评审与验证');
  assertRule(reviews, /复杂任务/, /诊断/, /定案/, /主代理先读 `orchestrate-model-workflow`/, /调度.*验收/);
  assertRule(reviews, /子代理/, /职责/, /任务交接/, /按需查阅/, /无需预读全文/);
  assert.match(reviews, /仅读取多个文件不触发协作/);
  assertRule(reviews, /选级.*只问一次/, /核实.*用户选择/, /来源/, /范围/);
  assert.match(reviews, /等级未定不得实施/);
  assert.match(reviews, /免审仍须取证自检/);
  assertRule(reviews, /轻量/, /正常审核/, /须实施后独立复审/);
  assertRule(reviews, /正常审核/, /专职需求评审员.*明确通过.*自行或委派实施/);
  assertRule(reviews, /强制底线.*不得降档/, /升级.*暂停受影响工作.*补审/);
  assert.match(text, /部署[^。]*推送[^。]*明确授权/);
  assert.match(text, /已暂存、未暂存和未跟踪/);
  const protection = markdownSection(text, '授权与保护');
  assertRule(protection, /删除其他内容/, /递归/, /通配符/, /不得包含.*\.git/);
  assertRule(protection, /清理或重建.*\.git/, /须用户专门授权/);
  assert.match(text, /未经用户明确授权[^。]*分支[^。]*工作树[^。]*仓库副本/);
});

test('decision requests distinguish supported recommendations from unresolved choices', async () => {
  const text = await readFile(baseAgents, 'utf8');
  assertRule(markdownSection(text, '沟通与决策'), /用户决策/, /选项差异/, /具体问题/, /依据充分时.*建议和理由/);
  assertRule(markdownSection(text, '取证与实施'), /关键依据不足时/, /不作确定性推荐/);
});

test('reports distinguish overall progress from a finished phase and give relevant next steps', async () => {
  const rules = markdownSection(await readFile(baseAgents, 'utf8'), '沟通与决策');
  const checkReport = text => {
    assertRule(text, /汇报前按用户原始目标和后续调整逐项核实，先说明整体是否完成及本轮成果$/);
    assertRule(text, /即使本轮已完成，也要主动简述与目标相关的剩余工作、后续阶段或未决问题，给出具体的下一步建议$/);
    assertRule(text, /受阻时说明原因和解除条件$/);
    assertRule(text, /无后续事项时不追加建议$/);
  };
  checkReport(rules);
  for (const [from, to] of [
    ['整体是否完成及本轮成果', '本轮成果'],
    ['先说明整体是否完成', '无需先说明整体是否完成'],
    ['即使本轮已完成，也要主动', '仅在本轮未完成时才'],
    ['给出具体的下一步建议', '无需给出具体的下一步建议'],
    ['无后续事项时不追加建议', '无后续事项时也要追加建议']
  ]) {
    assert.throws(() => checkReport(rules.replace(from, to)), assert.AssertionError, from);
  }
  const workflow = await readFile(skillBase, 'utf8');
  assertRule(markdownSection(workflow, '适用范围'), /交接或压缩上下文时保留整体目标、当前阶段、已完成及剩余事项/);
  assertRule(workflowStage(workflow, 'Promote'), /交付前对照原始目标、已确认计划和后续安排核对整体进度，按全局规则汇报/);
});

test('both review stages apply the global evidence rules to reviewers’ own recommendations', async () => {
  const text = await readFile(baseAgents, 'utf8');
  const evidence = markdownSection(text, '取证与实施');
  assertRule(evidence, /改变关键决策/, /影响成本或风险/, /难以撤销/, /主动查找.*反例/);
  assertRule(evidence, /职责边界/, /不擅加功能/);
  assertRule(evidence, /新增安全措施/, /防御逻辑/, /重复校验/, /参数限制及其取值须有可核依据/, /明确需求、适用契约或具体风险/);
  assert.match(evidence, /日常设计、开发和评审遵守适用的安全规范，安全检查限于本次需求及其影响/);
  assert.match(evidence, /有依据但影响不明的安全线索定向核实/);
  assert.match(evidence, /仅在用户或项目明确要求时，按授权范围开展专项安全审计/);
  assertRule(evidence, /实现和维护成本/, /性能/, /用户体验/, /影响最小/);
  assert.match(evidence, /防护措施显著影响正常使用且取舍未定，交用户决定/);
  const reviews = markdownSection(text, '评审与验证');
  assertRule(reviews, /需求评审和实施后复审/, /审核者自己的建议/, /遵守「取证与实施」/, /说明必要性和取值依据/);
  assertRule(reviews, /不得凭个人偏好/, /假想风险/, /无关远期问题/, /追加要求/, /收紧限制/, /阻断交付/);
});

test('review choices, kickoff explanations and operation approvals require evidence', async () => {
  const rules = markdownSection(await readFile(baseAgents, 'utf8'), '授权与保护');
  assertRule(rules, /三档/, /选级提问或开工说明/, /授权请求/, /均须写明/, /具体事项/, /可核事实及出处/, /影响范围/);
  assert.match(rules, /定级须说明理由/);
  assert.match(rules, /提问须说明为何需要用户决定/);
  assert.match(rules, /申请授权[^。]*现有授权缺口/);
  assert.match(rules, /缺证先补/);
  assert.match(rules, /已有授权覆盖时无需重复询问/);
});

test('standalone workflow skill has the five behavior stages and no obsolete protocol terms', async () => {
  const text = await readFile(skillBase, 'utf8');
  assert.match(text, /^---\r?\nname: orchestrate-model-workflow\r?\n/);
  const scope = markdownSection(text, '适用范围');
  assertRule(scope, /整体影响/, /配套测试和文档/, /不按文件数分级/, /不拆分规避/);
  assert.match(workflowStage(text, 'Explore'), /根因不明、涉及共享状态或回归风险高[^。]*沿影响链核查/);
  assert.match(scope, /只读查询[^。]*主代理直接完成/);
  const stageSection = markdownSection(text, '阶段要求');
  const stages = Array.from(stageSection.matchAll(/^### (.+?)\s*$/gm), (match) => match[1]);
  assert.deepEqual(stages, ['Explore', 'Plan', 'Work', 'Critique', 'Promote']);
  for (const forbidden of [
    'workflow_controller', 'workflow_', 'claim_id', 'routing_schema_version',
    'coordinator_task_path', 'review_history_digest', 'controller', 'plugin',
    'MCP', 'SQLite', 'DAG', 'checkpoint', 'lease', 'heartbeat', 'cursor', 'envelope'
  ]) {
    assert.doesNotMatch(text, new RegExp(forbidden));
  }
  assert.match(text, /默认优先选择成本最低且能胜任的取证角色/);
  assert.match(text, /风险与回滚、验收、验证、停止条件/);
  assertRule(scope, /需要分工/, /边界清晰/, /互不依赖/, /产出明确/, /优先并行/);
  assertRule(scope, /仅在.*使用单代理/, /无法安全拆分/, /拆分成本高于收益/, /工具受限/);
  assert.match(scope, /分工不改变审核要求/);
  assert.match(text, /fallback 只对本次派发生效/);
  assert.match(text, /能胜任同一职责的角色替代/);
  assert.match(text, /子代理只修改分配范围/);
  assertRule(markdownSection(text, '协作边界'), /共享文件/, /数据/, /外部状态/, /按必要顺序处理/);
  assertRule(workflowStage(text, 'Plan'), /写入范围/, /互不重叠/, /共享部分.*顺序/);
  assert.match(text, /未决选择、权限、依赖或环境问题由主代理解决/);
  assert.match(text, /拒绝不等于角色或模型不可用，不触发 fallback/);
  assert.match(text, /不得把写入任务派给只读角色/);
  assert.match(text, /拒绝场景下，主代理仅在授权、权限、范围和责任边界均已满足时直接继续/);
  assertRule(text, /允许改派/, /按档位就近回退/);
  assert.match(text, /派发一个继承当前会话模型的子代理/);
  assert.match(text, /继承当前会话模型的子代理[^。]*承担原角色职责/);
  assert.match(text, /恢复后回到原角色/);
  assert.doesNotMatch(text, /spawn_agent|agent_type|subagent_type/);
  assert.doesNotMatch(text, /路径锁|并行写入安全|所有.*串行/);
  assert.match(text, /角色定义的权威来源是当前宿主实际安装的角色清单/);
  assert.match(text, /派发前以清单为准/);
  assert.match(text, /不假定清单之外的角色/);
  assert.match(text, /<!-- preset-roles -->/);
  assert.doesNotMatch(text, /\bgpt_\d+(?:\.\d+)?_[a-z]+/);
  assert.doesNotMatch(text, /gpt_5\.6|terra/);
  const interfaceText = await readFile(skillInterface, 'utf8');
  assert.match(interfaceText, /default_prompt: .*说明审核依据[^。]*按需请用户选一次[^。]*触及底线自动升级/);
  assert.match(interfaceText, /可拆任务优先多 agent 并行/);
});

function assertReviewCoverage(rules) {
  assertRule(rules, /正常或深度档需求评审/, /两位首轮评审员各自覆盖完整清单/, /不拆分核查项或互看结论/);
  assertRule(rules, /其他首轮审核/, /每个对象的每个核查项只有一名负责人/);
  assertRule(rules, /(?:仅在|只有)覆盖完整/, /各范围均明确通过/, /无阻断或未决冲突/, /(?:时|才)整体通过/);
  assertRule(rules, /漏项/, /错版/, /无有效回复/, /不得放行/, /只补缺失和受影响范围/);
}

test('review scope follows independent work and coverage is checked before accepting any stage', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const rules = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assertRule(rules, /主代理/, /按等级/, /直接派发独立实例/, /审核者不得再派发/);
  assertRule(rules, /仅 Critique/, /复审与修复/, /按授权修改被审对象/, /其余审核实例只读/);
  assertRule(rules, /人数.*自定/, /并发.*不降低资格和覆盖/);
  assertRule(rules, /需求评审/, /实施后复审/, /深度复审/, /已安装角色标准/);
  assertRule(rules, /独立核实/, /适用项/, /不适用的理由/);
  assertRule(rules, /原始回复/, /版本/, /范围/, /结论/, /逐项结论及依据/, /通过项/, /阻断项/, /未核项/, /不通过/);
  assertRule(rules, /主代理核对/, /职责/, /独立性/, /只读或修复边界/, /阶段/, /版本/, /原始回复/);
  assertRule(rules, /两位需求评审员的结论一致/, /覆盖完整时可定案/);
  assertRule(rules, /有实质分歧时/, /未参与首轮/, /第二轮给出最终定案/);
  assertRule(rules, /不得投票/, /代签/, /追加全量汇总审核/);
  assertRule(rules, /全局终审/, /一个合格终审实例/, /独立完整核验/, /专项要求仍有效/);
  assertReviewCoverage(rules);
  for (const [from, to] of [['每个对象的每个核查项只有一名负责人', '每个对象的每个核查项可以无人负责'], ['各范围均明确通过', '任一范围通过'], ['不得放行', '可以放行']]) {
    assert.throws(() => assertReviewCoverage(rules.replace(from, to)), assert.AssertionError);
  }
});

test('workflow reuses verified evidence within each independent review and expands on uncertainty', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const rules = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assertRule(rules, /适用规则/, /范围/, /阶段/, /版本/, /未提交变更/, /文件路径/, /关键符号/, /已核事实/, /验证结果/, /缺口/);
  assertRule(rules, /版本/, /环境/, /覆盖范围相符/, /原始结果可核/, /复用验证/);
  assertRule(rules, /检索失败/, /报告原始错误/, /已查范围/, /不能当作无匹配/);
  assertRule(rules, /共用证据/, /路径失效/, /跨界风险/, /主代理/, /只由一人补查/, /共享结果/);
  assertRule(rules, /同阶段同类审核/, /派发前/, /主代理/, /新实例/, /原回复及依据/, /通过项/, /证据位置/, /未决项/, /差异/, /修订证据/, /版本/, /影响范围/);
  assertRule(rules, /收到回复即按轮保留/, /被审版本/, /未决项/, /完整原文/, /优先.*接收方可访问的引用/, /摘要不能替代/);
  assertRule(rules, /上轮原回复/, /缺项先补/);
  assertRule(rules, /引用不可访问/, /补发对应版本原文/, /分段/);
  assertRule(rules, /原回复确实无法恢复/, /不得沿用/, /重新核查/);
  assertRule(rules, /独立核对基线/, /复核范围限于/, /未决项/, /变化/, /调用方/, /既有行为/);
  assertRule(rules, /仅对独立确认未受影响/, /沿用原依据和结论/, /区分复核与沿用项/, /完整覆盖当前版本/);
  assertRule(rules, /基线不明/, /缺证/, /冲突/, /遗漏/, /新风险/, /扩查/, /范围不明则完整核查/);
  assertRule(workflowStage(workflow, 'Plan'), /增量复评/, /重新独立评审/);
  assertRule(workflowStage(workflow, 'Critique'), /全新独立复审者/, /增量复评/);
});

test('normal requirements reviews use parallel independent reviewers and bound same-version adjudication', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const roles = markdownSection(workflow, '角色选择');
  const common = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assertRule(roles, /正常或深度档需求评审首轮/, /两位同档专职只读评审员/, /并行独立/, /同一版本和完整范围/);
  assertRule(roles, /实质争议可例外派/, /未参与首轮/, /只裁决争议项及其影响/);
  assertRule(roles, /最高需求评审档位/, /已经最高则保持/);
  assert.match(roles, /该裁决不构成整份需求的第二档复审/);
  assertRule(common, /除正常或深度档需求评审首轮的规定双评外/, /不重复派发/);
  assertRule(common, /正常或深度档需求评审的两位首轮评审员/, /各自覆盖完整清单/, /不拆分核查项或互看结论/);
  assertRule(common, /只审会影响通过状态/, /必需计划内容/, /授权边界/, /验收或用户取舍/);
  assert.match(common, /同一版本第二轮给出最终定案/);
  assertRule(common, /最高可用需求评审档位/, /独立裁决/);
  assertRule(common, /最高档保持不变/, /不得跨 provider/, /借用终审职责/);
  assertRule(common, /要求补证时由主代理补齐争议材料/, /原裁决者在第二轮定案/);
  assert.match(common, /无法补证则报告未决项和解除条件/);
  assertRule(common, /同一版本最多两轮/, /裁决不投票/, /不重审已一致部分/);
  assert.match(common, /不得按轮次放行/);
  assertRule(common, /修改后的新版本/, /增量复评/, /新实例/, /新证据可能改变判断时/);

  const body = await readFile(path.join(sharedBodiesRoot, 'requirements_review_high.md'), 'utf8');
  assertRule(body, /首轮由两位评审员并行独立核查/, /同一版本的完整范围/, /不拆分核查维度或先互看结论/);
  assertRule(body, /未参与首轮/, /只裁决争议项及其影响/);
  assert.match(body, /不得按票数定案/);
  assertRule(body, /要求补证时由主代理补齐争议材料/, /原裁决者在第二轮定案/);
  assert.match(body, /无法补证则报告未决项和解除条件/);
  assertRule(body, /同一版本首轮双评为第一轮/, /争议裁决为第二轮并形成最终结论/);
  assertRule(body, /修改后的版本须由未参与写入的新实例/, /增量复评/);

  for (const [preset, roleId, phrase] of [
    ['gpt', 'requirements_review_xhigh', /实质争议裁决/],
    ['glm', 'requirements_review_max', /实质争议裁决/],
    ['ds', 'requirements_review_max', /实质争议裁决/],
  ]) {
    const text = await readFile(path.join(presetsRoot, preset, 'preset.toml'), 'utf8');
    const block = text.split(/\[\[(?:codex|zcode)\.role\]\]/).slice(1)
      .find(candidate => candidate.match(/^id = "([^"]+)"/m)?.[1] === roleId);
    assert.ok(block, `missing dispute review role: ${preset}/${roleId}`);
    assert.match(block, phrase);
  }
});

test('one review record survives handoff without granting write access', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const rules = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assertRule(rules, /免审不建/, /轻量审核直接复用会话交接和原回复/, /正常审核默认/, /已有计划/, /获准/);
  assertRule(rules, /只读/, /不能落盘/, /会话/, /恢复限制/);
  assertRule(rules, /主代理/, /同一份/, /评审记录/, /授权.*限制/, /评审结论/, /能否实施/);
  assertRule(rules, /派发/, /记录位置/, /版本/, /分工/, /按需引用/, /只补变化和缺口/);
  assertRule(rules, /公开记录/, /敏感/);
  assertRule(workflowStage(workflow, 'Plan'), /通过前仅可/, /只读取证/, /按授权维护评审记录/);
  assertRule(rules, /主代理核对差异/, /仅维护评审记录/, /被审内容未变且无额外审核要求/, /被审版本不变/, /不因此重审/);
  assert.doesNotMatch(workflowStage(workflow, 'Promote'), /仅(?:追加|维护)评审记录/);
  assert.doesNotMatch(workflow, /主代理直接交接|正常审核附各范围的评审原结论/);
});

test('reviewers recheck affected findings on new evidence even within the same version', async () => {
  const rules = markdownSection(await readFile(skillBase, 'utf8'), '阶段要求').split('### Explore')[0];
  assertRule(rules, /新证据/, /版本未变/, /暂停采信受影响/, /在审/, /已返回/, /审核者独立核实并更新/);
});

test('a wait timeout does not transfer ownership and late counterevidence still matters', async () => {
  const recovery = markdownSection(await readFile(skillBase, 'utf8'), '错误与恢复');
  assert.match(recovery, /等待超时[^。]*核对[^。]*状态[^。]*输出/);
  assert.match(recovery, /未确认原任务停止[^。]*不得重派或接管/);
  assert.match(recovery, /确认停止后保留有效结果[^。]*只对缺口撤销原委派再派发/);
  assert.match(recovery, /只采信现任负责人的结论[^。]*迟到回复[^。]*反证[^。]*按新证据处理/);
});

test('workflow justifies all three recommendations and keeps independent post-review for light changes', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const scope = markdownSection(workflow, '适用范围');
  assertRule(scope, /主代理先取证/, /整体影响.*推荐等级/);
  assertRule(scope, /三档/, /提问或开工说明/, /可核事实及出处/, /影响范围/, /理由/, /不另写报告/);
  assertRule(scope, /缺证先补/, /用户指定等级.*不例外/);
  assertRule(scope, /各档均须/, /核对授权/, /验证/, /验收/);
  const tier = name => scope.split(/\r?\n/).find(line => line.includes('**' + name + '**'));
  const exempt = tier('免审');
  assertRule(exempt, /无审核要求/, /仅整理/, /错字/, /注释/, /文字/, /格式/, /不改变语义、行为、契约或验收/, /自动免审/);
  assertRule(exempt, /直接执行/, /主代理.*核对差异.*自检/, /免独立前后审/);
  const light = tier('轻量审核');
  assertRule(light, /目标明确/, /影响局部/, /风险低/, /路径清楚/, /可恢复/, /可靠验证/, /推荐/);
  assertRule(light, /免前审/, /实施后.*须独立复审/);
  const normal = tier('正常审核');
  assert.match(normal, /其余实施.*推荐/);
  assertRule(normal, /开工前.*专职需求评审.*明确通过/, /实施后.*须独立复审/);
  assert.doesNotMatch(scope, /所有实施任务[^。]*独立需求评审|按整体影响自主分级/);
  assert.match(workflowStage(workflow, 'Critique'), /轻量审核和正常审核均派发未参与本次写入的独立复审者/);
  assertRule(workflowStage(workflow, 'Explore'), /简单任务/, /最小改法/, /应保留的行为/, /关键反例/, /证据充分/, /适用项查全/);
  assertRule(workflowStage(workflow, 'Critique'), /轻量审核/, /独立复审者/);
  assert.match(workflowStage(workflow, 'Plan'), /优先复用现有路径/);
  assert.match(workflowStage(workflow, 'Work'), /简单任务[^。]*主代理/);
});

test('review choice precedes implementation and is reused only within the same task scope', async () => {
  const scope = markdownSection(await readFile(skillBase, 'utf8'), '适用范围');
  assertRule(scope, /命中底线/, /说明.*事实/, /不问等级/, /不得降档/);
  assert.match(scope, /按对象.*定级/);
  assert.match(scope, /明确等级.*优先于审查重点/);
  assertRule(scope, /等级未定/, /主代理.*先查原问答/, /仅未问/, /前审或实施前.*问一次/);
  assertRule(scope, /可选档/, /审核环节/, /推荐.*置首/, /说明理由/);
  assertRule(scope, /无限制/, /三档任选/, /主动免审/);
  assertRule(scope, /有效选择.*仅限原任务、原范围/, /分阶段/, /修改/, /返工/, /恢复.*沿用/, /不因复杂度变化.*重问或改档/);
});

test('handoffs distinguish pending questions from verified decisions and retain the original options', async () => {
  const scope = markdownSection(await readFile(skillBase, 'utf8'), '适用范围');
  assertRule(scope, /保留对象和范围/, /推荐.*依据/, /未问/, /待答/, /已选/, /原问题/, /用户原话或答复出处/, /生效等级/);
  assertRule(scope, /推荐/, /序号/, /以原问题为准/);
  assertRule(scope, /接手或恢复.*先核原证/, /不凭摘要放行/);
  assert.match(scope, /待答不重发/);
  assert.match(scope, /找不回原证[^。]*只澄清缺口/);
  assertRule(scope, /交接或压缩/, /授权与限制/, /原话或出处/);
  const protection = markdownSection(await readFile(baseAgents, 'utf8'), '授权与保护');
  const checkLimits = text => assertRule(text, /用户明确解除前/, /限制持续有效/, /确认设计、选级或评审通过都不能扩大授权/);
  checkLimits(protection);
  assert.throws(() => checkLimits(protection.replace('都不能扩大授权', '即可扩大授权')), assert.AssertionError);
});

test('timeouts, selected defaults and tool approvals cannot choose a review level', async () => {
  const scope = markdownSection(await readFile(skillBase, 'utf8'), '适用范围');
  assertRule(scope, /只采信用户明确指令/, /可核实.*用户提交.*原始答复/);
  assertRule(scope, /原生选项.*适用/, /区分人工与自动答复.*优先/, /否则.*对话中问/);
  assertRule(scope, /沉默/, /超时/, /自动继续/, /预选/, /操作审批/, /来源不明/, /均保持待答/, /只读取证或澄清/);
  assert.match(scope, /选级不授予操作权限/);
});

test('requested post-review stays scoped to the target and preserves stricter risk gates', async () => {
  const scope = markdownSection(await readFile(skillBase, 'utf8'), '适用范围');
  assert.match(scope, /仅评审时[^。]*不实施/);
  assertRule(scope, /未指定等级/, /前审或完整审核[^，]*正常/, /仅后审[^，]*轻量/, /泛称审核至少轻量/);
  assertRule(scope, /排除环节.*只缩小选项/, /不等于免审/);
  assert.match(scope, /沟通偏好[^。]*不算选级/);
  assert.match(scope, /冲突[^。]*只澄清分歧/);
  assert.doesNotMatch(scope, /用户已指定等级或环节[^。]*不再询问/);
  assert.doesNotMatch(scope, /用户明确要求审核时同样适用/);
});

test('mandatory review overrides size and risk escalation covers work already done', async () => {
  const scope = markdownSection(await readFile(skillBase, 'utf8'), '适用范围');
  const floor = scope.split('\n').find(line => line.includes('正常审核底线优先'));
  for (const trigger of [
    '资金', '计费', '权限', '认证', '安全', '隐私', '迁移或删除数据', '不可逆操作',
    '公共接口', '业务契约', '核心状态转换', '并发', '事务', '缓存一致性', '限流', '重试机制',
    '重大歧义', '修复根因未明', '影响范围不清', '缺乏可靠验证', '错误后果严重', '实验',
  ]) assert.ok(floor?.includes(trigger), trigger);
  assert.match(floor, /均须正常审核.*项目和专项的更严要求仍有效/);
  assertRule(scope, /强制要求未满足/, /自动免审失效/, /立即暂停受影响的工作和交付/, /无关工作可继续/);
  assertRule(scope, /回到 Plan/, /确认相关写入.*转派.*全部停止后.*核对最新差异/);
  assertRule(scope, /命中底线/, /说明新证据/, /自动升级/, /不再选级/);
  assertRule(scope, /自动免审失效/, /无强制要求/, /首次定级/);
  assertRule(scope, /按生效等级/, /补审已有差异/);
  assertRule(scope, /按生效等级建立或接续评审记录/, /授权与限制/, /已有差异/, /有效证据/);
  assertRule(scope, /升为正常审核/, /原复审不能替代/, /专职需求评审/);
  assert.match(scope, /未确认停写不得送审或放行/);
  assertRule(scope, /升为正常审核/, /专职需求评审通过.*才可复工/, /交付前仍须独立复审/);
  assertRule(scope, /不得因.*降级/, /审核受阻/, /超时/, /角色不可用/);
});

test('requirements review gates normal implementation and handoff plans even in mixed requests', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const scope = markdownSection(workflow, '适用范围');
  const plan = workflowStage(workflow, 'Plan');
  assertRule(scope, /开发者独立执行/, /需求、设计或计划/, /简短/, /与实施同轮交付/, /须专职需求评审/);
  assert.match(scope, /内部计划随任务分级/);
  assertRule(scope, /未通过只交.*草案和缺口/, /通过.*不自动授权实施/);
  assert.match(plan, /用户原话与澄清[^。]*相关代码和测试位置[^。]*阶段计划及版本[^。]*未参与编写的专职只读需求评审员全新实例/);
  assertRule(plan, /需求评审通过记录/, /阶段/, /范围/, /排除项/, /追溯/, /原始回复/);
  const checkRecheck = text => {
    assertRule(text, /仅因交接材料缺失/, /方案和版本未变/, /补齐后/, /原评审员续审/);
    assertRule(text, /无法续审/, /缺证、不通过或有条件通过/, /方案修订/, /交新实例/, /重新独立评审/);
  };
  checkRecheck(plan);
  assert.throws(() => checkRecheck(plan.replace('交新实例', '交原评审员')), assert.AssertionError);
  assertRule(markdownSection(workflow, '阶段要求'), /不得投票/, /代签/);
  assert.match(plan, /单独评审最小验证计划[^。]*隔离范围[^。]*停止条件/);
  assert.match(workflowStage(workflow, 'Promote'), /阶段验收及约定观察条件满足后[^。]*下一阶段回到 Plan 复核风险和原选择的适用范围/);
});

function assertWriteGate(text, label) {
  const [body] = text.split('承担复审或终审时：');
  assert.match(body, /实施(?:或转派)?前独立核对生效等级、事实依据、适用的用户选择及其来源和强制底线[^。]*按需查工作流“适用范围”和 Work[^。]*正常审核还须核对有效的需求评审通过记录/, label);
  const leaf = label.includes('write_low');
  const destination = leaf ? /停止并交回直接委派者/ : /停止并交回主代理/;
  const stop = body.split('。').find(sentence => sentence.includes('自动免审失效'));
  assert.match(stop, /缺证、分级不符或自动免审失效/, label);
  assert.match(stop, destination, label);
  assert.match(stop, /不自行降级或询问用户/, label);
  if (leaf) assert.doesNotMatch(body, /交回主代理/, label);
  assert.doesNotMatch(body, /核对需求评审通过记录，缺失、失效或范围不符就停止并交回/, label);
}

test('requirements review survives delegation, recovery, stale approvals and missing model matches', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const work = workflowStage(workflow, 'Work');
  const recovery = markdownSection(workflow, '错误与恢复');
  assert.match(work, /自行实施、派发、转派、接手或返工前核对生效等级及依据（风险事实、适用的用户选择及来源或强制要求）/);
  assert.match(work, /正常审核须先核对有效的需求评审通过记录，未通过不得实施/);
  assertRule(work, /自行实施、派发、转派、接手或返工前/, /核对操作授权与限制/);
  assertRule(work, /委派/, /等级及依据/, /正常审核/, /各范围的评审原结论与依据/);
  assert.match(work, /写入前复核授权、等级、阶段、版本和范围，缺失或不符则停止并交回/);
  assert.match(work, /关键假设[^。]*验收口径[^。]*结论失效[^。]*回到 Plan 重评/);
  assert.match(recovery, /需求评审不适用下述通用回退和自查放行/);
  assert.match(recovery, /仅可另派符合当前模型路由的独立只读需求评审员/);
  assertRule(recovery, /无匹配角色/, /超时、结论缺失/, /遵守 Plan 的评审通过前限制/, /不得自行放行/);
  assert.match(recovery, /中断恢复、并行拆分和主代理接手[^。]*重新核对/);
  for (const preset of Object.keys(requirementsReviewerNames)) {
    const dir = path.join(presetsRoot, preset);
    const blocks = (await readFile(path.join(dir, 'preset.toml'), 'utf8')).split(/\[\[(?:zcode|codex)\.role\]\]/);
    for (const block of blocks.filter((item) => /^readonly = false$/m.test(item))) {
      const id = block.match(/^id = "(.+)"$/m)[1];
      const body = await readFile(path.join(dir, 'roles', id + '.md'), 'utf8');
      assertWriteGate(body, preset + '/' + id);
    }
  }
});

test('review effort follows the user goal and material risks', async () => {
  const global = await readFile(baseAgents, 'utf8');
  assertRule(global, /默认省略/, /审核过程/, /技术和验证细节/);
  assertRule(global, /复杂度增加/, /原始目标/, /必要性/);
  const workflow = await readFile(skillBase, 'utf8');
  assertRule(workflow, /待答/, /不得按推荐.*放行/);
  const common = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assertRule(common, /除正常或深度档需求评审首轮的规定双评外/, /同一核查项在审或已有有效结论时不重复派发/);
  assertRule(common, /派发前/, /核实.*全新实例/, /上轮原回复/);
  assertRule(common, /连续出现新阻断/, /原始目标/, /更简单的方案/, /分阶段/, /取舍/);
  const body = await readFile(path.join(sharedBodiesRoot, 'requirements_review_high.md'), 'utf8');
  assertRule(body, /明显超出/, /先核实.*必要性/);
  assertRule(body, /实施者可自行决定/, /无需提前定稿/);
  assertRule(body, /正确性、安全性、可实施性、授权边界或验收/, /实质影响/, /适用项/);
});

test('new review blockers require a counterexample and escalations require new evidence or changes', async () => {
  const body = await readFile(path.join(sharedBodiesRoot, 'requirements_review_high.md'), 'utf8');
  const checkEvidence = text => assertRule(text,
    /^复评新增阻断须指出受影响的需求或契约及具体反例，重新阻断已通过项或将建议升为阻断还须说明新证据或相关变化$/);
  checkEvidence(body);
  for (const [from, to] of [
    ['新增阻断须指出', '新增阻断无需指出'],
    ['重新阻断已通过项或', ''],
    ['将建议升为阻断还须说明', '将建议升为阻断无需说明']
  ]) {
    assert.throws(() => checkEvidence(body.replace(from, to)), assert.AssertionError, from);
  }
});

test('requirements reviewer checks feasibility and traceability without writing or self-approving', async () => {
  const body = await readFile(path.join(sharedBodiesRoot, 'requirements_review_high.md'), 'utf8');
  assert.match(body, /升级补审须将已有差异纳入需求评审，不能代替实施后独立复审/);
  assert.deepEqual([...body.matchAll(/^(\d+)\. /gm)].map(m => Number(m[1])), Array.from({ length: 12 }, (_, i) => i + 1));
  assert.match(body, /未分工时覆盖[^。]*十二个维度[^。]*分工时只核查分配范围/);
  assert.match(body, /分工不明[^。]*不自行缩小范围/);
  assert.match(body, /局部通过不能代表整体通过/);
  assert.match(body, /简单任务[^。]*最小改法[^。]*既有行为和验收[^。]*不逐维另做调查/);
  assert.match(body, /适用项查全、证据充分即结束/);
  assert.match(body, /至少一个[^。]*反例检查边界/);
  assert.match(body, /回报[^。]*失败检索[^。]*不原样重试/);
  assertRule(body, /原回复/, /引用不可访问/, /错版/, /关键决策/, /不得沿用/, /向主代理索取/);
  assertRule(body, /无法直接通信/, /最终回复/, /缺口/, /已核项/, /不通过/);
  assertRule(body, /缺证/, /冲突/, /新风险/, /沿影响范围扩查/);
  assert.match(body, /始终只读[^。]*不编辑任何文件[^。]*不做实验[^。]*不派生/);
  assert.match(body, /独立核对[^。]*源码、配置、调用方及测试/);
  assertSharedEvidenceHandoff(body, 'requirements_review_high');
  assertRule(body, /分工内/, /非共用/, /自行只读检索/);
  assert.match(body, /增量复评[^。]*原阻断[^。]*变化影响[^。]*独立判定当前版本/);
  assert.match(body, /未参与讨论的开发者[^。]*无需临场猜测关键决策/);
  assert.match(body, /需求正确性[^\n]*误解、遗漏和过度设计/);
  assert.match(body, /技术可行性[^\n]*关键假设[^\n]*最小验证[^\n]*不能放行/);
  assertRule(body, /可行性已有依据/, /验收条件和验证路径明确/, /实施后验证/, /不阻断前审/);
  assert.match(body, /项目适配性[^\n]*插件边界[^\n]*复用/);
  assert.match(body, /改造成本[^\n]*模块及数量[^\n]*实施、验证、维护及用户使用成本[^\n]*成本明显更低[^\n]*相同约束/);
  assert.match(body, /影响范围[^\n]*调用方、数据和外部接口/);
  assert.match(body, /设计完整性[^\n]*数据结构[^\n]*状态转换、异常行为/);
  assert.match(body, /兼容与迁移[^\n]*新安装[^\n]*升级[^\n]*历史数据[^\n]*回滚/);
  assert.match(body, /测试完整性[^\n]*正常、异常、边界和回归/);
  assert.match(body, /阶段合理性[^\n]*运行观察[^\n]*前一阶段实际结果/);
  assert.match(await readFile(skillBase, 'utf8'), /本项目、本需求和独立评审任务的原始回复/);
  assert.match(body, /关键文件、函数或类型及其调用方[^。]*拟新增定义/);
  assert.match(body, /配置核对默认值[^。]*实际生效值/);
  assertRule(body, /核实限制的必要性/, /具体取值依据/, /固定阈值/);
  assertRule(body, /额外功能/, /防御逻辑/, /重复校验/, /必要性/);
  assertRule(body, /通过前须消除/, /当前阶段/, /关键歧义/);
  assertRule(body, /需用户决策/, /选项和代价/, /一次性汇总给主代理/, /由主代理询问用户/);
  assert.match(body, /定量要求[^。]*基线或对照[^。]*测量条件和方法/);
  assert.match(body, /需求追到任务[^。]*预期断言[^。]*反查每项改动/);
  assert.match(body, /首行只写“通过”或“不通过”/);
  assert.match(body, /不通过[^。]*通过项及证据位置[^。]*阻断项[^。]*未核项/);
  assert.match(body, /适用项未核[^。]*一律不通过/);
  assert.match(body, /缺少决定性证据，一律不通过/);
  assert.match(body, /最小补齐动作、责任方和解除条件/);
  const planner = path.join(repository, 'shared', 'skills', 'project-doc-planner');
  const template = await readFile(path.join(planner, 'references', 'templates', 'plan-template.md'), 'utf8');
  assert.match(template, /评审记录[^。]*当前阶段和版本的原始结论[^。]*自填“通过”不能作为实施依据/);
  assert.match(template, /代码依据[^。\n]*关键定义、函数及其调用方/);
  const deepDive = await readFile(path.join(repository, 'shared', 'skills', 'deep-dive-review', 'SKILL.md'), 'utf8');
  assert.match(deepDive, /修复或写入项目测试[^。]*通过独立需求评审/);
  assertSingleFixRouting(deepDive);
});

function assertSingleFixRouting(text) {
  assert.match(text, /单点(?:\s*bug\s*(?:修复)?|修复)\s*(?:须|应)?按\s*`orchestrate-model-workflow`\s*分级处理/u);
}

test('workflow keeps single fixes subject to grading across equivalent wording', () => {
  for (const term of ['单点 bug', '单点 bug 修复', '单点修复']) {
    const rule = term + '按 `orchestrate-model-workflow` 分级处理。';
    assertSingleFixRouting(rule);
    assert.throws(() => assertSingleFixRouting(rule.replace('分级处理', '无需分级处理')), assert.AssertionError);
    assert.throws(() => assertSingleFixRouting(rule.replace('按', '不按')), assert.AssertionError);
  }
});

test('delegated questions and evidence gaps follow the direct parent chain', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const rules = markdownSection(workflow, '协作边界');
  assert.match(rules, /只向直接委派者[^。]*汇报[^。]*提问[^。]*逐级转达/);
  assert.match(rules, /仅主代理[^。]*询问用户/);
  assert.match(rules, /无法确认父任务[^。]*只在自身最终消息返回/);
  assert.match(rules, /跨会话通信[^。]*主代理明确授权/);
  assert.match(rules, /主代理只采纳当前直接子代理的结果/);
  assert.doesNotMatch(workflow, /子代理[^。]*只向主代理(?:提出|提问|汇报)/);
});

test('GPT write tiers can delegate only simple writes to the write_low leaf', async () => {
  for (const id of ['write_medium', 'write_high']) {
    const body = await readFile(path.join(presetGptRoles, `${id}.md`), 'utf8');
    const delegation = body.match(/可直接委派的执行子节点仅限 ([^；。]+)/u);
    assert.ok(delegation, `${id} must list its permitted execution children`);
    assert.equal(delegation[1], '`{{role:write_low}}`');
    assertRule(body, /简单写入/, /\{\{role:write_low\}\}/);
    if (id === 'write_high') assertRule(body, /不可用时.*本角色直接负责/, /保留原始.*错误/);
  }
  const leaf = await readFile(path.join(presetGptRoles, 'write_low.md'), 'utf8');
  assert.match(leaf, /只接受主代理或 `\{\{role:write_medium\}\}`、`\{\{role:write_high\}\}` 的直接委派/);
  assertRule(leaf, /主代理可交办简单和常规写入/, /其他委派者仅可转派可控的简单写入/);
  assertRule(leaf, /转派涉及共享写入/, /停止并交回/);
  assert.match(leaf, /不派生子 agent/);
});

test('the preset manifest covers every source file of all built-in presets', async () => {
  const lines = (await readFile(presetManifest, 'utf8')).trim().split(/\r?\n/);
  const files = await readdir(presetsRoot, { recursive: true, withFileTypes: true });
  const entries = new Map(lines.map((line) => {
    const match = line.trim().match(/^([0-9a-f]{64}) {2}([^\s]+)$/);
    assert.ok(match, `invalid preset manifest line: ${line}`);
    return [match[2], match[1]];
  }));
  assert.equal(entries.size, lines.length, 'duplicate preset manifest entry');
  const sources = files.filter(file => file.isFile()).map(file =>
    path.relative(presetsRoot, path.join(file.parentPath, file.name)).split(path.sep).join('/'));
  assert.deepEqual([...entries.keys()].sort(), sources.sort(), 'manifest must cover exactly the preset sources');
  for (const rel of sources) {
    assert.equal(entries.get(rel), normalizedHash(await readFile(path.join(presetsRoot, rel))), 'preset manifest hash mismatch: ' + rel);
  }
});

test('shared role bodies match every generated preset copy', async () => {
  const targetText = (await readFile(path.join(sharedBodiesRoot, 'targets.txt'), 'utf8')).trim();
  assert.ok(targetText, 'shared body targets must not be empty');
  const targets = targetText.split(/\r?\n/);
  for (const preset of ['gpt', 'glm', 'ds']) {
    for (const role of ['requirements_review_high', 'review_fix']) {
      assert.ok(targets.includes(`${preset}/roles/${role}.md`), `missing sync target: ${preset}/${role}`);
    }
  }
  for (const preset of ['ds', 'glm']) {
    for (const role of ['review_high', 'review_max', 'write_high']) {
      assert.ok(targets.includes(`${preset}/roles/${role}.md`), `missing sync target: ${preset}/${role}`);
    }
  }
  for (const target of targets) {
    const source = await readFile(path.join(sharedBodiesRoot, path.basename(target)), 'utf8');
    const copy = await readFile(path.join(presetsRoot, ...target.split('/')), 'utf8');
    assert.equal(copy.replaceAll('\r\n', '\n'), source.replaceAll('\r\n', '\n'), `stale shared body: ${target}`);
  }
});

async function checkRoleBodySynchronization(installer, args) {
  const root = await mkdtemp(path.join(os.tmpdir(), 'role-body-sync-'));
  const fixture = await realpath(root);
  try {
    const bodies = path.join(fixture, 'shared', 'roles', 'bodies');
    const presets = path.join(fixture, 'shared', 'roles', 'presets');
    await mkdir(bodies, { recursive: true });
    const targets = ['alpha/roles/shared.md', 'beta/roles/shared.md'];
    await writeFile(path.join(bodies, 'targets.txt'), targets.join('\n') + '\n');
    await writeFile(path.join(bodies, 'shared.md'), 'updated shared role\n');
    for (const preset of ['alpha', 'beta']) {
      await mkdir(path.join(presets, preset, 'roles'), { recursive: true });
      await writeFile(path.join(presets, preset, 'preset.toml'), `description = "${preset}"\n`);
      await writeFile(path.join(presets, preset, 'roles', 'other.md'), `unchanged ${preset}\n`);
    }
    for (const target of targets.slice(1)) {
      await writeFile(path.join(presets, ...target.split('/')), 'old body\n');
    }
    const fixtureInstaller = path.join(fixture, path.basename(installer));
    await cp(installer, fixtureInstaller);
    const runUpdate = async () => {
      const updateFlag = installer === posixInstaller ? '--update-role-manifest' : '-UpdateRoleManifest';
      const commandArgs = [...args.slice(1), fixtureInstaller, updateFlag];
      const result = await runResult(args[0], commandArgs, { cwd: fixture });
      assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    };
    await runUpdate();
    const manifestPath = path.join(fixture, 'shared', 'roles', 'presets.sha256');
    const firstManifest = await readFile(manifestPath, 'utf8');
    const entries = new Map(firstManifest.trim().split(/\r?\n/).map((line) => {
      const match = line.match(/^([0-9a-f]{64})  (.+)$/);
      assert.ok(match, `invalid manifest line: ${line}`);
      return [match[2], match[1]];
    }));
    for (const target of targets) {
      const actual = await readFile(path.join(presets, ...target.split('/')));
      assert.deepEqual(actual, await readFile(path.join(bodies, path.basename(target))), target);
      assert.equal(entries.get(target), normalizedHash(actual), `manifest mismatch: ${target}`);
    }
    for (const preset of ['alpha', 'beta']) {
      assert.equal(await readFile(path.join(presets, preset, 'roles', 'other.md'), 'utf8'), `unchanged ${preset}\n`);
    }
    await runUpdate();
    assert.equal(await readFile(manifestPath, 'utf8'), firstManifest);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
}

test('POSIX manifest maintenance synchronizes shared role bodies', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  await checkRoleBodySynchronization(posixInstaller, [shell]);
});

test('PowerShell manifest maintenance synchronizes shared role bodies', { skip: process.platform !== 'win32' }, async () => {
  await checkRoleBodySynchronization(powerInstaller, ['pwsh.exe', '-NoLogo', '-NoProfile', '-File']);
});

test('all gpt preset roles carry model routing fields', async () => {
  const expectedAllocation = {
    scan_low: { model: 'gpt-6.2-sol', nativeEffort: 'low', name: 'gpt_6.2_sol_scan_low' },
    evidence_medium: { model: 'gpt-6.2-sol', nativeEffort: 'medium', name: preReviewRoles.gpt.evidence_medium },
    forensics_high: { model: 'gpt-6.2-sol', nativeEffort: 'high', name: preReviewRoles.gpt.forensics_high },
    write_low: { model: 'gpt-6.3-astra', nativeEffort: 'low', readonly: 'false', name: 'gpt_6.3_astra_write_low' },
    write_medium: { model: 'gpt-6.3-astra', nativeEffort: 'medium', readonly: 'false', name: 'gpt_6.3_astra_write_medium' },
    write_high: { model: 'gpt-6.3-astra', nativeEffort: 'high', readonly: 'false', name: 'gpt_6.3_astra_write_high' },
    review_fix: { model: 'gpt-6.3-astra', nativeEffort: 'high', readonly: 'false', name: reviewFixNames.gpt },
    review_high: { model: 'gpt-6.3-astra', nativeEffort: 'high', name: 'gpt_6.3_astra_review_high' },
    requirements_review_high: { model: 'gpt-6.3-astra', nativeEffort: 'high', name: requirementsReviewerNames.gpt },
    requirements_review_xhigh: { model: 'gpt-6.3-astra', nativeEffort: 'xhigh', name: deepReviewerNames.gpt },
    review_xhigh: { model: 'gpt-6.3-astra', nativeEffort: 'xhigh', name: 'gpt_6.3_astra_review_xhigh' },
    final_max: { model: 'gpt-6.3-astra', nativeEffort: 'max', name: 'gpt_6.3_astra_final_max' }
  };
  const text = await readFile(path.join(presetsRoot, 'gpt', 'preset.toml'), 'utf8');
  const blocks = text.split(/\[\[codex\.role\]\]/).slice(1);
  assert.equal(blocks.length, Object.keys(expectedAllocation).length);
  const field = (block, key) => block.match(new RegExp(`^${key} = "([^"]*)"`, 'm'))?.[1];
  for (const [id, expected] of Object.entries(expectedAllocation)) {
    const block = blocks.find((candidate) => field(candidate, 'id') === id);
    assert.ok(block, `missing gpt preset role: ${id}`);
    const expectedName = expected.name;
    assert.equal(field(block, 'name'), expectedName, `name mismatch: ${id}`);
    assert.ok(field(block, 'description'), `description missing: ${id}`);
    assert.equal(field(block, 'model'), expected.model, `model mismatch: ${id}`);
    if (expected.nativeEffort) {
      assert.equal(field(block, 'model_reasoning_effort'), expected.nativeEffort, `native effort mismatch: ${id}`);
      assert.doesNotMatch(block, /^effort = /m, `effort must be absent when native effort is set: ${id}`);
    } else {
      assert.equal(field(block, 'effort'), expected.effort, `effort mismatch: ${id}`);
      assert.doesNotMatch(block, /^model_reasoning_effort = /m, `native effort must be absent when effort is set: ${id}`);
    }
    if (expected.readonly === 'false') assert.match(block, /^readonly = false$/m, `readonly mismatch: ${id}`);
    else assert.match(block, /^readonly = true$/m, `readonly mismatch: ${id}`);
  }
});

test('shared workflow skill stays free of host-specific sources', async () => {
  const text = await readFile(skillBase, 'utf8');
  assert.match(text, /^---\r?\nname: orchestrate-model-workflow\r?\n/);
  for (const stage of ['Explore', 'Plan', 'Work', 'Critique', 'Promote']) assert.match(text, new RegExp(`\\b${stage}\\b`));
  for (const forbidden of [
    'CODEX_HOME', 'ZCODE_HOME', 'agents/ai-vibecode-superpower', '顶层平铺', 'toml role', 'Agent 工具'
  ]) {
    assert.ok(!text.includes(forbidden), `host-specific source leaked into the shared skill: ${forbidden}`);
  }
  assert.doesNotMatch(text, /\{\{/);
  assert.doesNotMatch(text, /<!-- @/);
  for (const required of [
    '宿主负责子代理',
    '承担写入职责的角色',
    '承担审核职责的角色',
    '承担终审职责的角色',
    '继承当前会话模型的子代理',
    '<!-- preset-roles -->'
  ]) {
    assert.ok(text.includes(required), `shared skill must state: ${required}`);
  }
});

test('post-review repairs stay with the finder and require independent acceptance after each change', async () => {
  const text = await readFile(skillBase, 'utf8');
  const critique = workflowStage(text, 'Critique');
  assertRule(critique, /常规首轮复审/, /实施后复审与修复职责的全新实例/, /按 Work 交接可写范围及限制/);
  assertRule(critique, /主代理只协调/, /即使回退也不得接手修复或代签/);
  assertRule(critique, /仅评审/, /修复后验收/, /深度复审/, /专项审核和终审/, /只读职责/, /首轮同样适用/);
  assertRule(critique, /先查全分配范围/, /未改动且通过时不追加验收/);
  assertRule(critique, /blocker/, /本人按 Work 在已授权范围内修复并验证/, /修复前的评审结论/, /不得自签/);
  assertRule(critique, /每次修复改动被审对象后/, /按原审核要求另派未参与写入的全新独立复审者/, /增量复评只读验收/);
  assertRule(critique, /只读审核发现阻断/, /原始证据交回原修复者续修/);
  assertRule(critique, /尚无修复者时派复审与修复实例/, /核实并修复/, /原实例无法续任/, /错误与恢复改派/);
  assertRule(workflowStage(text, 'Promote'), /除上述复审修复外/, /仅调整文字或格式/, /沿用原结论/);
  const body = await readFile(path.join(sharedBodiesRoot, 'review_fix.md'), 'utf8');
  assertRule(body, /只接受主代理直接委派/, /不参与原实施/, /不转派/);
  assertRule(body, /只自行修复已核实且获准的阻断项/);
  assertRule(body, /受保护执行/, /停下相关写入/, /主代理核对执行条件/);
  assertRule(body, /验证证据/, /不验收自己的改动/);
});

test('workflow rejects pre-review sign-off, stale coverage and repeated disputes', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  const promote = workflowStage(workflow, 'Promote');
  const recovery = markdownSection(workflow, '错误与恢复');
  const checkAuthority = text => {
    assertRule(workflowStage(text, 'Critique'), /取证和预审(?:不能|不得)代替正式复审或终审/, /增量复评同样适用/);
    assertRule(markdownSection(text, '角色选择'), /通用复审和用户确认(?:不能|不得)代替需求评审/);
  };
  checkAuthority(workflow);
  for (const subject of ['取证和预审', '通用复审和用户确认']) {
    const changed = workflow.replace(new RegExp(subject + '(?:不能|不得)代替'), subject + '可直接代替');
    assert.throws(() => checkAuthority(changed), assert.AssertionError);
  }
  assert.match(promote, /最终版本[^。]*未提交变更[^。]*验证证据/);
  assert.match(promote, /免审由主代理核实自动免审依据或用户选择仍有效且未触底线[^。]*轻量审核和正常审核须有覆盖最终版本的独立复审通过结论/);
  assert.match(promote, /一般性安全加固等非阻断建议默认只报告，不自动修改或送审/);
  assert.match(promote, /主代理核对差异[^。]*仅调整文字或格式[^。]*不影响语义、行为、契约和验收且无额外审核要求[^。]*可沿用原结论[^。]*无需重测或再审/);
  assert.match(promote, /相关变化或影响不明[^。]*补验[^。]*新的独立复审者增量复评[^。]*回到 Plan/);
  assert.match(recovery, /替代审核者须能独立承担原审核职责/);
  const common = markdownSection(workflow, '阶段要求').split('### Explore')[0];
  assert.match(common, /已解决[^。]*新证据[^。]*不再阻断/);
  assert.match(common, /结论冲突[^。]*无实质进展[^。]*停止重复送审/);
  assert.match(common, /独立裁决/);
  assert.match(common, /不得按轮次放行/);
});

test('workflow distinguishes report-only review from implementation delivery', async () => {
  const text = await readFile(skillBase, 'utf8');
  const critique = workflowStage(text, 'Critique');
  const promote = workflowStage(text, 'Promote');
  const work = workflowStage(text, 'Work');
  assert.match(work, /仅评审时[^。]*被审对象原样/);
  assert.match(critique, /仅评审任务[^。]*blocker[^。]*证据[^。]*报告/);
  assert.match(promote, /实施任务[^。]*验收条件满足[^。]*无必需工作遗留/);
  assert.match(promote, /独立复审通过结论，方可交付/);
  assert.match(promote, /不授权安装、发布、部署、推送/);
  assert.match(promote, /仅评审任务[^。]*交付报告[^。]*结论、证据和未验证项/);
  assert.match(promote, /被审对象[^。]*blocker[^。]*未通过/);
});

test('workflow routes review, investigation and final acceptance by responsibility', async () => {
  const text = await readFile(skillBase, 'utf8');
  const critique = workflowStage(text, 'Critique');
  assert.match(critique, /常规定案或复审[^。]*承担审核职责的角色/);
  assert.match(critique, /证据充分[^。]*权衡多项约束[^。]*承担复杂定案或深度复审职责的角色/);
  assert.match(critique, /证据冲突或根因未明[^；。]*承担升级调查职责的角色/);
  assert.match(critique, /最终升级验收[^；。]*承担终审职责的角色/);
  assert.doesNotMatch(critique, /复杂、高不确定性或最终升级验收[^；。]*承担终审职责的角色/);
});

test('workflow preserves safe work and discloses missing review when no subagent can be created', async () => {
  const text = await readFile(skillBase, 'utf8');
  const recovery = markdownSection(text, '错误与恢复');
  assertRule(recovery, /角色或模型不可用/, /回退不得突破.*转派限制/);
  assertRule(recovery, /子代理.*无权改派/, /按角色约定接手/, /无此约定.*交回直接委派者/);
  const critique = workflowStage(text, 'Critique');
  assert.match(recovery, /没有合适替代且宿主能创建子代理时[^。]*派发[^。]*继承当前会话模型的子代理[^。]*承担原角色职责/);
  assert.match(recovery, /宿主无法创建子代理时[^。]*原授权、权限和准入条件内安全接手/);
  assert.match(critique, /宿主无法创建任何子代理时[^。]*错误与恢复[^。]*交付/);
  assert.match(recovery, /无法取得规定的独立复审或终审[^。]*注明缺口[^。]*只交付进展[^。]*不得以自查放行/);
  assert.doesNotMatch(recovery, /独立验收未列为必需项|自查证据[^。]*交付结果/);
});

test('workflow routes role variants by the current provider model', async () => {
  const text = await readFile(skillBase, 'utf8');
  const selection = markdownSection(text, '角色选择');
  const recovery = markdownSection(text, '错误与恢复');
  assert.match(selection, /角色清单行带有 `model: <providerId>\/<modelId>` 标注时/);
  assert.match(selection, /完整[^。]*精确匹配[^。]*按组去重/);
  assert.match(selection, /唯一[^。]*同组[^。]*相同[^。]*providerId[^。]*按职责/);
  assert.match(selection, /缺失[^。]*无匹配[^。]*多组[^。]*不得猜/);
  assert.match(selection, /只有 `model:`[^。]*完全一致/);
  assert.match(selection, /无标注[^。]*按职责/);
  assert.doesNotMatch(selection, /You are powered by/);
  assertFallbackBoundary(recovery);
});

function assertFallbackBoundary(text) {
  assertRule(text, /回退/, /角色选择/, /(?:禁止|不得)跨组(?:或|、)跨\s*provider\s*借用变体/);
}

test('workflow fallback cannot cross either group or provider', () => {
  const rule = '回退受角色选择限制，禁止跨组或跨 provider 借用变体。';
  assertFallbackBoundary(rule.replace('禁止', '不得').replace('或', '、'));
  for (const replacement of ['允许跨组或跨 provider', '禁止跨组或允许跨 provider', '禁止跨组', '禁止跨 provider']) {
    assert.throws(() => assertFallbackBoundary(rule.replace('禁止跨组或跨 provider', replacement)), assert.AssertionError);
  }
});

test('workflow checks authorization before selecting protected execution', async () => {
  const text = await readFile(skillBase, 'utf8');
  const work = workflowStage(text, 'Work');
  const highImpact = work.slice(work.indexOf('涉及不可逆变更')).split('。')[0];
  const orderedSteps = ['不可逆变更', '先核对已有用户授权', '补齐缺失的授权、回滚和验收条件', '再决定', '保护执行职责的角色'];
  let previous = -1;
  for (const step of orderedSteps) {
    const position = highImpact.indexOf(step);
    assert.ok(position > previous, `missing or out-of-order authorization step: ${step}`);
    previous = position;
  }
});

test('existing design constraints follow the affected behavior through review', async () => {
  const rules = markdownSection(await readFile(baseAgents, 'utf8'), '取证与实施');
  assertRule(rules, /新需求/, /现行设计/, /业务规则/, /明确排除项/);
  assertRule(rules, /优先.*兼容/, /实现方案.*不构成.*授权/);
  assertRule(rules, /未获用户明确授权/, /仅暂停受影响部分/, /原规定及出处/, /已知理由/, /冲突/, /影响/, /可选方案/, /用户决定/);
  assertRule(rules, /不得以.*文档、验收条件或测试预期.*替代授权/);
  const workflow = await readFile(skillBase, 'utf8');
  assertRule(workflowStage(workflow, 'Explore'), /直接和间接影响/, /查阅/, /设计文档/, /有效决策/);
  assertRule(workflowStage(workflow, 'Plan'), /必改与不得改变的行为/, /设计和授权依据/);
  const work = workflowStage(workflow, 'Work');
  assertRule(work, /遗漏的约束/, /立即复核/);
  assertRule(work, /方案与约束冲突/, /停止该部分/, /回到 Plan/);
  assertRule(workflowStage(workflow, 'Critique'), /独立对照改动前的设计和行为/, /每处改动的必要性及授权依据/);
});

test('workflow review checks restraint, impact, proportion and companion changes', async () => {
  const text = await readFile(skillBase, 'utf8');
  const plan = workflowStage(text, 'Plan');
  const critique = workflowStage(text, 'Critique');
  assert.match(plan, /变更边界[^。]*不得改变的行为[^。]*既有实现[^。]*调用方/);
  const dispatch = critique.split(/\r?\n\r?\n/).find(p => p.includes('未参与本次写入的独立复审者'));
  assert.ok(dispatch, 'missing independent review dispatch');
  for (const required of ['生效等级及可核依据（含适用的选择来源）', '原始目标', '验收条件', '环境与场景', 'Plan 的变更边界', '清单',
    '当前 diff 或产物', '测试与验证记录', '可访问位置']) {
    assert.ok(dispatch.includes(required), `missing review input: ${required}`);
  }
  assert.match(critique, /默认保留需求未要求改变的行为/);
  assert.match(critique, /授权范围内的必要实现调整不算越界/);
  assert.match(critique, /逐条列出越界[^。]*行为影响/);
  assertRule(critique, /实际差异/, /职责边界/, /额外功能/, /防御逻辑/, /重复校验/, /参数限制/, /具体取值的依据/);
  assert.match(critique, /错误处理和命名[^。]*其他配套改动/);
  assert.match(critique, /修复还须核对边界和原先通过的部分/);

  const verdict = critique.split(/\r?\n\r?\n/).find(p => p.includes('裁决项'));
  assert.deepEqual(verdict?.split(/[，。；]/u).map(part => part.trim()).filter(Boolean), [
    '命中上表任一条件即阻塞交付', '即使既有行为未变',
    '越界改动未命中上表且未改变既有行为时', '列为裁决项交用户决定去留', '不因此阻塞交付或重复送审',
    '该裁决项不影响复审通过', '也不授权主动越界',
    '复审者仍须明确本范围是否通过'
  ]);
});

// 逐条核对完整条件，避免插入否定或例外后仍命中关键词。行序和断句不影响判级。
function assertReviewBlockers(table) {
  const [header, , ...rows] = table.map(line => line.split('|').slice(1, -1).map(cell => cell.trim()));
  assert.deepEqual(header, ['核查项', '判定为 blocker 的条件']);
  const expected = new Map([
    ['需求', ['遗漏必需行为', '违反验收条件', '或缺少必要的验证证据']],
    ['安全', ['违反本次适用的安全要求（用户确认不能豁免）', '或本次改动引入或加剧了安全风险且能指出可核实的触发路径和具体后果（仅排除用户知情后明确接受的部分）']],
    ['范围', ['未经用户明确授权改变现行设计', '或越界改变既有行为', '包括新增校验拒绝此前能成功的正常请求']],
    ['影响', ['破坏调用方或消费者', '无需求依据却修改、删除或跳过既有测试', '或经过改动代码的既有功能缺少验证证据']],
    ['实现', ['改动放错层或模块', '或无理由重复已有能力']],
    ['配套', ['未按项目要求同步配套文档或契约']],
    ['修复', ['缺少根因证据或引入回归', '包括破坏此前的修复']]
  ]);
  assert.equal(rows.length, expected.size);
  for (const [item, condition, ...extra] of rows) {
    assert.equal(extra.length, 0);
    const clauses = condition.split(/[，。；]/u).map(part => part.trim()).filter(Boolean);
    assert.deepEqual(clauses.sort(), expected.get(item)?.sort(), item);
    expected.delete(item);
  }
}

test('workflow blocker conditions stay attached to their verdict across reordering and punctuation changes', async () => {
  const critique = workflowStage(await readFile(skillBase, 'utf8'), 'Critique');
  const table = critique.match(/^\|.*\|$/gm);
  assertReviewBlockers(table);
  const [header, divider, ...rows] = table;
  assertReviewBlockers([header, divider, ...rows.reverse().map(row => row.replaceAll('，', '。'))]);
  assert.throws(() => assertReviewBlockers([header.replace('判定为', '不判定为'), divider, ...rows]), assert.AssertionError);
  for (const [original, replacement] of [
    ['遗漏必需行为', '遗漏必需行为可放行'],
    ['违反本次适用的安全要求', '未采纳一般性安全加固建议'],
    ['用户确认不能豁免', '用户确认即可豁免'],
    ['仅排除用户知情后明确接受的部分', '用户同意方案即排除全部风险'],
    ['可核实的触发路径和具体后果', '假想风险'],
    ['未经用户明确授权改变现行设计', '未经用户明确授权改变现行设计且行为已变'],
    ['越界改变既有行为', '越界改变既有行为通常不阻塞交付'],
    ['越界改变既有行为', '越界改变既有行为之外的改动'],
    ['正常请求', '正常请求时可予通过'],
    ['或无理由重复已有能力', '']
  ]) {
    const changed = table.map(row => row.replace(original, replacement));
    assert.throws(() => assertReviewBlockers(changed), assert.AssertionError);
  }
});

function assertOrdinaryWriter(body) {
  assertRule(body, /复杂契约/, /受保护写入/, /共享状态处理/, /复杂集成/, /停止并交回主代理派发 `\{\{role:write_max\}\}`/);
  assertRule(body, /普通共享文件/, /仅可按计划串行修改/);
  assert.doesNotMatch(body, /共享状态[^。]*(?:补齐授权|可(?:直接)?(?:处理|写入|代替))|串行写入共享文件、数据或外部状态/);
}

test('workflow integration roles distinguish planned shared writes from conflicts', async () => {
  for (const preset of ['glm', 'ds']) {
    for (const id of ['write_high', 'write_max']) {
      const body = await readFile(path.join(presetsRoot, preset, 'roles', id + '.md'), 'utf8');
      assertWriteGate(body, id);
      assertRule(body, /未决选择/, /责任或资源冲突/, /计划外共享写入/, /范围漂移/, /停止并返回证据/);
      assert.doesNotMatch(body, /[、，]共享写入或范围漂移时停止/);
      if (id === 'write_high') {
        assertOrdinaryWriter(body);
        assert.throws(() => assertOrdinaryWriter(body.replace('停止并交回主代理派发', '可直接代替')), assert.AssertionError);
        assert.throws(() => assertOrdinaryWriter(body + '共享状态可补齐授权后写入。'), assert.AssertionError);
      } else {
        assertRule(body, /负责/, /受保护写入/, /共享状态处理/, /集成/);
        assertRule(body, /共享状态/, /向主代理说明风险并补齐授权/);
        assertRule(body, /按计划串行写入共享文件、数据或外部状态/);
      }
    }
  }
});

function assertSharedEvidenceHandoff(body, label) {
  assert.match(body, /共用证据缺口[^。]*跨界风险[^。]*先报主代理[^。]*继续无关检查[^。]*获指派后再补查/, label);
}

function assertReviewScope(text, id, label) {
  const body = text;
  assert.match(body, /实施后复审须独立核对生效等级、事实依据、适用的用户选择及其来源和强制底线[^。]*按需查工作流“适用范围”/, label);
  assert.match(body, /缺复审清单或必要的分级信息时[^。]*先请主代理补齐/, label);
  assert.match(body, /轻量审核与正常审核的独立复审标准相同/, label);
  assert.match(body, /推荐差异不推翻用户选择/, label);
  assert.doesNotMatch(body, /不再符合轻量条件时/, label);
  assert.match(body, /轻量任务触及强制底线时不得放行[^。]*主代理回到 Plan 升级补审/, label);
  assert.match(body, /首轮[^。]*独立核验差异、产物与验证记录/, label);
  assert.match(body, /单人查全[^。]*分工时查全本范围适用项/, label);
  assert.match(body, /版本、范围和未核项[^。]*仅对本范围逐项给出结论、依据/, label);
  assert.match(body, /适用项全部核实且证据充分、符合要求才通过/, label);
  assertSharedEvidenceHandoff(body, label);
  assert.doesNotMatch(body, /(?:证据不足|发现关键未知)时停止并请求补充取证/, label);
  assert.match(body, /简单任务按差异直查关键原始证据和受影响路径/, label);
  assert.match(body, /版本、环境、范围相符[^。]*原始结果可核时复用验证[^。]*查全且证据充分即停/, label);
  assert.match(body, /返工只复核未决项、变化及其影响[^。]*独立确认无影响后沿用原依据和结论/, label);
  assert.match(body, /缺证、冲突、遗漏或新风险[^。]*扩查[^。]*范围不明则完整核查/, label);
  if (id.endsWith('_max')) assert.match(body, /明确要求的全局终审[^。]*独立完整核验/, label);
}

function assertPreReviewScope(body, label) {
  assert.match(body, /复用有效证据[^。]*只补分配的缺口[^。]*查清即停/, label);
  assert.match(body, /误派(?:正式|独立)复审或终审[^。]*增量复评[^。]*交回主代理[^。]*不出具通过结论/, label);
}

test('pre-review roles return misrouted review requests without signing off', async () => {
  for (const [preset, roles] of Object.entries(preReviewRoles)) {
    for (const id of Object.keys(roles)) {
      const body = await readFile(path.join(presetsRoot, preset, 'roles', `${id}.md`), 'utf8');
      assertPreReviewScope(body, `${preset}/${id}`);
    }
  }
});

test('every review role answers the checklist attached to the dispatch', async () => {
  for (const [preset, roles] of Object.entries(reviewRoles)) {
    for (const id of Object.keys(roles)) {
      const body = await readFile(path.join(presetsRoot, preset, 'roles', `${id}.md`), 'utf8');
      assertReviewScope(body, id, `${preset}/${id}`);
    }
  }
});

test('workflow omits UI design roles and visual skills while preserving functional checks', async () => {
  const workflow = await readFile(skillBase, 'utf8');
  assert.doesNotMatch(workflow, /界面设计|界面复审|界面定案|视觉重构|设计模式|主任务脚本|visual-aesthetics/);
  assert.match(workflowStage(workflow, 'Work'), /授权环境[^。]*操作和状态反馈/);
  const references = path.join(repository, 'shared', 'skills', 'project-doc-planner', 'references');
  const standards = await readFile(path.join(references, 'development-standards.md'), 'utf8');
  assert.doesNotMatch(standards, /营销页|装饰标题|大面积渐变|页面结构保持稳定/);
  assert.match(standards, /关键状态必须有可读文字/);
  assert.doesNotMatch(await readFile(path.join(references, 'doc-architecture.md'), 'utf8'), /样式规范\.md/);
  for (const dir of [sharedBodiesRoot, ...Object.keys(requirementsReviewerNames).map(p => path.join(presetsRoot, p, 'roles'))]) {
    assert.ok(!(await readdir(dir)).some(name => name.startsWith('design_')), dir);
  }
  for (const dir of ['shared/skills', 'codex-global-config/skill-assets']) {
    assert.ok(!(await readdir(path.join(repository, dir))).includes('visual-aesthetics'), dir);
  }
  for (const file of [powerInstaller, posixInstaller, path.join(repository, 'README.md')]) {
    assert.doesNotMatch(await readFile(file, 'utf8'), /visual-aesthetics/);
  }
});

test('glm preset keeps model routing and cross references', async () => {
  const presetText = await readFile(path.join(presetsRoot, 'glm', 'preset.toml'), 'utf8');
  assert.match(presetText, /\[zcode\]\r?\nmodel = "local:glm_flash"/);
  const expectedAllocation = {
    flash_low: { name: 'glm_5.3_flash_low', model: null, effort: 'basic', readonly: true },
    flash_high: { name: 'glm_5.3_flash_high', model: null, effort: 'deep', readonly: true },
    write_high: { name: 'glm_5.3_flash_write_high', model: null, effort: 'deep', readonly: false },
    write_max: { name: 'glm_5.3_flash_write_max', model: null, effort: 'max', readonly: false },
    review_fix: { name: reviewFixNames.glm, model: 'local:glm_main', effort: 'deep', readonly: false },
    review_high: { name: 'glm_5.4_high', model: 'local:glm_main', effort: 'deep', readonly: true },
    review_max: { name: 'glm_5.4_max', model: 'local:glm_main', effort: 'max', readonly: true },
    requirements_review_high: { name: requirementsReviewerNames.glm, model: 'local:glm_main', effort: 'deep', readonly: true },
    requirements_review_max: { name: deepReviewerNames.glm, model: 'local:glm_main', effort: 'max', readonly: true },
  };
  const blocks = presetText.split(/\[\[zcode\.role\]\]/).slice(1);
  assert.equal(blocks.length, Object.keys(expectedAllocation).length);
  const field = (block, key) => block.match(new RegExp(`^${key} = "([^"]*)"`, 'm'))?.[1];
  for (const [id, expected] of Object.entries(expectedAllocation)) {
    const block = blocks.find((candidate) => field(candidate, 'id') === id);
    assert.ok(block, `missing glm preset role: ${id}`);
    assert.equal(field(block, 'name'), expected.name, `name mismatch: ${id}`);
    assert.ok(field(block, 'description'), `description missing: ${id}`);
    if (expected.model === null) assert.equal(field(block, 'model'), undefined, `model must be inherited from host default: ${id}`);
    else assert.equal(field(block, 'model'), expected.model, `model mismatch: ${id}`);
    assert.equal(field(block, 'effort'), expected.effort, `effort mismatch: ${id}`);
    assert.match(block, new RegExp(`^readonly = ${expected.readonly}$`, 'm'), `readonly mismatch: ${id}`);
    assert.doesNotMatch(block, /^thoughtLevel = /m, `native effort must be absent: ${id}`);
    if (id.startsWith('requirements_review_')) assert.match(block, /^tools = \["Read", "Glob", "Grep", "WebFetch", "WebSearch"\]$/m);
  }
  const lowBody = await readFile(path.join(presetsRoot, 'glm', 'roles', 'flash_low.md'), 'utf8');
  assert.match(lowBody, /建议升级到 `\{\{role:flash_high\}\}` 取证/);
  const reviewHighBody = await readFile(path.join(presetsRoot, 'glm', 'roles', 'review_high.md'), 'utf8');
  assert.match(reviewHighBody, /升级到 `\{\{role:review_max\}\}` 复审/);
});

test('ds preset distinguishes implementation, review and repair, and read-only acceptance', async () => {
  const presetText = await readFile(path.join(presetsRoot, 'ds', 'preset.toml'), 'utf8');
  assert.match(presetText, /\[zcode\]\r?\nmodel = "local:ds_flash"/);
  const expectedAllocation = {
    flash_low: { name: 'ds_4.1_flash_low', effort: 'basic', readonly: true },
    flash_high: { name: 'ds_4.1_flash_high', effort: 'deep', readonly: true },
    write_high: { name: 'ds_4.1_flash_write_high', effort: 'deep', readonly: false },
    write_max: { name: 'ds_4.1_flash_write_max', effort: 'max', readonly: false },
    review_fix: { name: reviewFixNames.ds, effort: 'deep', readonly: false },
    review_high: { name: 'ds_4.1_flash_review_high', effort: 'deep', readonly: true },
    review_max: { name: 'ds_4.1_flash_review_max', effort: 'max', readonly: true },
    requirements_review_high: { name: requirementsReviewerNames.ds, effort: 'deep', readonly: true },
    requirements_review_max: { name: deepReviewerNames.ds, effort: 'max', readonly: true },
  };
  const blocks = presetText.split(/\[\[zcode\.role\]\]/).slice(1);
  assert.equal(blocks.length, Object.keys(expectedAllocation).length);
  const field = (block, key) => block.match(new RegExp(`^${key} = "([^"]*)"`, 'm'))?.[1];
  for (const [id, expected] of Object.entries(expectedAllocation)) {
    const block = blocks.find((candidate) => field(candidate, 'id') === id);
    assert.ok(block, `missing ds preset role: ${id}`);
    assert.equal(field(block, 'name'), expected.name, `name mismatch: ${id}`);
    assert.ok(field(block, 'description'), `description missing: ${id}`);
    assert.equal(field(block, 'model'), undefined, `model must be inherited from host default: ${id}`);
    assert.equal(field(block, 'effort'), expected.effort, `effort mismatch: ${id}`);
    assert.match(block, new RegExp(`^readonly = ${expected.readonly}$`, 'm'), `readonly mismatch: ${id}`);
    if (id.startsWith('requirements_review_')) assert.match(block, /^tools = \["Read", "Glob", "Grep", "WebFetch", "WebSearch"\]$/m);
  }
  const highBody = await readFile(path.join(presetsRoot, 'ds', 'roles', 'flash_high.md'), 'utf8');
  for (const id of ['review_fix', ...Object.keys(reviewRoles.ds)]) assert.ok(highBody.includes('{{role:' + id + '}}'));
  const lowBody = await readFile(path.join(presetsRoot, 'ds', 'roles', 'flash_low.md'), 'utf8');
  assert.ok(lowBody.includes('{{role:flash_high}}'));
  assert.doesNotMatch(presetText, /ds_4\.1_flash_max/);
});

test('shared base and zcode sources do not leak codex placeholders or model ids', async () => {
  const glmFiles = [baseAgents, zcodeDocsReadme, skillBase];
  const glmDir = path.join(presetsRoot, 'glm');
  for (const file of (await readdir(glmDir, { recursive: true })).filter((name) => /\.(md|toml)$/.test(name))) {
    glmFiles.push(path.join(glmDir, file));
  }
  for (const file of glmFiles) {
    const text = await readFile(file, 'utf8');
    assert.doesNotMatch(text, /CODEX_HOME|gpt-5\.6|avsp_/, `codex leakage in: ${file}`);
  }
});

test('merged installer sources register the zcode client with transactional state', async () => {
  const text = await readFile(zcodePosixInstaller, 'utf8');
  assert.match(text, /client_label=ZCode/);
  assert.match(text, /home_env=ZCODE_HOME/);
  assert.match(text, /default_home=\.zcode/);
  assert.match(text, /placeholder=ZCODE_HOME/);
  assert.match(text, /client_label=Codex/);
  assert.match(text, /placeholder=CODEX_HOME/);
  assert.match(text, /sed "s\|<\$\{placeholder\}>\|\$escaped_home\|g;/);
  assert.match(text, /mark_state backed-up/);
  assert.match(text, /mark_state install-started/);
});

test('PowerShell installer has no compatibility or legacy-removal surface', async () => {
  const text = await readFile(powerInstaller, 'utf8');
  assert.doesNotMatch(text, /Get-LegacyPluginState|Remove-LegacyPlugins|workflow-controller|agnets-workflow|plugin remove/);
  assert.match(text, /Expand-Placeholders/);
});

test('POSIX installer has no compatibility or legacy-removal surface', async () => {
  const text = await readFile(posixInstaller, 'utf8');
  assert.doesNotMatch(text, /get_legacy_plugin_state|remove_legacy_plugins|workflow-controller|agnets-workflow|plugin remove/);
  assert.match(text, /source_model_provider_settings=/);
});

test('Windows SSH and SCP examples inherit the port unless explicitly set', async () => {
  const template = await readFile(path.join(path.dirname(ripgrepDoc), '跨系统操作示例.md'), 'utf8');
  const commands = [...template.matchAll(/```powershell\r?\n([\s\S]*?)```/g)].map((match) => match[1]).join('\n');
  assert.match(commands, /^\$port = \$null\b/m);
  assert.match(commands, /^\$commonOptions = .*'StrictHostKeyChecking=yes'/m);
  for (const client of ['ssh', 'scp']) {
    assert.ok(commands.includes('$' + client + 'Options = $commonOptions'));
  }
  const guard = commands.match(/if \(\$null -ne \$port\) \{([^}]+)\}/);
  assert.ok(guard, 'port flags require an explicit port');
  assert.match(guard[1], /\$sshOptions \+= @\('-p', "\$port"\)/);
  assert.match(guard[1], /\$scpOptions \+= @\('-P', "\$port"\)/);
  assert.doesNotMatch(commands.replace(guard[0], ''), /['"]-[pP]['"]/);
  assert.match(commands, /& \$sshPath @sshOptions /);
  assert.match(commands, /& \$scpPath @scpOptions /);
});

test('ripgrep install examples surface failures before the next command', async () => {
  const text = await readFile(ripgrepDoc, 'utf8');
  const windows = markdownSection(text, 'Windows');
  assert.match(windows, /& \$rgPath --version\s+if \(\$LASTEXITCODE -ne 0\) \{ throw /);
  assert.match(markdownSection(text, 'macOS'), /brew install ripgrep && rg --version && command -v rg/);
  for (const platform of ['macOS', 'Linux']) {
    const section = markdownSection(text, platform);
    assert.match(section, /set -eu\s+release_url=\$\(curl [^\n]+\)\s+version=/);
    assert.doesNotMatch(section, /\$expected_hash，/, 'a full-width comma can extend the variable name in sh');
  }
});

test('direct ripgrep release examples verify SHA-256 before extraction', async () => {
  const text = await readFile(ripgrepDoc, 'utf8');
  const windows = text.slice(text.indexOf('## Windows'), text.indexOf('## macOS'));
  const macos = text.slice(text.indexOf('## macOS'), text.indexOf('## Linux'));
  const linux = text.slice(text.indexOf('## Linux'));
  const assertBefore = (section, required, extraction) => {
    const requiredIndex = section.indexOf(required);
    const extractionIndex = section.indexOf(extraction);
    assert.notEqual(requiredIndex, -1, `missing checksum step: ${required}`);
    assert.notEqual(extractionIndex, -1, `missing extraction step: ${extraction}`);
    assert.ok(requiredIndex < extractionIndex, `${required} must run before ${extraction}`);
  };
  assertBefore(windows, '$checksumAsset = "$asset.sha256"', 'Expand-Archive');
  assertBefore(windows, 'Get-FileHash', 'Expand-Archive');
  assertBefore(macos, 'shasum -a 256', 'tar -xzf');
  assertBefore(linux, 'sha256sum', 'tar -xzf');
  assertBefore(linux, 'shasum', 'tar -xzf');
});

test('shared instruction and skill bases are host-agnostic', async () => {
  const baseText = await readFile(baseAgents, 'utf8');
  assert.doesNotMatch(baseText, /<!-- @section|<!-- @override|\{\{|CODEX_HOME|ZCODE_HOME|Codex|ZCode/);
  assert.match(baseText, /<GLOBAL_HOME>/);
  assert.match(baseText, /保持正常语义/);
  const skillText = await readFile(skillBase, 'utf8');
  assert.doesNotMatch(skillText, /<!-- @section|<!-- @override|\{\{|CODEX_HOME|ZCODE_HOME|Codex|ZCode/);
  assert.match(skillText, /<!-- preset-roles -->/);
  assert.match(skillText, /宿主负责子代理/);
  assert.match(skillText, /承担写入职责的角色/);
});

// 独立代理只读取 behavior-cases.json 中的 prompt，用 expected 人工核对选测结果。
test('test strategy skill references resolve and installers register it', async () => {
  const skillDir = path.join(repository, 'shared', 'skills', 'test-strategy');
  const text = await readFile(path.join(skillDir, 'SKILL.md'), 'utf8');
  assert.match(text, /^---\r?\nname: test-strategy\r?\n/);
  const decisions = markdownSection(text, '决策步骤');
  assertRule(decisions, /设计阶段/, /TLA\+/, /TLC/, /\]\(references\/formal-verification\.md\)/);
  assertRule(decisions, /输入/, /操作序列/, /属性测试/, /\]\(references\/property-based-tests\.md\)/);
  assertRule(decisions, /并发测试/, /故障注入/, /恢复与一致性验证/, /\]\(references\/concurrency-and-recovery\.md\)/);
  const formal = await readFile(path.join(skillDir, 'references', 'formal-verification.md'), 'utf8');
  assert.match(formal, /assets\/tla2tools\.jar/);
  assert.match(formal, /-Duser\.home=/);
  await assertTlcAssets(skillDir);
  const timing = markdownSection(await readFile(path.join(skillDir, 'references', 'scenario-tests.md'), 'utf8'), '何时运行');
  for (const guidance of [text, timing]) {
    assert.match(guidance, /最终验收/);
    assertRule(guidance, /已评审/, /阶段或实验/, /真实环境/, /才能继续/, /授权范围内提前/, /最小相关/);
  }
  assert.match(timing, /用户明确指定执行时机时以其为准/);
  assert.match(timing, /缺少授权.*暂停依赖该结论/);
  assert.doesNotMatch(text, /Codex|ZCode|CODEX_HOME|ZCODE_HOME/);
  const prose = text.replace(/<!--[\s\S]*?-->/g, '')
    .replace(/^\s*(```|~~~)[^\n]*\n[\s\S]*?^\s*\1[^\n]*$/gm, '')
    .replace(/`[^`\n]*`/g, '');
  const references = [...prose.matchAll(/\[[^\]\n]+\]\(references\/([\w-]+\.md)\)/g)]
    .map((match) => match[1]);
  const referenceFiles = (await readdir(path.join(skillDir, 'references')))
    .filter((name) => name.endsWith('.md')).sort();
  assert.deepEqual([...new Set(references)].sort(), referenceFiles, 'every reference must be linked and resolve');
  for (const ref of referenceFiles) {
    const content = await readFile(path.join(skillDir, 'references', ref), 'utf8');
    assert.match(content, /^# /, `reference must have a heading: ${ref}`);
    assert.doesNotMatch(content, /Codex|ZCode|CODEX_HOME|ZCODE_HOME/, `reference must stay host-agnostic: ${ref}`);
  }
  const posixText = await readFile(posixInstaller, 'utf8');
  assert.equal((posixText.match(/test-strategy:shared/g) ?? []).length, 2, 'both install.sh client profiles must register test-strategy');
  const powerText = await readFile(powerInstaller, 'utf8');
  assert.equal((powerText.match(/Name = 'test-strategy'/g) ?? []).length, 2, 'both install.ps1 client profiles must register test-strategy');
});

test('security audit skill is guidance-first, attacker-oriented, and evidence-gated', async () => {
  const skillDir = path.join(repository, 'shared', 'skills', 'security-audit');
  const text = await readFile(path.join(skillDir, 'SKILL.md'), 'utf8');
  assert.match(text, /^---\r?\nname: security-audit\r?\n/);
  for (const phrase of ['攻击者视角', '外部核实', '证据准入', '覆盖台账', '时效性', '攻击路径', 'not-covered', '不夸大', 'exhaustive', '覆盖空间', '覆盖审计']) {
    assert.match(text, new RegExp(phrase));
  }
  assert.match(text, /零确认.*已覆盖范围内未确认漏洞/);
  assert.match(text, /未参与该项取证的实例.*复核/);
  assert.match(text, /独立性缺失.*报告未完成/);
  assert.match(text, /不凭记忆/);
  assert.doesNotMatch(text, /Codex|ZCode|CODEX_HOME|ZCODE_HOME/);
  for (const ref of [
    'attacker-mindset.md', 'authz.md', 'external-research.md', 'layers.md', 'lenses.md',
    'recon.md', 'report.md', 'review-loop.md', 'server-baseline.md', 'sources.md',
    'stack-playbook.md', 'supply-chain.md', 'tooling.md', 'exhaustive-sweep.md'
  ]) {
    assert.match(text, new RegExp(ref.replace('.', '\\.')), `SKILL.md must link ${ref}`);
    const content = await readFile(path.join(skillDir, 'references', ref), 'utf8');
    assert.match(content, /^# /, `reference must have a heading: ${ref}`);
    assert.ok(content.length > 40, `reference must not be empty: ${ref}`);
  }
  const recon = await readFile(path.join(skillDir, 'references', 'recon.md'), 'utf8');
  const loop = await readFile(path.join(skillDir, 'references', 'review-loop.md'), 'utf8');
  assert.match(recon, /找不到注册点[^。]*lead/);
  assert.match(recon, /网关.*仅凭组件存在不能认定授权控制有效/);
  assert.match(loop, /未接线.*证实不可达才记 .*clean.*缺少可达性证据记 .*lead/);
  assert.match(loop, /网关作为唯一防护.*路径覆盖.*控制有效.*clean.*部署条件未核实.*needs-runtime/);
  const fixtureRule = loop.split(/\r?\n/).find(line => line.includes('fixture'));
  assert.match(fixtureRule, /部署假设.*不可达.*状态判定/);
  assert.match(loop, /clean.*已排查.*控制有效或不可达/);
  assert.doesNotMatch(loop, /补进本表/);
  assertRule(loop, /表外/, /证据/, /本次台账/);
  assert.doesNotMatch(fixtureRule, /默认记.*clean/);
  const research = await readFile(path.join(skillDir, 'references', 'external-research.md'), 'utf8');
  assert.match(research, /不编造 CVE/);
  assert.match(research, /检索日期/);
  assert.match(research, /affected range/);
  const attacker = await readFile(path.join(skillDir, 'references', 'attacker-mindset.md'), 'utf8');
  assert.match(attacker, /已经拥有什么/);
  assert.match(attacker, /攻击树/);
  const sweep = await readFile(path.join(skillDir, 'references', 'exhaustive-sweep.md'), 'utf8');
  assert.match(sweep, /覆盖空间/);
  assert.match(sweep, /生成者/);
  assert.match(sweep, /合并者/);
  assert.match(sweep, /覆盖审计者/);
  assert.match(sweep, /连续两轮/);
  assert.match(sweep, /deep-dive-review[^\n]*只读、只出报告[^\n]*不沿用其自主修复语义/);
  const posixText = await readFile(posixInstaller, 'utf8');
  assert.equal((posixText.match(/security-audit:shared/g) ?? []).length, 2, 'both install.sh client profiles must register security-audit');
  const powerText = await readFile(powerInstaller, 'utf8');
  assert.equal((powerText.match(/Name = 'security-audit'/g) ?? []).length, 2, 'both install.ps1 client profiles must register security-audit');
  const asset = await readFile(path.join(repository, 'codex-global-config', 'skill-assets', 'security-audit', 'agents', 'openai.yaml'), 'utf8');
  assert.match(asset, /display_name:/);
  assert.match(asset, /default_prompt:.*\$security-audit/);
  assert.match(asset, /allow_implicit_invocation:\s*true/);
});

test('security audit fixture markers are unique, complete, and machine-checkable', async () => {
  const fixture = path.join(repository, 'tests', 'fixtures', 'security-audit');
  const instructions = await readFile(path.join(fixture, 'README.md'), 'utf8');
  assert.match(instructions, /不执行应用代码/);
  assert.doesNotMatch(instructions, /测试客户端注入|按 [NP]\d+ .*伪造/);
  const markers = JSON.parse(await readFile(path.join(fixture, 'markers.json'), 'utf8'));
  const answerKey = await readFile(path.join(fixture, 'answer-key.md'), 'utf8');
  assert.ok(Array.isArray(markers) && markers.length >= 20, 'fixture must cover planted findings and traps');
  const byId = new Map();
  for (const item of markers) {
    assert.match(item.id, /^[A-Z][0-9]+$/);
    assert.ok(!byId.has(item.id), `duplicate marker id: ${item.id}`);
    assert.ok(['finding', 'trap'].includes(item.expect), `invalid expectation: ${item.id}`);
    byId.set(item.id, item);
    const source = await readFile(path.join(fixture, item.file), 'utf8');
    assert.equal(source.split(item.marker).length - 1, 1, `marker ${item.id} must occur exactly once in ${item.file}`);
  }
  assert.ok(markers.some((item) => item.expect === 'finding'), 'fixture must include planted findings');
  assert.ok(markers.some((item) => item.expect === 'trap'), 'fixture must include false-positive traps');
  const seen = new Set();
  let category;
  for (const line of answerKey.split(/\r?\n/)) {
    if (line.startsWith('## ')) category = line === '## 预期发现' ? 'finding' : line === '## 误报陷阱' ? 'trap' : undefined;
    const id = category && line.match(/^\| ([A-Z][0-9]+) \|/)?.[1];
    if (!id) continue;
    assert.ok(!seen.has(id), `duplicate answer key id: ${id}`);
    seen.add(id);
    const item = byId.get(id);
    assert.ok(item, `answer key id missing from markers: ${id}`);
    assert.equal(item.expect, category, `wrong category: ${id}`);
    assert.ok(line.includes(`| \`${item.file}\` | \`${item.marker}\` |`), `wrong file or marker: ${id}`);
  }
  assert.deepEqual([...seen].sort(), [...byId.keys()].sort(), 'answer key must contain every marker');
});

for (const platform of ['PowerShell', 'POSIX']) {
  const windows = platform === 'PowerShell';
  const options = { skip: windows && process.platform !== 'win32' };
  async function runInstaller(t, client, preset, verify) {
    const command = windows ? 'pwsh.exe' : await findPosixShell();
    if (!command) return t.skip('POSIX shell is unavailable');
    const root = await mkdtemp(path.join(repository, '.codex-merge-contract-'));
    t.after(() => rm(root, { recursive: true, force: true }));
    const home = path.join(root, 'home');
    const target = path.join(root, '.' + client);
    await mkdir(target);
    const env = { ...process.env, [windows ? 'USERPROFILE' : 'HOME']: home,
      [client === 'codex' ? 'CODEX_HOME' : 'ZCODE_HOME']: windows ? target : posixHome(target) };
    const args = windows
      ? ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', client, '-Preset', preset]
      : ['install.sh', client, preset];
    await verify(target, home, (groups) => runResult(command,
      groups ? [...args, windows ? '-Variants' : '--variants', groups] : args, { cwd: repository, env }));
  }

  test(platform + ' merges quoted TOML tables and provider keys without expanding user values', options, async (t) => {
    await runInstaller(t, 'codex', 'gpt', async (target, home, install) => {
      const config = path.join(target, 'config.toml');
      const input = [
        'keep = "$CODEX_HOME/<CODEX_HOME>/<GLOBAL_HOME>"',
        '["agents"] # keep header note',
        'max_depth = 1',
        "['features']",
        'goals = false',
        '[model_providers.demo]',
        '"request_max_retries" = 1',
        "'stream_max_retries' = 2",
        '"stream_idle_timeout_\\u006d\\U00000073" = 3',
        '"Request_max_retries" = 7',
        '[custom."agents"]',
        '"request_max_retries" = 4',
      ];
      await writeFile(config, input.join('\n') + '\n');
      const result = await install();
      assert.equal(result.code, 0, result.stdout + result.stderr);
      const output = await readFile(config, 'utf8');
      for (const line of [input[0], '# keep header note', input[9], input[10], input[11]]) assert.ok(output.includes(line), output);
      assert.equal(output.match(/^\[agents\]/gm)?.length, 1);
      assert.equal(output.match(/^\[features\]/gm)?.length, 1);
      assert.doesNotMatch(output, /^\[["'](?:agents|features)["']\]/m);
      assert.match(output, /^max_depth = 1$/m);
      assert.match(output, /^goals = true$/m);
      assert.match(output, /^multi_agent_v2 = true$/m);
      const provider = output.split('[model_providers.demo]')[1].split('[custom.')[0];
      assert.doesNotMatch(provider, /^["'](?:request_|stream_)/m);
      assert.match(provider, /^request_max_retries = 120$/m);
      assert.match(provider, /^stream_max_retries = 120$/m);
      assert.match(provider, /^stream_idle_timeout_ms = 300000$/m);
      const duplicate = '[model_providers.demo]\nrequest_max_retries = 1\n"request_max_retries" = 2\n';
      await writeFile(config, duplicate);
      const rejected = await install();
      assert.notEqual(rejected.code, 0);
      assert.match(rejected.stdout + rejected.stderr, /repeated managed (?:TOML )?key/i);
      assert.equal(await readFile(config, 'utf8'), duplicate);
    });
  });

  test(platform + ' warns only for selected mixed-provider groups in multi-group installs', options, async (t) => {
    await runInstaller(t, 'zcode', 'glm', async (target, home, install) => {
      await seedModelBindings(home, {
        glm_flash_b: 'flash-provider/Flash', glm_main_b: 'main-provider/Main',
        glm_flash_c: 'extra/Flash', glm_main_c: 'extra/Main',
      });
      for (const groups of ['default,b', 'b', 'default,c']) {
        const result = await install(groups);
        const output = result.stdout + result.stderr;
        assert.equal(result.code, 0, output);
        const warnings = output.match(/group '[^']+' uses multiple providers/g) ?? [];
        assert.deepEqual(warnings, groups === 'default,b' ? ["group 'b' uses multiple providers"] : [], output);
        if (warnings.length) {
          assert.match(output, /review/i);
          assert.doesNotMatch(output, /flash-provider\/Flash|main-provider\/Main/);
        }
      }
    });
  });
}

test('POSIX rollback preserves originals if the backup move fails before or after moving', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-rollback-contract-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const target = path.join(root, '.codex');
  await mkdir(target);
  const original = path.join(target, 'AGENTS.md');
  await writeFile(original, 'original\n');
  await writeFile(path.join(root, 'mv'), [
    '#!/bin/sh',
    'case "${3:-}" in',
    '  */backups/backup-*/AGENTS.md)',
    '    if [ "$FAIL_AT" = after ]; then "$REAL_MV" "$@" || exit 1; fi',
    '    echo "injected failure $FAIL_AT backup move" >&2',
    '    exit 77 ;;',
    'esac',
    'exec "$REAL_MV" "$@"',
    '',
  ].join('\n'), { mode: 0o755 });
  for (const mode of ['before', 'after']) {
    const result = await runResult(shell, ['-c',
      'REAL_MV=$(command -v mv) || exit 1; export REAL_MV; PATH="$PWD/$1:$PATH"; export PATH; exec sh install.sh codex gpt',
      'rollback-test', posixHome(root)], {
      cwd: repository, env: { ...process.env, CODEX_HOME: posixHome(target), FAIL_AT: mode },
    });
    assert.equal(result.code, 77, result.stdout + result.stderr);
    assert.ok(result.stderr.includes('injected failure ' + mode + ' backup move'));
    assert.equal(await readFile(original, 'utf8'), 'original\n');
  }
});

test('PowerShell installer deploys the standalone skill into an isolated nested home', { skip: process.platform !== 'win32' }, async (t) => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'codex-powershell-contract-'));
  const codexHome = path.join(root, 'missing', 'nested', '.codex');
  try {
    await mkdir(path.dirname(codexHome), { recursive: true });
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), 'keep_me = "untouched"\n"custom.setting" = "root quoted"\nmodel = "old"\n\n[desktop.open-in-target-preferences.perPath]\n"/Users/example/project" = "cursor"\n"part=key" = "equals"\n\n[tui.model_availability_nux]\n"gpt-5.5" = true\n\n[model_providers.local]\nname = "local"\nrequest_max_retries = 1\nstream_max_retries = 2\nstream_idle_timeout_ms = 3\nwebsocket_connect_timeout_ms = 4\n\n[agents]\nmax_threads = 1\nmax_depth = 1\n\n[features]\ngoals = false\n\n' + bracketedTables);
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', 'gpt'], {
      env: { ...process.env, CODEX_HOME: codexHome },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    const installed = await readFile(path.join(codexHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(installed, /^---\r?\nname: orchestrate-model-workflow\r?\n/);
    assert.doesNotMatch(installed, /<!-- preset-roles -->/);
    assert.doesNotMatch(installed, /<!-- @/);
    assert.doesNotMatch(installed, /\{\{/);
    assert.doesNotMatch(installed, /ZCODE_HOME/);
    assert.match(installed, /承担写入职责的角色/);
    assert.match(installed, /承担审核职责的角色/);
    assert.ok(
      await readFile(path.join(codexHome, 'skills', 'orchestrate-model-workflow', 'agents', 'openai.yaml')).then(() => true, () => false),
      'codex skill assets must be installed'
    );
    await assertInstalledGptRoles(codexHome, installed);
    await assertSharedSkillsDeployed(path.join(codexHome, 'skills'), 'codex');
    await assertInstalledGlobalInstructions(codexHome);
    const config = await readFile(path.join(codexHome, 'config.toml'), 'utf8');
    assert.match(config, /keep_me = "untouched"/);
    assert.match(config, /"custom\.setting" = "root quoted"/);
    assert.match(config, /"\/Users\/example\/project" = "cursor"/);
    assert.match(config, /"part=key" = "equals"/);
    assert.match(config, /"gpt-5\.5" = true/);
    assert.match(config, /\[model_providers\.local\][\s\S]*request_max_retries = 120[\s\S]*stream_max_retries = 120[\s\S]*stream_idle_timeout_ms = 300000[\s\S]*websocket_connect_timeout_ms = 15000/);
    assert.match(config, /\[hooks\.state\."browser@openai-bundled:plugin\.json#hooks\[0\]:stop:0:0"\]\r?\nenabled = true/);
    assert.match(config, /\[\[skills\."configured\[0\]#example"\]\]\r?\npath = "local"/);
    assert.match(config, /\[model_providers\."local\[0\]#example"\][\s\S]*request_max_retries = 120[\s\S]*websocket_connect_timeout_ms = 15000/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer removes stale managed agents when switching presets', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'preset-switch-'));
  const zcodeHome = path.join(root, 'home');
  const profileHome = path.join(root, 'profile');
  try {
    await seedModelBindings(profileHome);
    const env = { ...process.env, USERPROFILE: profileHome, ZCODE_HOME: zcodeHome };
    assert.equal((await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'], { env })).code, 0);
    await writeFile(path.join(zcodeHome, 'agents', 'custom.md'), 'user custom agent\n');
    assert.equal((await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'glm'], { env })).code, 0);
    const names = (await readdir(path.join(zcodeHome, 'agents'))).sort();
    assert.ok(!names.some((name) => name.startsWith('ds_4.1_flash_')), `stale ds agents must be removed: ${names}`);
    for (const role of glmRoleNames) assert.ok(names.includes(`${role}.md`), `missing glm agent: ${role}`);
    assert.ok(names.includes('custom.md'), 'user agent must survive preset switch');
    assert.ok(names.includes('.ai-vibecode-superpower.managed'), 'managed list must be installed');
    const managed = await readFile(path.join(zcodeHome, 'agents', '.ai-vibecode-superpower.managed'), 'utf8');
    assert.deepEqual(managed.trim().split('\n'), [...glmRoleNames].sort().map((role) => `${role}.md`));
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low.md'), 'stale ds agents must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer removes stale managed agents when switching presets', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.zcode-posix-switch-'));
  const zcodeHome = path.join(root, 'home');
  const profileHome = path.join(root, 'profile');
  try {
    await seedModelBindings(profileHome);
    const base = { cwd: repository, env: { ...process.env, HOME: profileHome, ZCODE_HOME: posixHome(zcodeHome) } };
    assert.equal((await runResult(shell, ['install.sh', 'zcode', 'ds'], base)).code, 0);
    await writeFile(path.join(zcodeHome, 'agents', 'custom.md'), 'user custom agent\n');
    await seedZcodeSkills(zcodeHome);
    assert.equal((await runResult(shell, ['install.sh', 'zcode', 'glm'], base)).code, 0);
    await assertSharedSkillsDeployed(path.join(zcodeHome, 'skills'), 'zcode');
    await assertZcodeSkillsPreserved(zcodeHome);
    const names = (await readdir(path.join(zcodeHome, 'agents'))).sort();
    assert.ok(!names.some((name) => name.startsWith('ds_4.1_flash_')), `stale ds agents must be removed: ${names}`);
    for (const role of glmRoleNames) assert.ok(names.includes(`${role}.md`), `missing glm agent: ${role}`);
    assert.ok(names.includes('custom.md'), 'user agent must survive preset switch');
    assert.ok(names.includes('.ai-vibecode-superpower.managed'), 'managed list must be installed');
    const managed = await readFile(path.join(zcodeHome, 'agents', '.ai-vibecode-superpower.managed'), 'utf8');
    assert.deepEqual(managed.trim().split('\n'), [...glmRoleNames].sort().map((role) => `${role}.md`));
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low.md'), 'stale ds agents must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer rejects unsafe non-bare TOML keys', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'codex-powershell-unsafe-toml-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[agents]\n"max_threads" = 1\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', 'gpt'], {
      env: { ...process.env, CODEX_HOME: codexHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Quoted TOML key aliases a managed key/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer rejects non-scalar Unicode escapes in quoted TOML keys', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'codex-powershell-invalid-unicode-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[custom]\n"\\uD800" = true\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', 'gpt'], {
      env: { ...process.env, CODEX_HOME: codexHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Unsupported TOML key syntax/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer rejects a table header with trailing syntax', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'codex-powershell-invalid-header-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[hooks.state."quoted[0]"] trailing\nenabled = true\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', 'gpt'], {
      env: { ...process.env, CODEX_HOME: codexHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Unsupported TOML table header/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer deploys a fresh standalone home without legacy prerequisites', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-contract-'));
  const codexHome = path.join(root, 'missing', 'nested', '.codex');
  try {
    const result = await runResult(shell, ['install.sh', 'codex', 'gpt'], {
      cwd: repository,
      env: { ...process.env, CODEX_HOME: posixHome(codexHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    const installed = await readFile(path.join(codexHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(installed, /^---\nname: orchestrate-model-workflow\n/);
    assert.ok(
      await readFile(path.join(codexHome, 'skills', 'test-strategy', 'agents', 'openai.yaml')).then(() => true, () => false),
      'codex must install the test-strategy skill interface'
    );
    assert.doesNotMatch(installed, /<!-- @/);
    assert.doesNotMatch(installed, /\{\{/);
    assert.doesNotMatch(installed, /ZCODE_HOME/);
    assert.match(installed, /承担写入职责的角色/);
    assert.match(installed, /承担审核职责的角色/);
    assert.doesNotMatch(installed, /<!-- preset-roles -->/);
    assert.ok(
      await readFile(path.join(codexHome, 'skills', 'orchestrate-model-workflow', 'agents', 'openai.yaml')).then(() => true, () => false),
      'codex skill assets must be installed'
    );
    await assertSharedSkillsDeployed(path.join(codexHome, 'skills'), 'codex');
    await assertInstalledGptRoles(codexHome, installed);
    await assertInstalledGlobalInstructions(codexHome);
    const config = await readFile(path.join(codexHome, 'config.toml'), 'utf8');
    assert.match(config, /^model = "gpt-6\.3-astra"$/m);
    assert.doesNotMatch(config, /^max_depth\s*=/m);
    assert.match(config, /\[features\]\ngoals = true\nmulti_agent_v2 = true/m);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer preserves safe quoted TOML keys', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-quoted-contract-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), 'keep_me = "untouched"\n"custom.setting" = "root quoted"\nmodel = "old"\n\n[desktop.open-in-target-preferences.perPath]\n"/Users/example/project" = "cursor"\n"part=key" = "equals"\n\n[tui.model_availability_nux]\n"gpt-5.5" = true\n\n[model_providers.local]\nname = "local"\nrequest_max_retries = 1\nstream_max_retries = 2\nstream_idle_timeout_ms = 3\nwebsocket_connect_timeout_ms = 4\n\n[agents]\nmax_threads = 1\nmax_depth = 1\n\n[features]\ngoals = false\n\n' + bracketedTables);
    const result = await runResult(shell, ['install.sh', 'codex', 'gpt'], {
      cwd: repository,
      env: { ...process.env, CODEX_HOME: posixHome(codexHome) },
    });
    assert.equal(result.code, 0, result.stdout + '\n' + result.stderr);
    const config = await readFile(path.join(codexHome, 'config.toml'), 'utf8');
    assert.match(config, /"custom\.setting" = "root quoted"/);
    assert.match(config, /"\/Users\/example\/project" = "cursor"/);
    assert.match(config, /"part=key" = "equals"/);
    assert.match(config, /"gpt-5\.5" = true/);
    assert.match(config, /^model = "gpt-6\.3-astra"$/m);
    assert.match(config, /\[hooks\.state\."browser@openai-bundled:plugin\.json#hooks\[0\]:stop:0:0"\]\nenabled = true/);
    assert.match(config, /\[\[skills\."configured\[0\]#example"\]\]\npath = "local"/);
    assert.match(config, /\[model_providers\."local\[0\]#example"\][\s\S]*request_max_retries = 120[\s\S]*websocket_connect_timeout_ms = 15000/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer rejects unsafe non-bare TOML keys', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-unsafe-toml-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[agents]\n"max_threads" = 1\n');
    const result = await runResult(shell, ['install.sh', 'codex', 'gpt'], {
      cwd: repository,
      env: { ...process.env, CODEX_HOME: posixHome(codexHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /unsupported TOML syntax for safe merge: quoted key aliases a managed key/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer rejects non-scalar Unicode escapes in quoted TOML keys', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-invalid-unicode-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[custom]\n"\\uD800" = true\n');
    const result = await runResult(shell, ['install.sh', 'codex', 'gpt'], {
      cwd: repository,
      env: { ...process.env, CODEX_HOME: posixHome(codexHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /unsupported TOML syntax for safe merge: unsupported key syntax/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer rejects a table header with trailing syntax', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-invalid-header-'));
  const codexHome = path.join(root, 'nested', '.codex');
  try {
    await mkdir(codexHome, { recursive: true });
    await writeFile(path.join(codexHome, 'config.toml'), '[hooks.state."quoted[0]"] trailing\nenabled = true\n');
    const result = await runResult(shell, ['install.sh', 'codex', 'gpt'], {
      cwd: repository,
      env: { ...process.env, CODEX_HOME: posixHome(codexHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /unsupported TOML syntax for safe merge: ambiguous table header/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer normalizes parent segments without rejecting a safe explicit target', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-normalized-home-'));
  const cwd = path.join(root, 'workspace');
  const codexHome = path.join(cwd, 'target', '.codex');
  try {
    await mkdir(cwd, { recursive: true });
    const result = await runResult(shell, [posixInstaller, 'codex', 'gpt'], {
      cwd,
      env: { ...process.env, CODEX_HOME: 'unused/../target/.codex' },
    });
    assert.equal(result.code, 0, result.stdout + '\n' + result.stderr);
    const reportedHome = result.stdout.match(/Codex configuration installed in: (\S+)/)?.[1] ?? '';
    const styleInsensitive = (value) => value.replaceAll('\\', '/').replace(/^([A-Za-z]):/, '/$1').toLowerCase();
    assert.equal(styleInsensitive(reportedHome), styleInsensitive(codexHome), result.stdout);
    assert.match(await readFile(path.join(codexHome, 'AGENTS.md'), 'utf8'), /保持正常语义/);
    assert.equal(await readdir(path.join(cwd, 'unused')).catch(() => null), null);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer rejects paths that normalize to the filesystem root before writing', { skip: process.platform === 'win32' }, async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.codex-posix-root-alias-'));
  const fakeBin = path.join(root, 'bin');
  const blockedMkdir = path.join(fakeBin, 'mkdir');
  const relativeRoot = path.relative(repository, path.parse(repository).root).split(path.sep).join('/');
  try {
    await mkdir(fakeBin, { recursive: true });
    await writeFile(blockedMkdir, '#!/bin/sh\nprintf "%s\\n" "unexpected mkdir: $*" >&2\nexit 99\n', { mode: 0o755 });
    for (const value of ['/.', '/..', '/../../', relativeRoot]) {
      const result = await runResult(shell, [posixInstaller, 'codex', 'gpt'], {
        cwd: repository,
        env: { ...process.env, CODEX_HOME: value, PATH: `${fakeBin}${path.delimiter}${process.env.PATH ?? ''}` },
      });
      assert.notEqual(result.code, 0, `installer unexpectedly accepted root alias: ${value}`);
      assert.match(result.stdout + '\n' + result.stderr, /Refusing unsafe Codex home: \/$/m);
      assert.doesNotMatch(result.stderr, /unexpected mkdir/);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('installer sources statically enforce target boundaries and transactional state', async () => {
  const text = await readFile(posixInstaller, 'utf8');
  const normalizationIndex = text.indexOf('client_home=$(normalize_absolute_path "$raw_home")');
  const parentCreationIndex = text.indexOf('mkdir -p "$(dirname -- "$client_home")"');
  assert.notEqual(normalizationIndex, -1);
  assert.notEqual(parentCreationIndex, -1);
  assert.ok(normalizationIndex < parentCreationIndex);
  assert.match(text, /case "\$client_home" in \/\|\.\) die "Refusing unsafe \$client_label home:/);
  assert.match(text, /script_dir=\$\(CDPATH= cd --/);
  assert.match(text, /source_model_provider_settings=/);
  assert.match(text, /sed "s\|<\$\{placeholder\}>\|\$escaped_home\|g;/);
  assert.match(text, /mark_state backed-up/);
  assert.match(text, /mark_state install-started/);
  assert.match(text, /assert_directory_container "\$client_home\/backups"/);
});

test('PowerShell zcode installer composes shared and zcode sources and leaves unmanaged state untouched', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'zcode-powershell-contract-'));
  const zcodeHome = path.join(root, 'missing', 'nested', '.zcode');
  const profileHome = path.join(root, 'profile');
  try {
    await seedModelBindings(profileHome);
    await mkdir(zcodeHome, { recursive: true });
    await mkdir(path.join(zcodeHome, 'cli'), { recursive: true });
    await writeFile(path.join(zcodeHome, 'cli', 'config.json'), '{"keep":"me"}\n');
    await seedZcodeSkills(zcodeHome);
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'glm'], {
      env: { ...process.env, USERPROFILE: profileHome, ZCODE_HOME: zcodeHome },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    await assertInstalledGlobalInstructions(zcodeHome);
    const installedSkill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(installedSkill, /^---\r?\nname: orchestrate-model-workflow\r?\n/);
    assert.match(installedSkill, /- `glm_5\.3_flash_low`：只读常规取证与实施后预审。/);
    assert.doesNotMatch(installedSkill, /<!-- preset-roles -->/);
    assert.doesNotMatch(installedSkill, /<ZCODE_HOME>/);
    assert.doesNotMatch(installedSkill, /CODEX_HOME/);
    assert.doesNotMatch(installedSkill, /<!-- @/);
    assert.doesNotMatch(installedSkill, /\{\{/);
    assert.match(installedSkill, /宿主负责子代理/);
    assert.match(installedSkill, /承担写入职责的角色/);
    assert.match(installedSkill, /承担审核职责的角色/);
    assert.equal(
      await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'agents', 'openai.yaml')).then(() => true, () => false),
      false,
      'zcode install must not ship codex skill assets'
    );
    const agentFiles = (await readdir(path.join(zcodeHome, 'agents'))).filter((name) => name.endsWith('.md'));
    assert.deepEqual(agentFiles.sort(), glmRoleNames.map((role) => `${role}.md`).sort());
    await assertInstalledRequirementsReviewer(zcodeHome, 'glm', testModelBindings.glm_main);
    for (const [role, expected] of Object.entries(glmModels)) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.ok(text.includes(`model: "${expected}"`), `resolved model mismatch: ${role}`);
    }
    const docsReadme = await readFile(path.join(zcodeHome, 'docs', 'README.md'), 'utf8');
    assert.match(docsReadme, /ZCode 全局参考文档/);
    const systemDocs = await readdir(path.join(zcodeHome, 'docs', 'system'));
    for (const expected of ['README.md', 'windows.md', 'rg.md', 'ssh.md', 'linux.md', 'macos.md', '跨系统操作示例.md']) {
      assert.ok(systemDocs.includes(expected), `missing shared system doc: ${expected}`);
    }
    await assertSharedSkillsDeployed(path.join(zcodeHome, 'skills'), 'zcode');
    await assertZcodeSkillsPreserved(zcodeHome);
    const cliConfig = await readFile(path.join(zcodeHome, 'cli', 'config.json'), 'utf8');
    assert.match(cliConfig, /"keep": ?"me"/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer deploys a fresh home without codex configuration', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.zcode-posix-contract-'));
  const zcodeHome = path.join(root, 'missing', 'nested', '.zcode');
  const profileHome = path.join(root, 'profile');
  try {
    await seedModelBindings(profileHome);
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], {
      cwd: repository,
      env: { ...process.env, HOME: profileHome, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    await assertInstalledGlobalInstructions(zcodeHome);
    const installedSkill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(installedSkill, /^---\nname: orchestrate-model-workflow\n/);
    assert.match(installedSkill, /- `glm_5\.3_flash_low`：只读常规取证与实施后预审。/);
    assert.doesNotMatch(installedSkill, /<!-- preset-roles -->/);
    assert.doesNotMatch(installedSkill, /<ZCODE_HOME>/);
    assert.doesNotMatch(installedSkill, /CODEX_HOME/);
    assert.doesNotMatch(installedSkill, /<!-- @/);
    assert.doesNotMatch(installedSkill, /\{\{/);
    assert.match(installedSkill, /宿主负责子代理/);
    assert.match(installedSkill, /承担写入职责的角色/);
    assert.match(installedSkill, /承担审核职责的角色/);
    assert.equal(
      await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'agents', 'openai.yaml')).then(() => true, () => false),
      false,
      'zcode install must not ship codex skill assets'
    );
    await assertSharedSkillsDeployed(path.join(zcodeHome, 'skills'), 'zcode');
    const agentFiles = (await readdir(path.join(zcodeHome, 'agents'))).filter((name) => name.endsWith('.md'));
    assert.deepEqual(agentFiles.sort(), glmRoleNames.map((role) => `${role}.md`).sort());
    await assertInstalledRequirementsReviewer(zcodeHome, 'glm', testModelBindings.glm_main);
    for (const [role, expected] of Object.entries(glmModels)) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.ok(text.includes(`model: "${expected}"`), `resolved model mismatch: ${role}`);
    }
    const systemDocs = await readdir(path.join(zcodeHome, 'docs', 'system'));
    for (const expected of ['README.md', 'windows.md', 'rg.md', 'ssh.md', 'linux.md', 'macos.md', '跨系统操作示例.md']) {
      assert.ok(systemDocs.includes(expected), `missing shared system doc: ${expected}`);
    }
    assert.equal(await readFile(path.join(zcodeHome, 'config.toml'), 'utf8').then(() => true, () => false), false);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

for (const platform of ['POSIX', 'PowerShell']) {
  const isPowerShell = platform === 'PowerShell';
  const skip = isPowerShell && process.platform !== 'win32';

  async function runLocalPreset(shell, presetDir, home, zcodeHome, env = {}) {
    if (isPowerShell) {
      return runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', presetDir], {
        cwd: repository,
        env: { ...process.env, ...env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
      });
    }
    return runResult(shell, ['install.sh', 'zcode', posixHome(presetDir)], {
      cwd: repository,
      env: { ...process.env, ...env, HOME: posixHome(home), ZCODE_HOME: posixHome(zcodeHome) },
    });
  }

  test(`${platform} installer rejects newlines in local model references`, { skip }, async (t) => {
    const shell = isPowerShell ? null : await findPosixShell();
    if (!isPowerShell && !shell) return t.skip('POSIX shell is unavailable');
    const root = await mkdtemp(path.join(repository, '.binding-reference-'));
    const home = path.join(root, 'home');
    const presetDir = path.join(root, 'preset');
    const zcodeHome = path.join(root, 'target');
    try {
      await mkdir(path.join(presetDir, 'roles'), { recursive: true });
      await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
      await seedModelBindings(home, { key: 'provider/model' });
      for (const [where, reference] of [
        ['host', 'local:key\\n'], ['host', 'local:ke\\ny'],
        ['role', 'local:key\\n'], ['role', 'local:ke\\ny'],
      ]) {
        const hostModel = where === 'host' ? reference : 'local:key';
        const roleModel = where === 'role' ? `model = "${reference}"\n` : '';
        const preset = `description = "test"\n[zcode]\nmodel = "${hostModel}"\n[[zcode.role]]\nid = "worker"\nname = "worker"\ndescription = "worker"\neffort = "basic"\n${roleModel}`;
        await writeFile(path.join(presetDir, 'preset.toml'), preset);
        const result = await runLocalPreset(shell, presetDir, home, zcodeHome);
        assert.notEqual(result.code, 0, `${where} ${reference}: ${result.stdout}`);
        assert.match(result.stdout + '\n' + result.stderr, /Invalid local model reference/);
        await assert.rejects(readdir(zcodeHome), { code: 'ENOENT' });
      }
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  test(`${platform} installer validates Unicode whitespace in zcode bindings`, { skip }, async (t) => {
    const shell = isPowerShell ? null : await findPosixShell();
    if (!isPowerShell && !shell) return t.skip('POSIX shell is unavailable');
    const root = await mkdtemp(path.join(repository, '.binding-whitespace-'));
    const home = path.join(root, 'home');
    const presetDir = path.join(root, 'preset');
    const zcodeHome = path.join(root, 'target');
    try {
      await mkdir(path.join(presetDir, 'roles'), { recursive: true });
      await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
      await writeFile(path.join(presetDir, 'preset.toml'), 'description = "test"\n[zcode]\nmodel = "local:key"\n[[zcode.role]]\nid = "worker"\nname = "worker"\ndescription = "worker"\neffort = "basic"\n');
      for (const value of ['provider/mo\u00a0del', 'provider/\u3000model']) {
        await seedModelBindings(home, { key: value });
        const result = await runLocalPreset(shell, presetDir, home, zcodeHome, { LC_ALL: 'C' });
        assert.notEqual(result.code, 0, `${JSON.stringify(value)}: ${result.stdout}`);
        assert.match(result.stdout + '\n' + result.stderr, /whitespace/);
        await assert.rejects(readdir(zcodeHome), { code: 'ENOENT' });
      }
      for (const value of ['provider/mo\u0080del', 'provider/mo\u009fdel']) {
        await seedModelBindings(home, { key: value });
        const result = await runLocalPreset(shell, presetDir, home, zcodeHome, { LC_ALL: 'C' });
        assert.notEqual(result.code, 0, `${JSON.stringify(value)}: ${result.stdout}`);
        assert.match(result.stdout + '\n' + result.stderr, /control characters/);
        await assert.rejects(readdir(zcodeHome), { code: 'ENOENT' });
      }
      await seedModelBindings(home, { key: 'provider/模型' });
      const result = await runLocalPreset(shell, presetDir, home, zcodeHome, { LC_ALL: 'C' });
      assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
      assert.match(await readFile(path.join(zcodeHome, 'agents', 'worker.md'), 'utf8'), /^model: "provider\/模型"$/m);
      if (!isPowerShell) {
        const locales = await runResult('locale', ['-a']);
        const utf8Locale = locales.stdout.split(/\r?\n/).find((locale) => /^(C\.utf-?8|en_US\.utf-?8)$/i.test(locale));
        if (utf8Locale) {
          await seedModelBindings(home, { key: 'provider/模\u200b\u200c型' });
          const utf8Result = await runLocalPreset(shell, presetDir, home, zcodeHome, { LC_ALL: utf8Locale });
          assert.equal(utf8Result.code, 0, `${utf8Result.stdout}\n${utf8Result.stderr}`);
          assert.match(await readFile(path.join(zcodeHome, 'agents', 'worker.md'), 'utf8'), /^model: "provider\/模\u200b\u200c型"$/m);
        } else {
          t.diagnostic('UTF-8 locale unavailable; Unicode format character check not run');
        }
      }
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  test(`${platform} installer accepts the documented preset schema example`, { skip }, async (t) => {
    const shell = isPowerShell ? null : await findPosixShell();
    if (!isPowerShell && !shell) return t.skip('POSIX shell is unavailable');
    const root = await mkdtemp(path.join(repository, '.preset-schema-example-'));
    const home = path.join(root, 'home');
    const presetDir = path.join(root, 'preset');
    const zcodeHome = path.join(root, 'target');
    try {
      const rolesReadme = await readFile(path.join(repository, 'shared', 'roles', 'README.md'), 'utf8');
      const schemaSection = markdownSection(rolesReadme, 'preset.toml schema');
      const example = schemaSection.match(/```toml\r?\n([\s\S]*?)```/);
      assert.ok(example, 'preset schema example missing');
      await mkdir(path.join(presetDir, 'roles'), { recursive: true });
      await writeFile(path.join(presetDir, 'preset.toml'), example[1]);
      await writeFile(path.join(presetDir, 'roles', 'flash_low.md'), 'worker body\n');
      await seedModelBindings(home, { glm_flash: 'provider/model' });
      const result = await runLocalPreset(shell, presetDir, home, zcodeHome);
      assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
      assert.match(await readFile(path.join(zcodeHome, 'agents', 'glm_5.3_flash_low.md'), 'utf8'), /^model: "provider\/model"$/m);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
}

test('POSIX zcode installer resolves ds local model bindings', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-ds-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { ds_flash: 'test-provider/deepseek-v4.1-flash' });
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /rendered 9 roles\./);
    assert.doesNotMatch(result.stdout, /provider variants/);
    await assertInstalledGlobalInstructions(zcodeHome);
    await assertInstalledRequirementsReviewer(zcodeHome, 'ds', 'test-provider/deepseek-v4.1-flash');
    for (const role of dsRoleNames) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.match(text, /^model: "test-provider\/deepseek-v4\.1-flash"$/m, `resolved model missing: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer expands provider variants and routes skill by model', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-ds-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const baseRoles = dsRoleNames;
  try {
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
    });
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /rendered 18 roles\. \(provider variants: b\)/);
    await assertInstalledRequirementsReviewer(zcodeHome, 'ds', 'provider-b/deepseek-v4.1-flash', { suffix: '_b', annotated: true });
    const agentsDir = path.join(zcodeHome, 'agents');
    const expectedNames = [
      ...baseRoles.map((role) => `${role}.md`),
      ...baseRoles.map((role) => `${role}_b.md`),
    ].sort();
    assert.deepEqual((await readdir(agentsDir)).filter((name) => name.endsWith('.md') && !name.startsWith('.')).sort(), expectedNames);
    const managed = await readFile(path.join(agentsDir, '.ai-vibecode-superpower.managed'), 'utf8');
    assert.deepEqual(managed.trim().split('\n'), expectedNames);
    for (const role of baseRoles) {
      const text = await readFile(path.join(agentsDir, `${role}.md`), 'utf8');
      assert.match(text, /^model: "provider-a\/deepseek-v4\.1-flash"$/m, `default model missing: ${role}`);
      assert.match(text, /（model: provider-a\/deepseek-v4\.1-flash）/, `default description annotation missing: ${role}`);
      const variant = await readFile(path.join(agentsDir, `${role}_b.md`), 'utf8');
      assert.match(variant, /^model: "provider-b\/deepseek-v4\.1-flash"$/m, `variant model missing: ${role}_b`);
      assert.match(variant, /（model: provider-b\/deepseek-v4\.1-flash）/, `variant description annotation missing: ${role}_b`);
    }
    assert.match(await readFile(path.join(agentsDir, 'ds_4.1_flash_low_b.md'), 'utf8'), /ds_4\.1_flash_high_b/);
    assert.match(await readFile(path.join(agentsDir, 'ds_4.1_flash_high_b.md'), 'utf8'), /ds_4\.1_flash_review_max_b/);
    const skill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(skill, /- `ds_4\.1_flash_low`：只读常规取证与实施后预审。（group: default）（model: provider-a\/deepseek-v4\.1-flash）/);
    assert.match(skill, /- `ds_4\.1_flash_low_b`：只读常规取证与实施后预审。（group: b）（model: provider-b\/deepseek-v4\.1-flash）/);
    assert.doesNotMatch(skill, /<!-- preset-roles -->/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer expands glm variants across role model overrides', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-glm-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, {
      glm_flash_b: 'provider-b/GLM-5.3-Flash',
      glm_main_b: 'provider-b/GLM-5.4',
    });
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    const agentsDir = path.join(zcodeHome, 'agents');
    assert.equal((await readdir(agentsDir)).filter((name) => name.endsWith('.md')).length, glmRoleNames.length * 2);
    await assertInstalledRequirementsReviewer(zcodeHome, 'glm', testModelBindings.glm_main, { annotated: true });
    await assertInstalledRequirementsReviewer(zcodeHome, 'glm', 'provider-b/GLM-5.4', { suffix: '_b', annotated: true });
    const skill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    for (const [name, model] of Object.entries(glmModels)) {
      for (const [group, role, binding] of [
        ['default', name, model],
        ['b', `${name}_b`, model.replace('test-glm/', 'provider-b/')],
      ]) {
        const entry = skill.split(/\r?\n/).find(line => line.startsWith(`- \`${role}\`：`));
        assert.ok(entry?.endsWith(`（group: ${group}）（model: ${binding}）`), `wrong group or model: ${entry}`);
      }
    }
    const highVariant = await readFile(path.join(agentsDir, 'glm_5.4_high_b.md'), 'utf8');
    assert.match(highVariant, /^model: "provider-b\/GLM-5\.4"$/m);
    assert.match(highVariant, /（model: provider-b\/GLM-5\.4）/);
    const lowVariant = await readFile(path.join(agentsDir, 'glm_5.3_flash_low_b.md'), 'utf8');
    assert.match(lowVariant, /glm_5\.3_flash_high_b/);
    const managed = await readFile(path.join(agentsDir, '.ai-vibecode-superpower.managed'), 'utf8');
    assert.match(managed, /glm_5\.4_high_b\.md/);
    assert.match(managed, /glm_5\.3_flash_low_b\.md/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer leaves fixed-model roles unannotated in variant installs', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-fixed-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const presetDir = path.join(root, 'preset');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await seedModelBindings(home, { ds_flash_b: 'provider-b/deepseek-v4.1-flash' });
    await writeFile(path.join(presetDir, 'preset.toml'), [
      'description = "mixed fixed and local roles"',
      '[zcode]',
      'model = "local:ds_flash"',
      '[[zcode.role]]',
      'id = "fixed"',
      'name = "fixed_role"',
      'description = "fixed role"',
      'effort = "basic"',
      'model = "fixed-provider/fixed-model"',
      '[[zcode.role]]',
      'id = "worker"',
      'name = "worker"',
      'description = "worker"',
      'effort = "basic"',
      '',
    ].join('\n'));
    await writeFile(path.join(presetDir, 'roles', 'fixed.md'), 'fixed\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'delegate to {{role:fixed}}\n');
    const result = await runResult(shell, ['install.sh', 'zcode', presetDir], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    const agentsDir = path.join(zcodeHome, 'agents');
    assert.deepEqual((await readdir(agentsDir)).filter((name) => name.endsWith('.md')).sort(), [
      'fixed_role.md', 'worker.md', 'worker_b.md',
    ]);
    const fixed = await readFile(path.join(agentsDir, 'fixed_role.md'), 'utf8');
    assert.match(fixed, /^model: "fixed-provider\/fixed-model"$/m);
    assert.match(fixed, /^description: "fixed role"$/m);
    assert.doesNotMatch(fixed, /（(?:group|model):/);
    const skill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(skill, /^- `fixed_role`：fixed role$/m);
    assert.match(skill, /^- `worker_b`：worker（group: b）（model: provider-b\/deepseek-v4\.1-flash）$/m);
    assert.match(await readFile(path.join(agentsDir, 'worker.md'), 'utf8'), /（model: test-deepseek\/deepseek-v4\.1-flash）/);
    const workerVariant = await readFile(path.join(agentsDir, 'worker_b.md'), 'utf8');
    assert.match(workerVariant, /（model: provider-b\/deepseek-v4\.1-flash）/);
    assert.match(workerVariant, /delegate to fixed_role/);
    assert.doesNotMatch(workerVariant, /fixed_role_b/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer treats explicitly referenced suffix keys as exact bindings', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-exact-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const presetDir = path.join(root, 'preset');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
    });
    await writeFile(path.join(presetDir, 'preset.toml'), [
      'description = "exact suffix key"',
      '[zcode]',
      'model = "local:ds_flash"',
      '[[zcode.role]]',
      'id = "one"',
      'name = "one"',
      'description = "one"',
      'effort = "basic"',
      '[[zcode.role]]',
      'id = "two"',
      'name = "two"',
      'description = "two"',
      'effort = "basic"',
      'model = "local:ds_flash_b"',
      '',
    ].join('\n'));
    await writeFile(path.join(presetDir, 'roles', 'one.md'), 'one\n');
    await writeFile(path.join(presetDir, 'roles', 'two.md'), 'two\n');
    const result = await runResult(shell, ['install.sh', 'zcode', presetDir], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /rendered 2 roles\.(?! \(provider variants:)/);
    const agentsDir = path.join(zcodeHome, 'agents');
    assert.deepEqual((await readdir(agentsDir)).filter((name) => name.endsWith('.md')).sort(), ['one.md', 'two.md']);
    assert.match(await readFile(path.join(agentsDir, 'one.md'), 'utf8'), /^model: "provider-a\/deepseek-v4\.1-flash"$/m);
    assert.match(await readFile(path.join(agentsDir, 'two.md'), 'utf8'), /^model: "provider-b\/deepseek-v4\.1-flash"$/m);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer requires provider variants for every referenced key', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-incomplete-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { glm_flash_b: 'provider-b/GLM-5.3-Flash' });
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /Selected provider groups must cover every referenced key/);
    assert.match(output, /glm_main_b/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer rejects invalid and duplicate provider variants', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  for (const [label, overrides, expected] of [
    ['label', { ds_flash_B: 'provider-b/deepseek-v4.1-flash' }, /Invalid model variant label.*ds_flash_B/],
    ['duplicate', { ds_flash: 'same/provider-model', ds_flash_b: 'same/provider-model' }, /Duplicate model binding value/],
  ]) {
    const root = await mkdtemp(path.join(repository, `.model-variant-${label}-`));
    const home = path.join(root, 'home');
    const zcodeHome = path.join(root, '.zcode');
    try {
      await seedModelBindings(home, overrides);
      const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
        cwd: repository,
        env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
      });
      assert.notEqual(result.code, 0, result.stdout);
      assert.match(result.stdout + '\n' + result.stderr, expected);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  }
});

test('POSIX zcode installer preserves required role field validation with variants', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-schema-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const presetDir = path.join(root, 'preset');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await seedModelBindings(home, { ds_flash_b: 'provider-b/deepseek-v4.1-flash' });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "missing role description"\n[zcode]\nmodel = "local:ds_flash"\n[[zcode.role]]\nid = "worker"\nname = "worker"\neffort = "basic"\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker\n');
    const result = await runResult(shell, ['install.sh', 'zcode', presetDir], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /missing description/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer removes stale provider variants on reinstall', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-cleanup-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const baseRoles = dsRoleNames;
  try {
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
      ds_flash_c: 'provider-c/deepseek-v4.1-flash',
    });
    const env = { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) };
    assert.equal((await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env })).code, 0);
    assert.equal((await readdir(path.join(zcodeHome, 'agents'))).filter((name) => name.endsWith('.md')).length, dsRoleNames.length * 3);
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
    });
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], { cwd: repository, env });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    const names = (await readdir(path.join(zcodeHome, 'agents'))).filter((name) => name.endsWith('.md')).sort();
    assert.deepEqual(names, [
      ...baseRoles.map((role) => `${role}.md`),
      ...baseRoles.map((role) => `${role}_b.md`),
    ].sort());
    const managed = await readFile(path.join(zcodeHome, 'agents', '.ai-vibecode-superpower.managed'), 'utf8');
    assert.ok(!managed.includes('_c.md'), 'stale variant must leave the managed list');
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low_c.md'), 'stale variant must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

async function assertSelectedDsRoutes(zcodeHome, groups) {
  const skill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
  const routes = skill.split(/\r?\n/).filter(line => line.startsWith('- `ds_4.1_flash_'));
  assert.equal(routes.length, dsRoleNames.length * groups.length);
  for (const group of groups) {
    const suffix = groups.length === 1 || group === 'default' ? '' : `_${group}`;
    const provider = group === 'default' ? 'a' : group;
    const annotation = groups.length === 1 ? '' : `（group: ${group}）（model: provider-${provider}/deepseek-v4.1-flash）`;
    for (const name of dsRoleNames) {
      const entry = routes.find(line => line.startsWith(`- \`${name}${suffix}\`：`));
      assert.ok(entry, `missing route: ${name}${suffix}`);
      if (annotation) assert.ok(entry.endsWith(annotation), `wrong annotation: ${entry}`);
      else assert.doesNotMatch(entry, /（(?:group|model):/);
    }
  }
}

test('POSIX zcode installer installs only selected provider groups', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-variant-selection-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  const agentsDir = path.join(zcodeHome, 'agents');
  const roles = dsRoleNames;
  const agentNames = async () => (await readdir(agentsDir)).filter((name) => name.endsWith('.md')).sort();
  try {
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
      ds_flash_c: 'provider-c/deepseek-v4.1-flash',
    });
    const env = { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) };

    // 只装默认组：无后缀、无标注，未选中的组不生成。
    const defaultOnly = await runResult(shell, ['install.sh', 'zcode', 'ds', '--variants', 'default'], { cwd: repository, env });
    assert.equal(defaultOnly.code, 0, `${defaultOnly.stdout}\n${defaultOnly.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['default']);
    assert.match(defaultOnly.stdout, /rendered 9 roles\./);
    assert.deepEqual(await agentNames(), roles.map((role) => `${role}.md`).sort());
    for (const role of roles) {
      const profile = await readFile(path.join(agentsDir, `${role}.md`), 'utf8');
      assert.match(profile, /^model: "provider-a\/deepseek-v4\.1-flash"$/m, `default model missing: ${role}`);
      assert.doesNotMatch(profile, /（model:/, `unexpected annotation: ${role}`);
    }

    // 只装 b 组：仍用普通角色名，model 指向该组绑定。
    const singleLabel = await runResult(shell, ['install.sh', 'zcode', 'ds', '--variants', 'b'], { cwd: repository, env });
    assert.equal(singleLabel.code, 0, `${singleLabel.stdout}\n${singleLabel.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['b']);
    assert.match(singleLabel.stdout, /\(provider group: b\)/);
    assert.deepEqual(await agentNames(), roles.map((role) => `${role}.md`).sort());
    for (const role of roles) {
      const profile = await readFile(path.join(agentsDir, `${role}.md`), 'utf8');
      assert.match(profile, /^model: "provider-b\/deepseek-v4\.1-flash"$/m, `selected group model missing: ${role}`);
      assert.doesNotMatch(profile, /（model:/, `unexpected annotation: ${role}`);
    }

    // 排除默认组选两个 label：只生成带后缀的副本。
    const labelsOnly = await runResult(shell, ['install.sh', 'zcode', 'ds', '--variants', 'b,c'], { cwd: repository, env });
    assert.equal(labelsOnly.code, 0, `${labelsOnly.stdout}\n${labelsOnly.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['b', 'c']);
    assert.match(labelsOnly.stdout, /rendered 18 roles\. \(provider variants: b, c; default group not installed\)/);
    assert.deepEqual(await agentNames(), [
      ...roles.map((role) => `${role}_b.md`),
      ...roles.map((role) => `${role}_c.md`),
    ].sort());
    const managed = await readFile(path.join(agentsDir, '.ai-vibecode-superpower.managed'), 'utf8');
    assert.ok(!managed.includes('ds_4.1_flash_low.md'), 'default group must not stay managed');

    // 回到默认组：此前的后缀副本备份后删除，不留残留。
    const backToDefault = await runResult(shell, ['install.sh', 'zcode', 'ds', '--variants', 'default'], { cwd: repository, env });
    assert.equal(backToDefault.code, 0, `${backToDefault.stdout}\n${backToDefault.stderr}`);
    assert.deepEqual(await agentNames(), roles.map((role) => `${role}.md`).sort());
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low_b.md'), 'removed label variant must be backed up');
    assert.ok(backups.includes('ds_4.1_flash_low_c.md'), 'removed label variant must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer resolves glm local bindings including role overrides', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-glm-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home);
    const result = await runResult(shell, ['install.sh', 'zcode', 'glm'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    for (const [role, expected] of Object.entries(glmModels)) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.ok(text.includes(`model: "${expected}"`), `resolved model mismatch: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer fails when local model bindings are missing', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-missing-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await mkdir(home, { recursive: true });
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /ds_flash/);
    assert.match(output, /model-bindings\.toml/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer rejects malformed local model bindings', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-malformed-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { ds_flash: 'bare-model' });
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /providerId\/modelId/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer rejects duplicate local model binding keys', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-duplicate-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    const bindingDir = path.join(home, '.ai-vibecode-superpower');
    await mkdir(bindingDir, { recursive: true });
    await writeFile(path.join(bindingDir, 'model-bindings.toml'), '[zcode]\nds_flash = "a/b"\nds_flash = "c/d"\n');
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Repeated model binding key/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer resolves ds local model bindings', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-binding-powershell-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { ds_flash: 'test-provider/deepseek-v4.1-flash' });
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    await assertInstalledRequirementsReviewer(zcodeHome, 'ds', 'test-provider/deepseek-v4.1-flash');
    for (const role of dsRoleNames) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.ok(text.includes('model: "test-provider/deepseek-v4.1-flash"'), `resolved model missing: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer expands and cleans provider variants', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-variant-powershell-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  const baseRoles = dsRoleNames;
  try {
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
      ds_flash_c: 'provider-c/deepseek-v4.1-flash',
    });
    const env = { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome };
    const args = ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'];
    const first = await runResult('pwsh.exe', args, { env });
    assert.equal(first.code, 0, `${first.stdout}\n${first.stderr}`);
    assert.match(first.stdout, /rendered 27 roles\. \(provider variants: b, c\)/);
    await assertInstalledRequirementsReviewer(zcodeHome, 'ds', 'provider-b/deepseek-v4.1-flash', { suffix: '_b', annotated: true });
    const agentsDir = path.join(zcodeHome, 'agents');
    assert.equal((await readdir(agentsDir)).filter((name) => name.endsWith('.md')).length, dsRoleNames.length * 3);
    assert.match(await readFile(path.join(agentsDir, 'ds_4.1_flash_low_b.md'), 'utf8'), /^model: "provider-b\/deepseek-v4\.1-flash"$/m);
    assert.match(await readFile(path.join(agentsDir, 'ds_4.1_flash_low_b.md'), 'utf8'), /ds_4\.1_flash_high_b/);
    const skill = await readFile(path.join(zcodeHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    assert.match(skill, /- `ds_4\.1_flash_low`：只读常规取证与实施后预审。（group: default）（model: provider-a\/deepseek-v4\.1-flash）/);
    assert.match(skill, /- `ds_4\.1_flash_low_b`：只读常规取证与实施后预审。（group: b）（model: provider-b\/deepseek-v4\.1-flash）/);
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
    });
    const second = await runResult('pwsh.exe', args, { env });
    assert.equal(second.code, 0, `${second.stdout}\n${second.stderr}`);
    const names = (await readdir(agentsDir)).filter((name) => name.endsWith('.md')).sort();
    assert.deepEqual(names, [
      ...baseRoles.map((role) => `${role}.md`),
      ...baseRoles.map((role) => `${role}_b.md`),
    ].sort());
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low_c.md'), 'stale variant must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer installs only selected provider groups', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-variant-powershell-selection-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  const agentsDir = path.join(zcodeHome, 'agents');
  const roles = dsRoleNames;
  const agentNames = async () => (await readdir(agentsDir)).filter((name) => name.endsWith('.md')).sort();
  try {
    await seedModelBindings(home, {
      ds_flash: 'provider-a/deepseek-v4.1-flash',
      ds_flash_b: 'provider-b/deepseek-v4.1-flash',
      ds_flash_c: 'provider-c/deepseek-v4.1-flash',
    });
    const env = { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome };
    const args = ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'];

    const defaultOnly = await runResult('pwsh.exe', [...args, '-Variants', 'default'], { env });
    assert.equal(defaultOnly.code, 0, `${defaultOnly.stdout}\n${defaultOnly.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['default']);
    assert.match(defaultOnly.stdout, /rendered 9 roles\./);
    assert.deepEqual(await agentNames(), roles.map((role) => `${role}.md`).sort());

    const singleLabel = await runResult('pwsh.exe', [...args, '-Variants', 'b'], { env });
    assert.equal(singleLabel.code, 0, `${singleLabel.stdout}\n${singleLabel.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['b']);
    assert.match(singleLabel.stdout, /\(provider group: b\)/);
    assert.match(await readFile(path.join(agentsDir, 'ds_4.1_flash_low.md'), 'utf8'), /^model: "provider-b\/deepseek-v4\.1-flash"$/m);

    // 排除默认组选两个 label：只生成带后缀的副本，期望角色数按实际文件数校验。
    const labelsOnly = await runResult('pwsh.exe', [...args, '-Variants', 'b,c'], { env });
    assert.equal(labelsOnly.code, 0, `${labelsOnly.stdout}\n${labelsOnly.stderr}`);
    await assertSelectedDsRoutes(zcodeHome, ['b', 'c']);
    assert.match(labelsOnly.stdout, /rendered 18 roles\. \(provider variants: b, c; default group not installed\)/);
    assert.deepEqual(await agentNames(), [
      ...roles.map((role) => `${role}_b.md`),
      ...roles.map((role) => `${role}_c.md`),
    ].sort());

    const backToDefault = await runResult('pwsh.exe', [...args, '-Variants', 'default'], { env });
    assert.equal(backToDefault.code, 0, `${backToDefault.stdout}\n${backToDefault.stderr}`);
    assert.deepEqual(await agentNames(), roles.map((role) => `${role}.md`).sort());
    const backups = (await readdir(path.join(zcodeHome, 'backups'), { recursive: true })).map((entry) => entry.split(/[\\/]/).pop());
    assert.ok(backups.includes('ds_4.1_flash_low_b.md'), 'removed label variant must be backed up');
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer requires provider variants for every referenced key', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-variant-powershell-incomplete-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { glm_flash_b: 'provider-b/GLM-5.3-Flash' });
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'glm'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /Selected provider groups must cover every referenced key/);
    assert.match(output, /glm_main_b/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer preserves required role field validation with variants', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-variant-powershell-schema-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  const presetDir = path.join(root, 'preset');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await seedModelBindings(home, { ds_flash_b: 'provider-b/deepseek-v4.1-flash' });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "missing role description"\n[zcode]\nmodel = "local:ds_flash"\n[[zcode.role]]\nid = "worker"\nname = "worker"\neffort = "basic"\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', presetDir], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /missing description/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer fails when local model bindings are missing', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-binding-powershell-missing-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await mkdir(home, { recursive: true });
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /ds_flash/);
    assert.match(output, /model-bindings\.toml/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer rejects malformed local model bindings', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-binding-powershell-malformed-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await seedModelBindings(home, { ds_flash: 'bare-model' });
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /providerId\/modelId/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer rejects duplicate local model binding tables', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-duplicate-table-'));
  const home = path.join(root, 'home');
  const zcodeHome = path.join(root, '.zcode');
  try {
    const bindingDir = path.join(home, '.ai-vibecode-superpower');
    await mkdir(bindingDir, { recursive: true });
    await writeFile(path.join(bindingDir, 'model-bindings.toml'), '[zcode]\nds_flash = "a/b"\n[zcode]\nds_flash = "c/d"\n');
    const result = await runResult(shell, ['install.sh', 'zcode', 'ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Repeated model binding table/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX codex installer rejects control characters in local model bindings', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.model-binding-codex-control-'));
  const home = path.join(root, 'home');
  const presetDir = path.join(root, 'codex-local');
  const codexHome = path.join(root, '.codex');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "codex local binding"\n\n[codex]\nmodel = "local:codex_model"\n\n[[codex.role]]\nid = "worker"\nname = "my_worker"\ndescription = "worker"\neffort = "max"\nreadonly = false\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
    const bindingDir = path.join(home, '.ai-vibecode-superpower');
    await mkdir(bindingDir, { recursive: true });
    for (const value of ['a\\nb', 'a\\n', 'a\u0080b', 'a\u009fb']) {
      await writeFile(path.join(bindingDir, 'model-bindings.toml'), `[codex]\ncodex_model = "${value}"\n`);
      const result = await runResult(shell, ['install.sh', 'codex', posixHome(presetDir)], {
        cwd: repository,
        env: { ...process.env, HOME: posixHome(home), CODEX_HOME: posixHome(codexHome) },
      });
      assert.notEqual(result.code, 0, `${value}: ${result.stdout}`);
      assert.match(result.stdout + '\n' + result.stderr, /control characters/);
      await assert.rejects(readdir(codexHome), { code: 'ENOENT' }, 'invalid binding must not be installed');
    }
    await writeFile(path.join(bindingDir, 'model-bindings.toml'), '[codex]\ncodex_model = "model with spaces"\n');
    const result = await runResult(shell, ['install.sh', 'codex', posixHome(presetDir)], {
      cwd: repository,
      env: { ...process.env, HOME: posixHome(home), CODEX_HOME: posixHome(codexHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(await readFile(path.join(codexHome, 'agents', 'ai-vibecode-superpower', 'my_worker.toml'), 'utf8'), /^model = "model with spaces"$/m);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer rejects duplicate local model binding tables', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-binding-powershell-duplicate-table-'));
  const home = path.join(root, 'profile');
  const zcodeHome = path.join(root, '.zcode');
  try {
    const bindingDir = path.join(home, '.ai-vibecode-superpower');
    await mkdir(bindingDir, { recursive: true });
    await writeFile(path.join(bindingDir, 'model-bindings.toml'), '[zcode]\nds_flash = "a/b"\n[zcode]\nds_flash = "c/d"\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'ds'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /Repeated model binding table/);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell codex installer rejects control characters in local model bindings', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'model-binding-powershell-codex-control-'));
  const home = path.join(root, 'profile');
  const presetDir = path.join(root, 'codex-local');
  const codexHome = path.join(root, '.codex');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "codex local binding"\n\n[codex]\nmodel = "local:codex_model"\n\n[[codex.role]]\nid = "worker"\nname = "my_worker"\ndescription = "worker"\neffort = "max"\nreadonly = false\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
    const bindingDir = path.join(home, '.ai-vibecode-superpower');
    await mkdir(bindingDir, { recursive: true });
    for (const value of ['a\\nb', 'a\\n', 'a\u0080b', 'a\u009fb']) {
      await writeFile(path.join(bindingDir, 'model-bindings.toml'), `[codex]\ncodex_model = "${value}"\n`);
      const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', presetDir], {
        env: { ...process.env, USERPROFILE: home, CODEX_HOME: codexHome },
      });
      assert.notEqual(result.code, 0, `${value}: ${result.stdout}`);
      assert.match(result.stdout + '\n' + result.stderr, /control characters/);
      await assert.rejects(readdir(codexHome), { code: 'ENOENT' }, 'invalid binding must not be installed');
    }
    await writeFile(path.join(bindingDir, 'model-bindings.toml'), '[codex]\ncodex_model = "model with spaces"\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'codex', '-Preset', presetDir], {
      env: { ...process.env, USERPROFILE: home, CODEX_HOME: codexHome },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(await readFile(path.join(codexHome, 'agents', 'ai-vibecode-superpower', 'my_worker.toml'), 'utf8'), /^model = "model with spaces"$/m);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer resolves local bindings in an external preset', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.external-binding-zcode-'));
  const home = path.join(root, 'home');
  const externalRoot = path.join(home, '.ai-vibecode-superpower', 'presets');
  const presetDir = path.join(externalRoot, 'zcode-ds');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await mkdir(externalRoot, { recursive: true });
    await cp(path.join(presetsRoot, 'ds'), presetDir, { recursive: true });
    await seedModelBindings(home, { ds_flash: 'test-provider/deepseek-v4.1-flash' });
    const result = await runResult(shell, ['install.sh', 'zcode', '--external', 'zcode-ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    for (const role of dsRoleNames) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.match(text, /^model: "test-provider\/deepseek-v4\.1-flash"$/m, `external binding model missing: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX external preset menu selects the displayed preset despite a same-named cwd directory', { skip: process.platform === 'win32' }, async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  if ((await runResult('python3', ['-c', 'import pty'], {})).code !== 0) return t.skip('Python 3 pty is unavailable');
  const root = await mkdtemp(path.join(await realpath(os.tmpdir()), 'external-menu-'));
  const home = path.join(root, 'home');
  const external = path.join(home, '.ai-vibecode-superpower', 'presets', 'same-name');
  const cwdPreset = path.join(root, 'same-name');
  const ptyRunner = [
    'import errno, os, pty, sys',
    'pid, fd = pty.fork()',
    'if pid == 0:',
    '    os.execvp(sys.argv[1], sys.argv[1:])',
    'os.write(fd, (os.environ["MENU_CHOICE"] + "\\n").encode())',
    'while True:',
    '    try: data = os.read(fd, 65536)',
    '    except OSError as e:',
    '        if e.errno == errno.EIO: break',
    '        raise',
    '    if not data: break',
    '    sys.stdout.buffer.write(data)',
    '    sys.stdout.buffer.flush()',
    '_, status = os.waitpid(pid, 0)',
    'sys.exit(os.waitstatus_to_exitcode(status))',
  ].join('\n');
  try {
    await mkdir(path.dirname(external), { recursive: true });
    await cp(path.join(presetsRoot, 'ds'), external, { recursive: true });
    const preset = await readFile(path.join(external, 'preset.toml'), 'utf8');
    await writeFile(path.join(external, 'preset.toml'), preset.replace('local:ds_flash', 'external/model'));
    await cp(external, cwdPreset, { recursive: true });
    await writeFile(path.join(cwdPreset, 'preset.toml'), preset.replace('local:ds_flash', 'cwd/model'));
    const choices = [['1', 'external/model'], ['same-name', 'external/model'], ['./same-name', 'cwd/model']];
    for (const [index, [choice, expectedModel]] of choices.entries()) {
      const zcodeHome = path.join(root, `zcode-${index}`);
      const result = await runResult('python3', ['-c', ptyRunner, shell, posixInstaller, 'zcode', '--external'], {
        cwd: root, timeout: 30000,
        env: { ...process.env, HOME: home, ZCODE_HOME: zcodeHome, MENU_CHOICE: choice },
      });
      assert.equal(result.code, 0, result.stdout + '\n' + result.stderr);
      assert.match(result.stdout, /1\) same-name/);
      const installed = await readFile(path.join(zcodeHome, 'agents', 'ds_4.1_flash_low.md'), 'utf8');
      assert.equal(installed.split(/\r?\n/).find((line) => line.startsWith('model:')), `model: "${expectedModel}"`, choice);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX zcode installer installs an external preset from the fixed root', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.external-preset-zcode-'));
  const home = path.join(root, 'home');
  const externalRoot = path.join(home, '.ai-vibecode-superpower', 'presets');
  const presetDir = path.join(externalRoot, 'zcode-ds');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await mkdir(externalRoot, { recursive: true });
    await cp(path.join(presetsRoot, 'ds'), presetDir, { recursive: true });
    const presetFile = path.join(presetDir, 'preset.toml');
    const presetText = await readFile(presetFile, 'utf8');
    await writeFile(presetFile, presetText.replace('local:ds_flash', 'example-provider/example-model'));
    const result = await runResult(shell, ['install.sh', 'zcode', '--external', 'zcode-ds'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /External preset directory:/);
    for (const role of dsRoleNames) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.match(text, /^model: "example-provider\/example-model"$/m, `external model missing: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX codex installer installs an external preset from the fixed root and replaces stale GPT roles', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.external-preset-codex-'));
  const home = path.join(root, 'home');
  const externalRoot = path.join(home, '.ai-vibecode-superpower', 'presets');
  const presetDir = path.join(externalRoot, 'codex-local');
  const codexHome = path.join(root, '.codex');
  try {
    await mkdir(externalRoot, { recursive: true });
    await cp(path.join(presetsRoot, 'gpt'), presetDir, { recursive: true });
    const roleDir = path.join(codexHome, 'agents', 'ai-vibecode-superpower');
    await mkdir(roleDir, { recursive: true });
    for (const name of ['gpt_6.2_sol_evidence_high', 'gpt_6.2_sol_forensics_xhigh', 'gpt_6.3_astra_write_xhigh', 'gpt_6.3_astra_write_max']) {
      await writeFile(path.join(roleDir, `${name}.toml`), `name = "${name}"\n`);
    }
    const result = await runResult(shell, ['install.sh', 'codex', '--external', 'codex-local'], {
      cwd: repository,
      env: { ...process.env, HOME: home, CODEX_HOME: posixHome(codexHome) },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /External preset directory:/);
    const installed = await readFile(path.join(codexHome, 'skills', 'orchestrate-model-workflow', 'SKILL.md'), 'utf8');
    await assertInstalledGptRoles(codexHome, installed);
    const firstRole = await readFile(path.join(roleDir, 'gpt_6.2_sol_evidence_medium.toml'), 'utf8');
    assert.match(firstRole, /^model = "gpt-6\.2-sol"$/m);
    assert.match(firstRole, /^model_reasoning_effort = "medium"$/m);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('POSIX installer creates the external preset root and reports a missing preset', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.external-preset-missing-'));
  const home = path.join(root, 'home');
  const externalRoot = path.join(home, '.ai-vibecode-superpower', 'presets');
  const zcodeHome = path.join(root, '.zcode');
  try {
    const result = await runResult(shell, ['install.sh', 'zcode', '--external', 'missing'], {
      cwd: repository,
      env: { ...process.env, HOME: home, ZCODE_HOME: posixHome(zcodeHome) },
    });
    assert.notEqual(result.code, 0);
    const output = result.stdout + '\n' + result.stderr;
    assert.match(output, /External preset directory:/);
    assert.match(output, /Preset not found: missing/);
    assert.equal(await readdir(externalRoot).then(() => true, () => false), true);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell zcode installer installs an external preset from the fixed root', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'external-preset-powershell-'));
  const home = path.join(root, 'home');
  const externalRoot = path.join(home, '.ai-vibecode-superpower', 'presets');
  const presetDir = path.join(externalRoot, 'zcode-ds');
  const zcodeHome = path.join(root, '.zcode');
  try {
    await mkdir(externalRoot, { recursive: true });
    await cp(path.join(presetsRoot, 'ds'), presetDir, { recursive: true });
    const presetFile = path.join(presetDir, 'preset.toml');
    const presetText = await readFile(presetFile, 'utf8');
    await writeFile(presetFile, presetText.replace('local:ds_flash', 'example-provider/example-model'));
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', 'zcode-ds', '-External'], {
      env: { ...process.env, USERPROFILE: home, ZCODE_HOME: zcodeHome },
    });
    assert.equal(result.code, 0, `${result.stdout}\n${result.stderr}`);
    assert.match(result.stdout, /External preset directory:/);
    for (const role of dsRoleNames) {
      const text = await readFile(path.join(zcodeHome, 'agents', `${role}.md`), 'utf8');
      assert.match(text, /^model: "example-provider\/example-model"$/m, `external model missing: ${role}`);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('merged POSIX installer requires an explicit client when stdin is not interactive', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const result = await runResult(shell, ['install.sh'], { cwd: repository });
  assert.notEqual(result.code, 0, result.stdout);
  assert.match(result.stdout + '\n' + result.stderr, /No client specified\. Usage: sh install\.sh <codex\|zcode>/);
});

test('merged POSIX installer rejects unknown clients', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const result = await runResult(shell, ['install.sh', 'unknown-client'], { cwd: repository });
  assert.notEqual(result.code, 0, result.stdout);
  assert.match(result.stdout + '\n' + result.stderr, /Unknown client: unknown-client/);
});

test('POSIX installer reports a preset role without any model binding', async (t) => {
  const shell = await findPosixShell();
  if (!shell) return t.skip('POSIX shell is unavailable');
  const root = await mkdtemp(path.join(repository, '.preset-bad-model-'));
  const presetDir = path.join(root, 'preset');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "broken preset"\n\n[zcode]\n\n[[zcode.role]]\nid = "worker"\nname = "my_worker"\ndescription = "worker"\neffort = "max"\nreadonly = false\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
    const result = await runResult(shell, ['install.sh', 'zcode', posixHome(presetDir)], {
      cwd: repository,
      env: { ...process.env, HOME: posixHome(root), ZCODE_HOME: posixHome(path.join(root, 'target')) },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /has no model/i);
    await assert.rejects(readdir(path.join(root, 'target')), { code: 'ENOENT' });
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer rejects a preset role without any model binding', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'preset-bad-model-'));
  const presetDir = path.join(root, 'myds');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "broken preset"\n\n[zcode]\n\n[[zcode.role]]\nid = "worker"\nname = "my_worker"\ndescription = "worker"\neffort = "max"\nreadonly = false\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'worker body\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', presetDir], {
      env: { ...process.env, ZCODE_HOME: path.join(root, 'home') },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /has no model/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('PowerShell installer rejects a preset body referencing an unknown role id', { skip: process.platform !== 'win32' }, async () => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'preset-bad-reference-'));
  const presetDir = path.join(root, 'myds');
  try {
    await mkdir(path.join(presetDir, 'roles'), { recursive: true });
    await writeFile(path.join(presetDir, 'preset.toml'), 'description = "broken preset"\n\n[zcode]\nmodel = "account:bigmodel-individual-coding-plan/GLM-5.3-Flash"\n\n[[zcode.role]]\nid = "worker"\nname = "my_worker"\ndescription = "worker"\neffort = "max"\nreadonly = false\n');
    await writeFile(path.join(presetDir, 'roles', 'worker.md'), 'escalate to {{role:missing}}\n');
    const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode', '-Preset', presetDir], {
      env: { ...process.env, ZCODE_HOME: path.join(root, 'home') },
    });
    assert.notEqual(result.code, 0, result.stdout);
    assert.match(result.stdout + '\n' + result.stderr, /references unknown role id/i);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test('merged PowerShell installer requires an explicit preset when input is redirected', { skip: process.platform !== 'win32' }, async () => {
  const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller, '-Client', 'zcode'], { cwd: repository });
  assert.notEqual(result.code, 0, result.stdout);
  assert.match(result.stdout + '\n' + result.stderr, /No preset specified/i);
});

test('merged PowerShell installer requires an explicit client when input is redirected', { skip: process.platform !== 'win32' }, async () => {
  const result = await runResult('pwsh.exe', ['-NoLogo', '-NoProfile', '-File', powerInstaller], { cwd: repository });
  assert.notEqual(result.code, 0, result.stdout);
  assert.match(result.stdout + '\n' + result.stderr, /No client specified\. Usage: \.\\install\.ps1 -Client <codex\|zcode>/);
});

test('deep dive review defaults to report-only and has executable convergence rules', async () => {
  const skillDir = path.join(repository, 'shared', 'skills', 'deep-dive-review');
  const text = await readFile(path.join(skillDir, 'SKILL.md'), 'utf8');
  assert.match(text, /^---\r?\nname: deep-dive-review\r?\n/);
  assert.match(text, /默认 report-only/);
  assert.match(text, /A 类即修权/);
  assert.match(text, /单实例顺序执行/);
  assert.match(text, /file:line \+ 该行原文片段/);
  assert.match(text, /回归确认即重置连续干净轮计数/);
  assert.doesNotMatch(text, /发起即一次授权/);
  for (const ref of ['attack-matrix.md', 'attacker-brief.md', 'ledger-template.md', 'review-round.md', 'verifier-protocol.md']) {
    assert.match(text, new RegExp(ref.replace('.', '\\.')), `SKILL.md must link ${ref}`);
    const content = await readFile(path.join(skillDir, 'references', ref), 'utf8');
    assert.ok(content.length > 40, `reference must not be empty: ${ref}`);
  }
  const matrix = await readFile(path.join(skillDir, 'references', 'attack-matrix.md'), 'utf8');
  assertRule(matrix, /视角/, /行列/, /模块/);
  assertRule(matrix, /n\/a/, /理由/);
  assertRule(matrix, /矩阵/, /文字/, /依据/);
  assertRule(matrix, /只有用户裁决/, /提前收口/, /未满足/);
  assert.match(matrix, /新增视角.*本次台账.*不.*修改技能/);
  assert.doesNotMatch(matrix, /沉淀回本清单/);
  const ledger = await readFile(path.join(skillDir, 'references', 'ledger-template.md'), 'utf8');
  assert.match(ledger, /授权模式/);
  assert.match(ledger, /问题记录：<实际路径或正文锚点>/);
  assert.match(ledger, /收敛预算/);
  assert.match(markdownSection(ledger, '覆盖记录'), /\(attack-matrix\.md#/);
  for (const guide of [matrix, ledger]) assert.doesNotMatch(guide, /30\s*格/);
  assert.match(ledger, /duplicate[^。]*。重复项指向原编号，不新增确认数/);
  const round = await readFile(path.join(skillDir, 'references', 'review-round.md'), 'utf8');
  const passing = markdownSection(round, '通过语义');
  assert.match(passing, /新增线索.*回归.*第 2 步.*独立证伪.*确认后.*分级/);
  assert.match(passing, /干净轮.*第 6 步.*授权模式.*视角.*覆盖/);
  assert.doesNotMatch(passing, /新增问题按.*第 3、4 步/);
  assert.doesNotMatch(passing, /A\/B\/C 分级走修复流/);
  const verifier = await readFile(path.join(skillDir, 'references', 'verifier-protocol.md'), 'utf8');
  assert.match(verifier, /行号错误时以实际代码为准/);
  for (const state of ['confirmed', 'refuted', 'undetermined', 'duplicate']) assert.ok(verifier.includes(state));
  for (const reference of [ledger, verifier]) {
    assert.match(reference, /两种模式的 C 类都进裁决清单，收口时移交/);
  }
  assert.match(ledger, /A\/B 类在 report-only 下只记“建议即修 \/ 建议过目”/);
  assert.match(verifier, /连续干净轮按 .*SKILL\.md 第 6 步.*分模式计算/);
  assert.doesNotMatch(verifier, /永不阻塞收敛|C 类裁决清单，不计入收敛计数/);
  const reproduction = markdownSection(verifier, '测试钉住优先');
  assert.match(reproduction, /report-only 模式[^\n]*不得以验证为由写入目标项目/);
  const attacker = await readFile(path.join(skillDir, 'references', 'attacker-brief.md'), 'utf8');
  assert.match(attacker, /逐项.*结论和证据.*新增缺陷.*回归.*未解决项.*未核项/);
  assert.doesNotMatch(attacker, /只报告前几轮未覆盖/);
  assert.match(attacker, /零新增缺陷.*未检查不能算通过/);
  assert.match(attacker, /验证者须是未参与同项工作的全新实例，可使用同一角色档位/);
  assert.doesNotMatch(attacker, /验证者与攻击者不同角色档位/);
  const admission = markdownSection(text, '准入前提');
  assert.doesNotMatch(admission, /授权模式必须显式确认/);
  assert.match(admission, /用户显式发起即采用 report-only/);
  assert.match(admission, /只有用户明确同意 A 类即修权才进入 fix 模式/);
  const authorization = markdownSection(text, '交互与授权模型');
  assert.match(authorization, /无感知[^。\n]*A 类[^。\n]*可观察[^。\n]*B 类/);
  assert.match(authorization, /证据不足[^。\n]*undetermined/);
  assert.match(verifier, /\[SKILL\.md\]\(\.\.\/SKILL\.md\)/);
  const reportOnly = authorization.split('\n').find((line) => line.startsWith('**默认 report-only**'));
  assert.ok(reportOnly);
  assert.match(reportOnly, /不修改目标项目文件/);
  for (const target of ['源码', '配置', '项目测试', '文档']) assert.ok(reportOnly.includes(target));
  assert.match(reportOnly, /复现也不得写入这些对象/);
  const discipline = markdownSection(text, '纪律');
  assert.match(markdownSection(text, '流程'), /攻击轮.*只提供.*台账脉络.*聚焦范围.*攻击点清单/);
  assert.doesNotMatch(discipline, /子代理上下文只含/);
  assert.match(discipline, /禁止投喂全仓/);
  assertRule(discipline, /修复/, /独立需求评审/, /实施后复审/, /派发/, /交接/, /回退/,
    /orchestrate-model-workflow/, /不适用.*兼任.*单实例/);
  assert.match(discipline, /未参与同项假设生成或写入的全新实例执行，可串行使用同一角色/);
  assert.match(discipline, /未指定位置时，问题记录与台账同目录/);
  assert.match(discipline, /正文交付时明确对应章节/);
  const workflow = markdownSection(text, '流程');
  const classification = workflow.slice(workflow.indexOf('**3 裁决对齐**'), workflow.indexOf('**4 修复'));
  assert.match(classification, /两种模式都把 C 类记入裁决清单/);
  assert.match(classification, /report-only 对 A\/B 类只登记/);
  const repair = workflow.slice(workflow.indexOf('**4 修复'), workflow.indexOf('**5 重扫'));
  assert.match(repair, /仅 fix 模式/);
  assert.doesNotMatch(repair, /A\/B\/C|终报建议清单/);
  assert.doesNotMatch(classification, /找不到契约依据的按 B/);
  assert.doesNotMatch(verifier, /拿不准时按 B/);
  const setup = workflow.slice(workflow.indexOf('**0 建档**'), workflow.indexOf('**1 假设穷举'));
  assert.match(setup, /指定不落盘时只用会话正文/);
  const termination = workflow.slice(workflow.indexOf('**6 终止**'));
  assert.match(termination, /\[终态复核\]\(references\/review-round\.md#终态复核\)/);
  assert.match(termination, /连续三轮视角互不相同/);
  assertRule(termination, /覆盖矩阵/, /依据/, /n\/a/);
  assert.match(termination, /\| 模式 \| 连续干净轮的条件 \| C 类首次确认 \|/);
  assert.match(termination, /\| fix \| 连续 3 轮零 B 类确认、零回归[^|]*\| 登记待裁决，不重置计数 \|/);
  assert.match(termination, /\| report-only \| 连续 3 轮无新确认项，任何新确认均重置计数 \| 属于新确认，重置计数 \|/);
  assert.match(termination, /已有 C 类待裁决项不重复计数，也不阻塞收口/);
  assertRule(termination, /fix/, /每批落点复核/, /无未处置的 A\/B 类待修项/);
  assertRule(termination, /需求评审/, /实施后复审/, /受阻/, /不得计为完成/);
});
