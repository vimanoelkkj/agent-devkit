# Regras comuns — VITOR.EXE

## Política compartilhada dos projetos

Antes de agir, leia e siga uma vez por sessão a política universal em `C:/Users/zzzzz/Documents/Codex/2026-11-04/referenced-chatgpt-conversation-this-is-an-2/outputs/agent-policy/AI_RULES.md`. Esta é uma instrução explícita de leitura, não uma importação automática. Se a fonte estiver indisponível, informe a limitação. As regras universais permanecem nessa fonte; não as copie para os arquivos de entrada dos agentes.

Este arquivo reúne somente os requisitos específicos do VITOR.EXE. `AGENTS.md` encaminha o Codex para esta fonte; `CLAUDE.md` a importa para o Claude Code. As instruções explícitas do usuário e a hierarquia de cada agente prevalecem sobre recomendações de skills.

## Escopo e identidade

- Trabalhe exclusivamente neste projeto. Chopp Delivery está fora do escopo.
- Preserve o Hero aprovado. Alterações visuais ou comportamentais nele exigem um pedido explícito do usuário.
- Preserve arquivos existentes, inclusive não rastreados. Não inicialize Git nem altere instalações globais como efeito colateral de uma tarefa.
- Biografia e preferências pertencem a Vitor Manoel. Não invente acontecimentos, datas, lugares, discos, jogos ou projetos pessoais. Mantenha placeholders claramente identificados.
- Siga a identidade documentada em [docs/VISUAL_IDENTITY.md](docs/VISUAL_IDENTITY.md). Uma skill não autoriza trocar a paleta, a fonte ou remover o índice de arquivo aprovado.
- Não crie skills substitutas nem aliases que se apresentem como skills ausentes. Consulte a disponibilidade em [docs/AGENT_SETUP.md](docs/AGENT_SETUP.md).

## Desenvolvimento e validação

- Preserve React, Vite e TypeScript/TSX (`strict`; `checkJs` para os módulos de lógica que permanecem `.js` por serem importados por testes e scripts Node). Não migre o stack sem pedido.
- Mudanças de capítulos ficam em `src/chapters/` (origin, influences e o cabeçalho comum). `src/styles/style.css` contém o baseline aprovado do Hero e estilos compartilhados; avalie seu alcance antes de editar.
- Sem 3D real, bibliotecas pesadas ou dependências sem necessidade demonstrada. Teclado, foco visível, responsividade e `prefers-reduced-motion` são requisitos.
- Antes de alterar código ou dependências, consulte `graphify-out/graph.json` com `graphify query`, `explain`, `path` ou `affected`, e confirme os achados nos arquivos atuais. O grafo não indexa CSS nesta versão.
- Atualize o grafo após mudanças estruturais ou de dependências, usando o fluxo do [README](README.md#grafo-estrutural). Alterações apenas em documentação não exigem regeneração; preserve a configuração de exclusões.
- Para mudanças técnicas, execute `npm.cmd run typecheck` e `npm.cmd run build`. Para mudanças de interface, teste os controles afetados, teclado, movimento reduzido e overflow; capture e examine 390 e 1440 px, comparando o Hero quando houver risco de impacto.
- Para documentação, valide links, imports de instruções, caminhos de skills e a preservação das fontes. Não alegue validação visual, acessibilidade completa ou descoberta em runtime sem executar a verificação correspondente.
- Registre a validação em `.taste-skill/` ou em um relatório específico, preservando os artefatos anteriores. `.taste-skill/` é histórico de design e QA, não um diretório de instalação de skills.
