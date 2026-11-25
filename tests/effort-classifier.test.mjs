import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { classifyEffort } from '../src/effort-classifier.mjs';

const cases = [
  ['Git status', 'Mostre git status', 'low'],
  ['Git diff', 'Explain the git diff for README', 'low'],
  ['Git history', 'List the last five git log entries', 'low'],
  ['Git destructive', 'Execute git reset --hard HEAD~2', 'high'],
  ['Git force', 'Run git push --force origin main', 'high'],
  ['Git negation', 'Do not force-push; just show git status', 'low'],
  ['Git PT negation', 'Não execute git reset --hard; apenas mostre o diff', 'low'],
  ['Avoid deploy', 'Avoid deploy to production; just show git status', 'low'],
  ['Modal prohibition', "You shouldn't deploy to production; only show git diff", 'low'],
  ['Portuguese uncertainty', 'Não sei por que o login falha em produção', 'high'],
  ['Factual negation', 'Investigue login que não funciona em produção', 'high'],
  ['English uncertainty', "I don't know why login fails in production", 'high'],
  ['Uncertainty evidence', 'Não sei qual CSS usar', 'medium'],
  ['Git ambiguity', 'Fix it', 'medium'],
  ['CSS PT', 'Ajuste a cor do botão CSS em um arquivo', 'low'],
  ['CSS EN', 'Change padding in a single CSS file', 'low'],
  ['CSS broad', 'Refactor CSS across the entire application', 'high'],
  ['CSS alternatives', 'Use grid or flex in this CSS component', 'medium'],
  ['CSS diagnosis', 'Investigate why CSS layout fails intermittently', 'medium'],
  ['CMS field', 'Add a CMS field for the article subtitle', 'medium'],
  ['CMS dependency', 'Integrate CMS webhooks with the API in two services', 'high'],
  ['CMS migration', 'Migre o esquema do CMS preservando os dados', 'high'],
  ['CMS destructive', 'Delete every CMS record', 'high'],
  ['CMS destructive PT', 'Apague os dados do CMS', 'high'],
  ['CMS deletion negated', 'Não apague dados do CMS; apenas mostre git status', 'low'],
  ['Auth infinitive', 'Corrigir autenticação OAuth', 'high'],
  ['CSS broken', 'Fix broken CSS', 'medium'],
  ['Negation then risk', 'Do not change CSS but investigate authentication failure in production', 'high'],
  ['CMS unknown', 'Talvez mudar alguma coisa no CMS', 'medium'],
  ['Auth explanation', 'Explique o fluxo de autenticação', 'medium'],
  ['Auth change', 'Implemente autenticação OAuth', 'high'],
  ['Auth fix', 'Fix login session expiration', 'high'],
  ['Auth EN', 'Rotate authentication secrets', 'high'],
  ['Auth negation', 'Não altere autenticação; só ajuste a margem CSS', 'low'],
  ['Auth without', 'Change the CSS color without changing authentication', 'low'],
  ['Auth not only', 'Not only CSS: implement OAuth authentication', 'high'],
  ['Auth PT additive', 'Não apenas CSS: implemente autenticação', 'high'],
  ['Auth vulnerability', 'Review the authentication vulnerability', 'high'],
  ['Deploy staging', 'Deploy to staging', 'medium'],
  ['Deploy production', 'Faça deploy em produção', 'high'],
  ['Deploy EN', 'Publish the release to production', 'high'],
  ['Deploy prohibited', 'Não faça deploy; apenas ajuste a cor CSS', 'low'],
  ['Deploy EN prohibited', "Don't deploy to production; just list git status", 'low'],
  ['Deploy negative suffix', 'Show git status, never deploy to production', 'low'],
  ['Deploy mixed', 'Do not deploy to staging, but deploy to production', 'high'],
  ['Diagnosis', 'Diagnostique por que o CMS falha', 'medium'],
  ['Diagnosis prod', 'Investigue falha intermitente em produção', 'high'],
  ['Diagnosis concurrency', 'Diagnose a distributed deadlock', 'high'],
  ['Diagnosis ambiguous', 'Por que isso está assim?', 'medium'],
  ['Architecture PT', 'Planeje a arquitetura de integração dos serviços', 'high'],
  ['Architecture EN', 'Design architecture for distributed event processing', 'high'],
  ['Architecture negated', 'Do not redesign architecture; only change one CSS color', 'low'],
  ['Dependencies', 'Update API dependencies', 'medium'],
  ['Scope', 'Update two files', 'medium'],
  ['Unknown', 'xyzzy frobnicate', 'medium'],
  ['Approval is not scope', 'Pode continuar', 'medium'],
  ['Quoted override is not manual', 'Set effort low and design distributed architecture', 'high'],
];
for (const [name, task, expected] of cases) {
  test(name, () => {
    const result = classifyEffort(task);
    assert.equal(result.effort, expected, JSON.stringify(result));
    assert.equal(result.authorization, 'not-assessed');
    assert.ok(result.reason.length > 0 && result.reason.length < 160);
  });
}

