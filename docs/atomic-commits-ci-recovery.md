# Atomic Commits & CI Recovery

Política compartilhada do Agent DevKit para integridade de commits, validação pré-push e recuperação disciplinada de falhas de CI.

## Regras obrigatórias

1. **Commits atômicos, semânticos e validados:** cada commit deve representar uma única mudança coerente, com mensagem semântica clara e validação local correspondente antes de ser considerado pronto.
2. **Gates locais pertinentes antes do push:** execute os gates locais proporcionais e obrigatórios (typecheck, lint/formatação, testes unitários/de integração afetados) antes de enviar alterações ao remoto.
3. **Investigar falhas de CI e identificar o commit responsável:** diante de falha de CI, diagnostique a causa raiz no código/ambiente e identifique exatamente qual commit introduziu ou expôs a regressão.
4. **Incorporar correções do mesmo escopo ao commit original:** em histórico local ainda não compartilhado ou branch de trabalho autorizada, incorpore correções do mesmo escopo ao commit original via `git commit --amend` ou `git commit --fixup` + `git rebase -i --autosquash`.
5. **Evitar commits de emenda desnecessários:** não acumule commits de "fix lint", "fix typo" ou "fix ci" para remendar um commit próprio ainda não integrado quando a consolidação atômica for aplicável.
6. **Preservar alterações semanticamente independentes:** nunca misture correções de outro escopo, refatorações oportunistas ou mudanças pré-existentes no mesmo commit atômico.
7. **Proibir enfraquecimento de testes para obter CI verde:** nunca remova asserções, relaxe contratos, adicione `skip` indevido ou ajuste expectativas para mascarar regressões reais.
8. **Tratar falhas transitórias de infraestrutura separadamente:** falhas de rede, runner, rate limit ou serviços externos devem ser isoladas, evidenciadas e reexecutadas sem contaminar o histórico de código com commits artificiais.
9. **Uso estrito de `--force-with-lease`:** permitido somente em branches de desenvolvimento explicitamente autorizadas, informando o SHA remoto esperado (`--force-with-lease=<ref>:<expected-sha>`) e confirmando ausência de alterações concorrentes no remoto.
10. **Proibir reescrita não autorizada de histórico compartilhado:** é proibido reescrever `main`, branches protegidas, tags de release ou histórico compartilhado sem autorização explícita do responsável.
11. **Confirmar CI verde no SHA definitivo:** após qualquer push ou ajuste final, acompanhe e confirme que os checks de CI passaram exatamente no SHA definitivo publicado.

## Integração e escopo nos perfis

- **Fonte base (`core/instructions/AI_RULES.md`):** disponível via fallback `core` para qualquer perfil que declare `AI_RULES.md` sem sobrescrita própria.
- **Perfis ativos (`chopp-delivery`, `rp-doces`):** incorporam a seção `Atomic Commits & CI Recovery` nas instruções geradas pelos seus perfis.
- **Perfil `vitor-exe`:** mantém snapshot imutável com proveniência fixada em `profiles/vitor-exe/provenance.json` até reconciliação autorizada específica.
