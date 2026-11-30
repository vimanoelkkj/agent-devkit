# AI_RULES — política compartilhada (Codex, Claude Code, Antigravity)

Política base do Agent DevKit para instruções compartilhadas (`source: core`). Perfis com requisitos próprios podem estender ou sobrescrever este arquivo mantendo estas regras fundamentais.

## Atomic Commits & CI Recovery

1. **Commits atômicos, semânticos e validados:** cada commit deve conter apenas uma mudança lógica coesa, com mensagem semântica precisa e validação local prévia.
2. **Gates locais pertinentes antes do push:** execute typecheck, lint/formatação e testes afetados antes de qualquer `git push`.
3. **Investigar falhas de CI e identificar o commit responsável:** analise os logs de falha, encontre a causa raiz e identifique o commit exato que originou o erro.
4. **Incorporar correções do mesmo escopo ao commit original:** quando aplicável em histórico não compartilhado, consolide a correção no commit original via `amend` ou `fixup`/`autosquash`.
5. **Evitar commits de emenda desnecessários:** evite commits subsequentes de remendo quando a correção pertencer ao mesmo commit ainda em preparação.
6. **Preservar alterações semanticamente independentes:** mantenha mudanças de escopos distintos em commits separados e nunca sobrescreva alterações alheias.
7. **Proibir enfraquecimento de testes para obter CI verde:** não remova asserções, não relaxe verificações nem silencie falhas para forçar aprovação.
8. **Tratar falhas transitórias de infraestrutura separadamente:** diferencie falhas de runner/rede/infraestrutura de defeitos de código e não crie commits artificiais para contorná-las.
9. **`--force-with-lease` restrito e explícito:** permitido apenas em branches de desenvolvimento autorizadas, com SHA remoto esperado explícito e verificação de ausência de commits concorrentes.
10. **Proibir reescrita não autorizada de histórico compartilhado:** nunca reescreva `main`, branches protegidas, releases ou histórico compartilhado sem autorização explícita.
11. **Confirmar CI verde no SHA definitivo:** valide que os workflows/checks remotos finalizaram com sucesso exatamente no SHA definitivo publicado.