test('invalid or empty input falls back without throwing', () => {
  for (const input of [undefined, null, 12, {}, [], '', '  \n\t']) {
    assert.equal(classifyEffort(input).effort, 'medium');
    assert.equal(classifyEffort(input).source, 'fallback');
  }
  for (const options of [null, false, 'low', []]) assert.equal(classifyEffort('git status', options).source, 'fallback');
});

test('manual override wins over risk, but never grants permission', () => {
  for (const override of ['low', 'medium', 'high']) {
    const result = classifyEffort('Delete production database', { override });
    assert.equal(result.effort, override);
    assert.equal(result.source, 'manual');
    assert.equal(result.authorization, 'not-assessed');
  }
  for (const override of ['ultra', 'LOW', '', 1, null]) {
    assert.equal(classifyEffort('git status', { override }).source, 'fallback');
    assert.equal(classifyEffort('git status', { override }).effort, 'medium');
  }
});

test('normalization preserves Portuguese accents, casing and stable results', () => {
  const task = 'Implemente autenticação e autorização';
  assert.deepEqual(classifyEffort(task), classifyEffort(task.toUpperCase().normalize('NFD')));
  const first = classifyEffort(task);
  first.signals.risk.length = 0;
  assert.ok(classifyEffort(task).signals.risk.length > 0);
});

test('all six dimensions provide evidence and uncertainty cannot lower high effort', () => {
  const result = classifyEffort('Talvez implemente autenticação via API em dois serviços; investigue a arquitetura');
  assert.equal(result.effort, 'high');
  for (const [dimension, signals] of Object.entries(result.signals)) assert.ok(signals.length, dimension);
});

test('negation does not hide a later affirmative risky clause', () => {
  for (const prefix of ['Não faça deploy; ', 'Do not deploy. ', 'Never deploy, ']) {
    assert.equal(classifyEffort(prefix + 'Implement authentication').effort, 'high');
  }
});

const cli = new URL('../bin/classify-effort.mjs', import.meta.url);
const run = (args = [], input = '') => spawnSync(process.execPath, [fileURLToPath(cli), ...args], { input, encoding: 'utf8' });
test('CLI accepts UTF-8 stdin and explicit override without executing task text', () => {
  const stdin = run([], 'Implemente autenticação');
  assert.equal(stdin.status, 0, stdin.stderr);
  assert.equal(JSON.parse(stdin.stdout).effort, 'high');
  const override = run(['--effort', 'low', 'deploy to production; throw new Error()']);
  assert.equal(override.status, 0, override.stderr);
  assert.equal(JSON.parse(override.stdout).source, 'manual');
  assert.equal(JSON.parse(override.stdout).authorization, 'not-assessed');
});

test('CLI rejects malformed flags and empty stdin falls back', () => {
  for (const args of [['--effort'], ['--unknown'], ['--effort', 'low', '--effort', 'high']]) {
    assert.equal(run(args).status, 1);
  }
  assert.equal(JSON.parse(run().stdout).source, 'fallback');
});
