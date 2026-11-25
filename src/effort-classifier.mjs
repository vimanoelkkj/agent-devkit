// Original Agent DevKit implementation; reference provenance is in docs/adaptive-effort-router.md.
const LEVELS = ['low', 'medium', 'high'];
const normalize = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
  .replace(/[’']/g, '').replace(/\b(?:dont|doesnt|shouldnt|mustnt|wont)\b/g, 'do not').replace(/\bcant\b/g, 'cannot');

// Negation ends at a clause boundary or an explicit replacement action. Negated
// work must not inflate effort; "not only" is additive, not a prohibition.
function activeClauses(text) {
  return text.split(/[.;!?:,\n]+|\b(?:but|however|mas|porem)\b/u).flatMap(clause => {
    const factual = clause.replace(/\b(?:nao sei|do not know)\b/g, 'maybe').replace(/\b(?:nao funciona|nao consigo|(?:does|do) not work|cannot)\b/g, 'failure');
    const additive = factual.replace(/\b(?:not (?:only|just)|nao (?:apenas|somente|so))\b/g, '');
    return additive.split(/\b(?:only|just|apenas|somente|so|instead|em vez disso)\b/u)
      .map(part => part.replace(/\b(?:do not|does not|must not|should not|avoid|evite|evitar|nao|nunca|never|without|sem)\b[\s\S]*$/u, '').trim())
      .filter(Boolean);
  });
}

const RULES = [
  ['intent', 1, /\b(?:status|diff|log|show|list|explain|describe|check|mostr\w*|list\w*|expli\w*|descrev\w*|consulte|verifique)\b/u, 'consulta ou explicação delimitada'],
  ['intent', 2, /\b(?:implement\w*|build|create|add|fix|change|edit|update|refactor\w*|crie|cri\w*|adicione|corri[gj]\w*|alter\w*|ajust\w*|atualiz\w*|refator\w*)\b/u, 'alteração de comportamento'],
  ['complexity', 2, /\b(?:diagnos\w*|debug\w*|investig\w*|troubleshoot\w*|root cause|causa raiz|por que|why|falh\w*|fail\w*|broken|error\w*|erro\w*|bug\w*|intermit\w*)\b/u, 'diagnóstico ou comportamento incerto'],
  ['complexity', 3, /\b(?:architect\w*|arquitet\w*|concurren\w*|concorr\w*|race condition\w*|deadlock\w*|distribuid\w*|distributed|migrat\w*|migr\w*|threat model|modelo de ameacas|security audit|auditoria de seguranca)\b/u, 'raciocínio estrutural ou concorrente'],
  ['scope', 1, /\b(?:css|color|cor|margin|margem|padding|typo|one line|single file|uma linha|um arquivo|readme)\b/u, 'escopo localizado'],
  ['scope', 2, /\b(?:multiple|several|two|three|multipl\w*|varios|varias|dois|duas|tres)\s+(?:files|services|components|arquivos|servicos|componentes)\b/u, 'múltiplos componentes'],
  ['scope', 3, /\b(?:entire|whole|repo-wide|system-wide|end.to.end|todo o|toda a|todos os|todas as|de ponta a ponta|monorepo)\b/u, 'escopo amplo'],
  ['ambiguity', 2, /\b(?:maybe|perhaps|talvez|nao sei|not sure|alguma coisa|something|whatever|qualquer coisa|decida por mim)\b/u, 'requisitos ou causa indefinidos'],
  ['dependencies', 2, /\b(?:dependenc\w*|dependency|dependencies|integrat\w*|integr\w*|cms|api|database|banco de dados|webhook\w*|oauth|provider|provedor)\b/u, 'integração ou dependência envolvida'],
  ['risk', 3, /\b(?:force[ -]push|push\s+--force(?:-with-lease)?|reset\s+--hard|clean\s+-[a-z]*f|drop\s+(?:table|database)|delete\s+(?:production|database)|apagu\w*\s+(?:banco|producao)|exclu\w*\s+(?:banco|producao)|vulnerabil\w*|exploit\w*|data loss|perda de dados|irrevers\w*)\b/u, 'operação destrutiva ou falha de segurança'],
];
const SECURITY = /\b(?:auth\w*|autentic\w*|autoriz\w*|login|permission\w*|permiss\w*|secret\w*|segred\w*|password\w*|senha\w*|token\w*|session\w*|sess\w*)\b/u;
const MUTATION = /\b(?:implement\w*|add|create|build|fix|change|edit|update|remove|disable|enable|rotate|bypass|crie|adicione|corri[gj]\w*|alter\w*|ajust\w*|atualiz\w*|remov\w*|desativ\w*|ativ\w*|rotacion\w*)\b/u;
const DEPLOY = /\b(?:deploy\w*|publish|release|rollout|publicar|publique|implantar|implante)\b/u;

/** Pure deterministic classification. Effort is never operational authorization.
 * @param {unknown} task Portuguese or English task text.
 * @param {{override?: 'low'|'medium'|'high'}} [options]
 */
export function classifyEffort(task, options = {}) {
  const signals = Object.fromEntries(['intent', 'complexity', 'scope', 'ambiguity', 'dependencies', 'risk'].map(key => [key, []]));
  const result = (effort, reason, source) => ({ effort, reason, source, authorization: 'not-assessed', signals });
  if (!options || typeof options !== 'object' || Array.isArray(options)) {
    return result('medium', 'Opções inválidas; fallback medium.', 'fallback');
  }
  if (options.override !== undefined) {
    if (LEVELS.includes(options.override)) return result(options.override, 'Override manual de esforço; autorização não avaliada.', 'manual');
    return result('medium', 'Override inválido; fallback medium.', 'fallback');
  }
  if (typeof task !== 'string' || !task.trim()) return result('medium', 'Tarefa ausente ou inválida; fallback medium.', 'fallback');
  const text = normalize(task);
  const clauses = activeClauses(text);
  const active = clauses.join('; ');
  const scores = Object.fromEntries(Object.keys(signals).map(key => [key, 0]));
  function record(dimension, score, reason) {
    scores[dimension] = Math.max(scores[dimension], score);
    if (!signals[dimension].includes(reason)) signals[dimension].push(reason);
  }
  for (const [dimension, score, pattern, reason] of RULES) {
    if (clauses.some(clause => pattern.test(clause))) record(dimension, score, reason);
  }
  for (const clause of clauses) {
    if (SECURITY.test(clause)) {
      record('complexity', 2, 'contexto de autenticação ou segurança');
      if (MUTATION.test(clause)) record('risk', 3, 'alteração de autenticação ou segurança');
    }
    if (/\b(?:delete|drop|wipe|erase|apagu\w*|exclu\w*|elimin\w*)\b/u.test(clause) && /\b(?:data|dados|database|banco|records|registros|cms)\b/u.test(clause)) record('risk', 3, 'exclusão de dados persistidos');
    if (DEPLOY.test(clause)) record('risk', /\b(?:prod\w*|live|real users|usuarios reais)\b/u.test(clause) ? 3 : 2, 'publicação ou deploy');
    if (/\b(?:producao|production)\b/u.test(clause) && /\b(?:diagnos\w*|investig\w*|fail\w*|falh\w*|outage|indispon\w*)\b/u.test(clause)) {
      record('risk', 3, 'diagnóstico em produção');
    }
  }
  if (/\b(?:isso|isto|aquilo|it|this|that)\b/u.test(active) && active.split(/\s+/u).length <= 7) {
    record('ambiguity', 2, 'referência curta sem contexto');
  }
  if (/\b(?:ou|or)\b/u.test(active)) record('ambiguity', 2, 'alternativas de implementação em aberto');
  if (scores.scope >= 2 && scores.dependencies >= 2) record('complexity', 3, 'dependências em múltiplos componentes');
  const high = ['risk', 'complexity', 'scope'].find(key => scores[key] === 3);
  if (high) return result('high', signals[high].at(-1) + '.', 'rules');
  const medium = ['ambiguity', 'complexity', 'dependencies', 'risk'].find(key => scores[key] >= 2);
  if (medium) return result('medium', signals[medium].at(-1) + '.', 'rules');
  if (scores.scope === 2) return result('medium', 'Alteração em múltiplos componentes.', 'rules');
  if (scores.scope === 1 || scores.intent === 1) return result('low', 'Tarefa delimitada com baixa complexidade observada.', 'rules');
  if (scores.intent === 2) return result('medium', 'Implementação sem complexidade adicional conhecida.', 'rules');
  return result('medium', 'Sinais insuficientes; fallback medium.', 'fallback');
}
