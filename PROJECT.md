# PROJECT.md

Fonte canônica, neutra e permanente de contexto, arquitetura, regras e decisões deste projeto.
Ela deve ser compreensível por qualquer pessoa ou agente, sem depender de Claude, Codex ou outro
fornecedor. Foi conferida contra o código em 2026-08-17.

Não use este arquivo como changelog. Atualize-o somente quando mudar arquitetura, integração,
regra permanente, modelo de dados, restrição operacional ou comportamento relevante. Alterações
triviais devem ficar no histórico do Git.

## Mapa da documentação

- Este arquivo: visão do produto, arquitetura, invariantes e decisões permanentes.
- [supabase-schema.sql](supabase-schema.sql): fonte de verdade executável do schema e das políticas.
- [DEPLOY.md](DEPLOY.md): configuração de ambientes, deploy, cutover, rollback e tarefas agendadas.
- [docs/IA-AMBIENTES.md](docs/IA-AMBIENTES.md): política operacional única de IA real por ambiente.
- [docs/IA_BASELINE.md](docs/IA_BASELINE.md): baseline observacional da IA (cohort, consultas fixas de
  leitura, gate de fechamento e critérios de regressão), referência antes de qualquer troca de modelo.
- [INTEGRACAO_SOPHIA.md](INTEGRACAO_SOPHIA.md): contrato externo da integração Sophia.
- [MIGRATION_NEXT.md](MIGRATION_NEXT.md) e [BASELINE_ETAPA0.md](BASELINE_ETAPA0.md): histórico e
  contrato de paridade da migração para Next.js.
- [PROTOTIPOS_LOCAIS.md](PROTOTIPOS_LOCAIS.md): protótipos isolados e limites de alteração.
- [docs/GARIMPO_EM_CAMPO_SMOKE.md](docs/GARIMPO_EM_CAMPO_SMOKE.md): roteiro final de smoke manual do
  Garimpo em Campo (o módulo em si está em "Garimpo em Campo: contratos permanentes do módulo").
- [AGENTS.md](AGENTS.md): regras de trabalho para agentes; [CLAUDE.md](CLAUDE.md) é apenas a ponte
  de compatibilidade do Claude.

## O que é

"Angario" — um CRM/dashboard single-tenant-por-login para corretores de imóveis
acompanharem a **angariação (captação) de imóveis para locação**, do primeiro contato com o
proprietário até o imóvel locado. Toda a UI, strings, comentários e mensagens são em **português
do Brasil**.

Atualmente o isolamento por tenant utiliza `user_id`, compatível com o modelo vigente de uma conta
por imobiliária. Esse desenho não é o modelo definitivo para um SaaS multiusuário: se futuramente
uma imobiliária puder possuir múltiplos usuários, o domínio deverá evoluir para uma entidade
explícita de organização/imobiliária (`imobiliaria_id` ou equivalente), preservando separadamente a
autoria por usuário.

> **Migração concluída (2026-07).** O app era um site estático puro (`index.html` + `app.js` +
> `style.css`) e foi migrado para **Next.js (App Router) + TypeScript**, hoje na pasta
> [`web/`](web/). O app antigo foi removido. O histórico completo da migração — decisões, achados e
> pós-mortem — está em [MIGRATION_NEXT.md](MIGRATION_NEXT.md); a lista de correções que ficaram
> para depois da paridade está na **§15** daquele documento e continua valendo.

## Stack e estrutura

O que fica na **raiz** do repositório:

- [supabase-schema.sql](supabase-schema.sql) — schema completo do banco. Inclui dados da carteira
  (`imoveis`, `metas`, `agenda`, `abordagens`, `protocolos`, `user_config`), avaliações de imóveis,
  mensagens agendadas, Central/Radar, integrações protegidas e tabelas operacionais. As tabelas
  acessíveis pelo usuário
  têm RLS por `auth.uid() = user_id`; secrets e dados globais de operação permanecem sem políticas
  de cliente.
  Idempotente — pode ser re-rodado no SQL editor do Supabase. **É a fonte de verdade do schema.**
- `supabase/migrations/` — histórico versionado das migrations, espelho do ledger remoto de Production.
  Em setembro de 2026 houve uma divergência temporária entre o ledger remoto de migrations e os
  arquivos locais. A origem exata da alteração anterior do ledger não foi determinada. O histórico foi
  posteriormente reconciliado e validado, ficando com 52 migrations locais e 52 remotas, sem pendências
  no `db push --dry-run`.
- [DEPLOY.md](DEPLOY.md) — passo a passo de deploy (Supabase + Vercel com Root Directory `web`),
  runbook de cutover e rollback.
- [docs/IA-AMBIENTES.md](docs/IA-AMBIENTES.md) — fluxo autorizado de IA real em Local, Preview,
  CI, Codex e Production.
- [MIGRATION_NEXT.md](MIGRATION_NEXT.md) / [BASELINE_ETAPA0.md](BASELINE_ETAPA0.md) — guia da
  migração e o baseline numérico de paridade (contrato de aceitação das views).
- [INTEGRACAO_SOPHIA.md](INTEGRACAO_SOPHIA.md) — o contrato da integração com o Sistema Principal,
  escrito para a equipe do OUTRO sistema (não pressupõe acesso a este repositório). É documento
  voltado para fora: mudou payload, chave de casamento ou código de resposta em
  `api/sophia/eventos`, muda aqui junto.
- [scripts/seed-teste.mjs](scripts/seed-teste.mjs) — semeia a conta de teste no Supabase
  (idempotente; credenciais via `SEED_EMAIL`/`SEED_PASSWORD`). Ver §15 do MIGRATION_NEXT para um
  bug conhecido do re-seed em `user_config`.
- [PROTOTIPOS_LOCAIS.md](PROTOTIPOS_LOCAIS.md) — documenta `mapillary-facade-test`, experimento local
  pausado, ignorado pelo Git e proibido de ser movido, apagado ou integrado sem pedido explícito.

O aplicativo vive em **[`web/`](web/)** — Next 16 (App Router, Turbopack), TypeScript, sem Tailwind:

- **`web/app/`** — App Router. `layout.tsx` (raiz: monta `SessaoProvider` + `Toasts` + o
  `AplicadorTema` e o script inline do tema, importa o CSS
  do Leaflet e o `style.css`), `page.tsx` (tela de acesso e queda do link de recuperação de senha),
  páginas públicas de termos/privacidade e o grupo **`(painel)/`** com o shell autenticado. As views
  atuais incluem `home`, `dashboard`, `pipeline`, `metas`, `agenda`, `mensagens`, `respostas`,
  `insights`, `mapa`, `relatorios`, `protocolos`, `configuracoes`, `cerebro-ia`, `avaliacao`,
  `central-angariacao`, `investigador-imoveis` e `admin`. A antiga rota `roadmap` redireciona para o
  Início: configuração e saúde técnica das
  integrações e da IA pertencem à Administração; o `Cérebro da IA` é uma explicação visual do
  produto, não uma superfície operacional.
  As rotas de servidor vivem em **`app/api/`**: `whatsapp/*`, `ia`, `assistente`, `google/*`,
  `admin/*`, `sophia/eventos`, `central-angariacao/*`, `investigador-imoveis` e `cron/*`. Elas protegem secrets, executam
  integrações externas ou realizam trabalho privilegiado que não pode ficar no browser.
- **`web/app/style.css`** — o CSS do app antigo, dirigido por custom properties em `:root`. Não
  houve redesign: classes e paleta escura seguem as do app estático. As duas mudanças estruturais
  vieram com o **tema claro** — a paleta ganhou um segundo conjunto de valores e as cores que
  estavam escritas à mão no meio das regras (sombra, borda de acento, cor de status) viraram
  token, porque literal no meio da folha só serve a um tema. Ver "Cor sempre por token" nas
  convenções.
- **`web/lib/`** — núcleo sem UI (ver "Arquitetura" abaixo), persistência e stores. O cálculo puro
  não importa React/Next; código exclusivo do servidor fica em `lib/servidor/`, e o Assistente se
  divide entre `lib/assistente/` (contratos/cliente) e `lib/servidor/assistente/` (orquestração).
- **`web/components/`** — os componentes React por view e os modais.
- **`web/tests/`** — Vitest. Testes de caracterização, regressão, segurança estrutural e o baseline
  como teste executável.

Variáveis de ambiente: `NEXT_PUBLIC_SUPABASE_URL` e `NEXT_PUBLIC_SUPABASE_ANON_KEY`
(em `web/.env.local` localmente; nas configs do projeto na Vercel). A anon key é **pública por
design** — o isolamento é 100% RLS. Nenhum outro segredo entra no cliente.

## Rodar / testar localmente

Tudo dentro de `web/`:

```bash
cd web
npm install
npm run dev        # http://localhost:3000
npm test           # Vitest (testes de caracterização + baseline)
npx tsc --noEmit   # type-check
npm run lint       # ESLint (regras do projeto incluídas)
npm run build      # build de produção
```

Precisa de um projeto Supabase real (schema + `.env.local`) para auth e dados — não há modo
offline/mock. Para dados de teste, use o `seed-teste.mjs` da raiz.

`npm test` executa somente testes locais com mocks/fixtures. Ensaios pagos da OpenAI vivem fora da
árvore comum, em `web/tests-real-openai/`, e possuem um runner manual separado. Eles nunca carregam
`.env.local`: a chave e `ALLOW_REAL_OPENAI=1` precisam ser fornecidos deliberadamente por uma
pessoa em ambiente local. O único comando agregado é `npm run test:openai-real:PERIGOSO`; CI e
Codex são bloqueados independentemente dessa variável. Consulte a política operacional única em
[`docs/IA-AMBIENTES.md`](docs/IA-AMBIENTES.md).

> **Atenção — Next 16 tem breaking changes** vs. versões anteriores. Antes de escrever código de
> app, consultar os docs empacotados em `web/node_modules/next/dist/docs/` (aviso do
> `web/AGENTS.md`). Duas regras do React Compiler que já morderam durante a migração: **não** chamar
> `setState` dentro de `useEffect` (derive o valor) e **não** escrever em `ref.current` durante o
> render (faça no efeito).

## Arquitetura

A regra de ouro herdada do app antigo: **o núcleo de cálculo é a fonte única de verdade** — Dashboard,
Metas, Insights e Relatórios consomem as mesmas funções, então nunca divergem. O domínio puro vive
principalmente em `web/lib/calculo/` e **não importa React, Next, Supabase nem o store** — só tipos e
helpers de data. Código com efeitos fica nas fronteiras (`persistencia`, `mutacoes`, stores, rotas e
`lib/servidor`). É o que torna as regras testáveis sem infraestrutura.

### `web/lib/` — núcleo e dados

- **`constantes.ts`** — `STATUS_FLOW` (funil: Novo contato → … → Locado), `STATUS_TERMINAL_NEGATIVE`
  (Sem resposta / Perdido / Cancelado — saídas laterais, fora do funil), `TIPOS_IMOVEL`,
  `FORMAS_ABORDAGEM`, `ORIGENS_IMOVEL`, `MOTIVOS_PERDA`, `STATUS_COLORS`, `AGENDA_TYPES`,
  `RESULTADOS_TENTATIVA`, `STALE_DAYS_THRESHOLD`, `VERIFICACAO_DISPONIBILIDADE_DIAS`.
- **`datas.ts`** — **único módulo autorizado a usar `new Date`** (regra de ESLint). Datas circulam
  sempre como string ISO `YYYY-MM-DD`, manipuladas por `parseDate`/`daysBetween`/`addDaysISO`/
  `todayISO`/`weekRange`. `new Date` cru interpreta ISO como UTC e desloca o dia.
- **`formatadores.ts`** — `fmtMoney`, `fmtDate`, etc.
- **`tipos.ts`** — `Imovel`, `Meta`, `AgendaItem`, `Abordagem`, `Tentativa`, `UserConfig`,
  `StatusHistoryEntry`.
- **`configuracaoUsuario.ts`** + **`persistencia/cidadePadrao.ts`** — separam padrão do produto,
  preferências explícitas de `user_config`
  e catálogos inferidos dos dados da própria conta. Origens já presentes em `imoveis` e tipos já
  presentes em `agenda` reaparecem automaticamente nos seletores e no Foco do dia, mesmo quando
  vieram de importação; a inferência fica em memória e não transforma um dado histórico em
  preferência permanente. A cidade padrão segue o mesmo limite: `cidade_padrao` + `uf_padrao`
  explícitas vencem; sem elas, só há inferência quando todos os imóveis com cidade e UF válidas
  representam a mesma combinação normalizada. Ambiguidade devolve ausência de default, e a cidade
  inferida nunca é persistida como escolha do usuário nem restringe operação multi-cidade. Dados
  sensíveis ou contratuais (`dados_pagamento`, empresa e percentual de comissão) nunca são inferidos.
  Nos formulários de imóvel, pré-cadastro, avaliação, avistamento, endereço identificado, busca da
  Central e criação de mercado monitorado, essa resolução é somente um valor inicial: entidade,
  prefill, rascunho e endereço escolhido vencem, e uma resposta assíncrona nunca sobrescreve o que
  o usuário já alterou. Cidade e UF são aplicadas sempre como par; limpar ou trocar os campos
  continua permitido, e cada novo formulário pode reaplicar o default sem herdar o cadastro anterior.
  Mercado monitorado e cidade padrão continuam conceitos independentes: ao criar um mercado, o
  usuário pode optar explicitamente por persistir a mesma cidade/UF como padrão; criar ou excluir o
  mercado sem essa escolha não altera `user_config`.
- **`calculo/motor.ts`** — o motor: `dateEnteredStatus`, `currentStatusSince`, `isStale`,
  `foiAngariado`, `metricsForRange`, coortes mensais, tempo médio, etc.
- **`calculo/motor.ts` → `isStale` / `diasSemMovimento`** — **"parado" é ausência de MOVIMENTO,
  não de mudança de status.** `isStale` contava dias desde a última transição do funil, e isso
  bastava enquanto o app era cego para o que acontecia entre uma etapa e outra. Deixou de bastar
  com as tentativas registradas e as respostas chegando pelo webhook: **nada move o status
  sozinho** (a mesma causa que levou "Novo contato" para `FOLLOWUP_STATUS_ALVO`), então um imóvel
  levava follow-up ontem, o proprietário respondia hoje, e o card seguia cobrando "parado há 14
  dias". Foi caso real — o LD-55 em 28/07/2026, em que o filho passou o telefone do pai e o pai
  confirmou ser o proprietário, tudo gravado, e a tela ignorando os dois. Na carteira daquele dia,
  **11 dos 46 marcados como parados tinham tido contato** depois da última mudança de status; 2
  tinham resposta do próprio proprietário. Movimento são as **três** coisas que o app sabe datar —
  mudança de status, tentativa e resposta —, porque cada uma tapa o buraco das outras: o corretor
  que trabalha o lead sem mexer na etapa, e o proprietário que reage sem ninguém confirmar nada.
  Fora ficam a nota escrita à mão (não distingue ação de lembrete — quem registra ação é a
  tentativa) e a nota do **encerramento automático**, que nasce com o mesmo prefixo `wa:` e é o app
  falando, não o proprietário. **O funil não mudou**: `daysInCurrentStatus`, coortes e tempo médio
  seguem medindo etapa, que é a pergunta deles. Quem exibe a palavra "parado" tem que exibir
  `diasSemMovimento` junto — o número que marcou o selo; com dias no status, a linha diria "parado
  há 20 dias" sobre quem respondeu ontem.
  **Imóvel IMPORTADO não é imóvel parado** (`Imovel.importado` + `teveAtividadeAposImportacao`).
  Uma planilha traz datas de meses ou anos atrás, e elas são história, não inatividade: ninguém
  deixou o lead parado no painel, o painel é que acabou de conhecê-lo. Sem a marca, a carteira
  importada abre com tudo acusado — medido em 04/08/2026, quando a conta da supervisora recebeu
  583 captações de 2023 a 2026 e o Pipeline exibiu **581 selos de estagnação no primeiro acesso**.
  Card que nasce cheio ninguém lê, e é assim que a faixa de "imóvel parado" morreu no termômetro.
  A marca **não esconde para sempre**, e essa é a metade que importa: vale só até a primeira ação
  de verdade — tentativa registrada, resposta do proprietário ou mudança de status —, e aí o prazo
  religa. Senão ela viraria um jeito de esconder imóvel que não anda, que é o oposto do que o selo
  existe para fazer. A distinção usa a **data** da entrada de status, não a existência dela: a
  importação carimba o histórico com a data antiga da planilha e `aplicarMudancaDeStatus` carimba
  hoje, então comparar com `dataAngariacao` separa as duas sem guardar quando a importação rodou.
- **`calculo/motor.ts` → `conversaoCaptacao`** — as **duas taxas do painel**, e por que são duas.
  `metricsForRange` mede LOCAÇÃO (locados ÷ processos fechados): é a régua do dinheiro, e continua
  valendo. Só que o trabalho medido aqui termina uma etapa antes — no "sim" do proprietário —, e
  medir só locação num painel de captação erra duas vezes: a amostra fica minúscula (locação é o fim
  de um funil longo; na carteira real, 0 locações contra 8 angariações) e a atribuição fica errada
  (imóvel captado que não aluga por causa do preço não diz nada sobre a qualidade da captação). Por
  isso `conversaoCaptacao` tem a **mesma forma** da outra — taxa sobre desfechos DECIDIDOS, nunca
  sobre a carteira toda —, senão as duas não seriam comparáveis e esta despencaria a cada dia de
  prospecção bem-feita, já que lead em aberto não é derrota. Três regras que caem do invariante do
  `statusHistory`: **angariado-e-depois-perdido conta como angariado** (a captação foi ganha; a perda
  veio em outra etapa); **quem está em jogo fica fora da taxa** (é pendência, não fracasso); e é o
  **único lugar do motor que não pergunta só ao `foiAngariado`** — "Locado" conta como captação ganha
  mesmo sem a etapa no histórico, porque não se aluga o que não se captou, e sem a ressalva o
  desfecho mais positivo que existe cairia em "ainda em disputa". `imoveisAngariadosNoMes` segue
  exigindo a entrada no histórico, e deve: lá a pergunta é em que MÊS, e sem data não há resposta.
- **`calculo/projecao.ts`** — o eixo do **TEMPO** na meta. O card de meta sabia dividir e subtrair,
  mas não sabia que existe calendário: no dia 3 do mês dizia o mesmo que no dia 28, e "faltam 4" é
  tranquilidade no começo e emergência no fim. Responde as duas perguntas reais ("no meu ritmo, dá?"
  e "quanto por dia?"). O ritmo é medido em dias **úteis**, não corridos — captação é trabalho de
  horário comercial, e dividir por dias corridos mandaria o corretor trabalhar sábado. **Sem meta
  não há projeção** (projetar contra zero acusaria "meta atingida" em todo card vazio), e mês
  encerrado não projeta. Não conhece feriado, de propósito: feriado municipal varia por cidade e
  inventar um calendário seria pior que ignorá-lo — a consequência (projeção levemente otimista em
  semana de feriado) está assumida. Na UI, o total da projeção usa **piso, não arredondamento**:
  9,6 contra meta 10 viraria "o mês fecha em 10" num card marcado em amarelo por não bater a meta,
  com o texto contradizendo a cor.
- **`calculo/transcricao.ts`** (+ `app/api/whatsapp/_transcricao.ts`, que não é rota) — o áudio do
  proprietário vira TEXTO. O webhook gravava `[áudio]`, e `ehSoMidia` ainda os tirava das pendências
  da caixa — honesto (não havia o que ler) e cego: eram **43 das 149 respostas** da carteira em
  31/07/2026, 20 num imóvel só. **Foi MEDIDO antes de construído**, como o próprio projeto exige
  desde o fiasco da leitura de placa por foto: os 43 áudios reais transcritos primeiro, com 41
  acertos, 43/43 ainda disponíveis na Evolution e ~1,1 s cada. O conteúdo decidia negócio — um
  "Novo contato" cujo áudio dizia "vai desocupar esse mês, está disponível", uma negociação inteira
  de contrato, e um "não dá exclusividade, já está com outra imobiliária". Duas decisões que a
  medição tomou: **transcreve ANTES de gravar a nota** (a intenção era `after()`; com ele, um "já
  aluguei" em áudio não encerraria o registro e um "pode quinta às 10h" não viraria compromisso,
  porque classificação, encerramento e agenda já teriam rodado sobre `[áudio]` — e a demora é
  segura, já que reentrega da Evolution esbarra na duplicata de `registrar_nota_whatsapp`); e
  **retry é requisito, não polimento** — 11 das 43 falharam com HTTP 403 `model_not_found` e 9
  passaram na segunda tentativa, mesma chave e mesmo modelo (é limite de taxa disfarçado, por isso
  403 é retentável aqui). Falhar grava `[áudio]`, que é o comportamento de antes: nada interrompe a
  rota. Não transcreve foto nem vídeo — isso é o caminho de VISÃO, já medido e reprovado. O
  backfill dos que já estavam no banco é `scripts/backfill-transcricao.mjs` (idempotente, só toca
  nota cujo texto ainda é o marcador; rodado em 31/07/2026: 43/43).
- **`calculo/resultadoObservado.ts`** — o desfecho de uma tentativa **derivado do que o app viu**,
  em vez de perguntado. A tentativa criada no envio nasce `"sem-resposta"` marcada com
  `aguardandoResultado`, e a resposta a essa pergunta era sempre "o corretor, clicando". A conta
  disso apareceu em 31/07/2026: **77 conversas esperando confirmação, das quais 73 eram silêncio
  puro** — nenhuma mensagem do proprietário. Setenta e três cliques para afirmar à mão o que o app
  já observa (ele está ouvindo o webhook, e nada chegou); e como ninguém faz, o dado ficava
  eternamente "chute" e o ranking subestimava a resposta de **todos** os roteiros. Isto **não**
  afrouxa "a IA sugere, o corretor confirma": não há IA opinando. Chegou nota `wa:` depois da
  tentativa é FATO; não ter chegado nada é igualmente observável. O que continua sendo pergunta é a
  **categoria** de quem respondeu (agendou / vai retornar / recusou) — isso a conversa diz e o app
  não vê, e é só ali que o clique tem valor. Eram 4. Duas regras: **silêncio nunca é pendência**
  (cobrar "não respondeu" foi o que encheu o nudge), e **nada é gravado** — a derivação roda na
  leitura, então as ~200 tentativas antigas ficam resolvidas sem migração, um bug se conserta
  editando uma função, e a resposta que chegar amanhã muda o desfecho de ontem sozinha. O flag
  `aguardandoResultado` continua intocado no banco de propósito: `alvoPendente`, no webhook, precisa
  dele para saber em qual tentativa registrar a resposta que chega.
- **`calculo/rodadaDia.ts`** — o índice executável do dia, no topo da Início. Toda a maquinaria de
  lote já existia e morava no **Pipeline**, atrás de um clique, numa tela que se abre para procurar
  imóvel e não para começar o dia. Medido em 31/07/2026: **82 proprietários com uma única tentativa,
  parados há 7+ dias** — todos elegíveis para a segunda cutucada, contra 18 que já a haviam recebido
  na história inteira. Não é falta de ferramenta nem de disciplina: nada nunca disse quantos eram. E
  custa caro porque **a segunda mensagem converte melhor que a primeira** (~15% no lote de 21–23/07
  contra ~12,5% da abertura) — é a fonte de lead mais barata que existe aqui, sem garimpo nenhum.
  O número que faltava não é "82": é **"82, e cabem 20 por dia"** — os freios anti-spam fazem a fila
  DRENAR, e dia pulado é vaga que não volta. `diasParaVazar` fala da fila de HOJE e ignora quem entra
  amanhã, de propósito: não é previsão, e a decisão que informa ("vale abrir o lote hoje?") não muda
  com isso. A ordem é **de quem é a vez**, não quem tem mais fila — `agora` (o outro lado já agiu:
  resposta sem leitura, hora marcada) > `hoje` (iniciativa nossa com vaga limitada) > `quando-der`
  (o que arruma registro). Ordenar por volume inverteria isso todo dia, porque em captação o
  silêncio é sempre a categoria mais populosa — a armadilha que matou a faixa de "imóvel parado" no
  termômetro. Não é o termômetro: aquele lista PESSOAS por sinal, este lista FRENTES com fila.
  Nenhuma contagem daqui pode divergir da tela que a origina (há teste fixando isso contra o badge).
  A cota aparece como **duas rodadas assistidas de 10**, e não como um saldo abstrato de 20: no uso
  real até 18/08/2026, 7 dos 10 dias com lote pararam em dez envios ou menos, apesar de ainda haver
  fila e cota. A Início mostra somente a fila, a capacidade, o progresso e o botão da rodada; etapas
  da cadência, retorno acumulado e listas completas ficam nas ferramentas próprias para não
  transformar o começo do dia em relatório. Ao abrir a segunda rodada, o modal reaproveita na mesma
  aba os roteiros e textos revisados naquele dia; o rascunho expira na virada do dia e nunca
  altera a Abordagem permanente. Continuar segue exigindo confirmação humana — não há envio
  automático nem mudança nos freios anti-spam.
- **`calculo/relatorioCompleto.ts`** — o terceiro relatório, que mede o **TRABALHO** e não o
  desfecho. `relatorios.ts` (mensal/semanal) segue intacto: é a régua do dinheiro. O problema é que
  em captação o desfecho é raro e lento — em 31/07/2026, 177 imóveis, 12 angariados e **zero
  locados**, ou seja, o documento imprimia zeros enquanto 200 tentativas saíam e 20 proprietários
  respondiam. Quatro seções: esforço, respostas, perdas e fila. Três decisões de medição: a taxa de
  resposta é por **COORTE** (dos imóveis cuja PRIMEIRA tentativa caiu no período, quantos já
  responderam — inclusive depois do fim dele; a fotografia jogaria no denominador quem foi abordado
  dia 30 e não teve tempo); o desfecho é o de **HOJE**, com "ainda em disputa" como categoria
  exibida e não zero escondido; e **"Sem resposta" não é perda decidida**. Esta última nasceu de um
  erro real: contando os três terminais juntos, a seção 3 dava por perdidos os 29 imóveis que a
  seção 4 mandava trabalhar hoje, e diluía "chegamos tarde" de **58% para 37%**, porque silêncio não
  tem `motivoPerda` e virava o maior balde da tela. A seção 4 reusa `rodadaDia` — relatório e Início
  não podem discordar sobre quantos esperam — e é sempre a fila de HOJE, mesmo com mês passado
  selecionado: a elegibilidade do follow-up conta a partir da data atual, e reconstruí-la exigiria o
  estado do banco naquele dia. A tela avisa quando o mês não é o corrente.
  **A seção 3 também separa a fase da perda**, e pelo mesmo motivo: perder a locação de um imóvel
  que JÁ foi angariado (o não exclusivo que a concorrente alugou, ou o proprietário fechando direto)
  não é "chegamos tarde" — chegamos, e ganhamos. É o motivo `MOTIVO_PERDA_LOCADO_FORA` e o balde
  `MOTIVOS_PERDA_POS_CAPTACAO`; sem ele, cada captação perdida piorava o número que existe para
  diagnosticar o GARIMPO, e o documento se contradizia com a `conversaoCaptacao`, que já lê esse
  imóvel como angariado. Quem separa as duas é `motivoPerdaPelaFase`, no **motor**: "já aluguei" é a
  mesma frase nas duas situações, e quem sabe a diferença é o `statusHistory`.
  **Ela roda na LEITURA, e é aí que ganha o caso real.** Nasceu no webhook (a IA lê uma frase solta
  e não sabe onde o imóvel está no funil), mas o caminho que a carteira usou foi o outro: o LD-123
  foi encerrado À MÃO, no seletor do cadastro, onde os dois rótulos de "chegamos tarde" continuam
  disponíveis e são os que mais se parecem com o que o proprietário escreveu. Corrigindo só na
  escrita, o relatório erraria pelo caminho mais comum e o que já está gravado exigiria migração;
  derivando na leitura, o clique errado de ontem sai certo no documento de hoje — a disciplina de
  `resultadoObservado.ts`. O webhook segue corrigindo também na escrita, e deve: lá o motivo vai
  para o banco e aparece no cadastro, e gravar "chegamos tarde" num imóvel captado mostraria ao
  corretor um rótulo que contradiz a própria tela.
  A regra vive de **três listas concordando sobre a mesma string** e nenhuma importa a outra
  (`MOTIVOS_QUE_DEPENDEM_DA_FASE`, `MOTIVOS_PERDA_IA`, `MOTIVOS_CHEGAMOS_TARDE`): reescrever um
  rótulo desligaria a correção sem erro de compilação, então há teste amarrando as três.
- **`calculo/importacao.ts`** — trazer a carteira de uma planilha. O `csv.ts` só EXPORTA; isto é o
  caminho de volta, para o corretor que chega com 200 imóveis numa planilha e hoje digitaria um a
  um. **O risco que dá forma ao módulo não é o parse** — é o que uma importação em massa faz com o
  resto do sistema, que é exatamente o motivo de a extensão de navegador ter sido descartada em
  27/07/2026: registro sem endereço não geocodifica, some do mapa, é invisível para a duplicidade e
  **mesmo assim** ocupa linha no pipeline disparando `isStale` todo dia. Daí endereço ser
  obrigatório e a linha sem ele ser recusada, em vez de entrar pela metade. Quatro regras:
  **tudo entra como "Novo contato"** (um "Locado" importado somaria à conversão, à comissão e à meta
  um negócio que nunca aconteceu aqui — mesma regra da unidade desdobrada); **o `statusHistory`
  nasce VAZIO**, porque importar não é transição e o motor já cai em `dataAngariacao` quando o
  histórico está vazio; **a data vem da planilha quando existe**, senão `imoveisContatadosNoMes`
  (que conta por `dataAngariacao`) anunciaria "200 contatados este mês" sobre imóveis de meses
  atrás; e **telefone ilegível não derruba a linha, mas não entra** — imóvel sem telefone é
  trabalhável, com telefone errado manda mensagem para um estranho. A duplicata é checada duas
  vezes, contra a carteira **e dentro do próprio arquivo**, porque planilha de verdade tem linha
  repetida. Datas são lidas por manipulação de string (nunca `new Date`): `new Date("10/07/2026")`
  entende mês/dia e joga um imóvel de julho para outubro, silenciosa e plausivelmente.
  O mesmo modal aceita o PDF **Imóveis Angariados** do CasaSoft. O arquivo vai a uma rota
  autenticada, limitada a 5 MB, é lido apenas em memória e volta como CSV interno para atravessar
  exatamente a mesma prévia e as mesmas travas acima. A extração usa as operações de texto com
  coordenadas, não o texto corrido do PDF.js: no relatório real, endereço e bairro encostam e o
  extrator comum produz strings como `AP 304CONJUNTO...`, perdendo a fronteira da coluna. O total
  lido precisa coincidir com `Total de registros` antes de a prévia aparecer. A coluna Aluguel do
  relatório representa 120% do aluguel-base guardado pelo app; a conversão divide por 1,2, contrato
  confirmado pelos imóveis que já existiam na conta. Referência CRM, unidade/bloco, responsável,
  quartos e garagem são preservados; áreas e suítes, que ainda não têm coluna em `imoveis`, ficam
  nas observações.
- **`calculo/solicitacaoAngariacao.ts`** (+ `lib/documentoDocx.ts`, que zipa) — o documento que
  COBRA a comissão, gerado no fim do funil. Quando a captação vira contrato, o corretor manda ao
  financeiro da imobiliária uma "Solicitação de recebimento de angariação de locação", e até aqui
  ela era digitada à mão no Word, uma por locação, recopiando do painel o endereço, as referências
  e o valor. O erro que o gerador evita não é a digitação em geral: é o **endereço sem a unidade**
  (num edifício, "Rua X, 150" não identifica contrato nenhum) e o valor recopiado errado — os dois
  campos que decidem para qual contrato o dinheiro vai. Sai em `.docx` de verdade (o formato que o
  financeiro já recebe) e em texto puro, para colar no WhatsApp.
  Três decisões: a **REF INQUILINO é derivada, e o número tem significado** — ela é
  `<REF PROP>.<NN>`, onde NN é a vez em que o imóvel foi locado (01 = primeiro locatário, 02 =
  segundo), coisa que o `statusHistory` sabe contar, com piso de 1 porque histórico vazio é locação
  fora do app e não ausência de locação; **nada é gravado** (o documento se monta na leitura, a
  disciplina de `resultadoObservado.ts`, então a solicitação de um contrato antigo sai igual à de
  hoje e um acerto de formatação é a edição de uma função); e **uma estrutura só alimenta as três
  saídas** (`linhasSolicitacao` gera o .docx, o texto e a prévia da tela, senão o que o corretor
  confere divergiria do que o financeiro abre, e a divergência só apareceria numa cobrança errada).
  O `.docx` é montado como OOXML à mão porque a fidelidade ao formulário que o financeiro reconhece
  é o ponto; o XML é texto puro e testável, e só o zip (JSZip, por import dinâmico) toca o browser.
  A conta/PIX mora em `user_config.dados_pagamento`, e não no imóvel: é dado do CORRETOR, igual em
  toda solicitação, e um dígito errado manda o dinheiro para outra pessoa. A entrada é o imóvel
  **Locado** (drawer do Pipeline e bloco Comissão do cadastro) — oferecê-la antes convidaria a
  pedir pagamento de uma locação que ainda não existe. A observação padrão diz "via <origem>" e não
  "pelo <origem>": nenhum dado do painel sabe o gênero de um rótulo que o próprio corretor
  cadastrou, e o artigo fixo produzia "pelo Redes sociais".
  **O valor da solicitação NÃO é o aluguel anunciado, e essa é a regra mais fácil de errar aqui.**
  A imobiliária roda uma campanha em que o proprietário define o que quer receber (`valorAluguel`,
  o que vai ao anúncio) e quem paga atrasado paga um acréscimo (`valorAluguelAtraso`). A angariação
  é cobrada sobre o valor **com** o acréscimo: no imóvel da Rua José Francisco Pereira, 800, o
  anúncio é R$ 1.600,00 e a solicitação diz "R$ 1.920,00 – 20% R$ 384,00". São duas contas sobre o
  mesmo contrato, e trocá-las erra o pedido de pagamento em ~20%. Por isso o campo em
  `CamposSolicitacao` chama-se `valorBase` e não `valorAluguel` — o nome antigo era o do OUTRO
  valor, e alimentá-lo por baixo deixaria tudo compilando com o documento errado; quem resolve qual
  dos dois é `valorBaseDaSolicitacao`, num lugar só, para o .docx, o texto e a prévia não poderem
  divergir. Sem valor de atraso gravado cai no aluguel, que é o caso do imóvel fora da campanha.
  **O acréscimo é GUARDADO, nunca derivado por ×1,2**: medido na carteira real, ele é 20% em 278 de
  279 imóveis e **21,6% em um** (ref 02256.001) — derivar poria R$ 1.266,67 onde o certo é
  R$ 1.250,00. E o CRM exporta o valor CHEIO na coluna "Valor do Aluguel", o que já fez 147 imóveis
  entrarem com o valor de atraso no campo do anúncio, inflando a carteira em R$ 47 mil: ao importar
  de lá, o que vale como aluguel é o "Aluguel Líquido".
- **Repasses previstos e recebimentos** — o documento acima continua sendo uma saída de cobrança,
  mas a obrigação financeira agora é persistida separadamente. `politicas_repasse` guarda as regras
  configuráveis da conta; `locacoes` representa cada ocorrência de locação do imóvel; e `repasses`
  guarda a previsão e, posteriormente, o recebimento real. A cardinalidade é **uma locação para zero
  ou um repasse**, nunca um repasse permanente por imóvel: após o imóvel sair de `Locado`, um novo
  ciclo legítimo recebe `numero_ciclo` seguinte e pode gerar outra obrigação.
  A fonte única de datas é `private.calcular_datas_repasse`, usada tanto pelo RPC de prévia quanto
  pelo RPC de confirmação. Para `mes_seguinte`, a data sempre parte do primeiro dia do mês seguinte;
  dias 29, 30 e 31 inexistentes são reduzidos deterministicamente ao último dia daquele mês. Dias
  úteis significam segunda a sexta. Feriados permanecem em `manter` até existir um calendário
  confiável por localidade — o sistema não embute uma lista nacional aproximada.
  `locar_imoveis_em_lote` valida política, tenant, estado e todos os imóveis antes de escrever; na
  mesma transação cria ocorrências e repasses pendentes, atualiza `status`/`locado_em`, deixa o trigger
  normal registrar `statusHistory` com o usuário autenticado e encerra lembretes de disponibilidade.
  O UUID da confirmação torna retries idempotentes, e `repasses.locacao_id unique` impede duplicar a
  obrigação de uma ocorrência. `receber_repasses_em_lote` faz o mesmo para recebimentos e sincroniza
  apenas os campos legados `comissao_recebida`/`comissao_recebida_data`; não calcula nem inventa valor.
  Cada repasse leva `politica_snapshot` imutável, além de `primeiro_vencimento` e `data_prevista`, para
  que editar a política só afete novas locações. Registros antigos permanecem exclusivamente no
  modelo legado e não recebem política retrospectiva inventada.
  As tabelas têm RLS por `user_id`. Os ledgers `locacoes` e `repasses` são somente leitura direta para
  `authenticated`; as escritas passam pelos RPCs transacionais `security definer`, com `search_path`
  vazio, `auth.uid()` obrigatório e filtros explícitos de tenant. Gatilhos conferem também a
  consistência de tenant entre política, imóvel, locação e repasse, inclusive para futuras escritas
  privilegiadas.
- **`calculo/filtros.ts`** — filtro/ordenação do Pipeline (parte pura), e o corte entre a carteira
  ATIVA e o que saiu dela. `PipelineViewMode` tem três modos, não dois: além de Lista e Kanban,
  **`retirados`** — o imóvel que o proprietário tirou (`Imovel.retirado`). Não é "Perdido", e a
  diferença importa: ali a captação falhou, aqui ela foi **ganha e depois encerrada**, e o motivo
  nem sempre é conhecido — o CRM da imobiliária registra só "RETIROU", que tanto cobre "locou por
  conta própria" quanto "tirou da imobiliária". Forçá-lo em "Locado" somaria comissão e faturamento
  de um contrato que não é nosso; em "Perdido", diria que a captação falhou.
  O corte mora **no filtro, não na tela**: retirado sai de Lista e Kanban e só aparece na própria
  aba, para o contador "X de Y", o quadro e a tabela concordarem sem cada um lembrar da regra.
  Deixá-lo nas três abas transformaria a aba num filtro decorativo — a carteira continuaria
  anunciando como em jogo o que já saiu (na conta da supervisora, 189 de 640 em 05/08/2026).
  A marca é **campo**, não texto: ela nasce da coluna RECEBIMENTO do CRM na importação, e uma
  busca por "RETIROU" dentro de `observacoes` morreria na primeira edição da observação — além de
  nunca poder marcar imóvel novo.
  **Quando e por quê (Retirados, Fase C / C1).** Três colunas guardam a retirada:
  `retiradoEm` (dia de Brasília; `null` = não se sabe), `retiradoMotivo` (lista fechada
  `MOTIVOS_RETIRADA`, em `constantes.ts`; `null` = "Não informado") e `retiradoObservacao`
  (obrigatória quando o motivo é "outro"). O banco carimba o dia de hoje só na transição real
  para retirado (UPDATE de `false` para `true` sem data); um imóvel inserido já retirado, ou um
  retirado antigo editado, continua com a data `null`, porque `null` é "data histórica
  desconhecida" e o banco não fabrica data (decisão D5A). Apaga os três ao reativar e recusa dado de retirada em imóvel da carteira
  (`20261002210000_retirada_data_motivo.sql`). O `toDbImovel` **nunca** manda essas colunas: o
  upsert do cadastro grava a linha inteira e apagaria o que a retirada guardou. Daqui em diante,
  imóvel **captado** que sai da carteira vira retirado, e não Perdido (lead nunca angariado
  continua Perdido): C2 pede o motivo no "Retirar da carteira", C3 leva a retirada ao relatório,
  C4 faz a IA retirar em vez de encerrar, C5 converte os Perdidos antigos de imóvel captado.
  **A janela de retirada (C2).** "Retirar da carteira" abre `ModalRetirada` (modo `criar`), que
  pede o motivo (obrigatório, nenhum pré-selecionado), a data (padrão hoje em Brasília pelo
  `dataOperacionalDeTimestamp`, nunca o `todayISO` em UTC, que depois das 21h já é amanhã; data
  futura recusada) e a observação (obrigatória em "outro", até 1000 caracteres contados como o
  `char_length` do banco). "Editar retirada" abre a mesma janela no modo `editar` para um imóvel
  já retirado: ali motivo e data podem continuar não informados, e uma data que ninguém sabe nunca
  vira hoje. As regras moram em `calculo/retiradaCarteira.ts`; só o `ModalImovel` abre a janela,
  pela ação explícita `abrirRetirada`. Retirar e reativar escrevem também uma nota no histórico de
  interações (a reativação registra a retirada que o banco apaga), e por isso a gravação é UM
  update condicional sobre o retrato lido do banco logo antes: `retirado` no estado de origem e
  `updated_at` igual à versão lida. O `trg_imoveis_updated_at` carimba `now()` em todo update de
  `imoveis` (nota do webhook, nota manual, tentativa, cadastro), então uma escrita no meio faz o
  update não casar linha: nada é aplicado, nenhuma nota alheia se perde, e a janela pede para
  recarregar ("O imóvel mudou enquanto a janela estava aberta"). Corrigir a retirada escreve só as
  três colunas, e só com o imóvel ainda retirado. O banco continua aceitando `{ retirado: true }`
  sozinho (uma aba aberta com a versão antiga): data de hoje, motivo `null`.
  **Relatório de imóveis atualmente retirados (C3).** A quarta aba de `/relatorios`, Retirados,
  apresenta uma fotografia de `retirado === true`, sem exigir status ou histórico de Angariado.
  O núcleo puro `calculo/relatorioRetirados.ts` combina motivo e data por AND: todos os períodos
  (padrão), intervalo inclusivo ou data não informada; motivos vêm de `MOTIVOS_RETIRADA`, com
  "Não informado" para a ausência. Data desconhecida não pertence a um intervalo e nenhum campo
  de cadastro, status, histórico ou nota pode substituí-la. Tabela, total, quantidade sem data,
  distribuição por motivo e CSV usam o mesmo conjunto filtrado; os três dados da retirada ausentes
  aparecem como "Não informado". O documento reusa a impressão do navegador e registra os filtros
  e o recorte. Reativados ficam fora e uma nova retirada usa somente os dados atuais: as colunas
  apagadas na reativação não constituem um histórico completo de eventos. Mensal, Semanal,
  Completo, seus indicadores e seus CSVs conservam os contratos existentes. Não há consulta,
  escrita, migration ou mudança de mapeador específica do relatório.
  **Retirada automática pelo webhook (C4).** Quando a classificação de resposta no webhook do
  WhatsApp encontra um motivo terminal da lista fechada (`MOTIVOS_PERDA_IA`), `encerramentoPorResposta`
  consulta `podeRetirarDaCarteira` (a mesma régua da UI: status em `DISPONIBILIDADE_STATUS_ALVO` e
  `captacaoGanha`). Se o imóvel já foi captado, o webhook marca `retirado = true`, `retirado_em`
  no dia civil de Brasília (`dataOperacionalDeTimestamp`), `retirado_motivo` da lista fechada
  (`motivoRetiradaPorResposta`) e `retirado_observacao` obrigatória quando `"outro"`, preservando
  `status` e `status_history` intactos, sob a mesma guarda de escrita `.not("retirado", "is", true)`
  e com a nota explicativa `wa:<id>:encerrado`. Leads ainda não captados mantêm o encerramento
  como `"Perdido"` e imóveis já retirados continuam imutáveis (B0).
  **Migração histórica por conta (C5).** O runbook parametrizado
  `supabase/scripts/retirados-c5-migrar-perdidos-captados.sql` converte, em transação única e
  idempotente (fail-closed por e-mail de conta), imóveis antigos com `status = 'Perdido'` que já
  passaram por `Angariado` ou `Autorização assinada` para `retirado = true`, restaurando o último
  status de carteira, removendo apenas o `'Perdido'` final do `status_history`, preservando a data
  original em `retirado_em` e mapeando `motivo_perda` para a lista fechada C1 com nota de auditoria
  `c5:migracao-retirado`.
  **Arquivamento de leads não angariados (`Imovel.arquivado` / `arquivadoEm`).** Segue o mesmo
  princípio de marca separada de `status`: `arquivado` (`20261130120000_imoveis_arquivado.sql`,
  regras em `calculo/arquivamentoCarteira.ts`) tira leads que nunca chegaram a `Angariado`,
  `Autorização assinada`, `Publicado` ou `Locado` (e que não estão `retirado`) do Pipeline ativo,
  do follow-up, da estagnação e do termômetro sem apagar do banco e sem alterar `status` nem
  `statusHistory`. O `toDbImovel` nunca envia `arquivado`/`arquivado_em`. Se um lead arquivado
  responder no WhatsApp, a mensagem é registrada normalmente sem reativar nem encerrar
  automaticamente, com aviso visível de "lead arquivado respondeu". O Assistente também pode
  preparar o arquivamento em lote (`arquivar_leads_em_lote`, alto risco com confirmação explícita
  e revalidação no banco).
  **A busca é insensível a ACENTO** (`semAcento`), e os dois lados passam por ela — normalizar só o
  que o usuário digita não resolveria: "Jose" tem que achar "José" no dado gravado. A normalização
  vale só para PESQUISAR; o cadastro continua guardando e exibindo "Rua José Francisco Pereira",
  porque corrigir digitação corrompendo o endereço é pior que o problema. A faixa dos diacríticos
  vai por escape, e não pelos caracteres em si, pelo motivo do `normalizarCabecalho` da importação:
  eles são invisíveis no editor e um salvamento noutra codificação os perderia sem ninguém ver.
  As colunas filtráveis incluem **`unidade`, `bloco` e `telefone`**. As duas primeiras reusam os
  campos que já existem no cadastro — sem elas a Lista mostra dezenas de linhas idênticas de "Rua
  André Gallo, 101", que é a carteira de quem trabalha com apartamento. A de telefone é derivada
  (`temTelefone`) e devolve sempre um dos dois rótulos, nunca vazio: "sem número" é um estado que
  se filtra, não a ausência de dado que viraria "(vazio)". Ao acrescentar coluna aqui, lembre que
  `setViewMode` (em `uiPipeline.ts`) copia os filtros campo a campo — esquecer a nova ali faz o
  filtro sumir ao trocar de aba, sem erro — e que as larguras da Lista são fixadas por `nth-child`
  no `style.css`, então inserir coluna no meio desloca todas as seguintes. `pipeline-colunas.test.ts`
  falha quando cabeçalho, linha e CSS discordam sobre quantas colunas existem. Também falha se a
  soma das colunas fixas + 240px mínimos para o Endereço passar do `min-width` da tabela (hoje
  1370 + 240 = 1610px); ao alargar ou criar coluna, suba o `min-width` junto. Abaixo dele a
  tabela rola na horizontal, o que é esperado.
  O filtro **Identificação dos imóveis** escolhe o rótulo destacado nos cards, na primeira coluna e
  no drawer: código interno ou referência do CRM. A referência só é elegível depois da captação
  (`Angariado`/etapas posteriores ou histórico equivalente); antes disso o código interno permanece
  como fallback, porque o imóvel ainda não existe no CRM da imobiliária. Se o identificador escolhido
  estiver vazio, o outro é exibido para nenhuma linha ficar anônima.
- **`calculo/dashboard.ts` · `insights.ts` · `relatorios.ts` · `agenda.ts`** — as métricas de cada
  view, extraídas da montagem de HTML antiga sem alterar nenhuma fórmula. **Duas exceções assinadas**
  no [BASELINE_ETAPA0.md](BASELINE_ETAPA0.md): a conversão do relatório (achado A3) e os rankings dos
  Insights, que passaram a medir angariação em vez de locação (ver `conversaoCaptacao` acima).
  Ao mexer em fórmula aqui, a divergência tem que ficar registrada lá **e** no teste do baseline.
- **`calculo/agenda.ts` → `separarPorHorario`** — parte o dia em **dois modos de trabalho**:
  `comHora` (faixa cronológica) e `semHora` (checklist do dia). Misturados, a visita das 10h vira
  mais uma linha no meio de sete follow-ups, e a lista de tarefas ganha uma ordem que não significa
  nada. Os rótulos dos blocos só aparecem quando existem os DOIS — com um tipo só, seriam ruído.
  Hora vazia, `null` e `"  "` caem todas em `semHora`: o modal grava `null`, mas dado antigo tem
  `""`, e um item sem horário na faixa cronológica é uma linha fantasma.
- **`calculo/canais.ts` · `abordagens.ts`** — features da pós-migração (sem oráculo do app antigo),
  os **dois eixos da captação**: `canais` mede a ORIGEM do imóvel (onde a oportunidade foi achada);
  `abordagens` mede o ROTEIRO usado no contato (o que se diz). Não confundir com a
  `formaAbordagem` do imóvel, que é o CANAL. Ver "Abordagens e tentativas" abaixo.
  **Ressalva que o cálculo não tem como corrigir: as taxas de `canais` NÃO são comparáveis entre
  canais**, porque o momento do cadastro muda por canal. Onde o corretor aborda pelo chat do portal
  (OLX, Marketplace, redes sociais) ele só cadastra depois que o proprietário responde e passa o
  telefone — os ignorados e os que recusaram nunca entram na base. Onde é preciso cadastrar ANTES
  para trabalhar o lead (garimpo em site, Copel, placa, porta a porta), os fracassos entram todos.
  A tela acaba comparando finalistas com populações inteiras. Medido em 27/07/2026: a tela dizia
  60% para OLX contra 5% para garimpo em site; com o denominador real (76 abordagens de OLX em três
  meses, contadas na mão) dá **3,9% contra 3,2% — praticamente iguais**. Ao mexer aqui, ou ao usar
  esses números para recomendar qualquer coisa, **confira primeiro se o canal cadastra antes ou
  depois do contato**. Taxa boa demais é sintoma disso, não de canal bom.
  Por isso o Dashboard não mostra uma taxa para escolher portal: o ranking "Portais que mais geram
  angariações" usa somente a contagem absoluta de imóveis da carteira que chegaram a `Angariado`,
  sem dividir por leads, tentativas ou abordagens. A série mensal duplicada saiu dali porque o
  gráfico vizinho já exibe angariados junto dos locados.
- **`calculo/followup.ts`** — elegibilidade e texto do follow-up em lote (os freios que impedem
  o disparo em rajada). A fila que executa é `filaFollowUp.ts`. Ver "Follow-up em lote" abaixo.
- **`calculo/evidenciaDisponibilidade.ts` · `contextoProprietario.ts`** — evidência temporal de
  disponibilidade de um imóvel e o contexto do proprietário com vários imóveis. Só fatos
  estruturados contam: tentativa com resultado `agendou` (confirmado por pessoa) e compromisso
  `Visita` com o código determinístico `visita_confirmada_pelo_proprietario` são evidência
  positiva; `retirado`, "Locado", "Perdido" e "Cancelado" no estado atual são evidência negativa.
  Visita classificada só pela IA (`prazo_combinado_na_resposta`), visita criada à mão, lembrete
  concluído (o `done` também nasce do envio do lote), mensagem pendente, texto livre e ausência de
  negativa não são evidência; visita não realizada não retira a evidência da combinação. Cada
  evidência carrega o instante do registro (tentativa `data`, `created_at` do compromisso, data da
  transição de status) no datetime civil operacional; a comparação usa a precisão mais grossa dos
  dois lados e empate entre sinais opostos é `conflitante`, nunca desempate silencioso. A
  identidade do proprietário é o par conta + telefone canônico (a mesma chave do webhook e da
  Sophia), nunca o nome; os estados dos imóveis de um mesmo dono permanecem independentes e o
  módulo apenas detecta verificações pendentes repetidas para a mesma pessoa. Nenhum dos dois
  módulos lê banco, cancela, reagenda ou aplica a cadência de 60 dias: isso pertence ao worker e
  às funções de transição que os consomem.
- **`calculo/conquistasDoMes.ts`** — o que se move ENQUANTO o mês corre, e o terceiro recorte do
  reconhecimento. Nasceu de um sintoma que o corretor descreveu melhor que qualquer métrica: "quando
  o mês vira, as conquistas não viram junto". Ele tinha razão — em 03/08/2026 a grade de medalhas
  estava congelada (13 angariações no total, todas de julho, próximo degrau em 25, locação parada em
  "0 de 1"), e entre 31/07 e 01/08 não mudava um pixel. Tela de progresso que não se move deixa de
  ser lida, que é o mesmo fim da faixa de "imóvel parado" no termômetro.
  **Mede ESFORÇO, não desfecho**, e isso não é preferência: fazer os desafios do mês medirem
  angariação os deixaria quase tão parados quanto as medalhas (13 em julho INTEIRO), porque em
  captação o desfecho é raro e lento — a mesma razão de `relatorioCompleto.ts` ter uma seção só para
  esforço. O que anda todo dia é tentativa enviada, proprietário respondendo e dia útil trabalhado.
  **Os alvos saíram da MEDIÇÃO** (julho/2026: 209 tentativas, 26 proprietários distintos
  respondendo, 16 dias úteis seguidos com atividade): cada escada tem o primeiro degrau caindo na
  primeira semana e o topo pouco acima do melhor mês observado. Alvo inventado erra dos dois lados —
  alto demais nunca acende, baixo demais acende no dia 2 e a tela volta a ficar parada, que é o
  problema que o módulo existe para resolver. Foi por isso que o topo da constância subiu de 15 para
  21 ao ser conferido contra a carteira: com 15 ele **nasceria conquistado**.
  Três regras: **respostas conta PROPRIETÁRIOS, não mensagens** (um dono mandou 64 sozinho em julho;
  contar mensagem encheria a barra por causa de uma conversa — a mesma unidade da caixa de
  respostas); **a constância ATRAVESSA o mês**, sozinha entre as quatro, porque zerar dia 1º diria
  "1" a quem trabalhou vinte dias seguidos, e constância medida em pedaços de calendário não é
  constância; e **o dia de hoje não conta contra** até somar, senão às 9h da manhã a sequência de
  dezesseis dias morreria por o corretor ter acordado cedo. Sem meta definida o desafio de meta não
  aparece, pela razão de `projecao.ts` (contra meta zero, todo card nasce "concluído").
- **`calculo/gamificacao.ts` · `celebracao.ts`** — o reconhecimento do progresso, em dois recortes
  que não se misturam: `gamificacao` são as **medalhas** (o acumulado, consultável a qualquer hora
  na view de Metas); `celebracao` é o **instante** — o card de parabéns que aparece quando um imóvel
  chega em "Angariado" ou quando a meta do mês fecha, e some depois. Ambos derivam do
  `statusHistory` e das metas já persistidas: **nenhum estado novo no banco**. A regra da
  `celebracao` é comemorar o **cruzamento**, nunca o estado — reeditar um imóvel que já era
  angariado não recomemora, senão corrigir um telefone jogaria confete na tela e o parabéns viraria
  ruído. Quem dispara é o `salvarImovel`; o card mora em `components/painel/Celebracao.tsx` e no
  store `lib/celebracao.ts`, **fora do `uiModal`** — o salvamento termina fechando o modal, e no
  mesmo store esse `fecharModal()` apagaria a festa no instante em que ela nasce.
- **`calculo/desdobramento.ts`** — um espaço captado que vira várias unidades (o galpão que o
  proprietário aceita dividir em salas). Ver "Desdobramento" abaixo.
- **`calculo/sistemaPrincipal.ts`** — a ponte com o **Sistema Principal (Sophia)**: ler o evento,
  achar a angariação, aplicar. Também os sete indicadores "da assinatura ao pagamento" do
  Dashboard, que contam a CARTEIRA e não a captação (uma sala desdobrada não é angariação nova, mas
  tem contrato e comissão próprios — e é dinheiro que esta seção mede), e a leitura do log para a
  tela de auditoria (`linhaDoHistorico`). Ver "As rotas de servidor → `api/sophia/eventos`"
  adiante, que é onde estão as decisões. O contrato para quem integra do outro lado está em
  [INTEGRACAO_SOPHIA.md](INTEGRACAO_SOPHIA.md) — **ao mexer em payload, casamento ou código de
  resposta, aquele documento tem que mudar junto**: ele é escrito para quem não lê este código, e
  desatualizado ele não é incompleto, é errado.
- **`calculo/timeline.ts`** — a evolução do imóvel numa lista só, do cadastro ao pagamento da
  comissão. Para registros legados, deriva de `dataAngariacao`, do `statusHistory` e dos campos que a
  integração carimba; locações novas acrescentam os marcos persistidos de previsão e recebimento de
  `repasses`, sem duplicar a comissão legada. Quatro decisões:
  **tentativa e resposta ficam de FORA** (na carteira real há imóvel com 74 mensagens e outro com 3
  tentativas; misturar isso com os quatro marcos faria o marco virar agulha em palheiro — a
  reincidência exata do que matou a faixa de "imóvel parado" no termômetro, e por isso a lista é de
  MARCOS, coisas que aconteceram uma vez e mudaram o estado do negócio); **a data do FATO vence a
  data em que o painel soube** (o `statusHistory` guarda quando o evento chegou, `autorizacaoAssinadaEm`
  guarda quando o proprietário assinou, e as duas divergem sempre que a integração é religada
  depois do fim de semana — uma linha do tempo com a data do nosso servidor conta a história errada);
  **cada ciclo de locação usa sua própria `data_locacao`**, porque `imoveis.locado_em` guarda apenas
  a ocorrência mais recente; e **a assinatura aparece UMA vez**, embora exista em três lugares ao mesmo tempo (etapa do funil,
  campo e nota `sophia:`) — daí a nota nem ser consultada ali, e o campo entrar só como correção da
  data da etapa que já existe.
- **`calculo/temperatura.ts`** — o **termômetro do proprietário**: de quem correr atrás hoje,
  do que já está na carteira. É a outra metade da manhã que o `planoDia` não responde (aquele diz
  ONDE prospectar; este, QUEM chamar). Ordena por **faixa** de sinal — compromisso vencido >
  agendou > vai retornar > respondeu > lead nunca contatado —, e cada linha carrega o
  `motivo` já escrito: faixa explicável, e não nota contínua, porque uma ordem em que o corretor
  não consegue concordar com o critério vira uma lista que ele para de ler.
  **Não há faixa de "imóvel parado", e tirá-la foi a correção mais importante daqui.** Ela existia
  e, na carteira real, 7 das 8 linhas viraram "parado há 11 dias" — os mesmos imóveis do card
  "Imóveis parados" logo abaixo, na mesma ordem, enterrando a única linha de calor de verdade. A
  causa é estrutural: em captação a esmagadora maioria dos contatos fica sem resposta, então a
  faixa mais fraca é sempre a mais populosa e sempre vence no volume. Estagnação já tem card
  próprio; **enviado e sem reação é espera, não calor** — quem cobra isso é o follow-up em lote e
  o nudge de resultados pendentes.
  Duas regras que caem daí: **quem foi contatado hoje sai inteiro** (a lista não manda cutucar de
  novo alguém com quem você acabou de falar — e o corte tem que vir antes das faixas, senão quem
  respondeu hoje reaparece como "parado há 8 dias", já que o status não muda quando o proprietário
  responde); e **quem já foi captado** (Angariado/Publicado/Locado) **não entra por faixa nenhuma**,
  porque a cobrança dessa fase são outras três telas — a agenda, o lembrete de disponibilidade e o
  nudge de resultados.
  Esse segundo corte é a **reincidência exata** da faixa de "imóvel parado", por outra porta, e
  levou duas correções. A primeira: o corte existia mas rodava **depois** das faixas, então qualquer
  reação do proprietário trazia o captado de volta — em 28/07/2026, 5 das 8 linhas eram imóveis já
  angariados, nenhuma com compromisso marcado, uma delas (LD-156) com 64 respostas de CPF, fotos e
  "Já Assinei". A causa é a de sempre: depois de angariar o proprietário fala muito mais, então essa
  categoria vence no volume. A segunda: a versão inicial do corte abria exceção para **promessa
  marcada** ("hora combinada é hora combinada"), e foi o corretor que mostrou o furo — em imóvel
  captado, a visita marcada é com o **inquilino**, e quem cobra hora marcada é a agenda. A exceção
  teria preservado justamente a linha que não era captação.
  O sinal mais forte já estava no banco e ninguém consumia: quando o proprietário diz "me chama
  semana que vem", o webhook grava em `sugestaoIa.retomarEm` — e até aqui isso só era *exibido* na
  lista de pendências, sem nada avisar no dia marcado.
- **`calculo/notas.ts`** — a convenção de id das notas automáticas (`wa:<id da mensagem>`, e
  `wa:<id>:encerrado` para a explicação do encerramento) e a leitura dela. Quem **cria** essas
  notas é o webhook; a convenção mora à parte porque tem três leitores, e um deles é o **motor**
  (resposta é movimento, ver `isStale`) — que não pode importar de `webhookWhatsapp.ts`, já que
  aquele importa `historicoComStatus` daqui e o ciclo se fecharia. Módulo sem dependência nenhuma,
  de propósito. `ehNotaDeResposta` existe para ninguém refazer o `startsWith("wa:")` a dedo e
  acabar contando a fala do próprio app como se fosse resposta de alguém.
  Desde 2026-08-17, o mesmo `notas` é também o **histórico bidirecional** de WhatsApp: entradas novas
  carregam `direcao`, `autor`, `tipo` e `origem`. Mensagens recebidas antigas continuam reconhecíveis
  por `wa:<id>`; não há migração que invente saídas que nunca foram armazenadas. Envios diretos,
  agendados e confirmações `fromMe` usam o mesmo append idempotente no banco.
  Conversas que aconteceram **antes do cadastro do imóvel** podem ser trazidas manualmente em
  Histórico de interações → *Importar conversa recente*. A tela primeiro pede uma prévia à rota
  `api/whatsapp/importar-conversa`; o servidor autentica o usuário, relê telefone e instância de
  fontes confiáveis, consulta `chat/findMessages` e filtra de novo pelo telefone canônico — não se
  confia no filtro da Evolution, que já foi ignorado por algumas versões. Somente depois da seleção
  a rota relê o histórico e grava até 30 mensagens por `registrar_nota_imovel`; texto vindo do
  browser nunca é persistido como fala do proprietário. Entradas retroativas usam os prefixos
  `wa-contexto-recebida:`/`wa-contexto-enviada:` e origem `importacao-evolution`: o agente de
  atendimento as lê, mas `ehNotaDeResposta` deliberadamente não. Portanto elas **não** criam
  pendência, status, agenda, tentativa nem efeito retroativo no ranking. Mensagem LID só entra se
  houver `remoteJidAlt` numérico que confirme o contato ou se o id de uma mensagem que o webhook já
  vinculou àquele imóvel servir de âncora para o LID. Essa segunda ponte cobre a troca de identidade
  que ocorre quando o contato é salvo depois do início da conversa; um LID global sem âncora
  verificável continua descartado. A rota de envio reutiliza a mesma ponte quando
  `/chat/whatsappNumbers` responde que o telefone não existe: ela procura, pelos ids externos já
  persistidos no imóvel sob RLS, um JID/LID observado naquela conversa. O browser continua sem poder
  escolher destinatário, e um JID numérico divergente do telefone continua recusado.
- **`calculo/respostas.ts`** — a **caixa de respostas** (view `/respostas`): o que o proprietário
  ESCREVEU, num lugar só. O webhook já gravava tudo, e três consumidores já liam esse dado — mas
  nenhum mostrava o texto: `isStale` usa só a data (resposta é movimento), o termômetro usa a data
  e escreve um `motivo`, e a IA guarda um resumo de uma linha na tentativa. Para ler o que a pessoa
  disse era preciso abrir imóvel por imóvel no modal de notas; com 110 respostas na carteira — 64
  num imóvel só — isso é o mesmo que não ter o dado.
  A view é uma central de mensagens: lista e busca conversas por imóvel, mostra o histórico
  bidirecional no centro e o contexto textual do proprietário, imóvel, negociação e próxima ação à
  direita. No tablet o contexto vira painel recolhível; no celular a lista abre primeiro e a conversa
  ocupa a tela após a seleção. Uma conversa é marcada como lida quando fica realmente visível — ao
  selecioná-la no celular ou ao aparecer no painel central do desktop. O compositor envia texto pela
  mesma rota protegida da Evolution, mantém respostas salvas e o rascunho da IA sob revisão humana e
  também marca as respostas como lidas só depois do envio confirmado. Notas internas ficam fora
  enquanto não houver domínio e persistência próprios; anexos sem URL persistida continuam como
  marcadores honestos com saída para o WhatsApp.
  Os filtros operacionais são calculados por imóvel e podem ser combinados com a busca: **Todas**,
  **Em andamento** e **Não respondidas** são mutuamente exclusivos; **Não lidas** e **Agendadas**
  são refinamentos independentes. Em andamento exige negociação não terminal e ao menos uma mensagem
  real recebida, inclusive mídia ou conteúdo técnico sem texto disponível. Não respondida exige
  negociação não terminal, ao menos um envio confirmado e nenhuma mensagem recebida. Reações,
  notas internas, eventos de sistema, agendamentos ainda não enviados e falhas de envio não contam
  como resposta nem como envio confirmado. Status de encerramento vêm das constantes do domínio;
  imóvel retirado e `Locado` também não entram nos filtros operacionais. As contagens são facetadas:
  acompanham a busca e os outros refinamentos sem zerar a própria opção.
  **Não é o termômetro de novo, e a diferença é o corte.** `temperatura.ts` responde "de QUEM eu
  corro atrás agora" e por isso exclui o já captado (a cobrança dessa fase é a agenda) e quem foi
  contatado hoje. É justamente ali que está o volume: depois de angariar o proprietário fala muito
  mais (CPF, fotos, "já assinei"), nada disso é captação e tudo isso é trabalho que se perde se
  ninguém ler. A caixa **não corta o captado** — sem ela, esse material não tem leitor nenhum.
  Manter o captado foi **medido**, não suposto, quando o corretor questionou a decisão. Em
  29/07/2026 ele respondia por 59 das 80 pendências — e também por **11 dos 17 conteúdos que
  importavam**: "Bloco 10 / Ap 701 / Garagem n° 299", "o valor cheio seria com o condomínio", "Já
  Assinei", "caso confirme a visita ligue pro meu esposo" e o aviso, no LD-163, de que outra
  imobiliária estava falando com o proprietário. Cortar por status jogaria fora as duas coisas
  juntas. A separação é por **bloco** (`fase`): "Captação" antes de "Carteira", para o operacional
  nunca enterrar um lead sem que nada se perca. O **badge do menu conta só captação** — somar as
  duas o deixaria permanentemente alto por causa de documentação e visita de inquilino, e badge que
  nunca baixa ninguém olha.
  **O ruído não tem status, e é ele que enche a caixa.** Na mesma medição, 63 das 80 pendências
  eram marcador de mídia ou mensagem de até 20 caracteres — e isso valia igual na captação (15 de
  21). Só o **marcador de mídia** deixa de cobrar (`ehSoMidia` em `calculo/notas.ts`): `[áudio]`,
  `[imagem]` e afins não têm o que ser lido no painel, e a única saída deles é abrir o WhatsApp, que
  é o que a linha já oferece. Eles continuam visíveis, e a linha diz quantos são — nove áudios são
  um proprietário muito ativo, e escondê-los faria a linha mentir. As mensagens **curtas continuam
  cobrando**, contra a intuição: "Ok" é ruído, mas "Pode sim" tem 8 caracteres e "Já Assinei" tem
  10 — nenhuma regra de tamanho separa uma da outra, e errar aí é perder o "sim". Pelo mesmo
  motivo a linha fechada mostra a `previa` (a última mensagem COM TEXTO) e não a `ultima`: com um
  áudio encerrando a conversa, a prévia seria "[áudio]" e não diria nada sobre o assunto.
  A unidade da lista é o **imóvel**, não a mensagem: no WhatsApp as pessoas mandam três mensagens
  curtas seguidas, e uma linha por mensagem faria um proprietário empurrar todos os outros da tela
  (mesmo motivo do "uma mensagem por PROPRIETÁRIO" no follow-up).
  **"Pendente" tem regra DUPLA, e nenhuma metade funciona sozinha.** Sai da caixa por **ação** —
  tentativa registrada, status mudado ou saída externa confirmada pelo webhook depois da resposta,
  então quem trabalha pelo painel não precisa marcar manualmente, igual ao `aguardandoResultado` que
  morre na confirmação — **ou** pelo flag `lida`
  (`NotaImovel.lida`, jsonb, sem migração). O flag existe porque "obrigado" e "combinado" não vão
  gerar tentativa nem mudar status nunca: só com a regra derivada essas mensagens ficariam
  pendentes para sempre, a caixa encheria de ruído e o corretor pararia de abri-la — que é
  exatamente como a faixa de "imóvel parado" matou o termômetro. Só com o flag, viraria burocracia
  diária. O empate de mesmo dia entre `statusHistory` (guarda DIA) e a nota (guarda datetime) cai
  para o lado de **continuar pendente**: dar por tratada uma resposta que ninguém leu é o único
  erro que esta tela não pode cometer, porque é a tela inteira.
  Há **saída em massa** (`marcarTodasRespostasLidas`) porque a caixa nasce sobre um backlog que
  nunca teve tela: medido em 29/07/2026, na estreia ela abria com **13 dos 14 imóveis pendentes e
  ~90 mensagens**, várias com tudo por tratar (LD-123 com 18 de 18). Sem um "limpar", a primeira
  abertura não deixa distinguir o que chegou hoje do que está parado há um mês — e a tela morreria
  na estreia, do mesmo jeito que a faixa de "imóvel parado" morreu no termômetro. Repare que a
  regra derivada não é o problema e está funcionando: no mesmo dia, o LD-156 tinha 64 mensagens e
  só 24 pendentes (tentativas e mudanças de status limparam 40).
  A view tem botão **Atualizar** (`recarregarEstado`) por um motivo estrutural: a resposta entra
  pelo **webhook, no servidor**, e o painel carrega o estado uma vez por sessão — numa aba aberta
  desde cedo, uma caixa vazia diria "nada chegou" quando significa "nada chegou desde o login".
  O botão continua ali como rede (ver `chegadaResposta.ts` abaixo: hoje o Realtime empurra a
  mudança, mas socket cai, aba dorme, e o botão é a saída que não depende de nada disso).
  Marcar respostas ou eventos como lidos passa por `marcar_notas_imovel_lidas`: a função autentica
  pelo `auth.uid()`, bloqueia somente a linha do imóvel e transforma o JSONB que está no banco. O
  browser nunca devolve seu snapshot de `notas`; por isso um append simultâneo da rota de envio ou
  do webhook não pode ser perdido. A RPC devolve o histórico confirmado para reconciliar o store,
  preservando também uma nota mais nova que o Realtime já tenha entregue durante a chamada.
- **`calculo/chegadaResposta.ts`** — a resposta do proprietário aparecendo **na hora**, sem F5.
  O buraco era estrutural e a caixa o contornava com um botão: quem escreve é o **webhook, no
  servidor**, e o painel lia o banco **uma vez por sessão**. Numa aba aberta desde cedo o badge
  marcava zero e o sino dizia "tudo em dia" enquanto as mensagens se empilhavam. Agora `imoveis`
  está publicada no **Realtime** (única tabela publicada — é a única que recebe escrita de fora do
  painel; as outras quatro só mudam pelas mãos do próprio usuário, na própria aba, e publicá-las
  seria devolver ao painel o que ele acabou de mandar). A RLS continua sendo o isolamento: sem
  sessão válida não chega evento. Quem assina é `components/painel/SincronizacaoRespostas`, montado
  no layout **fora do `<main>`** como o `IndicadorFollowUp` — navegar não pode reabrir o canal.
  O módulo daqui é só o **diff**, e ele é a peça que impede o aviso errado. Três regras:
  **sem retrato anterior não há aviso** (imóvel que o painel nunca viu chega com o histórico
  inteiro — o LD-156 real tem 64 respostas, e "tudo que existe é novo" seriam 64 caixinhas de uma
  vez); **compara por ID de nota, nunca por quantidade** (o encerramento automático ACRESCENTA uma
  nota `wa:<id>:encerrado` escrita pelo próprio app, e um contador anunciaria como "resposta do
  proprietário" um texto nosso — é para isso que `ehNotaDeResposta` existe); e por tabela **a nossa
  própria escrita não avisa**, que é o caso de todo dia, já que cada tentativa registrada devolve um
  evento com as mesmas notas. A **rajada vira UM aviso** ("(3 mensagens)", prévia da mais recente):
  no WhatsApp três mensagens curtas seguidas são a regra, e três interrupções pelo mesmo assunto
  são o caminho mais curto para a pessoa desligar a permissão — mesmo raciocínio do "uma mensagem
  por PROPRIETÁRIO" no follow-up. Onde o aviso sai depende da aba: **visível → toast**; **oculta →
  notificação do sistema** (`lib/notificacaoSistema.ts`), porque ali o toast nasceria e morreria
  sem ninguém ver. Por isso o aviso sai daqui em partes SOLTAS (`quem`/`imovel`/`mensagem`) **e**
  já compostas (`titulo`/`corpo`): a caixinha do sistema é do SO e só aceita duas linhas de texto
  puro, enquanto o toast é HTML nosso e vira **cartão** (`toastCartao` + `.toast-cartao`) — nome em
  destaque, imóvel fino, mensagem em citação, e um clique que leva à caixa, igual ao clique na
  notificação do sistema. Compor as duas formas no mesmo lugar é o que impede os dois avisos de
  contarem histórias diferentes da mesma mensagem. O cartão também fica mais tempo na tela que um
  toast comum: 2,6s é o tempo de reconhecer "Imóvel salvo", não o de LER o que o proprietário
  escreveu. Isso exige o painel ABERTO em alguma aba — Web Push (service worker + VAPID +
  tabela de inscrições) ficou de fora por ser outro tamanho de obra e em boa parte redundante: a
  mensagem já faz o celular apitar pelo WhatsApp, e o que o painel acrescenta é o CONTEXTO.
  A permissão do navegador é a **única** preferência, sem toggle nosso em localStorage — duas
  fontes de verdade viram o clássico "desliguei e continua chegando".
- **`calculo/googleAgenda.ts`** — as partes puras do espelhamento no Google Agenda: a tradução de
  um `AgendaItem` em evento (dia inteiro vs. cronometrado, fuso, o "✓" do concluído), o vocabulário
  de falhas e a URL de autorização. Mesmo papel de `calculo/whatsapp.ts` no envio. Ver
  "As rotas de servidor → `api/google/*`".
- **`calculo/mapa.ts`** — em qual dos quatro baldes de cor cada imóvel cai no mapa
  (`categoriaMapa`: locado / angariado / andamento / sem-sucesso) e as cores/rótulos da legenda
  (`CATEGORIAS_MAPA`). Fonte única: o pino (`MapaLeaflet`) e a legenda-filtro (`MapaView`) leem
  daqui. A prioridade é por **desfecho atual**, não por histórico — angariado-e-depois-perdido é
  "sem sucesso", não captação viva; "angariado" fica para o captado que segue na carteira sem locar.
  O mesmo módulo filtra busca/bairro/status/responsável/origem/período, evita inflar captações com
  unidades desdobradas e produz a leitura territorial que a IA apenas interpreta; ela não calcula
  nem escolhe bairros sobre os dados crus.
- **`calculo/focoDia.ts`** — fila determinística das próximas ações; a **Início exibe somente a
  primeira**, porque mostrar a fila inteira transforma prioridade em backlog: respostas pendentes,
  compromissos vencidos/de hoje, imóveis estagnados e prospecção. A pontuação e a ordem são do motor,
  com no máximo uma ação por imóvel; a IA pode explicar a fila, mas não inventá-la nem reordená-la.
  Quando a ação já identifica um imóvel estagnado, a Início abre o caso diretamente; respostas e
  agenda continuam nas filas próprias. O Dashboard permanece como leitura analítica, sem duplicar o
  plano operacional. Abaixo da ação e da rodada, a Início mantém apenas um panorama compacto e
  clicável de Conversas, Agenda, Pipeline e meta de angariações; não repete listas nem relatórios.
- **`calculo/ativacao.ts`** — a jornada **Comece por aqui** da Início. Conta sem imóvel recebe
  acesso direto à importação, ao pré-cadastro e à Central de Angariação, sem indicadores zerados.
  Depois do primeiro imóvel, a Home normal volta e um checklist compacto acompanha primeiro contato
  (tentativa registrada), próxima ação pendente vinculada à carteira e meta do mês. Tudo é derivado
  dos dados escopados pela sessão; não existe flag, preferência ou coluna de ativação, e o bloco some
  quando as quatro etapas estão concluídas.
- **`calculo/avaliacao.ts`** — motor determinístico da **Avaliação Rápida** (`/avaliacao`). A V5
  combina a carteira com a base durável `comparaveis_mercado`. Na base externa, filtros de usuário,
  finalidade, UF + cidade, família de tipo, área e quartos são aplicados no Postgres antes da ordenação
  vetorial; no caminho híbrido, candidatos vetoriais e estruturados são sempre combinados e
  deduplicados por identidade do catálogo, porque a busca vetorial só enxerga linhas já vetorizadas.
  Contagem de candidatos não é suficiência: quem decide se a amostra basta é `avaliarImovel()`,
  depois de região, proximidade e score. O score expõe separadamente similaridade estrutural, semântica e
  comparabilidade final. O embedding só seleciona/reordena comparáveis: o peso do preço continua
  estrutural. Quando há ao menos três opções na mesma rua, elas prevalecem sobre as demais do
  bairro. Depois o motor ajusta parcialmente por área, remove outliers por mediana/desvio absoluto
  e usa mediana ponderada por estrutura, recência, estágio e origem para produzir faixa,
  recomendação e confiança. Com menos de três comparáveis locais, a busca pode ampliar a amostra
  somente para imóveis estruturalmente compatíveis da mesma região e ainda apresenta uma **referência
  preliminar**: confiança obrigatoriamente baixa, intervalo mais largo e sem estratégias de preço.
  A fronteira de mercado é sempre **UF + cidade**; linhas antigas sem UF comprovada não entram em
  buscas multiestado estritas. Em Londrina/PR, e somente nesse mercado, a coordenada é classificada
  localmente por uma cópia simplificada dos polígonos
  públicos da Lei 13.718/2023/SIGLON; nenhum endereço ou coordenada é enviado ao serviço municipal
  durante a avaliação. Para o imóvel-alvo, a região segue esta ordem de confiança: rótulo explícito,
  bairro oficial do ViaCEP (dado dos Correios, gravado ao escolher uma sugestão do autocomplete),
  coordenada precisa nos polígonos, bairro digitado e, por último, centroide. A coordenada carrega a
  precisão com que o geocoder a achou (`endereco`, `rua`, `bairro`, `cidade`): centroide de bairro ou
  de cidade resolve região, mas nunca vira distância fina entre imóveis. O bairro digitado casa com
  o rótulo dos portais e o oficial com o dos Correios; qualquer um dos dois é evidência de mesmo
  bairro. Para comparáveis, a região persistida no catálogo ou o bairro servem como fallback.
  Se a região do imóvel não puder ser determinada, o motor mantém somente evidência local e nunca
  usa "mesma cidade" como substituto de proximidade.
  Somente a ausência total de preço observado deixa o resultado sem valor. Preço externo é valor
  pedido, recebe peso menor e sozinho nunca produz confiança alta. Diferenciais informados, como
  móveis planejados e box nos banheiros, refinam a busca semântica quando ela está disponível, mas
  não recebem acréscimo fixo inventado no preço. A expectativa do proprietário é comparada somente
  depois e nunca entra no preço.
  Como `imoveis` e a base externa só têm locação, venda responde dados insuficientes. Área ausente
  não é inventada. Cada execução grava em `avaliacoes_imoveis` uma fotografia imutável da entrada,
  versão da metodologia e comparáveis utilizados. Uma avaliação histórica pode preencher novamente
  o formulário para correção ou refinamento, mas o recálculo sempre cria uma nova execução e preserva
  a versão anterior sem `UPDATE`. O corretor também pode registrar um valor comercial final diferente
  da recomendação: essa decisão fica em `ajustes_valor_avaliacao`, de forma append-only e auditável,
  enquanto a faixa e a referência calculadas permanecem inalteradas e visíveis.
  Anúncios persistidos da Central e do Radar também podem preencher esse formulário por uma referência
  curta resolvida sob a sessão. Eles não viram `Imovel`, não iniciam o cálculo automaticamente e o
  anúncio-alvo é excluído da própria amostra por ID e identidade pública do portal.
- **`calculo/comparaveisMercado.ts` · `calculo/historicoComparaveisMercado.ts` ·
  `servidor/comparaveisMercado.ts` ·
  `api/avaliacao/comparaveis`** — identidade, representação semântica, ingestão e busca híbrida dos
  anúncios observados. A identidade aceita, em ordem, portal+código, URL canônica ou fingerprint
  forte, sempre dentro da mesma finalidade. A oferta é identificada por usuário +
  finalidade + identidade externa; o fingerprint físico permanece independente da finalidade.
  Finalidade e autoria de uma oferta persistida são imutáveis. Venda exige finalidade observada
  explícita e conflitos de evidência são rejeitados; Locação legada preserva compatibilidade.
  Sem a RPC de registro, a escrita falha fechada, sem upsert pelo contrato V2.
  Preço não faz parte da identidade. `observacoes_comparaveis_mercado` é append-only e conserva
  anúncio novo, mudança de preço/status e confirmação diária. Ausência nunca prova locação, venda,
  remoção ou inatividade e não altera `status_anuncio`: **ausência de observação não é observação de
  ausência**. `primeiro_visto_em` e `ultimo_visto_em` significam somente primeira e última observação
  positiva conhecidas, sem afirmar disponibilidade antes ou depois. O histórico legado e as
  confirmações no mesmo dia não permitem contar todas as aparições; mudanças de status e
  reaparecimentos só podem ser apresentados como fatos quando houver evidência explícita da origem.
  Na Avaliação, frescor e histórico são metadata informativa: usam exclusivamente a última
  observação positiva, não alteram peso, ranking, seleção, preço nem status e não retiram um
  comparável por idade. A ausência de histórico aparece como limitação, nunca como indisponibilidade.
  A URL identifica e permite revalidar a fonte, mas também não prova disponibilidade atual. Status
  explicitamente observados como não encontrado, removido ou histórico preservam o preço observado
  e recebem peso progressivamente menor na avaliação, sem serem apagados. O texto do embedding tem ordem e versão fixas; seu SHA-256, modelo e dimensão
  impedem geração repetida e comparação entre modelos diferentes. A V3 usa pgvector/HNSW com 512
  dimensões. Sem `OPENAI_API_KEY`, falha de geração ou RPC ainda não aplicada, a busca estruturada
  da V2 continua funcionando. Como os anúncios dos portais são referências públicas de mercado,
  sua leitura forma um catálogo único para todas as contas autenticadas. A conta coletora continua
  registrada para auditoria e somente ela pode inserir ou alterar suas linhas; carteira, avaliações
  e demais dados privados permanecem isolados por `user_id`.
- **`mercados_monitorados`** — configuração persistida dos mercados cuja inteligência cada usuário
  quer manter atualizada. É um domínio separado de `radar_buscas`: não cria, altera nem exclui Radar
  e não representa job, execução, anúncio ou imóvel. O tenant permanece `user_id`, a identidade é
  `user_id + UF + cidade_chave + finalidade + segmento` e a primeira capacidade operacional
  é locação residencial, limitada à cobertura dos adaptadores. Criar um mercado apenas configura:
  a primeira execução (data ainda nula) entra na seleção do cron diário. Frequência é por mercado,
  com padrão de 30 dias; o browser não pode alterar o estado operacional de execução/lease.
- **`calculo/centralAngariacao.ts` · `radarAngariacao.ts`** — contratos e regras da Central/Radar.
  Resultado de portal não é `Imovel` e só chega à carteira após revisão humana. As buscas cobrem
  OLX, Chaves na Mão, Wimoveis e Viva Real; o Radar persiste filtros e anúncios novos em tabelas
  próprias, com unicidade por busca/portal/id externo e intervalo mínimo de duas horas.
  Portal **conhecido** e portal **ativo** são conceitos separados. `PORTAIS_CONHECIDOS`
  (`PortalAngariacao`) é o que o sistema representa, lê e persiste; `PORTAIS_ATIVOS`
  (`PortalAtivoAngariacao`) é o que pode ser consultado: entrada da busca da Central, builder,
  capacidade geográfica, parsers, planejador, cron do Radar e telemetria de coleta. Todo ativo é
  conhecido. Leitura de dado salvo aceita qualquer conhecido; coleta aceita só ativo e falha
  fechada para o resto, nunca com lista vazia silenciosa. Tornar um portal ativo exige coleta
  própria e é decisão explícita.
  O ZAP é ativo com capacidade funcional **restrita** a Londrina/PR + locação, sem bairro.
  O contrato explícito admite recortes Casa (tipos observados Casa ou Sobrado) e Apartamento
  (tipo observado Apartamento); a compatibilidade legada continua restrita a Apartamento.
  Os builders preservam URLs distintas comprovadas para Casa e Apartamento; preço e dormitórios
  são filtrados depois da extração, só na primeira página. Isso não representa paginação completa,
  baseline consolidado nem recência. O parser (`servidor/parserZap.ts`) parte dos cards e associa
  Product e House/Apartment somente pelo mesmo ID nativo, recusando vínculos incompatíveis;
  o aluguel vem do `RentAction` da Offer em BRL (`Offer.price` apenas corrobora) e cidade/UF só
  do que o anúncio publica, nunca do filtro, então anúncio sem UF não vira comparável. `datePosted`
  não é recência; autoria é sempre `incerto`. Sem Playwright nem HTTP direto para o ZAP.
- **`calculo/duplicidade.ts`** — detecta imóvel já cadastrado. A identidade é
  `endereço + cidade + unidade + bloco`, comparada por chave normalizada (grafia, acento,
  pontuação e abreviação de logradouro não contam). `unidade`/`bloco` fazem parte da identidade
  de propósito: no mesmo prédio o ap 101 e o ap 202 são imóveis **diferentes**. O modal **avisa,
  não bloqueia** — recadastrar às vezes é proposital (um "Perdido" que voltou a atender).
- **`persistencia/mapeadores.ts`** — `toDb*`/`fromDb*` que traduzem entre o camelCase do app e o
  snake_case do Supabase. Definem o contrato de dados.
- **`persistencia/supabase.ts`** — cliente singleton do browser. **`persistencia/carregarEstado.ts`**
  — o `loadState()`: busca as 6 tabelas em paralelo no login. Erro em `user_config`, `abordagens` ou
  `protocolos` **não** derruba o carregamento (o app inteiro funciona sem eles); erro nas outras
  três propaga.
- **`persistencia/avaliacoes.ts`** — fronteira tipada e isolada do histórico de avaliações. Faz
  somente `select`/`insert`; a UI aguarda a gravação antes de publicar o resultado, e a RLS também
  valida que o `imovel_id` opcional pertence ao mesmo usuário.
- **`store.ts`** — store Zustand espelhando o `STATE` legado, mais o catálogo de abordagens e os
  protocolos da imobiliária (`{ imoveis, metas, agenda, abordagens, protocolos, config }`).
- **`mutacoes.ts`** — escritas do estado central no Supabase num só lugar (criar/editar/excluir
  imóvel, metas, agenda, abordagens, tentativas, verificação, config, dados demo). Mensagens
  agendadas, Radar e integrações têm fronteiras próprias porque não pertencem ao store central.
  No cliente, `aplicarMudancaDeStatus()` é o ponto único de transição; o trigger do schema é a rede
  final que protege o histórico contra outros caminhos, inclusive integrações.
- **`uiPipeline.ts` / `uiModal.ts`** — estado de UI (filtros/drawer do Pipeline; modal ativo).
- **`filaFollowUp.ts`** — a fila do follow-up em lote (estado + orquestração dos envios). Como o
  `mutacoes.ts`, é exceção consciente à regra abaixo: orquestra efeitos, não calcula.
- **`rascunhoFollowUp.ts`** — escolhas de roteiro/texto das duas rodadas do dia. Vive só na aba,
  separado da fila e do Supabase, e descarta o dia anterior ao receber a primeira escolha nova.
- **`tema.ts`** — a troca entre **escuro** (padrão, a identidade do app) e **claro**. Nada aqui
  sabe de cor: a paleta inteira vive nos tokens do `app/style.css`, e este módulo só decide QUAL
  conjunto vale e escreve `data-tema` no `<html>`. A decisão tem duas metades de propósito, e
  separá-las é o que evita a tela piscar: **a preferência do SISTEMA é resolvida em CSS puro**
  (`@media (prefers-color-scheme: light)`), que pinta certo já no primeiro quadro; o `SCRIPT_TEMA`
  — inline, antes do React — aplica só a **escolha explícita** do corretor, que mora no
  localStorage. O script do Next entra junto com o corpo da página, tarde demais para ser a única
  defesa. A escolha é do **dispositivo**, não da conta (não vai para `user_config`): tema é
  preferência de tela — escuro no monitor da imobiliária, claro no celular sob o sol —, e
  sincronizar pelo banco significaria esperar o login para saber com que cor pintar a tela de
  login. Sem escolha salva, a janela segue o sistema ao vivo (`sincronizarTema`).
  `inscreverTema` existe para quem pinta **fora do CSS**: hoje só o Chart.js, que desenha em canvas
  e guarda a cor que recebeu — token nenhum chega lá sozinho (ver `components/graficos/Grafico.tsx`
  e o `corToken`).
- **`calculo/custoIa.ts` · `calculo/admin.ts`** — o painel de quem OPERA o sistema (não de quem usa):
  tokens virando dinheiro e o estado de cada corretor. Ver "O super admin" adiante — inclusive a
  regra de que modelo sem preço devolve `null`, nunca zero.
- **`toast.ts` / `notificacaoSistema.ts` / `geo.ts` / `dadosDemo.ts` / `auth/`** — aviso dentro da
  tela; aviso do SISTEMA operacional (a caixinha do Windows, para quando a aba está oculta — ver
  `calculo/chegadaResposta.ts`); CEP por uma fronteira interna de servidor (`api/viacep`, host fixo,
  validação e timeout) + geocoding (Nominatim); seed de exemplo; força de
  senha e tradução de erros do Supabase Auth.

### `web/components/` — UI

Cada view é `components/<view>/<View>.tsx` renderizado pela rota correspondente. Chart.js e Leaflet
são instanciados em `useEffect` **com cleanup** (`chart.destroy()` / `map.remove()`) — é o que
substitui o destroy que o `renderCurrentView()` fazia no app antigo; sem isso, vazam. Leaflet entra
por `dynamic(..., { ssr: false })`. Os modais vivem em `components/modais/`, orquestrados por
`ModalOverlay` (um modal ativo por vez, via `uiModal.ts`).
Configurações é uma página própria (`/configuracoes`), com navegação interna responsiva e salvamento
por seção. Ela reutiliza os modais apenas para fluxos autocontidos que já existiam (conexão do
WhatsApp, abordagens e importação CSV); preferências continuam persistidas juntas em `user_config`.
O `components/assistente/Assistente.tsx` é montado no layout autenticado e sobrevive à navegação.
Seu acionador e painel podem ser arrastados; a posição do acionador e a opção de exibir o flutuante
são preferências locais do navegador. Resultados são renderizados em blocos estruturados e Markdown seguro.
Superfícies bloqueantes registram sua presença transitória em `lib/superficiesBloqueantes.ts`:
`ModalOverlay` e a criação de Vendas suspendem acionador e painel flutuante até o último registro
ser liberado. A suspensão preserva o estado do Assistente e não altera a preferência local de exibição.

### Invariante do `statusHistory`

A posição atual mora em `status`; a verdade histórica sobre por onde o imóvel passou mora no
**`statusHistory`**. No cliente, toda transição usa `aplicarMudancaDeStatus()`. No banco, o trigger
`proteger_status_history_imovel` impede que uma edição comum apague ou reescreva a trilha e acrescenta
atomicamente a transição quando qualquer caminho altera `status`. Em sessão autenticada, a autoria
vem de `auth.uid()`; integrações com service role podem preservar `authorName` e `source`, como
`sophia`. A ação confirmada do Assistente preserva o mesmo `userId` autenticado e identifica a
procedência com `source: assistente`.

As primeiras entradas em **Angariado**, **Publicado** e **Locado** são marcos permanentes, mesmo que
o status atual avance ou mude depois. Angariado e Publicado usam a primeira entrada correspondente;
Locado prefere `locadoEm`, data real confirmada pela Sophia, e cai para a primeira entrada em Locado.
Reentradas continuam no histórico. Não existe backfill inventado: legado sem transição datada
permanece incompleto. `foiAngariado()` só reconhece a passagem real por Angariado; cadastrar ou
contatar não conta como captação concluída.

### Desdobramento: carteira ≠ captação

O proprietário aceita angariar o galpão **e** dividi-lo em salas comerciais. São quatro anúncios e
até quatro contratos, mas **uma** conversa ganha — e os cenários são parcialmente excludentes
(locou o galpão inteiro, não há salas). O sistema separa os dois eixos com um campo só,
`imovel.imovelPrincipalId`:

- **Carteira** — a unidade é uma linha inteira, com aluguel, contrato, comissão e locação próprios.
  Sem isso o dinheiro não fecha: `valorAluguel` é um campo só por imóvel.
- **Captação** — a unidade **não** conta. O corte mora nas quatro funções de esforço de
  `calculo/motor.ts` (`imoveisAngariadosNoMes/Periodo`, `imoveisContatadosNoMes/Periodo`), que
  filtram por `imoveisDeCaptacao`. Num lugar só, porque é delas que descendem o KPI, a meta, as
  coortes e o relatório — e é o que mantém as quatro views concordando.

Consequência deliberada: **a meta de angariação passa a significar "negociações ganhas"**. Quantas
unidades saem de cada uma é decisão do proprietário, não trabalho do corretor.

Regras ao mexer:

- **Só desdobra depois de angariado** (`motivoNaoPodeDesdobrar`). Antes disso as unidades seriam
  imóveis que talvez nunca existam — e imóvel que não existe não fica quieto: entra no pipeline,
  dispara `isStale` cobrando o corretor por imóvel parado, empilha no mapa e entra na fila do
  follow-up. Quem desdobra é quem já tem interessado numa sala.
- **A unidade herda o `statusHistory`, não as tentativas.** O histórico de status é copiado porque
  ela É a mesma captação (e faz `tempoAteLocacao` medir o negócio inteiro); as tentativas ficam no
  principal, porque duplicá-las faria uma mensagem enviada valer por quatro no ranking de
  abordagens — o viés exato que `calculo/abordagens.ts` existe para não ter.
- **Unidade nunca nasce "Locado"**, nem quando o principal está: somaria à conversão, ao
  faturamento e à comissão do mês um contrato que não existiu.
- **O vínculo não vira corrente** — não se desdobra uma unidade. Com dois níveis, "de quem é esta
  captação?" deixaria de ter resposta única, que é a pergunta inteira que o campo responde.
- No banco, `on delete set null` (não cascade): excluir o galpão não pode levar junto salas com
  contrato ativo.

### Abordagens e tentativas

Mesma ideia do `statusHistory`, aplicada à captação: a verdade mora no **histórico de tentativas**,
não num campo único do imóvel.

- **Abordagem** é o **roteiro** — o que se diz ao proprietário ("ofereço avaliação gratuita").
  Vive na tabela `abordagens` (catálogo por usuário) e pode declarar as **origens** de imóvel que
  atende (`origens`, jsonb), que é como o follow-up em lote sabe qual texto mandar para cada pedaço
  da fila (ver "Um lote não é uma conversa só"). Arquivada não declara nada: ela sai dos seletores,
  e pré-selecionar um roteiro que o corretor não consegue trocar seria pior que não sugerir.
  **Não confundir** com `imovel.formaAbordagem`,
  que é o **canal** (WhatsApp, ligação, visita). São eixos independentes: o mesmo roteiro roda em
  canais diferentes.
- **Tentativa** é um contato feito. Fica em `imoveis.tentativas` (`jsonb`, como `notas` e
  `status_history`), com `{ abordagemId, canal, resultado, data, observacao }`.
- **O canal não se pergunta duas vezes.** `imovel.formaAbordagem` é derivado do histórico, não
  chutado num seletor: `registrarTentativa` o preenche com o canal da tentativa quando o campo está
  **vazio**, e o ModalImovel cai em `canalObservado()` (a primeira tentativa com canal) antes de
  oferecer "Não informado". Nenhum campo do cadastro nasce no primeiro item da lista — um padrão
  fixo dizia "Ligação telefônica" logo depois de um WhatsApp enviado pelo próprio painel, e o
  palpite ia direto para os insights por forma de abordagem. Mesma regra para `origemImovel`, que
  alimenta o ranking de canais.

Um imóvel tem **várias** tentativas de propósito. Creditar só uma enviesaria o ranking: os roteiros
de fechamento sempre pareceriam melhores que os de abertura, porque só eles apareceriam nos casos
que deram certo. Por isso `calculo/abordagens.ts` mede três coisas **separadas** — `taxaResposta`
(o proprietário reagiu; recusa conta, porque reagir ≠ aceitar), `taxaAngariacao` (participação, sem
atribuir causa) e `destravou` (foi a última tentativa antes da entrada em "Angariado").

**Tentativa registrada ≠ tentativa de ALCANCE, e contar tudo junto mente.** A lista guarda duas
coisas diferentes: o esforço para conseguir falar com o proprietário e as réplicas de uma conversa
já aberta. Elas moram juntas de propósito — o webhook precisa de uma tentativa em aberto para
pendurar a classificação da resposta que chega —, então quem conta ESFORÇO separa na leitura, com
`tentativasDeAlcance` (as anteriores à primeira mensagem do proprietário). Nasceu do LD-178
(31/07/2026): uma abordagem enviada, a proprietária respondeu, o corretor treplicou duas vezes pelo
painel e o card anunciava **"3ª tentativa"** — a leitura exata oposta da realidade, e justamente
sobre a conversa mais bem-sucedida da carteira. As réplicas saíram como "Primeiro contato" porque é
o modelo que o modal pré-seleciona para o status "Novo contato", e ele está em `MODELOS_CAPTACAO`.
Medido no mesmo dia: dos 34 imóveis com 2+ tentativas, só 2 mudam — os outros 32 são silêncio de
verdade, inclusive o LD-55, com 3 tentativas TODAS anteriores à resposta, que segue dizendo "3ª".
O corte **não** é "respondeu → esconde o selo": quem só respondeu na 3ª cutucada levou 3 cutucadas.
Quem exibe contagem de registros (o drawer do Pipeline diz "3 tentativa(s) registrada(s)", ao lado
do botão que abre a lista das 3) **não** usa esta função — ali filtrar faria a linha contradizer a
lista que ela mesma abre.

Duas regras ao mexer nisso:

- **Abordagem se arquiva, não se exclui** (`arquivada`). As tentativas apontam para o `id`; apagar
  deixaria o histórico órfão e o ranking perderia a leitura do que já foi feito.
- **Amostra mínima é parte do contrato.** Abaixo de `MIN_TENTATIVAS` a linha é marcada e vai para o
  fim do ranking — com 1 tentativa, "100% de conversão" só significa que aconteceu uma vez.

#### O ranking no momento da escolha (`abordagensParaEnvio`)

O ranking era só **relatório**: vivia na view de Relatórios e no resumo da IA. No seletor do
ModalWhatsapp e no do follow-up em lote — onde a decisão acontece — a lista saía na ordem do
CATÁLOGO, isto é, na ordem em que o corretor cadastrou os roteiros. O sistema sabia qual roteiro
fecha mais e não dizia nada ali; para usar o que sabia, era preciso sair do envio, abrir Relatórios,
ler o ranking e voltar. `abordagensParaEnvio` leva o ranking para o seletor: comprovadas primeiro,
com selo de desempenho, e no máximo **uma** marcada como recomendada.

Três regras que impedem a sugestão de virar palpite:

- **Sem amostra não há recomendação nem selo**, e nenhuma abordagem é recomendada se a líder tiver
  0% de angariação — sugerir a "melhor" de uma carteira que não converte é sugerir repetir o que não
  funcionou. Na carteira real isso já acontece: os dois roteiros com amostra estão em 0%, e o app
  corretamente não recomenda nenhum.
- **Abertura e seguimento não disputam o mesmo lugar.** Primeiro contato e retomada de quem não
  respondeu são conversas diferentes, e o mesmo seletor serve as duas. O momento (`momentoDoContato`,
  derivado do próprio histórico de tentativas) entra como **desempate**, não como filtro — filtrar
  esconderia roteiro bom por falta de histórico numa das pontas. No lote o momento é sempre
  `"seguimento"`: o público é quem já foi contatado.
- **O lote NÃO pré-seleciona a recomendada.** Um padrão que se autoaplica faria o ranking se
  autoconfirmar — o sugerido é usado, o usado sobe —, e mudaria em silêncio o que fica registrado na
  tentativa. Quem escolhe o roteiro continua sendo o corretor, mesma regra do "a IA sugere, o
  corretor confirma".

#### De onde vêm as tentativas (e por que isso quase matou o ranking)

Por muito tempo a tentativa **só** entrava por registro manual, no ModalTentativas. O caminho real
de envio — o ModalWhatsapp — mandava a mensagem e não registrava nada, então o ranking media apenas
o que alguém lembrasse de anotar depois. Na prática, quase nada.

Hoje há quatro origens, e a diferença entre elas é o que mantém o ranking honesto:

- **Manual** (ModalTentativas) — o corretor afirma o que aconteceu. É a única em que o `resultado`
  é uma observação de verdade no instante em que é gravado.
- **Envio por abordagem** (ModalWhatsapp, grupo "Abordagens sugeridas por IA" do seletor) — registra
  sozinho, creditando a abordagem escolhida. É o elo que liga o que se FAZ ao que se MEDE.
- **Envio por modelo de captação** (ModalWhatsapp, modelo próprio do corretor ou modelo do sistema
  listado em `MODELOS_CAPTACAO`) — registra sem creditar ninguém no ranking.
- **Follow-up em lote** — idem, uma por imóvel da fila.

Três regras que caem daí:

- **Só registra com envio confirmado** pela Evolution. Registrar antes criaria tentativa fantasma
  toda vez que o número não tivesse WhatsApp, e o ranking mediria mensagem que nunca saiu. O `wa.me`
  não tem essa confirmação — ele só abre a conversa, quem aperta enviar é a pessoa —, então ali o
  app **pergunta**: ao voltar do link, o rodapé do ModalWhatsapp vira "você chegou a mandar a
  mensagem?", e só o "sim" grava. A resposta é afirmação do corretor, do mesmo tipo da tentativa
  anotada à mão; o que não pode é o app afirmar sozinho. O critério de o que se registra é o
  mesmo dos dois lados (`registraTentativa`) — o histórico não deve depender de por onde a
  mensagem saiu.
  > Até 21/07/2026 o `wa.me` era o único caminho de envio e não registrava nada. É por isso que
  > não existe tentativa nenhuma no banco antes dessa data: o histórico anterior foi reconstruído
  > por backfill (assinado na `observacao`), não observado.
- **Registrar ≠ creditar.** Registram tentativa: abordagem do catálogo, **modelo próprio do
  corretor** (`user_config.whatsapp_modelos`), **modelo do sistema que é contato de captação**
  (`MODELOS_CAPTACAO` em `calculo/whatsapp.ts`) e follow-up em lote. Ficam de fora os modelos
  operacionais — "imóvel locado", "confirmação de visita", cobrança de documentação, divulgação:
  tratam de um passo já combinado, não buscam o sim do proprietário.
  Mas só a **abordagem** entra no ranking: ela tem id estável e se arquiva em vez de ser
  excluída, então as séries continuam comparáveis. Os modelos gravam `abordagemId: null` +
  `modeloNome` (por VALOR, não por id — modelo tem botão de apagar, e guardar o id deixaria o
  histórico órfão). Aparecem no histórico, no resumo e no nudge; no ranking, não.
  O motivo de registrá-los apesar disso é o webhook: sem tentativa não há o que fechar quando a
  resposta do proprietário chega.
  > A classificação já foi por GRUPO ("modelo do sistema não registra"), e o balde misturava
  > "primeiro contato" e "retomada" com "imóvel locado". O caminho mais usado do app — o botão 💬
  > do Pipeline, que abre um modelo do sistema — não registrava nada: carteira inteira com zero
  > tentativas e ranking cego. Não volte a classificar por grupo.
- **`aguardandoResultado` separa palpite de fato.** No instante do envio ninguém sabe o desfecho,
  então a tentativa automática nasce `"sem-resposta"` **marcada**. Sem alguém confirmando depois,
  toda `taxaResposta` tenderia a zero e o ranking diria "nenhum roteiro funciona" quando o que
  faltou foi anotação. O nudge (`resultadosPendentes` + `ModalResultadosPendentes` + o chip no
  Pipeline) existe só para cobrar essa confirmação, e cobra por `DIAS_COBRANCA_RESULTADO` dias —
  passado o prazo, "não respondeu" é quase certamente verdade. A tentativa **manual não leva a
  marca** e nunca é cobrada: ali o "sem resposta" é afirmação do corretor, não chute do sistema.

**Os históricos jsonb somem sem avisar.** `notas`, `tentativas` e `status_history` moram em colunas
jsonb da linha do imóvel, e `salvarImovel` faz **upsert da linha inteira**. Quem montar um `Imovel`
campo a campo (é o que os modais fazem) e esquecer de carregar um desses históricos o **apaga no
banco** — sem erro, sem toast, com o imóvel salvando "com sucesso". Foi um bug real: as tentativas
ficaram de fora do `ModalImovel` e toda edição de imóvel zerava o histórico, corrompendo o ranking
em silêncio. Hoje `salvarImovel` repõe o que vier `undefined`, mas a rede não cobre quem passa `[]`
— esvaziar de verdade é trabalho das mutações próprias de cada histórico, que usam update parcial
da coluna.

### Follow-up em lote

Uma mensagem para cada proprietário que não respondeu, de uma vez. As partes puras
(elegibilidade, texto, intervalo, resumo) ficam em `calculo/followup.ts`; a execução em
`filaFollowUp.ts`, um store Zustand que roda a fila em background chamando a rota de WhatsApp já
existente uma vez por imóvel. Entrada pelo Pipeline; UI em `ModalFollowUpLote` +
`painel/IndicadorFollowUp`.

**O público são DOIS status, e o segundo entrou por medição** (`FOLLOWUP_STATUS_ALVO`): "Sem
resposta" **e "Novo contato"**. O lote atendia só o primeiro, partindo de que um contato sem
retorno viraria "Sem resposta" em algum momento. **Não vira** — nada move esse status sozinho:
`confirmarResultadoTentativa` marca o desfecho da TENTATIVA e não toca no imóvel, então confirmar
"não respondeu" no nudge deixa o imóvel exatamente onde estava. Na carteira real de 27/07/2026 isso
prendia **68 imóveis** num beco (primeira mensagem enviada, silêncio, invisíveis para a única
ferramenta feita para esse caso), com 28 deles cruzando os 14 dias na semana seguinte. "Perdido" e
"Cancelado" seguem de fora e por outro motivo: são saídas DELIBERADAS, o proprietário disse não.
"Novo contato" não é saída de ninguém — é silêncio.

**São DOIS lotes, uma máquina só.** Além do seguimento acima, há a **confirmação de
disponibilidade** (`selecionarVerificacaoDisponibilidade` + `ModalConfirmarDisponibilidade`):
imóveis já **angariados/publicados** há tempo, perguntando se ainda estão disponíveis — a versão
em LOTE do lembrete individual de "verificar disponibilidade" (ver `ModalVerificacao` / a agenda).
Os dois lotes compartilham a fila, os freios anti-spam abaixo, o relatório de falhas e o **teto do
dia** (mesma instância, mesma conta — o que protege o número é o total de envios, não o tipo). O
que muda no lote de disponibilidade:

- **Alvo e cadência longos.** Público é `DISPONIBILIDADE_STATUS_ALVO` (Angariado/Publicado) parado
  há ≥ `VERIFICACAO_DISPONIBILIDADE_DIAS` (60) dias desde a angariação. E a janela de recência é os
  mesmos 60 dias, não os 14 do seguimento: confirmar disponibilidade é cutucada de ciclo longo.
- **Sem corte de "tentativas demais".** Um imóvel anunciado um ano é perguntado várias vezes de
  propósito; quem segura a insistência é a janela de recência, não uma contagem.
- **Sem seletor de abordagem.** Não é roteiro de captação e não entra no ranking — a tentativa nasce
  com `abordagemId: null` + `modeloNome: "Confirmar disponibilidade"` (aparece no histórico e no
  nudge, nunca no ranking). O texto padrão é o modelo do sistema `confirmacao-disponibilidade`.
- **Dá baixa e reagenda o lembrete.** Cada envio confirmado chama `registrarConfirmacaoDisponibilidade`
  (via o `aposEnvioOk` da fila): marca como feito qualquer lembrete "Verificar disponibilidade"
  pendente do imóvel e agenda o próximo para +60 dias. Sem isso, o lote e o lembrete da agenda
  cutucariam o mesmo proprietário pelos dois caminhos.
- **`DISPONIBILIDADE_STATUS_ALVO` é a régua dos DOIS lados** (`deveTerVerificacaoAberta`): quem entra
  na fila do lote é exatamente quem tem lembrete em aberto, e `salvarImovel` cria ou cancela por ela.
  Antes eram dois critérios diferentes, e ambos erravam para o mesmo lado: cancelava só em "Locado",
  então imóvel dado como **Perdido ficava com o lembrete aberto** (o LD-123 real, encerrado em
  01/08/2026 e ainda cobrando "confirme se segue disponível" em 20/09 — com direito a evento no
  Google Agenda); e criava por `foiAngariado()`, que lê o HISTÓRICO e **nunca deixa de ser verdade**,
  então encerrar um imóvel captado podia AGENDAR um lembrete novo pedindo a disponibilidade de algo
  que acabara de sair da carteira. Ler o status ATUAL é o que faz a regra se corrigir sozinha nos
  dois sentidos.

**Um lote não é uma conversa só** (`calculo/lotePorOrigem.ts`). O que se pode AFIRMAR ao proprietário
depende de como o imóvel foi achado: anúncio em site de outra imobiliária está declaradamente para
locação, e do Copel só se sabe que o imóvel está **desocupado** (pode ser para venda, pode ser o dono
voltando a morar). O lote tinha um seletor para as dez mensagens, e a fila ordena por sinal e
antiguidade, que não sabem nada de origem: em 03/08/2026, entre 12:31 e 12:36, quatro proprietários
de imóvel apenas desocupado receberam "vi que o imóvel está disponível para locação", que é uma frase
falsa na primeira linha que aquela pessoa lê da imobiliária. No mesmo dia o envio individual
acertava (22 das 26 tentativas em imóveis do Copel usavam o roteiro escrito para imóvel vazio) — quem
misturava era só o lote. A regra é uma: **um texto nunca cobre duas origens diferentes, a menos que
uma abordagem declare que serve as duas.** Três consequências:

- **Quem junta origem com roteiro é a DECLARAÇÃO do corretor** (`Abordagem.origens`), não uma tabela
  de premissas no código. Foi medido: das 61 pessoas elegíveis naquele dia, 22 estavam em origens que
  ele mesmo criou (Copel desocupado, Chaves na mão, Wimoveis) — Copel inclusive, que é o caso que deu
  origem a tudo. Constante nossa nenhuma conhece esses rótulos, então uma tabela fixa erraria
  justamente onde importa. Como as origens que compartilham um roteiro declarado viram **um** grupo, a
  declaração é também o que transforma oito origens em três conversas.
- **Sem declaração, um grupo por origem.** É o pior caso aceitável: mais escolhas para o corretor e
  nenhuma mistura silenciosa. Nunca um texto só para todos, que era o comportamento antigo.
- **Pré-selecionar aqui não contradiz "o lote não pré-seleciona a recomendada".** Lá quem escolheria
  era o ranking, e a sugestão se autoconfirmaria (o sugerido é usado, o usado sobe). Aqui quem
  escolheu foi o corretor, uma vez, ao dizer que aquele roteiro serve aquela origem — e por isso
  **duas** abordagens declarando a mesma origem também não pré-selecionam nada: aí o app voltaria a
  estar adivinhando. O lote de **disponibilidade** segue com texto único de propósito: "seu imóvel
  ainda está disponível?" vale igual para todo imóvel já captado, e a origem só muda o que se pode
  afirmar na ABERTURA da conversa.

O desenho é governado por um risco que **não é de software**: disparar mensagens em rajada pela
mesma instância derruba o número da imobiliária, e o público aqui é o pior possível para o detector
de spam — gente que já não respondeu. Os freios não são preferência de UX:

- **O lote nunca vira rajada.** 10 por rodada, 20 por dia, envio sequencial com intervalo
  **sorteado** entre 30 e 60s (cadência exata de N em N segundos é assinatura de bot). Mexer nesses
  números é mexer na chance de o número ser banido, não em conforto.
- **A espera entre cutucadas CRESCE** (`FOLLOWUP_DIAS_POR_TENTATIVA` = 7, 14, 30 —
  `diasDesdeUltimoContato`). Era 14 fixo, e o defeito não era o 14: era o "sempre". A **segunda**
  tentativa e a **quarta** são conversas diferentes, e o intervalo único tratava as duas igual —
  tarde demais para a que converte (o lote de 21–23/07/2026 teve ~15% de resposta na segunda) e
  cedo demais para a que já beira a insistência. Repare que isto **não** é um freio anti-banimento:
  encurtar o começo não aumenta o volume diário, que é travado pelo teto e pelo intervalo acima —
  só faz a fila se reabastecer. O que a escala protege é a paciência do proprietário.
- **Os cortes saem das tentativas, não de campo novo.** "Falou há menos de 14 dias" e "já acumulou
  4 tentativas" são lidos do histórico que já existe — mesma leitura do ranking de abordagens.
  Nenhuma coluna, nenhuma migração, nenhuma política RLS a mais.
- **Uma mensagem por PROPRIETÁRIO, não por imóvel.** Quem tem quatro imóveis parados em "Sem
  resposta" — o galpão desdobrado em salas, os três apartamentos anunciados de uma vez — levaria
  quatro mensagens quase iguais no mesmo número em três minutos, que é assinatura de bot. Nenhum
  dos outros freios pega esse caso, por um detalhe fácil de não ver: **todos leem as tentativas
  daquele imóvel**, e quatro imóveis têm quatro históricos limpos. O corte roda depois da
  ordenação (fica quem espera há mais tempo), casa os telefones pela forma canônica de
  `telefoneCanonico` — a mesma do webhook, senão o mesmo número com e sem o nono dígito passaria
  por duas pessoas — e os demais voltam na rodada seguinte.
- **Um seletor por GRUPO DE ORIGEM, e um só dentro do grupo** (`calculo/lotePorOrigem.ts`). Dentro
  do grupo vale a regra antiga: a abordagem é ao mesmo tempo o texto que sai (o `roteiro`) e o
  `abordagemId` que fica registrado na tentativa, e dois seletores permitiriam divergir "o que eu
  disse" de "o que eu anotei que disse", fazendo o ranking medir ficção. Por isso o
  `ItemFila.abordagemId` é **por item**: com um id só para os dez, metade das tentativas creditaria
  um roteiro que aquele proprietário nunca leu.
- **O texto base é um MOLDE**, com `{nome}`/`{endereco}` — nunca a mensagem já preenchida de um
  proprietário, senão as outras nove sairiam com o nome errado. Sem `{nome}` o modal avisa: as
  mensagens sairiam idênticas, que é a assinatura de spam mais forte que existe.
- **Falha de ambiente encerra a fila** (`falhaEncerraLote`): instância caída ou token recusado vai
  falhar igual nos nove seguintes. Falha do contato da vez (`sem-whatsapp`, número inválido) não
  interrompe — não diz nada sobre o próximo.
- **O que falhou fica na tela.** Ao fim do lote o indicador vira relatório (`resumoAberto`), com
  nome, motivo e ação por imóvel. Antes o motivo era coletado e jogado fora: via-se "1 falhou" e a
  fila era zerada na rodada seguinte, então o telefone errado de um proprietário nunca aparecia — e
  o imóvel voltava para a fila do dia seguinte com o mesmo número. As ações (corrigir telefone,
  dar como Perdido por `MOTIVO_PERDA_NUMERO_NAO_ENCONTRADO`) só aparecem quando `falhaEhDoNumero`:
  Evolution fora do ar não diz nada sobre o proprietário, e encerrar o imóvel ali seria dá-lo como
  perdido por um mau minuto do nosso servidor. Como no nudge, **pergunta antes** — número errado
  não é sinônimo de negócio perdido.

A fila mora num store, e não no modal, porque o corretor segue prospectando enquanto as mensagens
saem; o indicador fica montado no layout do painel (fora do `<main>`) para sobreviver à troca de
view. Cada envio bem-sucedido registra a tentativa em modo **silencioso** — dez toasts por cima do
formulário que ele está preenchendo tornariam a feature inutilizável; o resumo é um toast só, no fim.

### Mensagens agendadas

Mensagens programadas não são itens da Agenda. Vivem em `mensagens_agendadas`, têm os estados
`agendada`, `processando`, `enviada`, `erro` e `cancelada`, e aparecem na view `/mensagens`. Podem ser
criadas pelo corretor ou a partir do fluxo de disponibilidade.

Regras permanentes:

- o browser escolhe o imóvel, mas o trigger do banco relê nome/telefone da linha pertencente ao mesmo
  `user_id`; payload de cliente não escolhe arbitrariamente o destinatário;
- nome e telefone são fotografados no agendamento, preservando o que seria enviado mesmo se o
  cadastro mudar depois;
- `tipo` distingue mensagem `livre` de `verificacao-disponibilidade`. Mensagens antigas permanecem
  `livre` por padrão; texto isolado nunca é usado para inferir o tipo;
- mensagens de disponibilidade guardam `agenda_id` quando nasceram de um compromisso. O vínculo é
  opcional e usa `(agenda_id, user_id)`, impedindo referência cruzada entre contas inclusive em
  escritas privilegiadas; excluir o compromisso apenas limpa o vínculo;
- um cancelamento novo pode registrar `cancelamento_motivo`, `cancelamento_origem` e `cancelada_em`.
  Linhas canceladas antigas sem esses dados continuam válidas, e o cancelamento manual grava origem
  e motivo `usuario`;
- **agendar não é garantir o envio.** Uma mensagem `verificacao-disponibilidade` é reavaliada pelo
  worker imediatamente antes do efeito externo, contra o estado atual do imóvel e as evidências
  estruturadas de `calculo/evidenciaDisponibilidade.ts`, pela função pura
  `calculo/decisaoMensagemDisponibilidade.ts`: imóvel `retirado` ou fora de
  `DISPONIBILIDADE_STATUS_ALVO` cancela a mensagem (`imovel-indisponivel`, origem `worker`);
  evidência positiva vigente em E com `E + VERIFICACAO_DISPONIBILIDADE_DIAS` depois da data da
  mensagem a reagenda para esse dia, na mesma hora (`reagendada_em`, `reagendamento_motivo`,
  `data_envio_original`); sem evidência, ou com evidência `conflitante`, nada muda e a mensagem
  segue o fluxo de sempre. Visita não realizada não cria evidência nova: E continua sendo o registro
  da combinação. Mensagem `livre` não passa por nada disso; falha ao carregar os fatos vira
  `erro`/`revalidacao-falhou`, nunca envio;
- **mensagem `livre` vinculada a imóvel é revalidada no worker** e não é enviada quando o imóvel
  está `Perdido`, `Locado` ou `retirado` (`calculo/mensagemLivreImovel.ts`, lida pelo worker e pelo
  modal, que não agenda nesse caso). O worker lê o imóvel pelo `imovel_id` + `user_id`, nunca pelo
  telefone, e cancela a linha `processando` com `imovel-indisponivel`, origem `worker`; falha de
  leitura vira `erro`/`revalidacao-falhou`. Livre sem imóvel segue como antes. A lista é
  deliberadamente mais estreita que o alvo do M4 (LD-163, 26/09/2026);
- **`retomada-retirado` é o recontato programado de um imóvel retirado** (Retirados, Fase B). O
  worker trabalha com lista fechada de tipos (B1, `classificarTipoParaEnvio`): `livre` e
  `verificacao-disponibilidade` seguem como acima; `retomada-retirado` vira
  `erro`/`retomada-envio-desabilitado` e qualquer outro valor vira `erro`/`tipo-desconhecido`,
  sempre antes de instância, revalidação, consolidação, histórico ou envio. O banco aceita o tipo
  desde o B2 (`20261001210000_retomada_retirado_schema.sql`), com as invariantes no próprio banco,
  valendo também para o service role: uma retomada nasce `agendada`, para imóvel do mesmo
  `user_id`, `retirado`, em `DISPONIBILIDADE_STATUS_ALVO`, com data futura, sem `agenda_id` (não é
  compromisso de Agenda) e sem `imoveis_consultados`; há no máximo uma ativa
  (`agendada`/`processando`) por imóvel; nenhuma linha entra nem sai do tipo, e o `imovel_id` de uma
  retomada existente é imutável, mesmo para outro imóvel retirado válido (para mudar o alvo, cancela e
  programa outra); livre ↔ verificação continua sem regra nova. A validação roda só na linha que resulta
  `agendada`, porque o claim, a expiração e o worker atualizam em lote e uma exceção ali abortaria o
  lote de todas as contas. Reativar o imóvel cancela as retomadas `agendada` dele
  (`imovel-reativado`, origem `automacao`); tirá-lo do status-alvo cancela com
  `imovel-indisponivel`, que prevalece quando as duas coisas acontecem na mesma atualização; o
  trigger é próprio (`trg_retomada_retirado_imovel`), separado do M3/M4, e fail-open: a falha vai
  para `log_eventos` (`retomada-cancelamento-falhou`) e, se nem o log puder ser gravado, a mudança no
  imóvel conclui mesmo assim. Excluir o imóvel nunca falha por causa dela: pela RPC a agendada é
  apagada como as outras; pelo DELETE direto, a FK `on delete set null` a cancela como
  `imovel-excluido`. O B4 oferece programação/edição no `ModalImovel` somente para retirados,
  sem reativar nem enviar. `retomadaImovelId` é identidade explícita; o resolver puro rejeita
  vínculos concorrentes e aceita a identidade válida de uma edição persistida. O modal comum
  aceita apenas `TipoMensagemComum`, e retomadas da gestão de mensagens passam pela UI própria,
  inclusive para cancelar. `/api/retomadas` autentica com o token do usuário e anon key (RLS),
  relê o imóvel e atualiza a mesma programação por id, dono, tipo, imóvel, `agendada` e
  `updated_at`; zero linhas é conflito. O destinatário é somente leitura, a data usa Brasília,
  o padrão é seis meses às 09h e os atalhos 3/6/12 preenchem uma programação pontual. A flag
  `RETOMADA_B4_LOCAL=1` exige `NODE_ENV=development`, ausência de Vercel/CI e Supabase em loopback;
  default, Preview e Production permanecem desligados. B1 continua bloqueando todo envio;
- **uma mutação só no banco.** `private.aplicar_transicao_disponibilidade(imovel, user_id, acao, …)`
  é a única implementação de "encerrar" (apaga lembretes abertos e cancela verificações pendentes) e
  de "confirmar" (conclui lembretes com `completion_reason`, garante um lembrete em E + cadência,
  reagenda a verificação mais antiga e cancela as demais do mesmo imóvel antes dessa data). As RPCs
  `registrar_confirmacao_disponibilidade` e `encerrar_disponibilidade_imovel` só autorizam (dono por
  `auth.uid()`; sob service role, pela linha do imóvel, e só ela aceita `p_mensagem_processando`, a
  linha que o worker já reclamou) e chamam a interna. O trigger
  `trg_transicao_disponibilidade_imovel` chama a mesma função com `NEW.id` e `NEW.user_id`, sem
  `auth.uid()`, sempre que o imóvel sai do alvo ou é retirado, por qualquer caminho (webhook, Sophia,
  assistente, RPC de locação, cliente); falha interna vai para `log_eventos`
  (`transicao-disponibilidade-falhou`) e não derruba a mudança de status. Tudo é idempotente:
  repetir a transição não cancela, reagenda nem cria nada de novo. As constantes SQL
  `private.disponibilidade_status_alvo()` e `private.verificacao_disponibilidade_dias()` são gêmeas
  das TS, com teste amarrando as duas;
- **um contato por proprietário, não uma mensagem por imóvel.** O proprietário é
  `(user_id, proprietario_telefone_canonico)`, nunca o nome. Ao enviar uma verificação, o worker
  reavalia as outras verificações `agendada` do mesmo proprietário no mesmo dia civil operacional e,
  quando todas são o modelo do sistema intocado (`ehTextoPadraoDisponibilidade`), envia uma mensagem
  só (`mensagemConfirmacaoDisponibilidadeConsolidada`) gravando em `imoveis_consultados` por quais
  imóveis perguntou. A consolidação é em dois tempos: antes do POST as candidatas só são
  **reservadas** (`agendada` → `processando` com `reservada_para_mensagem_id` = âncora, condicionado
  a `agendada`; é a coluna, e não o status, que distingue no banco "reservada para uma consolidação"
  de "reclamada para envio"); só depois de o envio ser aceito a RPC `efetivar_consolidacao_contato`
  (service role, uma transação) grava juntos âncora `enviada` + texto que saiu + `imoveis_consultados`,
  absorvidas `cancelada`/`contato-consolidado` apontando para a âncora em `consolidada_em_mensagem_id`
  com a reserva limpa, e as notas `wa:` (montadas no TypeScript, gravadas por `registrar_nota_imovel`
  na mesma transação). Falha ANTES de o POST começar devolve as reservadas a `agendada`; falha DEPOIS
  de o POST ter começado (timeout, rede, resposta perdida, RPC recusada) não prova que a mensagem não
  saiu: as reservadas viram `erro`/`consolidacao-resultado-incerto` mantendo o vínculo, nunca voltam à
  fila (contato duplicado) e nunca viram `contato-consolidado` (não comprovado). A varredura do claim
  trata a reserva órfã (`processando` + reserva + 10 min) como `consolidacao-interrompida`, antes da
  regra genérica e com a mesma lógica. A persistência registra o contato que houve, nunca o
  pretendido; a reserva nunca significa consolidação concluída. Texto editado pelo corretor nunca é
  reescrito e
  segue sozinho. A nota `wa:` é gravada em cada imóvel consultado. O estado de cada imóvel continua
  individual, e uma resposta do proprietário não se aplica a todos sem contexto inequívoco (isso
  ainda não é interpretado automaticamente);
- **a tela explica, nunca decide.** `calculo/explicacaoMensagemAgendada.ts` (puro) transforma só os
  campos estruturados de uma mensagem em linguagem operacional, e é a única fonte do que
  `/mensagens` e o assistente dizem sobre ela: motivo humano do cancelamento (pelo usuário; imóvel
  indisponível; imóvel excluído; disponibilidade já confirmada), reprogramação com as duas datas
  (`data_envio_original` → `data_envio`), "Incluída em outra mensagem" para `contato-consolidado` (o
  banco continua `cancelada`; nenhum status novo), "Perguntou pela disponibilidade de N imóveis" a
  partir de `imoveis_consultados` (códigos só quando todos estão carregados; nunca UUID), e a
  tradução do código de `erro` em famílias: não enviada (janela, revalidação, transição, instância,
  telefone), falha no envio (recusa do provedor), envio não confirmado (resultado incerto,
  consolidação ou processamento interrompidos, e qualquer código desconhecido, sempre com a
  orientação de conferir o histórico do imóvel antes de novo contato) e enviada com registro
  incompleto. O código técnico fica em `tecnico`, para áreas administrativas; a tela normal nunca o
  mostra, nem cita reserva, claim, RPC ou trigger. Nada disso é ação: resultado incerto é só
  leitura. Mensagem `livre` recebe apenas o que os próprios campos provam, sem semântica de
  disponibilidade e sem ser escondida por causa do estado do imóvel. Na Agenda,
  `rotuloAutomacaoLembrete` marca o lembrete concluído pela transição ("Concluído por confirmação
  de disponibilidade", por `completion_reason`) e o criado/reposicionado por ela ("Próxima
  verificação programada automaticamente", por `reason_code`); lembrete tocado à mão continua sem
  rótulo. O assistente (`consultar_mensagens_agendadas`) recebe `tipo`, `situacao`, `explicacao`,
  `imoveisConsultados`, `incluidaEmOutraMensagem` e `reprogramada` pelo mesmo módulo e só explica;
- a central de mensagens lista agendamentos ativos (`agendada` ou `processando`) por `imovel_id`
  e sempre filtra a leitura pelo `user_id` autenticado; Realtime atualiza a lista e uma releitura
  periódica cobre ambientes em que a tabela ainda não foi publicada no canal;
- `claim_mensagens_agendadas` usa `FOR UPDATE SKIP LOCKED`, de modo que execuções concorrentes não
  obtêm a mesma mensagem;
- o worker aceita no máximo a janela de dez minutos. Atraso maior vira `janela-expirada`; nunca envia
  de surpresa hoje uma mensagem prometida para ontem;
- o Supabase `pg_cron` chama `/api/cron/mensagens` a cada minuto com `CRON_SECRET`. O worker usa
  service role, busca a instância do próprio `user_id`, envia sequencialmente e persiste a saída no
  histórico bidirecional;
- o claim é repetido somente em falha transitória (fetch que não completou, 5xx do gateway,
  SQLSTATE das classes 08/40/53/57), com o motivo classificado por allowlist em `log_eventos`
  (`agendamento-fila-indisponivel` / `agendamento-fila-recuperada`); recusa determinística não é
  repetida. Uma linha `processando` há mais de dez minutos pertence a um worker morto (a função vive
  no máximo 300 s) e o próprio claim a vence como `erro`/`processamento-interrompido` — nunca volta
  à fila, porque o envio pode ter saído antes da morte;
- falha de persistência após envio não recoloca a mensagem na fila, evitando duplicidade real.
- excluir um imóvel chama `excluir_imovel_com_dependencias`: na mesma transação bloqueia a fila,
  remove mensagens `agendada`, exclui a agenda vinculada e só então exclui o imóvel. Se um envio
  já está `processando`, a exclusão inteira falha para nunca concluir em paralelo ao efeito externo.
  Mensagens concluídas permanecem como histórico, com a fotografia do destinatário; o worker ainda
  relê o estado imediatamente antes do envio para descartar um item removido do lote em memória.

Configuração e verificação do job ficam em [DEPLOY.md](DEPLOY.md); não presuma que aplicar o schema
sozinho cadastrou URL e segredo no Vault.

### Contatos: pessoa ≠ telefone ≠ imóvel

A fundação relacional de contatos (migration `20260921183930_contatos_fase1a`) separa três coisas
que `imoveis.proprietario_nome/telefone` misturavam. **`contatos.id` é a identidade da pessoa**;
nome e telefone nunca identificam ninguém e o sistema nunca agrupa pessoas por nome.
**`contatos_telefones` é o canal**: uma pessoa tem 0..N números com histórico (`desativado_em`,
`motivo`), o canônico vem da mesma `telefone_canonico()` do legado, e só o número **ativo** é único
por conta (`unique (user_id, telefone_canonico) where desativado_em is null`) — regra de roteamento,
não de identidade; o mesmo número pode existir em outra conta. **`imoveis_contatos` é N:N** (não
existe `imoveis.contato_id`): `papel` é só `proprietario | contato`, `relacao` é texto livre
("filha", "administradora"), e `principal` — no vínculo, ≤ 1 vigente por imóvel — significa *com
quem falar sobre este imóvel*, não *quem é o dono*; um principal pode não ter telefone ativo, e
quem precisar de canal falha explicitamente. Vínculo nunca é apagado: `encerrado_em` + motivo.
`contatos_revisoes` é a fila persistente do que só um humano decide (mesma pessoa ou outra? qual
nome?); "precisa de revisão" é derivado da fila, não de um booleano. Fusão de pessoas é humana
(`fundido_em_contato_id` como lápide, ainda sem RPC). O browser só **lê** as quatro tabelas (RLS por
dono; grants só `select`); toda escrita é por trigger `security definer` ou, futuramente, RPC. As
views `imoveis_contato_principal` e `imoveis_proprietario` separam "com quem falo" de "quem é o dono".

**Compatibilidade com o legado (transição).** `proprietario_nome/telefone/_canonico` continuam
existindo e continuam sendo o que webhook, Sophia, lote, M2/M3/M4 e a UI leem; passam a ser
**projeção** com precedência fixa: principal vigente → senão, o **único** proprietário vigente →
senão (zero ou dois+ proprietários, sem principal) **NULL** — nunca se escolhe uma pessoa por
`updated_at`, ordem, nome ou id. A projeção grava só quando o valor muda e respeita revisão
pendente **por dimensão e por escopo**: uma revisão de nome congela só `proprietario_nome`, uma de
telefone só `proprietario_telefone`; revisões nascidas de um imóvel (`nome-alterado-legado`,
`telefone-alterado-legado`, `nome-divergente-importacao`) valem só para aquele imóvel e morrem com
ele; as de pessoa (`nome-divergente-backfill`, e as reservadas `fusao`/`telefone-conflito`) valem
para todos os imóveis da pessoa. Dimensão congelada não é sobrescrita nem anulada.

INSERT legado (modal, pré-cadastro, importação, promoção do Garimpo) cria ou resolve a pessoa pelo
número **ativo** (resolução de canal, não prova de identidade): se o nome informado não é exatamente
o nome confirmado da pessoa — inclusive quando ela ainda não tem nome — vincula **e** abre
`nome-divergente-importacao`; **telefone nunca autoriza preencher ou renomear `contatos.nome`**.
Sem telefone confiável nasce pessoa própria; nunca se agrupa por nome. UPDATE legado de
nome/telefone (o modal atual) é **aceito na coluna e registrado como revisão**
(`telefone-alterado-legado` / `nome-alterado-legado`, uma por imóvel, com histórico): o modelo novo
não é alterado por ele, porque trocar o número pode ser "corrigi o número da mesma pessoa" ou
"agora falo com outra pessoa", e introduzir/trocar um nome pode ser correção ou outra pessoa — isso
não se adivinha; toda introdução ou alteração de nome pelo legado que não esteja semanticamente
resolvida vira revisão. Imóvel sem nenhum vínculo (nem histórico) que ganha nome/telefone depois
recebe o primeiro contato pela mesma regra conservadora do INSERT.

O backfill (por conta, por `(user_id, telefone canônico)`; classes A–G; ambíguos viram revisão
`nome-divergente-backfill`; sem telefone plausível é uma pessoa por imóvel) é idempotente, não
escreve no legado, deixa o relatório em `log_eventos` (`contatos-backfill`) e **nunca reabre
vínculo histórico**: imóvel com qualquer vínculo, vigente ou encerrado, é pulado, porque um vínculo
encerrado é decisão humana. Número já ativo numa pessoa é reaproveitado só como canal: nome legado
diferente do confirmado vira `nome-divergente-importacao` por imóvel.

**A qual imóvel a mensagem pertence (motor da 1a-B).** Resolver a pessoa não resolve o assunto:
uma pessoa pode ter vários imóveis. `web/lib/calculo/atribuicaoMensagem.ts` é a função **pura** que
decide isso, e nada a chama ainda — a integração com o webhook é fatia própria. Precedência única:
(1) **referência explícita** no texto ao **código** ou ao **endereço/edifício/unidade/bairro**
inequívoco de um imóvel vinculado (regra conservadora: dois imóveis na mesma rua sem número ou
unidade continuam em empate `pendente`; número solto não casa unidade sem marcador `ap`/`bloco`); (2) exatamente um imóvel
plausível com **tentativa pendente** elegível (mesma regra do nudge: `aguardandoResultado` dentro de
`DIAS_COBRANCA_RESULTADO`); (3) exatamente um imóvel plausível com **mensagem programada enviada**
dentro de `ATRIBUICAO_MENSAGEM.janelaAgendamentoHoras` (48 h), expandindo a consolidação
(`imoveis_consultados`) — mensagem única que perguntou por dois plausíveis é empate, a âncora não
ganha; (4) exatamente um imóvel plausível. Qualquer outro caso é `pendente`. **Um nível com dois
candidatos encerra a busca** — não se desce para desempatar; a contagem do nível 2 é por imóvel, não
por tentativa. **Terminal para atribuição** é `Perdido`, `Cancelado`, `Locado` ou `retirado` — lista
própria do módulo, porque **"Sem resposta" continua plausível** aqui (é o público do follow-up, e o
silêncio de ontem é quem responde hoje). Terminal só é alcançado por referência explícita (ou, desde
o B3 de Retirados, pelo contexto de retomada descrito adiante), e o resultado sai marcado como
histórico. `imoveis.updated_at` não participa de nenhuma decisão (ele
muda por motivos alheios à conversa, inclusive pela projeção de contatos); o instante de referência
é `mensagem.recebidaEm`, vindo da entrada — mesma entrada, mesma saída, em qualquer máquina e em
qualquer ordem de array. Endereço no texto foi avaliado e **rejeitado** como referência nesta fase:
na carteira real há imóveis com endereço sem número e contatos com dois imóveis no mesmo logradouro,
e o falso positivo é pior que a pendência.

**Sombra da atribuição (1a-C1).** O webhook continua escolhendo o imóvel como sempre escolheu — o
`order("updated_at").limit(2)` segue lá, de propósito — e, **depois da resposta sair** (`after()`),
roda em paralelo a resolução do modelo novo: canal ativo → contato (seguindo `fundido_em_contato_id`
com profundidade limitada, ciclo detectado e tenant nunca atravessado) → vínculos vigentes →
`resolverAtribuicaoMensagem`. O resultado **não decide nada**: vai para `log_eventos`
(`webhook-atribuicao-shadow`, ou `webhook-atribuicao-falhou` como aviso) num evento por mensagem,
com categoria da comparação (`concordante`, `divergente`, `novo-pendente`, `novo-sem-candidatos`,
`terminal-historico`, `sem-contato-relacional`, `falha`), nível, contagens e ids técnicos — sem
telefone, nome, texto ou endereço. `observarAtribuicao` **nunca lança**: qualquer falha vira
categoria `falha` e o fluxo legado segue intacto. O shadow não escreve dado de negócio, não chama
IA nem transcrição e não carrega `notas`. Trocar a escolha do imóvel é a fatia seguinte, e só com
os números que esta produzir — em Production, 46% dos contatos têm apenas imóveis terminais, e
trocar a regra sem medir isso apagaria mensagens que hoje aparecem na caixa.

Quatro fatos que a sombra deixa registrados para quando o imóvel passar a ser escolhido pelo motor,
e que **não** estão implementados: (1) no ponto em que a sombra roda, o imóvel legado nunca é nulo
— o casamento por telefone já resolveu um —, então "sem imóvel legado" só passa a existir quando o
motor virar autoridade; (2) a janela de 48 h atravessa duas representações de tempo (o `enviado_em`
`timestamptz` das mensagens programadas, convertido por `instanteParaISOOperacional`, e o ISO local
da mensagem recebida), e isso precisa de teste de fuso explícito antes do cutover; (3) o cutover é
a primeira etapa que vai precisar carregar `notas` dos candidatos, para o dedupe do `wa:<id>` entre
imóveis do mesmo contato e para o contexto agregado que a IA lê; (4) o armazenamento de uma mensagem
sem imóvel resolvido precisa de regra estável — a planejada é o menor id entre os candidatos —,
porque uma regra que dependa de estado mutável muda de linha entre duas entregas do mesmo evento e
duplica a mensagem.

**Autoridade parcial (1a-C2.1a).** A resolução acima deixou de ser sombra: o webhook a calcula
uma vez por mensagem, de forma síncrona, antes da nota (nas recebidas, depois da transcrição,
porque a referência explícita lê o texto), e a função pura `decidirImovelOperacional`
(`web/lib/calculo/autoridadeAtribuicao.ts`) escolhe o imóvel operacional. O motor manda
**somente** quando resolveu um imóvel não terminal; pendente, sem candidatos, terminal, sem
contato relacional, falha técnica, estado desconhecido e falha ao carregar o imóvel do motor
(sempre por `id` e `user_id`) caem no **legado explícito**, com o motivo registrado. A mesma
regra vale para recebidas e para saídas `fromMe`, e a nota `wa:`/`wa-enviada:` guarda o
metadado opcional `atribuicao` (autoridade, estado, nível ou nível do empate, contato, ids de
candidatos e terminais, imóvel do legado e do motor, motivo do fallback), sem migration e fora
de `tipos.ts`; nota antiga sem o campo continua válida. O evento por mensagem passou a ser
`webhook-atribuicao` (falha segue `webhook-atribuicao-falhou`). **Portão de efeitos no empate
(1a-C3-B):** quando `avaliarPortaoEfeitos` devolve `pendencia === true` (`novo-pendente`, 2+
imóveis plausíveis sem contexto inequívoco), o webhook grava a mensagem no histórico com o
metadado `atribuicao` (`estado: "pendente"` e `candidatos`), suprime os quatro efeitos
operacionais (`followup`, `tentativa`, `encerramento`/retirada e `agenda` ficam `barrado`),
evita chamada desnecessária à IA e a tela de Mensagens sinaliza a ambiguidade com links para os
imóveis candidatos. Nos demais estados (`concordante`, `divergente`, `contexto-retomada`,
`sem-contato-relacional`, `falha`), o fluxo segue sem regressão. A consulta legada por
`updated_at` segue existindo só como fallback e caminho de rollback.

**Resposta a uma retomada (Retirados, Fase B / B3).** O motor tem um nível entre a referência
explícita e o resto, `contexto-retomada`: exatamente um imóvel vinculado **retirado** que recebeu
uma mensagem `retomada-retirado` com status `enviada` dentro de
`ATRIBUICAO_MENSAGEM.janelaRetomadaHoras` (48 h, a mesma semântica de janela do N3, e nunca maior
que a janela do N3, que é a que limita a consulta dos envios) resolve nesse imóvel, marcado
`terminal`. Ele fica **antes** da saída "sem plausíveis" (o dono que só tem o retirado não fica sem
candidato) e antes do N2, do N3 e do N4, então vence o ativo do mesmo dono que hoje ganharia como
único plausível; a referência explícita continua soberana. Contexto de **outro** imóvel conta como
concorrência e vira `pendente` nesse nível: tentativa pendente elegível ou mensagem enviada na
janela do N3 num plausível, ou retomada em outro retirado. O contexto do próprio retirado não
concorre. Tipo e status são exigidos explícitos, então contexto sem eles (e qualquer outro tipo, ou
retomada agendada, processando, cancelada ou em erro) se comporta como antes; uma retomada cujo
imóvel foi reativado antes da resposta cai no N3 normal, sem regra especial. Na autoridade, é a
**única** exceção à regra do terminal: o motor vence quando resolveu por `contexto-retomada` com
`terminal === true`; referência explícita a um Perdido, marca ausente e qualquer outro nível seguem
com o legado. Os efeitos de sempre vão para o retirado (nota, follow-ups, sugestão da IA e agenda),
o encerramento automático continua barrado para retirado (B0) e nada reativa o imóvel. Sem
retomada enviada, nada muda: o caminho só existe depois do envio da retomada (B5).

**Uma mensagem, uma identidade por conta (1a-C2.1b.1).** A identidade da mensagem é `user_id` +
`key.id` da Evolution (há uma instância por conta: `whatsapp_instancias` tem `primary key
(user_id)`), e a família do id é a de `idExternoDaNotaWhatsapp` (`wa:`, `wa-enviada:`,
`wa-contexto-recebida:`, `wa-contexto-enviada:`; `wa:<id>:encerrado` é nota derivada e fica fora),
espelhada em SQL por `whatsapp_mensagem_externa_id`. O webhook (recebida e `fromMe`) grava por
`registrar_nota_whatsapp_conta`: sob um advisory lock por `user_id` + id, procura a mensagem em
**todos** os imóveis da conta, direto no JSONB (notas antigas contam, sem backfill), e só grava se
ela não existe; duplicata no mesmo ou em outro imóvel não repete IA, tentativa, follow-up, agenda
nem encerramento, e falha da RPC não cai para a gravação por linha (log de erro, 200, nada
gravado). O envio feito pelo próprio Angario com imóvel conhecido (painel e cron **sem**
consolidação) grava por `registrar_nota_whatsapp_origem`, sob o mesmo lock: **a origem declarada
vence o eco `fromMe`**: um eco (`wa-enviada:<mesmo id>` com origem `webhook-evolution`) que
tenha caído em outro imóvel é removido de lá, e um eco no próprio alvo é substituído no lugar pela
nota da origem (a mais rica, sem a `atribuicao` do eco); qualquer outra ocorrência fora do
conjunto é `conflito` e nada se move. Id interno (`api:<uuid>`, `agendamento:<uuid>`, quando a
Evolution não devolve `key.id`) não se correlaciona com eco e é marcado `fallback-interno`. A
importação de conversa continua pela primitiva por linha, porque replica o mesmo id em N imóveis
de propósito. A garantia depende de a nota continuar no JSONB: se outro fluxo a apagar (lost
update, LD-281), uma reentrega posterior volta a ser tratada como nova.

**A consolidação entra na identidade por conta (1a-C2.1b.2).** Uma verificação consolidada
pergunta por vários imóveis numa mensagem só, e o histórico de cada um precisa dela: para a
identidade X e o conjunto consultado S (`imoveis_consultados`, sem repetição), ao fim da
efetivação os imóveis que têm X são **exatamente S**. N cópias em S são deliberadas; nenhuma fora
de S. `efetivar_consolidacao_contato` chama `registrar_nota_whatsapp_origem` uma vez, na própria
transação, com o mesmo advisory lock do webhook, do painel e do cron simples: o eco `fromMe`
dentro de S é substituído pela nota da origem, o eco fora de S é removido, uma ocorrência que
não é eco dentro de S conta como já presente e fica como está, e qualquer ocorrência que não é
eco fora de S é conflito. **Efeito do envio e cópia do histórico são separados:** a efetivação só
roda depois de a Evolution aceitar o envio, então âncora `enviada` e absorvidas
`contato-consolidado` acontecem exatamente uma vez (o gate é a âncora `processando` sob `for
update`); o histórico roda numa subtransação, e conflito ou erro o desfazem inteiro, nunca os
efeitos. Um envio confirmado nunca vira `consolidacao-resultado-incerto` por causa da nota: o
cron registra um evento `historico-envio-atribuicao` (`origem: consolidacao`) só para conflito,
eco reconciliado ou id interno, nunca um por imóvel.

**Fronteira com a 1b.** A resolução por canal segue a lápide (`fundido_em_contato_id`) até o
sobrevivente como rede de segurança, mas a RPC de fusão da 1b é obrigada a reparentear os vínculos
e a desativar/reparentear os números do absorvido, para que nada volte a resolver para ele;
contato arquivado continua resolvendo (arquivar é esconder da lista, não negar a pessoa) e a 1b
decide o que fazer ao vinculá-lo de novo. Para a 1a-B/1a-C: a projeção que muda o legado passa
pelo `trg_imoveis_updated_at` normal (a linha mudou de fato), e por isso **`updated_at` não pode
ter semântica de seleção de imóvel** em nenhum consumidor — a arquitetura de atribuição já
determina isso. Consumidores que agrupam por `proprietario_telefone_canonico` —
`contextoProprietario.ts` (M2) e `disponibilidadeMensagem.ts` (M3/M4) — continuam válidos e migram
para `contato_id` só na 1c.

### Modelo de RLS

Supabase (Postgres + Auth) é o backend dos **dados**. O CRUD normal do painel usa o cliente
autenticado diretamente; rotas participam quando há secret, integração externa ou trabalho
privilegiado. O isolamento do acesso de usuário é definido pelas políticas RLS
(`auth.uid() = user_id`) em `supabase-schema.sql`. O schema também declara os grants da Data API:
`anon` não acessa tabelas; `authenticated` recebe apenas as operações usadas pelo browser; tabelas
de credenciais, administração e auditoria ficam exclusivas da service role no servidor. Grants não
substituem RLS. Ao adicionar dado user-scoped, ele precisa de políticas RLS no mesmo padrão,
tipo explícito e tradução consistente entre banco e domínio — nos dados centrais, pelo par
`toDb*`/`fromDb*` em `web/lib/persistencia/mapeadores.ts`; features isoladas podem ter adaptadores
tipados próprios. Tabelas que guardam secrets (`whatsapp_instancias`, `google_contas`, `admins`) não
ganham políticas de cliente apenas para facilitar uma tela: são acessadas por rotas autenticadas.
`imoveis (id, user_id)` é único (`imoveis_id_user_id_key`, redundante com a PK) para que tabelas
filhas possam declarar FK composta por tenant, `references imoveis (id, user_id)`, como já fazem
`agenda` e `mensagens_agendadas`; nenhuma FK depende dela ainda.

**A produção carrega uma rede extra que o repositório não consegue reproduzir.** O banco tem uma
event trigger legada, `ensure_rls`, que liga RLS sozinha em qualquer `create table` no `public`.
Ela pertence à role `postgres` e não há como recriá-la a partir do repositório: `create event
trigger` exige superuser, e hoje no Supabase nem `postgres` é — só `supabase_admin`. Projeto novo
nasce sem ela. A garantia que vale é estática e mora em `web/tests/rls-obrigatoria-schema.test.ts`:
todo arquivo SQL que cria tabela precisa ligar RLS nela no mesmo arquivo. As 29 tabelas já
satisfazem isso no `supabase-schema.sql` e em cada migration, então a trigger é redundância — ao
criar tabela, não conte com ela.

**Ao consultar o banco por fora do app — SQL editor, MCP do Supabase, service role — a RLS não
vale, e o banco tem mais de uma conta**: a real do corretor, a de teste do `seed-teste.mjs` e
sobras de experimentos. **Toda consulta administrativa leva `where user_id = '...'`.** Não é
zelo: em 27/07/2026 uma análise de conversão por origem foi montada sem esse filtro, misturou as
contas e foi apresentada ao corretor com números de seed dentro — inclusive imóveis "Locado" numa
carteira que nunca locou nenhum. Quem pegou o erro foi ele. Número estranho na análise (locação
onde não devia haver, angariação demais) é sintoma disto antes de ser sintoma de bug no cálculo.

### As rotas de servidor e integrações privilegiadas

São as exceções ao acesso normal do browser. Uma rota deve proteger segredo, autenticar uma chamada
externa, executar trabalho com service role ou oferecer uma fronteira de custo/segurança que não
pode ser confiada ao cliente. Código que não satisfaz um desses critérios deve permanecer no núcleo
ou no cliente.

#### `api/whatsapp/enviar`

O envio direto de WhatsApp (Evolution API) existe por um motivo: o token da Evolution não pode
chegar ao browser. O fluxo é
`ModalWhatsapp` → `lib/envioWhatsapp.ts` (browser) → a rota (servidor) → Evolution.

Três regras ao mexer nela:

- **O destinatário sai do banco, não do browser.** A rota recebe `{ imovelId, mensagem }` e lê o
  telefone com o token de quem chamou (o RLS escopa ao dono). Aceitar o número do cliente
  transformaria a rota num disparador para qualquer número.
- **Toda requisição valida a sessão do Supabase** (`Authorization: Bearer <access_token>`). Sem
  isso, qualquer um na internet manda WhatsApp pela nossa instância.
- **O número de saída é do CORRETOR, não do deploy.** Nome da instância e token vêm da tabela
  `whatsapp_instancias` (uma linha por conta), lida com a service role — aquela tabela não tem
  política de leitura, porque o token é segredo. Só `EVOLUTION_SERVER_URL` continua sendo env var,
  e nenhuma delas leva `NEXT_PUBLIC_`. Sem linha na tabela a rota **recusa** (`sem-instancia`) em
  vez de cair num padrão: com vários corretores, o padrão é sempre o número de outra pessoa — e a
  resposta do proprietário voltaria para a caixa errada.

As partes puras (`numeroEvolution`, `mensagemFalhaEnvio` e o tipo `FalhaEnvio`) ficam em
`lib/calculo/whatsapp.ts`, para cliente e servidor concordarem no mesmo vocabulário de erros.

**O número: quem valida é o WhatsApp, não uma regex.** `numeroEvolution` só confere o *formato*
(DDI 55 + DDD + 8–9 dígitos); antes de enviar, a rota chama `/chat/whatsappNumbers` e usa o **jid
canônico** que volta. Isso resolve duas coisas que regex nenhuma resolve:

- **O nono dígito.** O WhatsApp guarda muitos celulares brasileiros *sem* o 9 — em Londrina,
  `5543998024316` e `554398024316` são a mesma conta, e o jid canônico é o sem o 9. Uma versão
  antiga deste código exigia "9 dígitos começando em 9" e **recusava números reais que funcionam**.
  Não reintroduza essa regra.
- **O telefone estrangeiro.** `telefoneWhatsapp()` prefixa `55` em qualquer número de 10–11 dígitos,
  então `+1 415 555 2671` vira `5514155552671` — que passa por qualquer teste de forma. Só a
  consulta revela que não existe, evitando mandar mensagem para um estranho.

#### `api/whatsapp/conexao` — o corretor reconecta o próprio número

O número cai — a sessão do WhatsApp Web expira, o celular fica dias sem internet, alguém
desconecta o aparelho pareado. Até aqui o corretor **não sabia**, descobria pelo toast de falha no
meio de um lote, e a única saída era alguém com acesso ao painel da Evolution ler o QR Code por
ele. Esse último passo é o que trava a operação com mais de um corretor: aquele painel tem as
instâncias de todo mundo.

**A decisão que dá forma à rota: ver e reconectar o próprio número não precisa da global api key.**
Criar e apagar instância precisa — e isso continua fora do app, com quem opera. Perguntar o estado
e pedir o QR funcionam com o **token daquela instância**, que já vive em `whatsapp_instancias` e já
é lido pela rota de envio. Nenhum poder novo entra no sistema por causa de uma tela de
conveniência. O token, claro, não volta ao browser: a rota o usa e devolve só estado e QR.

**O que fala com a Evolution mora em `api/whatsapp/_conexao.ts`** (o `_` o mantém fora do
roteamento), compartilhado com `api/admin/conexao` — mesmo papel de `_espelho.ts` no Google. A
duplicação seria especialmente traiçoeira aqui porque as três sutilezas abaixo foram **medidas**,
não lidas na documentação: uma segunda cópia escrita a partir dos docs nasceria com o campo
"conectado como…" eternamente vazio, sem erro nenhum. Há teste estrutural fixando que os três
endpoints da Evolution são chamados de um arquivo só. O `pedirQr` é parâmetro porque pedir o QR faz
a Evolution **começar a parear**: faz sentido na tela de um corretor reconectando, e seria
disparar pareamento em série numa varredura de todas as contas.

Três coisas medidas contra a Evolution real em 01/08/2026, e não deduzidas da documentação:

- `connectionState` devolve `{instance:{state}}` — **sem `owner`, sem número**. O campo "conectado
  como…" teria ficado eternamente vazio, sem erro nenhum. O número sai de `fetchInstances`, e por
  isso ele só é consultado quando o estado JÁ é "conectado" (a única hora em que a tela o exibe, e
  quando o intervalo de consulta é o longo).
- A resposta de `fetchInstances` **inclui o token da instância**. Só `ownerJid` sai de lá — é a
  razão de `identidadeConectada` devolver uma string, e não o objeto para o chamador escolher.
- O QR aparece em formatos diferentes conforme a versão (`base64`, `qrcode.base64`, `code`), daí
  os três serem tentados. `qrParaImagem` normaliza o prefixo `data:`, senão a imagem quebrada só
  apareceria em produção.

Duas regras no cliente (`calculo/conexaoWhatsapp.ts`, puro e testado): **QR não aparece em
"conectando"** — ali ele já foi lido e a sessão está subindo; mostrar outro faz o corretor escanear
de novo, e o segundo pareamento derruba o primeiro, prendendo-o num laço. E **o intervalo de
consulta depende do estado**: rápido só enquanto algo muda, zero quando insistir não muda nada
(sem instância, sem ambiente) — cada consulta ocupa a mesma instância que precisa estar livre para
enviar.

#### `api/whatsapp/webhook` — a resposta do proprietário chegando

É a rota de entrada da Evolution: a **Evolution** chama quando uma mensagem chega ou uma saída
`fromMe` é observada no número do corretor. É o que fecha o buraco que o `aguardandoResultado` tapava na
marra — antes o app enviava e ficava cego, e o desfecho dependia de alguém lembrar de anotar.

O webhook hoje recebe os dois sentidos. Entrada do proprietário segue o fluxo de nota, transcrição,
classificação, encerramento seguro e agenda; evento `fromMe` confirma uma saída e a acrescenta ao
mesmo histórico. A rota `api/whatsapp/enviar` persiste a mensagem somente depois de a Evolution
confirmar o envio, e o worker de mensagens agendadas faz o mesmo. Todos usam o id real retornado pela
Evolution e `registrar_nota_imovel`, cujo append idempotente evita duplicar o envio quando API e
webhook observam a mesma mensagem. Se a mensagem saiu mas o append falhou, ela não é reenviada: o
webhook ainda pode recuperar o histórico, e duplicar uma mensagem real seria pior que uma lacuna.

As partes puras vivem em `lib/calculo/webhookWhatsapp.ts`; a rota só aplica.

**O filtro é o coração dela.** O número é o da imobiliária: por ele passa proprietário, mas também
colega, cliente e grupo. O evento não diz quem é quem — quem diz é a carteira do corretor. Daí a
cadeia, em que cada etapa só existe para descartar:

```
segredo → é mensagem recebida? → de qual corretor (instância)?
       → esse telefone é de algum imóvel DELE? → só então interessa
```

Regras ao mexer nela:

- **Não tem sessão de usuário**, então a autenticação é um segredo próprio
  (`EVOLUTION_WEBHOOK_SECRET`, por header **ou** no fim da URL — nem toda instalação da Evolution
  deixa configurar header). Ele protege o sentido contrário do usual: não esconde nada de quem
  hospeda a Evolution, e sim impede que qualquer um **poste** aqui forjando "o proprietário
  respondeu", o que envenenaria o ranking.
- **O `user_id` nasce do nome da instância**, nunca da requisição (ver "Modelo de RLS").
- **O telefone é casado por forma canônica**, e `telefoneCanonico()` é **gêmea** da função SQL
  `telefone_canonico()`. Divergir uma da outra faz o casamento falhar **em silêncio** — sem erro,
  sem log, só respostas que nunca acham o imóvel. Os testes rodam a mesma tabela de casos.
- **Idempotência sem tabela nova:** o id da nota é `wa:<id da mensagem>`, e
  `registrar_nota_whatsapp` faz checagem de duplicata e append numa instrução só. Isso resolve os
  dois problemas juntos — a reentrega da Evolution e a **rajada** (no WhatsApp as pessoas mandam
  três mensagens curtas, e um read-modify-write perderia notas sem dar erro).
- **A IA sugere o desfecho, o corretor confirma** (`sugerirNaTentativaPendente` mantém a marca de
  pendente). Ela lê uma frase solta, sem o resto da conversa.
- **Ela classifica a CONVERSA, não a frase** (`MAX_MENSAGENS_CONTEXTO`). Cada mensagem do WhatsApp é
  um evento próprio, então uma classificação por evento é uma classificação por pedaço de recado. No
  LD-110 (03/08/2026) o proprietário mandou "Boa tarde", "Por hora, não tenho interesse" e "Já está
  em negociação para venda" em três mensagens: nenhuma delas encerra o imóvel sozinha — a segunda é
  recusa mole pelo próprio prompt, e a terceira, isolada, é um fato sobre o imóvel e não uma resposta
  ao corretor —, e o imóvel ficou em "Novo contato" com a recusa escrita no histórico. Partir um
  recado em três mensagens curtas é o normal do WhatsApp, a mesma observação que fez a chegada de
  resposta virar UM aviso e o compromisso automático ter trava de um por imóvel/dia. As anteriores
  vão ao prompt como CONTEXTO, nunca como alvo: quem se classifica é sempre a mais recente, e
  encerrar por causa de uma mensagem antiga que a última não confirme é proibido no texto do prompt.
  O contexto é **bidirecional**: preserva a autoria das falas recentes do proprietário e do corretor.
  Sem a saída imediatamente anterior, uma resposta como “na quinta a gente se fala” perde a pergunta
  e a data concreta às quais está respondendo. As mensagens saem das notas lidas antes de a nota desta
  resposta ser gravada, filtradas por `ehNotaDeResposta`/`ehNotaDeMensagemEnviada` + `ehSoMidia` —
  marcador de mídia não desambigua nada, e a nota de encerramento é fala do sistema.
  O mesmo caso mostrou uma lacuna de VOCABULÁRIO: nenhum `MOTIVOS_PERDA_IA` cobria "vai vender em vez
  de alugar", e "Imóvel já vendido" seria falso enquanto a venda não fecha. Hoje isso é
  "Proprietário desistiu de alugar" — o fato que interessa é a locação que não vai acontecer, não a
  venda que aconteceu.
- **A agenda inteligente.** "Pode ser quinta às 10h" É um compromisso, e o webhook o cria
  (`compromissoDaResposta` + a inserção na rota). Antes a data ficava só em
  `sugestaoIa.retomarEm`, exibida numa lista de pendências que ninguém abre — o corretor tinha
  horário marcado pelo próprio proprietário e nada o avisava no dia. É escrita automática como o
  encerramento, mas **barata de errar**: compromisso errado custa um clique para apagar, enquanto
  encerramento errado tira um imóvel bom da carteira — por isso as travas são menores. As que
  existem: **sem data não cria** (inventar um dia faz ligar no dia errado); **data no passado não
  cria** (é leitura errada); **imóvel encerrado não ganha compromisso** (marcar retorno para quem
  acabou de dizer que já alugou); **um pendente por imóvel/dia** — a reentrega do mesmo evento já
  para na `registrar_nota_whatsapp`, mas no WhatsApp as pessoas mandam três mensagens curtas
  ("pode quinta", "às 10h", "combinado") e cada uma é um evento diferente com a mesma data. E a
  nota do compromisso **diz de onde ele veio**, com a frase do proprietário: compromisso que
  aparece sozinho e não se explica é compromisso que o corretor apaga por desconfiança.
  A `horaRetomar` entrou junto no esquema da classificação — é ela que separa "te ligo quinta"
  de "quinta às 10h", e só com hora o item cai na faixa de horários da agenda.
  Referência curta a dia da semana recebe ainda uma trava determinística: quando a mensagem recente
  do corretor contém uma única data futura confirmada, a resposta afirmativa é resolvida na semana
  dessa data, não automaticamente na semana de hoje. Assim, depois de “confirmado para 04/09; posso
  falar um dia antes”, “na quinta a gente se fala” aponta para 03/09; se já houver compromisso
  pendente do imóvel nesse dia, a trava de imóvel/dia impede a duplicação. Negação, dúvida, mais de
  um dia ou mais de uma data deixam a decisão para a classificação sem forçar calendário.

  A **confirmação de visita** tem também um caminho determinístico, sem depender de a IA extrair
  uma data de um “ok”. Ao escolher esse modelo, o corretor informa dia e horário; os dois viajam
  como `confirmacaoVisita` na nota da mensagem efetivamente enviada. Somente uma confirmação curta
  e inequívoca na resposta imediatamente posterior promove a intenção para a Agenda. Uma saudação
  isolada pode precedê-la, porque “Bom dia” + “ok” costuma chegar em dois eventos; pergunta, recusa,
  remarcação, resposta ambígua, data passada, nova mensagem do corretor ou “ok” sem esse metadado
  não criam compromisso. A criação continua usando a mesma trava por imóvel/dia e o mesmo
  espelhamento painel → Google Agenda dos demais compromissos automáticos.
- **As três escritas são INDEPENDENTES — nenhuma é pré-condição da outra.** A sugestão na
  tentativa, o encerramento e o compromisso derivam todos do que o proprietário ESCREVEU, não um
  do outro. A rota já teve um `return` quando não achava tentativa pendente, e ele levava junto o
  encerramento e a agenda. **Não ter tentativa pendente é comum e não diz nada sobre a conversa:**
  o registro automático de envio nasceu depois de boa parte dos contatos (imóvel antigo não tem
  tentativa); backfill e tentativa manual não levam `aguardandoResultado` de propósito; e passados
  `DIAS_COBRANCA_RESULTADO` dias o palpite deixa de ser cobrado. Medido em 28/07/2026: dos 14
  imóveis que já haviam respondido, **2 não tinham tentativa alguma e somavam 65 das 110
  respostas** — o LD-156 sozinho tinha 64, todas descartadas ali, com a chamada da IA já paga.
  O sintoma que abriu a investigação foi um compromisso perdido (LD-123, hora marcada por escrito
  que nunca chegou à agenda); o efeito grave era outro — **um "já aluguei" nesses imóveis não
  encerrava o registro**.
- **A exceção:** encerramento automático. Quando a resposta não deixa nada a fazer ("já aluguei",
  indisponibilidade definitiva, recusa terminal ou exclusividade vigente explicitamente informada),
  o imóvel vai para **Perdido** com o motivo, sem clique. **Outra imobiliária, sozinha, não é
  perda:** a classificação permanece aberta e uma trava determinística descarta o motivo
  `Optou por outra imobiliária` sem evidência textual de exclusividade vigente (ou de locação já
  concluída pela outra empresa). O que
  segura isso é o motivo sair de uma lista fechada e **menor** que `MOTIVOS_PERDA`
  (`MOTIVOS_PERDA_IA`, sem os que exigem julgamento), só valer junto de `recusou`, e uma segunda
  nota explicar na tela por que o status mudou — senão o imóvel sairia da carteira e a única
  explicação estaria no log do servidor. “O imóvel não está mais disponível” também encerra, mas
  com um motivo genérico próprio: a frase prova o encerramento, não se ele foi alugado, vendido ou
  retirado. Mencionar venda, informar seu preço ou aceitar propostas **não prova desistência da
  locação**: as duas modalidades podem coexistir, e `Proprietário desistiu de alugar` exige uma
  retirada inequívoca no próprio texto (“não vou mais alugar”, “somente venda”). Marcas de
  provisoriedade (“por enquanto”, “no momento”, “talvez”) mantêm o imóvel aberto.
  **Nunca vira "Locado":** "já aluguei por conta própria" é
  PERDA, e marcá-lo como ganho somaria à conversão, à comissão e à meta do mês um negócio que não
  existiu.
  Prazo relativo curto que completa uma conversa sobre disponibilidade ou visita (por exemplo,
  "daqui 10 dias") tem fallback determinístico: se a classificação não trouxer data, cria um
  compromisso de **retorno** no dia calculado, sem fingir que uma visita ou horário já foi combinado.

#### `api/ia` — operações especializadas de IA (OpenAI)

A rota atende operações tipadas: roteiros e ranking, análises de Dashboard/Mapa/Foco, extração e
geração de anúncio, abordagem de anúncio e atendimento ao proprietário. O fluxo espelha o do
WhatsApp — `lib/ia.ts` (browser) → a rota (servidor) → OpenAI. Tipos conhecidos passam pelo
`lib/servidor/ia/dispatcher.ts`; cada domínio pode ganhar um handler especializado sem transformar a
rota em outro monólito. Operações ainda não extraídas permanecem no fluxo legado da rota.

A chave (`OPENAI_API_KEY`, **sem** `NEXT_PUBLIC_`) é cobrada por token consumido. Sem ela o app
não quebra: os botões respondem "não configurado" e o resto segue igual.

A chave sozinha nunca habilita chamadas locais, nem mesmo com `NODE_ENV=production`. A autorização
automática exige simultaneamente `VERCEL=1` e `VERCEL_ENV=production`; qualquer ambiente Vercel não
produtivo permanece bloqueado mesmo com `ALLOW_REAL_OPENAI=1`. A variável é exclusivamente um
opt-in local. `lib/servidor/openai-real.ts` centraliza a decisão, bloqueia CI/Codex e é o único ponto
autorizado a construir o cliente real. O executor repete a checagem antes do transporte e testes
unitários usam um executor mockado exclusivo de `NODE_ENV=test`. Consulte a matriz e o fluxo em
[`docs/IA-AMBIENTES.md`](docs/IA-AMBIENTES.md).

O executor OpenAI está isolado em `lib/servidor/ia/executor-openai.ts`; prompts, esquemas e contratos
de domínio não importam o SDK. Na ausência de uma configuração publicada, o padrão seguro continua
em `lib/servidor/ia/config.ts`/`lib/ia/configuracao.ts`, atualmente `gpt-5.4-mini` em todas as
rotas (`CONFIGURACAO_IA_PADRAO`). `CONFIGURACAO_IA_RECOMENDADA` — que sugere `gpt-5.6-luna` para
`classificacao` — é só a proposta que o `/admin` monta; ela **não é promovida automaticamente** e
passa a valer somente quando o admin a salva como versão. Nenhum fluxo (webhook, Garimpo em Campo,
painel) resolve modelo por conta própria: todos leem a mesma configuração, e um fluxo novo não
ganha configuração paralela. Transcrição e embeddings são independentes porque têm contratos
próprios.

##### Governança central da IA

`lib/ia/system-prompt.ts` contém o **System Prompt central** das operações textuais. Ele define
somente regras permanentes: identidade e função da IA, limites de afirmação, uso de ferramentas e
protocolos, tratamento de contexto e conflitos, ausência de informação, proteção contra invenção e
proibição de expor raciocínio interno. O executor compartilhado garante essa camada aos handlers;
as chamadas textuais legadas de `/api/ia`, a classificação do webhook e o Assistente também a
compõem explicitamente. Na Chat Completions ele é enviado com o papel `developer`, equivalente
moderno da instrução de sistema; na Responses API ocupa `instructions`. Transcrição e embeddings
não recebem esse prompt porque não geram respostas de negócio e têm contratos próprios.

Há duas ordens diferentes, que não devem ser confundidas:

- **Autoridade** determina como a IA pode agir: código/permissões/bloqueios determinísticos → System
  Prompt central → protocolos ativos → prompt específico da operação → solicitação do usuário.
- **Evidência** determina o que sustenta uma afirmação: dados estruturados atuais → resultado real de
  ferramenta → protocolo ativo aplicável → contexto autorizado → conhecimento geral apenas para
  explicações genéricas. Uma fala no histórico ajuda a entender a conversa, mas não transforma um
  fato ausente em dado confirmado.

A ordem geral de uma execução textual é: governança central → protocolos relevantes, quando o fluxo
os utiliza → contexto autorizado e dados recuperados → objetivo específico da operação → modelo →
validações determinísticas e/ou validação independente já prevista pelo domínio → resposta. O
System Prompt não contém taxas, condições comerciais, conhecimento detalhado do produto nem regras
editáveis: esses conteúdos permanecem, respectivamente, em Protocolos, no conhecimento específico
do Assistente e nos prompts de operação.

`lib/ia/observabilidade.ts` define metadados seguros e factuais de execução: operação, IDs de
protocolos considerados/aplicados, ferramentas chamadas, entidades, fontes, validações, blocos de
contexto selecionados, duração/tamanho aproximado do contexto, leituras reutilizadas, resultado e
motivo. No atendimento, "aplicado" significa que o título foi declarado na saída estruturada da
geração, corresponde inequivocamente a um protocolo selecionado e passou pelas validações
disponíveis; não é uma tentativa de inferir o raciocínio interno do modelo. Títulos duplicados não
são convertidos em IDs aplicados. Esses dois campos de IDs representam a seleção comercial; as
regras de conduta, fornecidas integralmente como restrições obrigatórias, permanecem identificadas
pela contagem operacional já existente. Atendimento e Assistente preenchem gradualmente esse
contrato usando o `log_eventos` já existente; não há segundo sistema de logs. Nunca entram conversa,
resposta completa, prompt ou chain-of-thought. Fluxos que ainda não produzem um fato não preenchem o
campo como se produzissem.

Erros de integrações externas devem entrar nos logs por allowlist de metadados técnicos:
provider, operação, código local e status HTTP. Nunca registrar o objeto de erro externo,
headers completos, tokens, mensagens/respostas cruas, HTML ou dados privados da consulta.
`lib/servidor/erroExterno.ts` fornece a extração mínima; falhas de logging não devem alterar
o fallback funcional. Headers operacionais pontuais exigem validação do valor, além do nome.

##### Centro de IA no ADM

O cartão **Centro de IA** em `/admin` é o mapa operacional e o roteador dos modelos. A configuração
é separada por responsabilidade — classificação, atendimento em três etapas, operações do painel e
Assistente global — com modelo e esforço próprios. A rota `classificacao` é compartilhada: o
classificador de respostas do webhook e a classificação de avistamentos do Garimpo em Campo leem a
mesma rota, e o Garimpo não tem (nem deve ganhar) configuração própria. O botão de recomendação
apenas monta uma proposta; nada muda em produção até o admin salvar — sem versão publicada, todas
as rotas ficam em `CONFIGURACAO_IA_PADRAO` (`gpt-5.4-mini`), mesmo que o recomendado sugira outro
modelo.

Cada salvamento insere uma linha imutável em `ia_configuracoes`; a maior `id` é a versão ativa e as
anteriores formam o histórico. A tabela tem RLS ligada, privilégios de `anon`/`authenticated`
revogados e nenhuma policy: somente rotas de servidor, depois de `exigirAdmin`, acessam com service
role. Se a tabela ou a configuração estiver indisponível/inválida, os fluxos voltam ao padrão de
código e nunca aceitam um nome de modelo arbitrário.

O campo editável de prompt é deliberadamente uma **orientação complementar de atendimento**, com
1.200 caracteres. Ele pode ajustar tom e prioridade, mas o prompt reafirma depois do conteúdo que a
orientação não substitui regras permanentes, não autoriza fatos comerciais e não amplia ações. Fatos
e procedimentos continuam em Protocolos; preferências pessoais continuam no perfil de comunicação;
contratos JSON e validações determinísticas continuam no código. Não transformar o Centro em editor
do prompt-base: uma edição aparentemente visual poderia retirar a trava contra invenção em todos os
corretores de uma vez.

Três regras ao mexer nela:

- **O prompt é montado no servidor, nunca recebido do browser.** O cliente manda no máximo um
  contexto curto e tipado, que `lib/calculo/ia.ts` trunca (`MAX_CONTEXTO`). Aceitar texto livre
  transformaria a rota num proxy de LLM aberto, pago na nossa conta — é o análogo exato do
  "o destinatário sai do banco".
- **Os números da análise saem do banco.** A rota relê os imóveis com o token de quem chamou e roda
  o **mesmo** cálculo puro da tela (`calculo/abordagens.ts`). Se o browser mandasse o ranking pronto,
  a análise sairia bem escrita em cima de números forjados — e ninguém notaria.
- **A IA não calcula métrica.** Ela recebe os números prontos e só interpreta. Trocar isso por "pede
  pra IA analisar os dados crus" devolveria número inventado com cara de relatório.

##### A captura de anúncio colado (`tipo: "extrair-anuncio"`)

O garimpo do corretor. O texto do anúncio entra no `ModalPreCadastro` e sai como campos
preenchidos — daí ele confere, salva, e o WhatsApp já abre. O gargalo do garimpo nunca foi *achar*
o imóvel: foi o telefone (que o portal esconde, às vezes ofuscado por extenso) e o tempo entre ver
o anúncio e mandar a mensagem.

> Este tipo de chamada continua sendo o extrator **manual** de texto colado: ele não busca portal nem
> automatiza chat. Central/Radar são uma fronteira separada, com coleta e revisão próprias.

**A leitura de IMAGEM foi removida em 2026-07-25** — ver "Garimpo automatizado" acima. Junto com ela
saíram `lib/imagem.ts`, `MAX_IMAGEM_BYTES`/`bytesDeBase64` e o caminho de visão da rota. O prompt
não menciona mais foto, e há teste guardando isso (a menção mais fácil de esquecer estava na regra
de `origemSugerida`, que citava "foto de uma placa/faixa").

Duas coisas a saber ao mexer:

- **É a única chamada em que o browser manda CONTEÚDO** (o texto colado), e não um contexto curto e
  tipado — desvio consciente da regra "o prompt é montado no servidor". O que o segura: prompt e
  esquema continuam do servidor, a saída é objeto **fechado** (enums de `TIPOS_IMOVEL`/
  `ORIGENS_IMOVEL` + `additionalProperties: false`, não texto livre), o acesso já passa por
  `podeUsarIa`, e `MAX_TEXTO_ANUNCIO` limita o custo por chamada. Não é proxy de LLM aberto — é um
  extrator de campos.
- **A IA preenche, o corretor confirma** — nada salva sozinho, mesma regra do webhook. Um telefone
  errado gravado sem revisão vira mensagem para um estranho. Por isso o prompt manda devolver `null`
  em vez de telefone "quase certo", e a `confianca` existe para a UI pedir conferência quando o
  texto vem cortado ou misturado com outro anúncio.

**A unidade é identidade, e a mensagem precisa dela.** `enderecoComUnidade()` em
`calculo/whatsapp.ts` é a fonte única que compõe "rua, número, ap X, bloco Y" — usada pela
referência curta (`{imovel}`), pelo marcador `{endereco}` dos modelos do corretor e pela
confirmação de endereço, para as três não divergirem. Sem ela, quem tem apartamento recebia uma
mensagem sobre "o imóvel na Rua X, 250" — o endereço do PRÉDIO, que não diz nada a quem mora no
806 e menos ainda a quem tem duas unidades ali. Dois detalhes que parecem enfeite e não são:
o prefixo respeita o tipo (sala comercial não é "ap") e não duplica quando o corretor já digitou
"ap 806"; e **`tokenizarModeloUsuario` troca o endereço COMPOSTO antes do simples** — na ordem
inversa, salvar um modelo gravaria `{endereco}, ap 806` e o apartamento daquele proprietário
viajaria para todos os contatos seguintes.

Três correções que vieram junto, no `ModalPreCadastro`, e valem por si. Ele agora tem
**`unidade`/`bloco`/`edificio`** — que num modal de cadastro *mínimo* parecem excesso, mas são a
identidade do imóvel: sem eles dois apartamentos vizinhos caem na mesma chave de duplicidade e o
cadastro acusa falso a cada unidade nova (e prédio é a maior parte do garimpo). Grava
**`origemImovel`** (não gravava nenhuma — e como `planoDia`/`canais` pulam imóvel sem origem, tudo
que entrava pelo cadastro rápido ficava invisível no Foco do dia e no ranking de canais, justamente
para quem só trabalha por garimpo). E checa **duplicidade de endereço** (checava só código repetido;
garimpo produz duplicata o tempo todo — a mesma placa fotografada duas vezes, o mesmo anúncio visto
na OLX e no Marketplace). Como no `ModalImovel`, o aviso de duplicata **avisa, não bloqueia**.

##### Responder o proprietário: réplica pronta (camada 1) e rascunho por IA (camada 2)

A caixa de respostas (`/respostas`) mostra o que o proprietário escreveu; o passo seguinte é
**responder**, e ele tem DUAS camadas — a divisão é entre o que dá para saber sem ler a mensagem e
o que não dá.

**Responder é EMENDAR, não recomeçar** — e isso vale nas duas camadas e no que a tela
pré-seleciona. Nenhuma réplica cumprimenta: elas abriam com "Olá, Fulano!" (saudação leve, já sem o
"Tudo bem?"), e não bastou. No LD-185 (04/08/2026), depois de cinco mensagens trocadas no mesmo dia,
a sugestão saía "Olá, Johann Diego Lima dos Santos!" — cumprimento no meio de conversa viva, com o
nome do cadastro inteiro. Hoje o nome entra como vocativo dentro da frase e só o PRIMEIRO. Pela
mesma razão a caixa **não cai mais no modelo por etapa do funil** quando não há classificação: aquele
padrão vem do Pipeline, onde a conversa pode nem ter começado, e ali ela sempre começou — a linha só
existe porque a pessoa escreveu. Ele propunha abertura no meio de conversa aberta ("Olá, Fulano! Tudo
bem?" mais o início da divulgação no LD-156, que tem 74 mensagens) e, em "Perdido"/"Sem resposta",
afirmava o falso: "não consegui retorno" para quem tinha acabado de responder. Eram 9 dos 32 imóveis
com resposta. O botão abre **em branco** (sem modelo, logo sem creditar tentativa) e o seletor segue
ali para quem quiser um modelo.

- **Camada 1 — réplica pronta, SEM IA** (`sugestaoRespostaModelo` em `calculo/whatsapp.ts`). O
  webhook já classificou a resposta e guardou o desfecho em `tentativa.sugestaoIa`; a camada 1 só
  traduz aquele desfecho num modelo de réplica: `motivoPerda`/`recusou` → encerramento cordial;
  `agendou` → confirmar; `vai-retornar` → aguardar; `numero-errado` → desculpar engano. São 4
  modelos do sistema NOVOS, **fora de `MODELOS_CAPTACAO`** (não são pitch — não registram tentativa
  nem entram no ranking). O botão "Responder (sugestão)" abre o `ModalWhatsapp` já preenchido. O
  `"respondeu"` genérico (uma dúvida, uma pergunta, "não entendi", "sou o proprietário") devolve
  `null` de propósito. Quando a IA está disponível e há texto, a camada 2 tem prioridade também
  sobre réplicas de recusa, retorno e agendamento; elas continuam visíveis como fallback. Número
  errado permanece determinístico.

- **Camada 2 — rascunho por IA** (`tipo: "rascunhar-resposta"`). Para o `"respondeu"` genérico, o
  botão "✨ Rascunhar resposta (IA)" chama a rota, que **relê a última mensagem do proprietário do
  BANCO** (a nota do webhook, com o token de quem chamou) — o browser manda só o `imovelId`, nem o
  alvo do rascunho ele escolhe. É a forma mais forte da regra "o conteúdo sai do banco": mais rígida
  que a extração de anúncio, que aceita texto colado. A saída é objeto **fechado** (`mensagem` e
  `protocolosUsados`) e cai no `ModalWhatsapp` **editável** (prop `textoInicial` + `abrirWhatsappRascunho`
  no `uiModal`), sem modelo associado — logo não credita tentativa. **A IA sugere, o corretor
  confirma:** nada sai sozinho.

  **O rascunho continua a conversa, não a recomeça.** O histórico bidirecional fornece mensagens do
  proprietário e do corretor em ordem; são selecionadas até 12 anteriores mais a mensagem atual.
  Fora dessa janela, uma seleção pura e auditável recupera até quatro mensagens antigas por
  sobreposição de termos e marcos de negociação (taxa, exclusividade, reparos, ocupação, visita,
  autorização), sem embeddings nem memória persistida. IDs acompanham as mensagens para a decisão
  poder declarar evidências; mensagens recentes prevalecem em contradições.
  Somente no legado sem saída textual persistida o handler reconstrói a última abordagem/modelo a
  partir da tentativa. Saudação, reapresentação e repetição da oferta no meio da conversa continuam
  proibidas.

  Desde 2026-08-15, esse fluxo é o primeiro **agente especializado** da rota `/api/ia`. O domínio
  puro vive em `lib/ia/atendimento/`; o handler em `lib/servidor/ia/handlers/atendimento.ts` executa
  três etapas separadas: decisão (intenção, objeção, tipo de resposta factual ou social, estado
  conversacional, informação já explicada, ação esperada, próximo passo permitido, ações proibidas,
  evidências, protocolos, lacunas e confiança),
  geração e validação independente. Uma lacuna comercial limita a afirmação correspondente:
  o contrato permite responder a parte comprovada e confirmar a desconhecida. A decisão só bloqueia
  quando considera inseguro até esse rascunho limitado. A auditoria retorna códigos específicos de
  cobrança/regra/entidade sem fonte, contradição, omissão relevante e incompatibilidade de conduta.
  Uma reprovação corrigível por reescrita permite uma única regeneração do zero, sem carregar a frase
  recusada; a segunda sugestão atravessa as mesmas travas determinísticas e a validação
  independente. Falha de transporte ou saída estrutural inválida continua 502 e não é mascarada pelo
  fallback. Fala atribuída ao proprietário é evidência conversacional, não fato oficial do cadastro;
  por isso uma resposta neutra que apenas reconhece "já foi locado", por exemplo, usa zero protocolos
  e não afirma que o sistema foi atualizado. Diagnósticos operacionais
  registram contagens, classificações, fingerprint e metadados estruturados reais da execução —
  incluindo IDs de protocolos considerados/aplicados, fontes e validações executadas —, nunca
  conversa, resposta completa, prompt ou raciocínio.

  O tipo de resposta considera somente a necessidade semântica da mensagem atual. Cortesia,
  agradecimento, confirmação simples ou encerramento sem pergunta, solicitação ou conteúdo factual
  são sociais; nesse caso, a decisão normalizada zera protocolos, evidências, lacunas e obrigações
  factuais para que o histórico comercial não crie assunto artificial. Cortesia acompanhada de
  pergunta ou necessidade factual continua no fluxo factual e preserva todas as validações.

  A IA recebe somente fatos tipados do imóvel (endereço/unidade/localização, tipo, quartos,
  banheiros, vagas, valores, autorização, pausa, responsável, origem e histórico de estágio quando
  cadastrados), estágio, conversa selecionada, informações comerciais aplicáveis e todas as regras
  de conduta ativas. Observações livres e texto de anúncio ficam fora. Fato ausente não pode ser
  inventado; o próximo passo deve reconhecer a lacuna. O acesso continua gated por `podeUsarIa`, e
  nada é enviado sem revisão do corretor.

  O jeito pessoal de escrever vem de `user_config.perfil_comunicacao` (tom, tamanho, emojis,
  tratamento e listas curtas de expressões preferidas/a evitar), normalizado com default seguro para
  contas existentes. Ele não contém regra comercial nem nome hardcoded de corretor/empresa. O texto
  final é rejeitado antes da validação se vazio, maior que 360 caracteres no perfil curto ou 600 no
  médio, incompatível com emojis desativados, fizer afirmação comercial sem protocolo declarado,
  insistir após recusa, executar ação proibida ou repetir apresentação de forma óbvia. A validação
  por modelo recebe o rascunho inteiro e os títulos de `protocolosUsados`.
  Mencionar taxa ou exclusividade não prova execução de uma ação comercial: a restrição
  explicar-condicoes é verificada pela auditoria semântica obrigatória, considerando a pergunta.
  Os parsers validam o mesmo JSON Schema estrito enviado ao provedor (tipos, enums, campos
  obrigatórios e propriedades adicionais). A saída da auditoria é { problemas: [...] }. A aprovação exige usar a parte relevante
  comprovada e preservar o momento de cada fonte. Retomar fato necessário à dúvida atual não é
  reapresentação; histórico sem confirmação atual permite relato atribuído ao passado, não
  afirmação de continuidade. Esses critérios usam os códigos existentes, sem ampliar o contrato.
  O teto é duas gerações e cinco chamadas totais (decisão, geração/auditoria, eventual
  geração/auditoria); o executor desativa retries do SDK somente no atendimento e aplica
  timeout de 45 segundos por chamada. Diagnósticos registram modelo, esforço, tentativa,
  duração e resultado da validação, sem conteúdo privado.
  Textos de conversa preservam início/fim até 2.400 caracteres de conteúdo e sinalizam cortes;
  a janela informa mensagens omitidas. Protocolos comerciais são usados inteiros até 4.000
  caracteres por item, 24.000 no catálogo e 40 itens; fontes além do limite ficam indisponíveis,
  sem presumir inexistência da regra. Conduta além do limite bloqueia com diagnóstico explícito
  em vez de aplicar regra cortada. Fatos atuais têm origem e ausência explícitas, e o fallback
  de abordagem legada informa sua fidelidade limitada. Isso não acopla o atendimento ao Assistente.


##### Feedback das mensagens sugeridas pela IA

A coleta é protegida no servidor por duas condições cumulativas, centralizadas no mesmo módulo:
a trava de código `IA_FEEDBACK_SCHEMA_READY` e a variável
`IA_FEEDBACK_SUGESTOES_ENABLED`. A trava permanece explicitamente `false` até uma alteração de
código posterior à validação/aplicação do schema; a variável só habilita com o literal `true`.
Assim, nenhuma configuração remota consegue antecipar a ativação. Isso permite integrar
funcionalidades dependentes de schema ainda não validado em ambiente real sem transformar a flag em
substituto dessa validação. Desativada, a geração e o envio mantêm o comportamento anterior, nenhum
`sugestaoId` chega à interface, os controles de feedback não são renderizados e não há consulta nem
escrita em `ia_sugestoes` ou `ia_feedbacks`.

Quando explicitamente ativa, toda mensagem que a IA oferece ao corretor para envio real — hoje o
rascunho de resposta e a abordagem baseada no anúncio — é persistida em `ia_sugestoes` **antes** de
chegar à interface. A linha é imutável e guarda o usuário autenticado, `imovel_id` (a identidade da
conversa/lead neste CRM), tipo, origem, modelo observável, texto sugerido e somente contexto compacto
estruturado. Não duplica conversa, prompt nem conteúdo de Protocolo. O `sugestaoId` acompanha o
texto pelo estado do compositor/modal até o envio, portanto a versão final nunca é associada por
comparação de strings soltas.

`ia_feedbacks` mantém **uma linha atual por sugestão**, com resultado `aprovado`, `editado` ou
`rejeitado`. A avaliação pode ser alterada e o estado mais recente substitui o anterior, preservando
a mesma linha e atualizando `updated_at`. Repetir uma ação é idempotente; um envio confirmado atualiza a mesma linha para
`editado` quando o texto final difere da sugestão. Aprovar não envia. Editar só se torna evidência
quando uma versão diferente é realmente enviada. Rejeitar aceita motivo classificado e comentário
opcionais. Nos caminhos Evolution e `wa.me`, o feedback de edição é gravado somente depois da
confirmação de envio, para não criar texto final fantasma. Se a mensagem sair e só a gravação do
feedback falhar, a interface bloqueia novo envio e oferece retry exclusivo do feedback.

As duas tabelas têm RLS e grants mínimos. O `user_id` do feedback vem da sessão validada pela rota,
nunca do corpo do browser; a FK composta `(sugestao_id, user_id)` impede associação cruzada mesmo
além da RLS. Excluir a conta remove o dataset; excluir o imóvel apenas remove a referência, como nas
avaliações históricas. Não existe leitura desse dataset em geração, perfil, memória, System Prompt
ou Protocolos nesta fase.

Depois de um envio confirmado cujo feedback foi persistido como `editado`, a interface pode oferecer
**Ensinar a IA**. Essa ação é opcional, posterior ao feedback e totalmente determinística: **Só nesta
mensagem** encerra sem escrita; **Preferência de escrita** atualiza um campo já existente de
`user_config.perfil_comunicacao`; **Regra da imobiliária** cria um Protocolo pelas mesmas mutações e
RLS das telas próprias. Os campos começam vazios ou em estado não selecionado, o usuário escreve ou
escolhe o conteúdo, revisa e confirma antes da gravação. A feature não interpreta a edição, não
consulta modelo, não chama endpoint de geração, não cria memória paralela e não altera os contratos
ou limites do Sugerir com IA.

Preferência continua sendo somente estilo; Protocolo continua sendo verdade comercial ou regra de
conduta aprovada. Endereço, valor, nome, telefone, proposta, condição pontual, exceção, informação
temporária, dado de Agenda/Pipeline/atendimento e afirmação legal ou regulatória não podem ser
promovidos automaticamente. Conteúdo legal continua dependente das fontes oficiais já previstas na
hierarquia e não é validado nem criado por esse fluxo.

  **As informações comerciais da imobiliária são a exceção a essa trava, e a única.** Não saber nada está certo
  para fato do IMÓVEL, que o painel não tem; está errado para regra da EMPRESA, que o corretor
  repete em toda conversa. Medido em 04/08/2026: das 49 respostas de proprietário com pergunta, ~18
  eram sobre a empresa (taxa, repasse, prazo, multa, quem paga o quê, exclusividade, horário, se
  trabalha com venda), e **12 delas no LD-156** — o único imóvel da carteira que chegou a assinar
  contrato. A pergunta não é rara: é a da fase que fecha o negócio, e por isso poucos chegam nela.
  Sem fonte de verdade o rascunho só sabia sugerir "vamos marcar uma ligação", doze vezes seguidas,
  enquanto o corretor respondia tudo por escrito.
  A tabela é `protocolos` (por usuário, no molde de `abordagens`), a tela é `/protocolos` e os
  contratos/prompts puros ficam em `lib/ia/atendimento/`. Decisões permanentes:
  **o conteúdo sai do BANCO** (a rota relê com o token de quem chamou; se o browser mandasse os
  protocolos, ele escolheria o que a IA está autorizada a afirmar a um proprietário real);
  **proibido deduzir e combinar** — assunto não coberto por um item volta à regra de sempre, e
  juntar "a taxa é 10%" com "o contrato é de 3 anos" para concluir o que acontece na renovação é o
  erro que um modelo comete com naturalidade; **a trava do fato do imóvel fica intacta** (protocolo
  é sobre a empresa, e há teste amarrando as duas regras); **informações comerciais são selecionadas
  na decisão, antes da geração**, e no máximo cinco podem ser aplicadas; e **o rascunho declara em que
  se apoiou** (`protocolosUsados` no esquema,
  filtrado na rota contra os títulos que existem de verdade, exibido no ModalWhatsapp) — "a IA
  sugere, o corretor confirma" não significa nada se conferir exigir reler a base inteira.
  O que decide se isso funciona não é o prompt e sim o **estado vazio da tela**: base vazia não muda
  nada, e tela que não muda nada ninguém reabre. Por isso ele lista os assuntos medidos acima, cada
  um a um clique de virar protocolo, e **sem conteúdo pré-preenchido** — um texto padrão sobre taxa
  de administração seria a IA afirmando um número que esta imobiliária nunca disse, com o corretor
  confirmando sem ler porque já estava escrito.
  Cada protocolo tem uma categoria obrigatória. **Informações comerciais** registram fatos objetivos
  da imobiliária e só entram na geração quando a decisão as considera relevantes. **Regras de
  conduta** definem como a IA deve agir e todas as regras ativas são incorporadas, sem seus títulos
  internos, ao prompt de sistema das etapas de decisão, geração e validação. Regras arquivadas não
  participam; regras de conduta nunca aparecem em `protocolosUsados` nem são apresentadas como fatos
  comerciais. Protocolos não são saudações nem preferências pessoais de escrita; estas pertencem ao
  perfil de comunicação.

#### `api/assistente` — consultas e ações operacionais controladas

O Assistente é uma superfície global do painel para consultar carteira, agenda, mensagens agendadas,
follow-ups, estagnação, Foco do dia, métricas e marcos históricos. Consultas continuam somente
leitura. As ações de escrita confirmáveis na Agenda são **agendar visita** e **criar compromisso**. A
única mudança de status liberada é a ação confirmável que leva para **Sem resposta** os imóveis ainda
em **Novo contato**, com pelo menos três tentativas registradas e sem resposta observada do
proprietário. Mensagens, exclusões e outras mudanças de status não são executadas diretamente.
O compromisso genérico exige título, tipo e data declarados pelo usuário; horário, observação e
vínculo com imóvel são opcionais e nunca são inventados. Pedidos explícitos de
**follow-up em lote** consultam a fila user-scoped e abrem a revisão já existente do Angario, que
mantém seleção, textos por origem, teto diário e confirmação final; abrir essa revisão não envia
nenhuma mensagem. A rota exige sessão válida e permissão de IA; consultas e operações usam o token
do chamador, preservando a identidade e o isolamento da RLS.

O modo **Análise aprofundada** compõe um diagnóstico somente leitura de um único imóvel de locação,
selecionado explicitamente pelo usuário. Antes da execução, a interface mostra as fontes fixas
Dados do imóvel, Mercado e comparáveis, Histórico operacional, Agenda/follow-ups e Protocolos;
Atendimento começa desligado e só participa após opt-in. Não há página, agente, fila, persistência
de relatório, coleta externa ou ferramenta operacional próprios. O servidor relê o imóvel no
escopo do usuário, monta um dossiê transitório limitado e sanitizado e faz uma síntese estruturada
em uma chamada normal ao modelo. Uma segunda chamada só é admitida para falha transitória de
transporte ou saída estruturalmente inválida; o teto absoluto é duas.

A análise reutiliza a última entrada completa de Avaliação de locação registrada para reexecutar,
somente em memória, o motor determinístico de `lib/calculo/avaliacao.ts` com os comparáveis internos
e de mercado já persistidos. Nenhum valor é recalculado pelo modelo. São aceitos no máximo 12
comparáveis, 12 eventos operacionais, 12 mensagens recentes, quatro antigas relevantes e cinco
Protocolos. Mensagens entram pelo seletor determinístico do Atendimento em modo retrospectivo e
nunca como conversa integral. Sem opt-in, a seção de Atendimento é obrigatoriamente uma lacuna sem
fontes e itens de Agenda originados do WhatsApp omitem título e observação derivados da conversa.
Anúncios, notas e mensagens são delimitados como dados não confiáveis;
Protocolos têm autoridade comercial intermediária, sem poder para liberar ferramentas, mudar
permissões ou sobrescrever validações.

A saída possui dez seções fixas, com exatamente uma afirmação concisa por seção. Cada afirmação
declara natureza **fato**, **inferência** ou **lacuna**, fontes, confiança e temporalidade. O backend rejeita fatos sem fonte, fontes ou
Protocolos ausentes do dossiê, outro imóvel, temporalidade incompatível e valores monetários sem
autoridade determinística. Lacunas e relatórios parciais são resultados válidos e não provocam nova
chamada. O cancelamento é propagado ao provedor; o single-flight em memória impede duas execuções
simultâneas do mesmo usuário/imóvel na mesma instância, sem criar estado compartilhado ou tabela.

A fundação do piloto automático de acompanhamento amplia o mesmo mecanismo, sem criar uma segunda
timeline ou um motor de workflow. **Registrar tentativa** usa o JSONB real de `imoveis.tentativas`,
congela ID, data, canal, resultado e observação e continua sendo ação de alto risco, com confirmação.
**Criar, reagendar e concluir um único follow-up interno** usam a tabela real `agenda`, são ações de
baixo risco e podem executar automaticamente somente depois de um pedido explícito e com imóvel/item
inequívoco. Não enviam mensagem, não criam nota livre e não alteram status. A política fechada fica
em `lib/assistente/politicas.ts`; exclusão, dados sensíveis, envio externo e mudança arbitrária de
status permanecem críticos e não são expostos como ferramentas.

O Assistente também pode identificar **proprietários que responderam** pela mesma classificação da
Central de Mensagens: uma conversa em andamento exige negociação ativa e ao menos uma mensagem real
recebida. A consulta pode restringir a lista às conversas cuja última fala foi do proprietário e
mostra a última resposta, sem telefone. Quando o usuário escolhe inequivocamente um imóvel, o
Assistente aciona o `rascunhar-resposta` já existente: a rota relê o histórico bidirecional sob RLS,
aplica perfil e protocolos e abre o WhatsApp com texto editável. O rascunho nunca é tratado como
envio; áudio, imagem ou documento sem texto suficiente exigem consulta manual.

Escrita segue um ciclo único: **a IA identifica, o backend valida e aplica a política, revalida e
registra o resultado**. Alto risco inclui a etapa de confirmação humana; baixo risco interno pode
executar na mesma transação. Ao preparar uma visita ou compromisso, uma função tipada valida os campos e o eventual
imóvel da própria carteira, gera previamente o ID da Agenda e grava o payload em
`assistente_acoes` por 15
minutos. A tabela tem RLS e nenhuma política/grant de escrita para o browser; somente as funções
fechadas podem preparar, confirmar ou cancelar. A confirmação recebe apenas o ID da ação e da
sessão atual, bloqueia a linha com `FOR UPDATE` e insere na Agenda exatamente os campos congelados.
A mesma transação marca
sucesso, impedindo duplo clique, retry ou refresh de criar duplicata. Na ação de status, o payload
congela os IDs, códigos, endereços, status de origem e contagem de tentativas apresentados no card.
Na confirmação, cada linha é bloqueada e revalidada pela mesma regra usada na preparação; imóvel
removido, com status alterado ou que tenha recebido resposta fica fora e aparece no resultado
parcial. O `UPDATE` muda somente `status`; o trigger canônico acrescenta o `status_history` com o
usuário autenticado e `source: assistente`. Ações substituídas, canceladas, expiradas ou concluídas
não voltam a executar. Depois da criação local de compromissos, o espelhamento existente do Google
Agenda é acionado como conveniência, sem transformar falha externa em rollback do compromisso.

`assistente_acoes` também registra `origin`, nível de autonomia, necessidade de confirmação, motivo
estruturado, evento de origem e autoria/data da confirmação. A Agenda preserva origem, motivo,
ação-fonte e dados de conclusão; um trigger impede que o browser se atribua autoria de Assistente.
Quando o webhook persiste uma resposta real do proprietário, uma RPC exclusiva da service role
conclui apenas follow-ups pendentes criados pelo Assistente/automação com motivo
`aguardando_resposta`. Compromissos manuais e `mensagens_agendadas` não são tocados. A chave do evento
é única por usuário/origem/tipo, então reentrega não duplica o processamento. Toda consulta e escrita
repete `user_id`, e linhas de Agenda e imóvel são revalidadas/bloqueadas antes de mudar.

A conversa pode ser usada tanto na página `/assistente`, acessível pela navegação, quanto no atalho
flutuante. As duas superfícies consomem o mesmo estado de sessão e o mesmo cliente da API; não há um
segundo agente. A preferência **Assistente flutuante** controla somente o atalho e é local ao
navegador, como sua posição arrastável. Desativá-la não afeta a página nem os demais recursos de IA.

As operações reais também são descritas pelo **catálogo de capacidades** em
`lib/assistente/capacidades.ts`. Ele concentra metadados de produto, exemplos, limitações,
disponibilidade e vínculo com ferramentas/ações; controles de autonomia são sempre derivados de
`politicas.ts`, nunca redefinidos pelo manual. O catálogo alimenta a ajuda expansível acessível por
**O que posso fazer?**, as boas-vindas e respostas determinísticas a perguntas de descoberta antes
de qualquer chamada ao modelo. Limites sem capacidade implementada também são resolvidos pelo
catálogo antes do modelo, sem oferecer ferramentas de outro domínio como substitutas. O contexto do
modelo recebe somente uma projeção compacta do mesmo catálogo. Permissão de IA continua sendo validada antes de expor a resposta, e capacidades que
dependem de protocolos ou do WhatsApp declaram essa condição sem assumir integração ativa. Este
documento descreve a arquitetura, mas não é fonte executável das capacidades.

Arquitetura:

- `lib/assistente/`: contratos cliente-servidor, contexto visual, contexto dinâmico tipado, histórico
  compacto, referências, posição, continuidade conversacional, catálogo de capacidades e políticas
  determinísticas de autonomia. Cada capacidade declara os blocos de contexto de que pode precisar;
  capacidades descrevem o que existe, enquanto políticas definem quanto poder cada ação possui.
- `lib/servidor/assistente/contextoTipado.ts`: seleciona deterministicamente e carrega no servidor
  somente os blocos pertinentes à solicitação. Imóvel, Agenda, Pipeline e Protocolos têm fonte,
  autoridade, temporalidade, instante observado e ausência explícitos. Conversas e mensagens ficam
  sob demanda das ferramentas existentes; Avaliação e Mercado são preenchidos apenas no modo
  Análise aprofundada, por seu carregador dedicado e sem alterar o chat genérico. Toda leitura repete
  `user_id` derivado da sessão. A serialização
  remove IDs internos, telefone e conteúdo livre desnecessário antes de chegar ao modelo.
- `lib/servidor/assistente/conhecimento.ts`: regras do produto fornecidas ao modelo. Não substitui o
  motor; explica quando usar cada consulta.
- `lib/servidor/assistente/ferramentas.ts`: ferramentas de leitura com argumentos estritos. Elas
  reutilizam motores reais para foco, follow-up, estagnação e métricas, em vez de duplicar regras no
  prompt. Leituras integrais repetidas da carteira são memoizadas somente durante a mesma resposta;
  não existe cache entre usuários, sessões ou requisições.
- `lib/servidor/assistente/acoes.ts`: contratos e adaptações das operações liberadas. Chat e menu
  guiado convergem para a mesma preparação tipada; follow-up em lote converge para o modal real de
  revisão, sem duplicar a fila nem seu envio; respostas contextuais convergem para o atendimento e o
  compositor já existentes; a mudança pontual para Sem resposta converge para `assistente_acoes` e
  para o trigger oficial de status; tentativas e follow-ups convergem para uma RPC operacional
  fechada; o modelo nunca recebe acesso genérico ao Supabase.
- `lib/servidor/assistente/orquestrador.ts`: OpenAI Responses API com tool calling sequencial, até
  quatro rodadas, `store: false`, identificador de segurança derivado por hash e registro de custo.
  Antes da geração, compõe um item separado de contexto dinâmico tipado. O catálogo de até 40
  protocolos comerciais ativos só é relido quando a intenção seleciona o bloco Protocolos, sempre
  pelo cliente do chamador e com filtro explícito por usuário. O modelo recebe apenas IDs/títulos
  candidatos e pode selecionar zero ou até cinco por argumentos estruturados; o backend valida os
  IDs e só então devolve o conteúdo real à geração. Protocolos arquivados e regras de conduta não
  entram nesse catálogo.
  Ao concluir, registra no log existente somente metadados seguros: nomes das ferramentas realmente
  chamadas, IDs de protocolos considerados/aplicados e de entidades retornadas, fontes e validações
  aplicadas, blocos selecionados, consultas executadas, duração/tamanho do contexto e quantidade de
  consultas reaproveitadas; não registra a pergunta, o conteúdo do protocolo nem a resposta. A mesma
  execução emite `[assistente-contexto]` no log do servidor com uma projeção ainda menor — blocos,
  fontes em allowlist, contagens, duração e tamanho — para permitir smoke de Preview mesmo quando o
  histórico persistido estiver indisponível. Essa linha não contém `user_id`, IDs de entidades,
  pergunta, prompt, resposta nem conteúdo dos blocos.
  O modelo padrão é `gpt-5.4-mini`; a ausência de versão no banco ainda respeita um
  `OPENAI_ASSISTENTE_MODEL` válido. Com versão publicada, o Centro de IA é a fonte ativa.
- `lib/servidor/assistente/analiseAprofundada.ts`: agregador transitório e orquestrador de
  profundidade única. Ele controla a coleta, reaproveita Avaliação, comparáveis, histórico, Agenda,
  Atendimento e Protocolos, não registra ferramentas, não pesquisa fora do catálogo persistido e
  valida deterministicamente a saída estruturada antes de entregá-la.
- `components/assistente/ManualCapacidadesAssistente.tsx`: projeção do catálogo em linguagem de
  produto, agrupada por consulta, organização, registro, alteração, automação e limites. Não contém
  uma segunda lista de funcionalidades nem decide segurança.

Essa separação mantém o cérebro em camadas: o **orquestrador** entende intenção e contexto;
**capacidades** informam operações existentes; **protocolos** fornecem regras e informações da
imobiliária; **políticas de autonomia** fixam o controle; **ferramentas** executam contratos tipados;
**eventos** iniciam comportamentos proativos; e o **histórico** registra decisões e resultados.

O cliente envia rota/página/superfície e, quando há drawer ou modal compatível, apenas tipo e ID da
entidade. O backend reconsulta o objeto; nenhum dado do card é aceito como verdade. A identidade
autenticada participa somente da autorização no servidor e não é serializada ao modelo. O contexto
factual segue em item separado das instruções permanentes e do histórico, e resultados de ferramenta
também declaram sua autoridade e temporalidade. Até 12 turnos são enviados com limites de tamanho.
Resultados estruturados anteriores são compactados só para resolver referências como “desses”,
“dele” e “o último”; memória conversacional é histórica e nunca prevalece sobre dado estruturado
atual. Ausência permanece ausência: `null`, bloco ausente ou fonte indisponível não viram padrão,
estimativa nem confirmação.
Previews anteriores também entram no histórico apenas como referência estruturada compacta. Se um
parâmetro muda, a preparação nova cancela a anterior da mesma sessão e exige nova confirmação. A
confirmação pode ocorrer no card ou por uma frase completa de intenção inequívoca reconhecida por
regras determinísticas; texto ambíguo nunca executa a ação.

A continuidade multi-turno compara ID (ou código canônico como fallback) do resultado singular novo
com a entidade visual ou com o único card de imóvel da resposta imediatamente anterior. Não procura
códigos no texto e não ressuscita contexto depois de uma resposta quantitativa. Para marcos de
Angariado, Publicado e Locado, texto e card nascem do mesmo resultado determinístico: se a entidade
é a mesma, reconhece a continuidade; se mudou, deixa a troca explícita. Essa camada melhora a
redação, mas nunca substitui a ferramenta nem a consulta ao banco.

#### `Cérebro da IA` — caminho operacional para todos os usuários

A página `/cerebro-ia` mantém uma visão geral de como a IA interpreta contexto, consulta dados
permitidos, aplica protocolos, valida e responde. Ao selecionar uma execução real, o mesmo mapa
destaca somente os núcleos observados, numera a sequência e sincroniza os nós com um painel de etapas
em linguagem de produto. Consultas, processamento, regras, validações, ações e resultados são
diferenciados; uma ação preparada para confirmação não aparece como alteração já executada. A página
não mostra chain-of-thought, prompt ou texto de resposta e não concede acesso à carteira: a fronteira
continua sendo a sessão e a RLS das consultas reais.

O resumo de fontes disponíveis deriva apenas contagens do estado user-scoped já carregado na sessão:
imóveis visíveis e protocolos não arquivados. Não consulta automaticamente o estado do WhatsApp,
porque essa rota também participa da reconexão, nem apresenta disponibilidade de ferramentas ou
validações sem fonte própria.

O painel de execuções consulta `/api/ia/atividades` com a sessão atual. A rota deriva a identidade por
`auth.getUser()`, usa a service role somente no servidor e filtra explicitamente por `user_id` tanto
`ia_uso` quanto os eventos da categoria `ia` em `log_eventos`. O primeiro fornece a existência, o
tipo e o horário de todas as chamadas reais; os eventos estruturados do Assistente e do atendimento
acrescentam fontes, ferramentas, contagens de protocolos, validações, resultado e estados de ação.
`detalhe` é interpretado e descartado no servidor: IDs de entidades e protocolos, nomes técnicos de
validações, modelo, tokens, custo, prompt, resposta e dados pessoais nunca saem da rota. Quando uma
chamada não possui metadados estruturados, a interface declara que o percurso detalhado está
indisponível e destaca somente solicitação, operação e conclusão confirmáveis.

Etapas técnicas próximas de uma mesma operação são consolidadas para que um rascunho validado, por
exemplo, não apareça como várias execuções. O histórico é carregado ao abrir a página e pode ser
atualizado manualmente, sem promessa de tempo real. `log_eventos` continua sendo uma tabela
operacional e administrativa; a página não a expõe, apenas consome no servidor a projeção sanitizada
dos eventos de execução da própria conta.

Como a explicação não depende de carteira, a rota e seu item de menu também ficam disponíveis para
o administrador com `opera_carteira = false`. Essa exceção não libera as demais telas do corretor.

#### `api/sophia/eventos` — os fatos da locação chegando do Sistema Principal

É a outra entrada de integração de negócio: quem chama é o
**Sistema Principal da imobiliária (Sophia)**, quando o proprietário assina a Autorização de
Locação, quando o imóvel é locado e quando o financeiro paga a comissão. As partes puras vivem em
`lib/calculo/sistemaPrincipal.ts`; a rota só aplica.

Ela existe porque o painel acompanha a **captação** e, depois do "sim" do proprietário, ficava
cego: o corretor descobria que a própria comissão tinha sido paga perguntando para alguém. A regra
que dá forma a tudo é **só se recebe** — nenhuma função daqui decide que uma comissão foi paga, e
toda regra de negócio (quem assina, quando loca, quanto paga) continua lá. É isso que evita a pior
coisa que uma integração cria: dois sistemas achando que mandam no mesmo dado.

- **O `user_id` nasce do IMÓVEL, e essa é a única novidade estrutural.** No webhook do WhatsApp o
  dono sai do nome da instância; aqui não dá — o Sistema Principal não sabe (nem deve saber) a qual
  corretor a angariação pertence, porque quem angariou é informação daqui. Então acha-se a
  angariação por uma chave forte e o dono é o da linha encontrada. Continua **não vindo da
  requisição**: vem do banco. É o único lugar do projeto onde uma consulta com service role roda
  sem filtro de `user_id` — porque é ela que o descobre. Da seguinte em diante, tudo é filtrado.
- **A chave de casamento foi MEDIDA, e a óbvia estava errada.** Em 05/08/2026, na conta da
  supervisora: `referencia_crm` presente em **101 de 101 "Locado"**, 42 de 42 "Publicado" e **3 de
  497 "Angariado"** — e, em toda a base, **zero** referências repetidas. Ou seja, a referência é
  chave excelente e **nasce tarde**: ela é criada no Sistema Principal no momento do Evento 1.
  Casar só por ela funcionaria nos eventos 2 e 3 e falharia justo no primeiro, o que na prática é
  falhar em todos. Daí a cascata **referência → código → telefone canônico** (a mesma
  `telefoneCanonico` do webhook, de propósito: duas normalizações diferentes fariam o casamento
  falhar sem erro nenhum) e, sobretudo, daí o **Evento 1 GRAVAR a referência recebida** — é assim
  que ela vira o id compartilhado entre os dois sistemas.
- **`localizarAngariacao` recusa em vez de chutar.** Casar por telefone traz todos os imóveis de um
  proprietário com vários, e o evento é sobre um. A escada de desempate é endereço (o único
  critério que fala do imóvel; usa a `chaveEndereco` de `duplicidade.ts`, **não** uma cópia — a
  primeira versão tinha uma gêmea sem a tabela de abreviações e falhava em "R." contra "Rua"),
  depois "ainda vivo", depois "mais avançado no funil". Sobrando empate, devolve `ambigua` e nada é
  aplicado. Escolher um dos dois acertaria na maioria das vezes e erraria **em silêncio** no resto,
  que é o pior desfecho possível quando o evento é o pagamento de uma comissão.
- **A nota vem antes das colunas, e a ordem é a idempotência.** `registrar_nota_imovel` faz
  checagem de duplicata e append numa instrução só — gravando as colunas primeiro, uma reentrega
  reescreveria status e comissão a cada retentativa. (Essa função é a antiga
  `registrar_nota_whatsapp` renomeada; o nome velho ficou como **casca que delega**, nunca como
  segunda cópia do corpo, e não foi apagado porque o schema é aplicado à mão e o código sai na
  Vercel, sem ordem garantida entre os dois.)
- **O status só ANDA, mas o fato é gravado sempre.** Eventos chegam fora de ordem (fila
  reprocessada, integração religada), e desfazer um "Locado" com uma assinatura antiga é pior que
  perder o evento. A exceção deliberada: imóvel **fora** do funil (Perdido, Cancelado, Sem resposta)
  sempre avança — se de lá vem que o contrato foi assinado, o "Perdido" registrado aqui era o
  corretor tendo desistido de um negócio que a imobiliária fechou, e recusar a correção manteria na
  carteira uma derrota que não aconteceu.
- **Campo ausente não apaga nada.** Só o que vem preenchido sobrescreve — um evento magro não pode
  zerar o número do contrato que um evento anterior trouxe. Pelo mesmo motivo, **sem valor no evento
  a comissão fica `null`** e o app segue exibindo a estimativa pelo fallback do motor: gravar a
  estimativa transformaria um palpite nosso num número do financeiro. E `lerValor` devolve `null`
  para o ilegível, **nunca zero** — `Number("")` é 0, e um evento com `valor: "a combinar"` gravaria
  R$ 0,00 como valor pago, com cara de exato, numa tela de dinheiro (foi um teste que pegou isso).
- **A rota responde 4xx, ao contrário do webhook do WhatsApp.** Lá o 200 sempre é para não ser
  reentregue em loop (a Evolution desativa webhook que falha demais). Aqui quem chama é um sistema
  da própria casa, e formato errado ou imóvel não encontrado precisam aparecer para quem está
  integrando — 404 para "não achei", 409 para "achei mais de um, mande a referência".

**A etapa nova no funil.** `STATUS_AUTORIZACAO_ASSINADA` entrou no `STATUS_FLOW` entre "Angariado" e
"Publicado": aquele é o "sim" falado, este é o "sim" assinado. Ao mexer nisso, saiba que a etapa
atravessa **quatro** réguas, e três delas quebram em silêncio se esquecidas:
`STATUS_STALE_LENTO` (sem ela, todo imóvel autorizado nasce com selo de estagnação em 7 dias — a
reincidência exata do que matou a faixa de "imóvel parado" no termômetro), `DISPONIBILIDADE_STATUS_ALVO`
(sem ela, o imóvel sai da fila de confirmação de disponibilidade no momento em que a captação é
formalizada), `STATUS_POS_CAPTACAO`/`captacaoGanha` no motor e o balde do mapa. Este último ponto
é o mais fácil de não ver: o Sistema Principal escreve "Autorização assinada" **sem saber** se o
corretor chegou a marcar "Angariado" aqui, então a ressalva que já valia para "Locado" (contar como
captação ganha mesmo sem a etapa no histórico) precisou virar lista e valer para as duas. A
divergência de baseline está assinada no [BASELINE_ETAPA0.md](BASELINE_ETAPA0.md): a série do funil
passou de 7 para 8 posições, e **nenhum número existente mudou**.

**A auditoria é o log que já existia**, filtrado por `categoria = "sophia"` e exibido na `/admin`
(`linhaDoHistorico` faz a leitura). Duas decisões: ela mora no painel de quem OPERA e não numa tela
do corretor, porque as linhas mais valiosas para depurar — "angariação não encontrada" e "mais de
uma angariação" — **não têm dono** (é justamente o `user_id` que faltou descobrir), e uma tela
escopada por corretor esconderia exatamente os eventos que se perderam; e a consulta é própria, e
não um recorte da lista geral, porque aquela abre filtrada por erro enquanto aqui o desfecho normal
— "aplicado" — é `info`. **A reentrega passou a ser REGISTRADA** (`sophia-duplicado`, nível info):
ela é o único caso em que tudo funcionou e ainda assim nada mudou, e sem a linha o integrador vê a
rota responder `ok:true`, o painel não mexer um pixel e nenhum lugar onde ler o porquê — concluindo
que está quebrado o que está fazendo exatamente o que deve. O `detalhe` começa **sempre** com o
tipo do evento (`detalheDoLog`), e é dali que a coluna "Evento" sai: escrita e leitura moram no
mesmo arquivo porque uma divergência aqui não daria erro, só deixaria a coluna vazia.

**As notificações são NOTAS, não uma tabela.** O centro do sino materializa individualmente dois
tipos de evento que já existem no histórico: mensagens `wa:<id da mensagem>` e atualizações
`sophia:<id do evento>`. Cada nota é uma notificação real, com texto, horário, imóvel, destino e
estado `lida`; o badge conta somente as não lidas. O Realtime a empurra para a tela na hora, e o
clique abre diretamente a conversa ou o imóvel correspondente. Agenda atrasada, imóvel parado e
outros estados calculados não entram: sem evento e leitura persistidos eles reapareceriam após cada
recarga, simulando notificações novas. Uma tabela nova exigiria RLS própria, mapeadores, mais
uma publicação de Realtime e uma regra de expiração — para guardar um texto que pertence ao
histórico daquele imóvel de qualquer forma. A nota dá tudo isso de graça: idempotência (pelo id do
evento, na função do banco), estado de leitura (o `lida` que a caixa de respostas inaugurou) e o
vínculo com a angariação. **O prefixo é separado do `wa:` de propósito**: caísse lá, três coisas
passariam a mentir juntas e caladas — `isStale` trataria a assinatura como manifestação do
proprietário, a caixa de respostas cobraria leitura de um recado que ninguém mandou, e
`dataUltimaResposta` diria que a pessoa respondeu no dia em que o financeiro pagou.
`marcarEventosLidos` é separada de `marcarRespostasLidas` pela mesma razão: uma função só com
parâmetro de prefixo faria o "limpar" de uma tela apagar o pendente da outra.

O sino agrega também as respostas de proprietário ainda não tratadas (notas `wa:`), mas não inclui
os anúncios do Radar. O estado `radar_anuncios.visto = false` alimenta `radarNovos`, exibido na
Central e na barra lateral; ele não participa da lista nem do badge do sino.
Compromissos vencidos e imóveis parados ficam fora do sino: são estados correntes da operação e
continuam nas superfícies de Agenda, Início e Insights, onde podem ser trabalhados sem transformar o
badge numa contagem permanente.

**Os campos novos precisaram entrar na rede de segurança do `salvarImovel`.** `autorizacaoAssinadaEm`,
`autorizacaoResponsavel`, `locadoEm`, `contratoNumero`, `comissaoFormaPagamento` e
`comissaoObservacao` não são digitados em formulário nenhum — chegam pela rota. Como o `salvarImovel`
faz **upsert da linha inteira**, e nenhum modal os monta, abrir um imóvel para corrigir um telefone
os gravaria como `null`: o painel perderia a data da assinatura e o número do contrato em silêncio, e
a única recuperação seria pedir o reenvio do evento. É o mesmo bug que já apagou as tentativas, agora
com dado que este sistema **não consegue recriar sozinho**. No cadastro eles aparecem em bloco de
**só leitura**: campo editável convidaria a "corrigir" a data da assinatura aqui, e aí os dois
sistemas voltariam a discordar sobre o mesmo contrato.

#### `api/google/*` — espelhar a agenda no Google Agenda

Quatro rotas (`conectar`, `callback`, `sincronizar`, `conta`) e dois módulos que não são rota (o `_`
os mantém fora do roteamento): `_comum.ts` e `_espelho.ts`. O segredo que as justifica é o `GOOGLE_CLIENT_SECRET` e,
mais ainda, o **refresh token** de cada corretor: ele não expira sozinho e dá acesso contínuo à
agenda pessoal da pessoa. Mora em `google_contas`, tabela com RLS ligada e **nenhuma política** —
o mesmo desenho de `whatsapp_instancias`, pelo mesmo motivo (uma política de select entregaria o
token ao browser com a anon key).

**A sincronização é de UMA VIA: painel → Google.** Não há reconciliação porque não há conflito
possível. É escolha, não falta de tempo: o bidirecional exige detectar mudança do lado do Google
(canais push que expiram toda semana, ou varredura periódica), decidir quem vence quando os dois
mudam, e distinguir "apagado no Google" de "nunca sincronizado" — é onde essa integração costuma
quebrar, e o problema real do corretor era outro (receber o lembrete no celular). Consequência
assumida: evento editado no Google é sobrescrito no próximo salvamento daqui.

Quatro coisas que caem disso e não são detalhe:

- **O `state` do OAuth é ASSINADO, e precisava ser.** O callback do Google é um redirect de
  navegação: chega sem sessão, porque a sessão do Supabase neste app vive em `localStorage` e
  servidor nenhum enxerga isso. Mandar o access token na query também não serve — query string
  entra em log, histórico e `Referer`. Então vai só o `user_id`, com HMAC. Sem a assinatura,
  qualquer um montaria um `state` com o id de outro corretor e plantaria a **própria** conta do
  Google na conta dele, passando a receber os compromissos do outro. A chave do HMAC é o
  `GOOGLE_CLIENT_SECRET` — reúso consciente, para não criar mais uma variável de ambiente para
  configurar errado.
- **`access_type=offline` + `prompt=consent`.** Sem o primeiro não vem refresh token e tudo morre
  em uma hora; sem o segundo, RECONECTAR não devolve refresh token nenhum (o Google só o manda na
  primeira autorização de cada conta) e o corretor fica preso num "conectado" que não funciona. O
  callback recusa gravar uma conexão sem refresh token, em vez de deixá-la morrer em silêncio.
- **O conteúdo do evento sai do BANCO**, nunca do corpo da requisição — mesma regra do "destinatário
  sai do banco" no envio de WhatsApp. Aqui o risco é que a rota viraria um "escreva o que eu quiser
  na agenda do usuário", e um bug de UI passaria a corromper a agenda pessoal dele. Pelo mesmo
  motivo a **remoção acontece ANTES** da exclusão local, com a linha ainda no banco: é assim que o
  `google_event_id` continua vindo do banco em vez de o cliente poder pedir a exclusão de qualquer
  evento da agenda da pessoa.
- **Falhar no Google não derruba o salvamento.** O compromisso é do corretor; a cópia lá é
  conveniência. `espelharNoGoogle` dispara e não espera (o botão Salvar não pode ficar lento por
  causa de serviço de terceiro), e é silenciosa: `sem-conexao-google` e `nao-configurado` são o caso
  NORMAL de quem nunca conectou, não erro. Só a exclusão espera, e mesmo assim segue em frente se o
  Google recusar — sobra um evento órfão, que é melhor que não conseguir apagar o compromisso.

**Todo caminho que CRIA compromisso precisa espelhar, e esquecer disso é invisível.** O espelhamento
morava só em `salvarAgenda` e `alternarAgendaDone`, e os **cinco** caminhos em que o app cria
compromisso sozinho ficavam de fora: os dois lembretes do salvamento de imóvel, o encadeado da
verificação, o do lote de disponibilidade e o da **agenda inteligente no webhook**. Nada falha
quando isso acontece: o compromisso aparece normal no painel, sem erro e sem toast, e o único
sintoma é o lembrete não tocar no celular — que só se descobre perdendo a visita. Medido em
03/08/2026 na carteira real: dos compromissos criados desde a conexão da conta, **nenhum** tinha
`google_event_id`, inclusive uma visita cuja hora a própria proprietária havia combinado por escrito.
A correção não foi espalhar chamadas e sim deixar **um caminho só** — `inserirCompromisso`, em
`mutacoes.ts`, que insere e espelha juntos —, com teste estrutural guardando que ninguém abra um
segundo. O webhook não passa por ali (roda no servidor, sem browser), então tem o seu:
`_espelho.ts` é o miolo que os dois chamadores compartilham, recebendo o cliente do Supabase e o
`userId` em vez de deduzi-los. Como o webhook lhe passa a **service role**, toda consulta lá dentro
filtra por `user_id` explicitamente, mesmo onde o RLS já faria isso: sob a service role esse filtro
é a única barreira entre um corretor e a agenda do outro. No webhook o espelhamento roda em
`after()`, pelo contrato do `registrarEvento` — quem espera a resposta é a Evolution, e ela não pode
ficar presa numa conversa nossa com o Google.
Os **dados demo** são a exceção deliberada: exemplo descartável não vai para a agenda pessoal de
ninguém, ainda mais porque `limparDados` apaga a linha daqui sem ter como apagar o evento de lá.
O que já estava no banco é `scripts/backfill-google-agenda.ts` (idempotente, só toca linha com
`google_event_id` nulo; rodado em 03/08/2026: 14/14). Ele cobre **só compromisso futuro e em
aberto** — evento com "✓" numa data que já passou é arqueologia, não lembrete. E importa
`eventoDoCompromisso` de `web/lib` em vez de reescrevê-lo (o Node 24 executa TypeScript direto):
com um construtor próprio, os compromissos antigos sairiam com formato diferente dos novos e a
divergência só apareceria olhando o celular.

Compromisso **sem hora vira evento de DIA INTEIRO** (a mesma distinção do `separarPorHorario`):
como evento cronometrado ele apareceria de madrugada e dispararia lembrete na hora errada. Com
hora, o `timeZone` é obrigatório — sem ele o Google assume UTC e a visita das 10h chega às 7h no
celular. Concluir **não apaga** o evento, põe "✓" no título: a agenda também é registro do que foi
feito, e uma visita que some depois de realizada apaga a prova de que aconteceu.

> **A armadilha que não é do código:** enquanto a tela de consentimento estiver em modo **Teste** no
> Google Cloud, o refresh token expira em **7 dias**. A sincronização funciona a semana inteira e
> quebra sozinha, sem erro visível — o sintoma é `invalid_grant`, que a rota traduz para
> `autorizacao-expirada` e a UI pede reconexão. Para uso real, publicar em "Em produção".

#### `api/central-angariacao/*` e `api/cron/radar` — Central e Radar

O contrato explícito de aquisição distingue `finalidade` (`locacao` ou `venda`) e
`tipoRecorte` (`casa` ou `apartamento`). A matriz pura em `calculo/aquisicaoRadar.ts`
classifica portal × finalidade × tipo e aplica o recorte geográfico. Somente `suportado`
executa; `parcial` e `nao-suportado` falham antes de cache, transporte ou persistência.
Venda é suportada para Casa/Apartamento no OLX, ZAP, Viva Real, Chaves na Mão e
Wimoveis, na primeira página de Londrina/PR, sem bairro. Os parsers de Venda
conservam caminhos separados da Locação. `servidor/parserVendaRadar.ts`:
ZAP/Viva exigem Product individual, ID/URL/Offer/target coerentes e BuyAction com
PriceSpecification BRL igual a Offer.price e ao preço principal do card. Chaves exige
RealEstateListing/Offer/SellAction, URL individual `/imovel/.../id-N/`, itemOffered
coerente e preço BRL igual ao principal. `servidor/parserVendaOlxWimoveis.ts`
exige no OLX card individual, listId/URL do estado RSC coerentes, real_estate_type
observado de Venda, tipo próprio e price/priceValue/preço principal concordantes.
No Wimoveis exige data-id/data-to-posting, postingId/URL e SellAction individuais
coerentes, operação Venda id 1, PROPERTY sem unidades agrupadas e preço R$/currency
id 3 concordante com o principal. DEVELOPMENT não é comparável individual.
Concordância numérica não supera semântica de direitos, entrada, repasse, parcela,
sinal ou financiamento. Preços antigos/promocionais ambíguos, “a partir de”,
agrupados, lançamentos, subtipos não aprovados, identidades contraditórias e preços
acessórios/ambíguos são recusados.
`finalidadeObservada=venda` nasce desses contratos, é preservada pela normalização
e exigida pela admissão e RPC; o filtro solicitado não a fabrica. Recência e
completude não são garantidas. O handoff atual de Avaliação continua em Locação.
Em Londrina/PR, os recortes comprovados de Locação
  são ZAP/Casa, ZAP/Apartamento, Chaves/Casa, Chaves/Apartamento, Wimoveis/Casa,
  Wimoveis/Apartamento, Viva Real/Casa, Viva Real/Apartamento, OLX/Casa e OLX/Apartamento,
  todos de locação e primeira página.
  Chaves/Apartamento e Wimoveis/Casa exigem tipo observado compatível e identidade não posicional
  também na finalização e persistência. No Wimoveis/Casa, `RentAction` deve corresponder ao
  `data-id` e à URL individual; o preço vem do card de aluguel, nunca do título comercial.
  No Viva Real explícito, o card individual é associado ao `Product` por URL canônica e ID
  nativo (`@id` e `-id-N/`), nunca por posição. `Offer.url` e `RentAction.target` devem
  corresponder à mesma URL. O aluguel vem de `RentAction.priceSpecification` em BRL,
  concordante com `Offer.price`; ausência, divergência ou ambiguidade mantém preço nulo,
  sem ingresso em comparáveis. Condomínio e IPTU não substituem aluguel. Card e `Product.name`
  precisam declarar o mesmo tipo textual; `House`/`Apartment` genérico não o substitui.
  A evidência individual acompanha o anúncio até a finalização e persistência. Cards agrupados,
  subtipos não comprovados e consultas por bairro são recusados. O navegador alternativo usa
  o mesmo parser sobre o HTML completo. Paginação e ordenação por recência não são garantidas.
  No OLX explícito, URLs distintas de aluguel/casas e aluguel/apartamentos restringem a aquisição
  a Londrina/PR, sem bairro e sem filtro de proprietário (ainda não comprovado, bloqueado
  antes da aquisição). O card individual deve corresponder ao `listId` e à URL do objeto
  `ads` com propriedades próprias no estado RSC; os scripts são lidos como JSON, nunca executados.
  Objetos completos duplicados são ambíguos; recomendações parciais e preços agregados não
  comprovam anúncios. Categoria, `real_estate_type` de aluguel e subtipo `Padrão` devem concordar.
  Casa em condomínio, Sobrado, Kitnet/Conjugado, Studio, Loft e títulos de Venda são recusados,
  inclusive quando a categoria ampla é Casa. O aluguel exige `price`, `priceValue` e o bloco
  próprio de preço do card concordantes; preço antigo/promocional, ausência ou divergência
  mantém valor nulo, sem ingresso em comparáveis. Condomínio/IPTU são propriedades separadas.
  A identidade e a evidência de finalidade, tipo e preço acompanham a persistência; não há
  fallback posicional. O navegador alternativo compartilha esse parser completo. O legado
  permanece separado. A ordenação observada é por relevância e não comprova recência.
  O planejador explícito conserva as quatro consultas anteriores e seu limite de quatro,
  sem deslocar o ZAP pela nova capacidade OLX; a ordem do planejador legado é preservada.
Isso não comprova completude nem consolida baseline. `tipoDeclarado` permanece observacional;
o tipo solicitado e o campo legado não o substituem. Famílias de comparáveis não definem
  recortes de aquisição. Somente no ZAP, o recorte Casa admite também Sobrado observado, preservando
  esse subtipo; House genérico sem tipo publicado não vira Casa. Condomínio e kitnet/studio não são
  admitidos automaticamente, e tipo ausente ou fora do recorte explícito é recusado.

Filtros persistidos antigos, sem `finalidade` nem `tipoRecorte`, conservam a execução anterior
e significam locação exclusivamente no adaptador de compatibilidade. No navegador, essa
exceção exige `buscaLegadaId`: o servidor lê os filtros salvos usando ID + usuário autenticado,
sem aplicar alterações do payload. Novas buscas informam as dimensões explícitas; omiti-las
não libera coleta. O worker de mercados monitorados conserva suas consultas amplas pelo
adaptador nomeado `planejarColetaMercadoLegado`; o planejador novo exige tipo explícito.
Não há backfill nem reinterpretação de anúncios históricos. A finalidade da aquisição segue
no JSON dos anúncios novos e na coluna já existente de comparáveis; finalidade conflitante
do anúncio não é reclassificada como aluguel.

A Central faz busca sob demanda em hosts fixos; o browser fornece filtros tipados, nunca uma URL
arbitrária. Com Firecrawl configurado, cache válido precede nova aquisição e Firecrawl permanece
primário. Após falha classificada, somente Chaves na Mão pode usar fallback HTTP direto: o HTML
passa pelo mesmo parser de cards, href relativo de imóvel com ID estável é resolvido para HTTPS
no domínio canônico e só há sucesso com ao menos um anúncio válido após os filtros aplicáveis.
Zero interpretado por HTTP é indeterminado, falha explicitamente e não entra no cache; anunciante
incerto não vira proprietário. OLX, Viva Real e Wimoveis não têm fallback HTTP após Firecrawl.
No Wimoveis, pedir o filtro de anunciante particular não comprova a autoria de cada card: sem
evidência individual, o anunciante permanece incerto nos caminhos Firecrawl e Playwright.
A rota da Central dispõe de 120 segundos; antes de iniciar HTTP Chaves, reserva até 15 segundos
para a aquisição e 35 segundos para interpretação/finalização. Se faltar essa janela, falha
explicitamente sem iniciar outra chamada. O cron conserva seu limite próprio de 300 segundos.
O cache HTTP Chaves só é reutilizado na Central com 35 segundos restantes; sem essa reserva,
falha sem iniciar outra aquisição.
Fora da Vercel, Playwright/Chromium continua disponível após falha das aquisições anteriores.
Sem Firecrawl configurado, a rota local conserva seu caminho legado Playwright seguido de
HTTP/JSON-LD; essa rota não é fallback do Firecrawl. Na Vercel, falha não recuperada conserva
o link de pesquisa pronto; no cron, registra falha da busca. Resultado coletado é oportunidade
para revisão, não gravação automática no Pipeline; UF + cidade são a fronteira geográfica e
divergência explícita de UF é rejeitada. A observabilidade R4.3 continua distinguindo aquisição,
reutilização e fases efetivamente observadas.

Central e cron do Radar compartilham a mesma finalização da coleta: normalizam os anúncios,
confirmam UF + cidade e registram ou atualizam cada resultado válido em `comparaveis_mercado`, sempre
sob o `user_id` autenticado ou pertencente à busca reclamada pelo cron. A leitura da base é
compartilhada entre contas autenticadas e elimina repetições de `portal + id_externo`; a escrita
continua restrita ao coletor. A deduplicação na ingestão combina
código externo, URL canônica e fingerprint forte; o trigger de
observações conserva preço e status ao longo do tempo. Campos objetivos declarados continuam em
colunas e a descrição normalizada recebe embedding somente quando seu SHA-256/modelo/dimensão
mudam. A Avaliação Rápida reutiliza essa base sem chamar o coletor a cada cálculo. No Firecrawl, a
consulta usa proxy básico e cache para manter o custo previsível; o fallback local preserva os
mesmos campos estruturados quando o portal os disponibiliza.

Exclusivamente para Londrina/PR, `calculo/regioesLondrina.ts` mantém os bairros nas cinco
regiões oficiais (Central, Sul, Leste, Oeste e Norte) e os polígonos simplificados do SIGLON usados
pela avaliação. Denominações postais ou comerciais que não constam na Lei 13.718/2023 (como
"Igapó", bairro dos Correios para a Av. Inglaterra) só resolvem região por equivalência explícita
a um bairro oficial, e só quando a base de CEP e o mapa IPPUL/SIGLON sustentam juntos; a lista
oficial e o plano de coleta não recebem esses nomes. A coleta paga continua restrita às quatro
zonas solicitadas (Sul, Leste, Oeste e Norte). O script `npm run coletar:zonas` exige confirmação
explícita e conta coletora, limita a rodada a 100 consultas Firecrawl sem repetição e desativa a
geração de embeddings durante a carga; os dados estruturados já ficam disponíveis à avaliação.

O Radar salva buscas e o baseline visto em `radar_buscas`/`radar_anuncios`. A chave única
`busca_id + portal + id_externo` impede duplicatas entre consulta manual e monitor. `ultimo_check`
mantém a janela geral de duas horas usada pelo navegador e pela ação manual;
`ultimo_check_automatico` registra separadamente a execução programada e
`ultimo_check_origem` distingue `manual`, `navegador` e `cron`. O cron diário da Vercel chama
`/api/cron/radar` com `CRON_SECRET`; o worker usa service role, processa somente buscas ativas sem
execução automática no dia civil de `America/Sao_Paulo`, no máximo oito por rodada e duas por vez,
sempre filtrando/escrevendo o `user_id` da própria busca. O cache regional existente pode atender
uma coleta equivalente recente sem nova chamada Firecrawl. O limite controla custo e evita rajada.
Falha numa busca atualiza os relógios da rodada automática e não bloqueia as demais.

Cada execução autenticada do cron registra em `log_eventos`, na categoria `radar`, o início e o fim
da rodada e classifica cada busca candidata como pulada, falha, vazia ou concluída. O detalhe é JSON
compacto com IDs internos, portal, códigos/motivos fechados, quantidades, duração e origem do HTML
(`cache`, `firecrawl` ou consulta já em andamento); nunca inclui HTML, conteúdo de anúncio, telefone
ou URL completa. A ausência do evento de rodada continua sendo o sinal para cruzar com o Cron Jobs
da Vercel. A falha do próprio registro é ignorada e não interfere na coleta.

No score da Central, os pontos de localização vêm da categoria de `qualidadeLocalizacaoRadar`
(R4.2i); o score não tem classificação própria. +20 exige logradouro útil com número confiável
(`logradouro_numero`); número placeholder, rua sem número, aviso do portal de endereço não
informado ou indisponível, bairro e cidade são localização parcial (+10); sem localização, 0. A
cidade vale só como parcial: no Viva Real ela pode vir do filtro. As sete categorias também seguem
no shadow de `radar-busca-ok`, mas nunca decidem seleção, entrada no Radar, deduplicação, filtros,
ordenação, coleta ou planejamento; categoria e nota são calculadas sob demanda, sem persistência.
A contagem de localização usa anúncios após o filtro; `id_fallback` usa todos os coletados. Score
graduado além de +10/+20, penalizações, filtros de bairro e endereço indisponível e uso da
localização em deduplicação/identidade permanecem sem promoção por falta de evidência.

A observabilidade do Radar correlaciona cada rodada do cron por `rodada_id`, cada tentativa de busca
por `execucao_id` gerado no servidor e, quando há consulta compartilhada na mesma instância, por
`coleta_id`. O iniciador (`cron`, monitor do navegador, Verificar agora ou Pesquisar) é distinto da
aquisição (`cache`, `firecrawl`, `playwright`, `http_direto` ou desconhecida) e da reutilização por
single-flight. O navegador informa seu iniciador por um valor fechado; essa origem declarada não é
uma autorização. Fases de coleta e desfecho só são registrados quando observados, sem inferir
ausência de chamada externa ou custo. A telemetria usa apenas IDs internos, enums, portal, códigos
fechados, status HTTP, contagens e duração; falhas de registro não alteram coleta nem persistência.
No Radar do navegador e da ação manual, o fechamento de `novos` ocorre depois da escrita normal em
`radar_anuncios`, autenticado e limitado à busca do próprio usuário. Pesquisar não tem contagem de
`novos`. A instrumentação não altera o agendamento automático do monitor no painel autenticado.

`api/central-angariacao/imagem` funciona apenas como proxy seguro para imagens de hosts esperados;
não deve virar fetch genérico controlado pelo cliente.

**Autenticação da Central e do Radar (AUTH-1b).** `buscar` e `telemetria-radar` validam o Bearer
pelo helper compartilhado `lib/servidor/autenticacao.ts` (`autenticarRequisicao`): um único
`auth.getUser(token)` por requisição, e o cliente Supabase devolvido, já com o Bearer do chamador,
é o mesmo usado no PostgREST, para o RLS seguir valendo. O servidor só valida: não faz refresh,
`signOut`, cookie nem sessão. Recuperar a sessão continua sendo papel do browser
(`lib/auth/recuperacaoSessao.ts`), que só reage a 401. A resposta separa as classes pelo tipo e
pelo `code`/`status` do SDK, nunca pela mensagem:

- **401 `sessao-invalida`**: sem token, scheme que não é Bearer, Bearer vazio, sessão revogada
  (`session_not_found`), JWT recusado (`bad_jwt`), `user_not_found`, `session_expired`. Token não
  vazio sempre vai ao Auth; não há validação local do formato do JWT.
- **503 `auth-indisponivel`**: Auth temporariamente indisponível (rede, 5xx, 52x, 429, resposta
  ilegível). Não é sessão expirada: o browser não recupera nem desloga.
- **500 `erro-auth`**: erro de Auth não classificado ou configuração ausente. Erro desconhecido
  nunca vira 401.
- **403** continua sendo autorização da rota (busca de outro usuário, RLS) e nunca passa pelo helper.

Falha de autenticação não é falha de portal: `buscarNaCentral` expõe `falhaAuth`, e o Radar não
avança `ultimo_check` quando ela existe, porque nenhum portal foi consultado. Falha de portal segue
avançando o relógio. O POST de `buscar` passa por `fetchAutenticado` com `repetivel: false` e nunca
é refeito automaticamente; a telemetria do Radar segue com fetch direto, fora da recuperação de
sessão. Cada falha registra `[auth]` com rota, motivo, status e, quando houver, o `code` e o status
do SDK. Nunca registra token, header, mensagem do SDK, e-mail, telefone ou `user_id`. As demais
rotas com Bearer ainda seguem o padrão antigo.

#### Baseline, cobertura e novidade do Radar

A verificação manual e o monitor do navegador usam `api/radar/verificar`: o servidor autentica o
chamador e carrega os filtros da busca pelo seu `user_id`. Cron e rota compartilham a ponte de
`servidor/ingestaoRadar.ts` e a RPC `registrar_coleta_radar`. A coleta usa portal, finalidade,
UF/cidade, Casa/Apartamento e, quando informado, bairro como dimensão opcional do universo.
Preço, região, proprietário e período permanecem privados; a distribuição reaplica os critérios
das buscas ativas. O estado privado continua em `radar_anuncios`, sob RLS por usuário.

A migration aditiva
[20261021120000_radar_baseline_cobertura_novos.sql](supabase/migrations/20261021120000_radar_baseline_cobertura_novos.sql)
conecta as primitivas A/B sem alterar suas migrations e sem backfill do legado. A transação serializa
o universo, deduplica ofertas/presenças, conserva a primeira observação, avança a última sem regressão,
fecha a execução, forma a primeira baseline e distribui as observações. A versão semântica 2 isola o
contrato de cobertura integral; baselines amostrais anteriores não habilitam essa comparação.

No contrato ativo, `radar_universos.bairro` contém a chave canônica ou NULL para cidade inteira.
A identidade única inclui essa dimensão; acento, caixa, espaços e hífen de slug não criam outro bairro.
Cidade inteira e bairro nunca compartilham baseline, marcos de comparação ou distribuição de uma
varredura. A mesma oferta mantém identidade portal + finalidade + ID nativo e pode ter presenças em
ambos os universos. Uma mudança servidora do contexto reinicia os marcos privados daquele universo,
sem transformar observações conhecidas em Novos. A/B permanecem intactas; a extensão da migration da
ponte protege a imutabilidade do bairro e não faz backfill.

A aquisição de bairro usa somente rota publicada qualificada para portal/cidade/UF/tipo/finalidade,
antes do coletor. `calculo/bairroUniversoRadar.ts` contém as rotas com evidência admitida, sem gerar
slugs de texto livre. Inicialmente há Jardim Tókio, Londrina/PR, Chaves na Mão, Casa/Locação. Isso
não estende automaticamente bairros a outro contexto nem altera a matriz geográfica. Sem rota
qualificada, não há transporte nem fallback para a cidade inteira; a cobertura permanece desconhecida.
O HTML deve comprovar a listagem no mesmo contexto qualificado. No Chaves, a URL documental
(`RealEstateListing.url` e canonical HTML) pode apontar à base em páginas posteriores: essa diferença
é registrada como `portal_document_url_not_pagination_aware`, sem servir como prova ordinal.
URL de outro contexto, canonical contraditória ou listagem ambígua continuam fechando o gate.
A RPC exige a prova servidora da rota para certificar bairro; prova ausente ou contraditória não
retira anúncios utilizáveis da consulta privada.

No recorte canônico observado do Radar, `Sobrado` pertence a `casa`. A normalização não altera
`tipoDeclarado` nem a tipologia original persistida. Os valores dos filtros continuam somente
Casa/Apartamento; nenhum outro alias é promovido e JSON-LD não substitui o tipo publicado no card.

O adapter paginado do Chaves combina pedido ordinal exato, HTTP bem-sucedido e URL efetiva da própria
aquisição sem retorno à base, sequência contígua, navegação publicada quando disponível, total
positivo estável e progresso por IDs nativos qualificados. Firecrawl conserva a URL final informada
nos metadados do provedor; HTTP direto conserva a URL final e o indicador de redirect da resposta.
Sem URL efetiva/status suficientes não há prova de P2+. Cache conserva esses fatos junto ao ID,
instante e hash originais; não os fabrica a partir da URL solicitada. Outros portais não herdam esse
contrato. Patrocinados idênticos repetidos são consolidados pelo adapter; cada página deve acrescentar
pelo menos uma identidade. A prova SQL mantém IDs únicos, atribuídos à primeira página que os
comprovou; IDs observados, URLs documentais e avisos também acompanham a evidência persistida.

No Chaves, IDs brutos do ItemList comprovam progressão e loop, enquanto a população qualificada
para portal/finalidade/cidade/UF/tipo/bairro reconcilia o total declarado. Extras com critério explícito
divergente permanecem na evidência e podem continuar na ingestão global apropriada; não são distribuídos
para o bairro solicitado. Tipo, bairro ou outra prova relevante ausente mantém a identidade indeterminada.
A rodada registra `raw_count`, `qualified_count`, `out_of_scope_count`, `indeterminate_count` e
`declared_total`. Somente igualdade da população qualificada com total estável, zero indeterminados,
sequência válida e fim sem continuação permitem cobertura integral. Os demais portais não herdam a regra.

A migration aditiva
[20261022180000_radar_chaves_populacao_qualificada.sql](supabase/migrations/20261022180000_radar_chaves_populacao_qualificada.sql)
confere a prova qualificada na mesma RPC. Para esse contrato, todo ID bruto precisa estar representado
na ingestão global admissível; os extras do bairro são reclassificados no SQL a partir dos próprios
campos objetivos, sem aceitar ausência de bairro como exclusão. A cobertura de conjuntos que não
satisfaçam essa representação continua fechada. A extensão não altera A/B, RLS, histórico ou regras
de baseline/Novo. Exige aplicação explícita antes de usar esse contrato em um ambiente existente.

Se não há next publicado e o total ainda não foi reconciliado, o adapter pode tentar somente o
ordinal consecutivo da mesma rota, dentro do orçamento existente. Isso não prova o fim nem uma
quantidade presumida de anúncios restantes. O gate exige todas as páginas admitidas, igualdade entre
união qualificada e total, e última página sem continuação. Total atingido com next continua aberto;
atingir o teto nunca certifica coverage. Cada página conserva o limite de
50 itens do parser; a rodada não é truncada novamente em 50. Fontes de páginas têm proveniência
verificável e uma janela máxima de 20 minutos. A varredura inicia no instante mais antigo do conjunto;
cada oferta/presença conserva o instante da sua própria página. A comparação usa essa observação
individual, impedindo que outra página em cache fabrique ou oculte novidade.

`RADAR_MAX_PAGINAS_RODADA` e `RADAR_MAX_CHAMADAS_PAGAS_RODADA` configuram os tetos, ambos com
padrão 10. No cron o orçamento é compartilhado entre buscas; na rota corresponde àquela verificação.
Cada envio ao Firecrawl, inclusive falho/retry, reserva uma chamada antes do envio; cache e
single-flight não geram outra chamada. O prazo existente também limita a aquisição.
A paginação consulta o mesmo deadline absoluto da rota/rodada em todas as fases, sem reiniciá-lo por
página. Antes de uma página/Firecrawl exige 60s do timeout de aquisição mais 35s de processamento e
finalização. Não soma antecipadamente os 15s de fallback: após falha, reavalia o restante e só inicia
HTTP com 15s mais os mesmos 35s. Os guards são conferidos antes dos envios e da reserva de crédito;
cache e esperas não renovam a janela. Insuficiência retorna `limite_tempo`, preservando a base parcial.
Retries usam o mesmo relógio e continuam sujeitos à política existente e ao teto compartilhado. Atingir qualquer
teto antes de comprovar o fim mantém `partial`, sem baseline e sem Novo. Contagens de páginas,
resultados, total declarado e motivo do término acompanham a resposta/log, além do orçamento da
rodada. A prova paginada é conferida novamente na RPC. Demais formatos, truncamento, inconsistências,
vazio sem contrato próprio e cobertura desconhecida/parcial não formam baseline nem geram Novo.
Sucesso HTTP, capacidade de aquisição e uma primeira página por relevância não bastam. A proveniência do HTML
é preservada por aquisição e, no cache Firecrawl, vinculada ao hash do conteúdo; cache antigo sem
proveniência não é promovido a observação nova. Nas aquisições novas do Radar, `maxAge=0` impede
atribuir ao momento atual conteúdo do cache externo; o cache regional e o single-flight continuam
reutilizando a aquisição original. A Central e o cron legado conservam seu contrato anterior de cache.

A primeira coleta válida forma baseline e gera zero Novos. Uma busca/assinatura sem marco de
comparação recebe Base não revisada; adesão posterior não transforma o histórico em novidade.
Novo exige baseline anterior compatível, cobertura integral atual, aquisição posterior aos marcos
e primeira admissão global da identidade nessa execução. Observações em parciais permanecem
conhecidas e não são promovidas retroativamente. Retry da mesma aquisição não duplica notificações;
payload divergente é recusado. A identidade é portal + finalidade + ID nativo qualificado, nunca
posição, URL ou fingerprint. Recência de publicação não é inferida.

`novidade_varredura_id` é certificação servidora; `visto` permanece ação privada. A UI e o contador
separam Base não revisada de Novo. Revisar uma oferta global marca suas cópias do mesmo usuário
por `anuncio_global_id`, que inclui finalidade; o histórico legado de visualização por portal/ID não
oculta outra finalidade. O cliente não pode escrever os marcos, vínculos globais ou certificação.
Nenhuma informação de salvo, descarte, interesse, investigação ou contato integra a oferta global.

O coverage gate certifica somente baseline e Novo; ele não bloqueia a consulta dos anúncios adquiridos.
Observações utilizáveis com URL segura do portal e contexto compatível continuam na distribuição
privada e são devolvidas em `anunciosColetados`; `anuncios` permanece reservado aos Novos certificados,
preservando os consumidores do contador. Sem proveniência/identidade suficiente para a camada global,
a observação fica apenas na assinatura solicitante, sem oferta global, certificação ou backfill. Essa
escrita participa da mesma transação. `cobertura_coleta` registra a classificação da cópia privada e só
pode ser atribuída pelo servidor. A UI mostra Base não revisada/Coleta parcial, mantém o link direto e
permite carregar mais páginas da base; 120 é tamanho de página de leitura, sem teto total da consulta.
A ordenação continua por `encontrado_em`, com desempate por ID para paginação estável.

#### Fundação resumível passiva

A [fronteira pré-H](docs/RADAR-FUNDACAO-PRE-H.md) mantém o leitor de coverage e os emissores publicados.
O adapter resumível compõe a continuação Flight sem alterar o caminho legado; observação fresca é
uma política explícita do motor. A fundação não ativa callers. O [receptor com opt-in estrito](docs/RADAR-RETORNO-LEVE.md)
seleciona o resumível somente com contrato explícito válido; ausência de contrato conserva o legado.
Somente a origem `manual` solicita H para Chaves com contexto suportado e rota disponível. Navegador e cron permanecem legados.

#### Fundação global do Radar — R6.1-A/B sem caller

A fundação global aditiva vive em `radar_universos`, `radar_anuncios_globais`,
`radar_varreduras` e `radar_presencas`. A migration
[20261014111445_radar_r6_1_fundacao_global_ofertas.sql](supabase/migrations/20261014111445_radar_r6_1_fundacao_global_ofertas.sql)
e o bloco `BEGIN/END RADAR R6.1-A` do schema representam somente o R6.1-A; R6.1 completo
não está encerrado. As tabelas nascem vazias, sem writer, caller, backfill, seed, scheduler,
leitura pelas telas ou ligação obrigatória ao legado. RLS está habilitada sem policies;
clientes não recebem acesso. No contrato A, service role recebe SELECT/INSERT e UPDATE somente em colunas
evolutivas; o endurecimento B abaixo restringe as operações transacionais. Nenhuma tabela
recebe DELETE/TRUNCATE.

A semântica oficial futura de **Novo no Radar** é **primeiro observado globalmente após baseline**:
primeira observação global confirmada pela plataforma após o baseline observacional confiável
do universo/versionamento correspondente. Isso não comprova publicação recente, entrada recente
no portal ou imóvel novo no mercado. Se um anúncio antigo fora da primeira página aparecer
depois do baseline pela primeira vez, será uma descoberta do Radar, sem claim de recência.
A classificação futura deriva de identidade, primeira proveniência, baseline anterior e
status/qualidade da execução; não há booleano mutável de novidade na oferta.

O universo é único por portal + finalidade + UF + cidade canônica + tipo de recorte +
anunciante de recorte + versão semântica no contrato original A/B. A extensão ativa da ponte inclui
também bairro canônico opcional, com NULL distinto de bairro específico. Cidade é canonicalizada na
fronteira; filtros pessoais não integram a chave. Tipos iniciais: casa/apartamento; anunciante: somente
todos. Oferta global é única por portal + finalidade + ID nativo qualificado; Locação e Venda
do mesmo ID coexistem. URL, fingerprint, título, posição e endereço não são identidades
alternativas automáticas. Sem ID confiável, o writer futuro deve recusar ingresso.

Baseline é observacional do alcance comprovado, não snapshot integral do mercado. A FK composta
garante que sua varredura pertence ao próprio universo; o par de campos começa nulo.
Varreduras separam running/success/partial/failed de cobertura amostra/universo_comprovado/desconhecida:
sucesso não significa completude, e a primeira página atual permanece amostra. A UNIQUE de
universo + chave de idempotência e o índice de uma running por universo são apenas garantias
estruturais. Campos de aquisição preservam espaço para proveniência de cache, ainda sem operação.
Presenças registram fatos positivos por varredura/oferta, com snapshots mínimos; não inferem ausência.

A migration [20261014130154_radar_r6_1_b_invariantes_globais.sql](supabase/migrations/20261014130154_radar_r6_1_b_invariantes_globais.sql)
acrescenta o R6.1-B local, ainda sem aplicação remota, caller ou mudança de produto. Triggers
protegem identidades, primeira proveniência, aquisição já definida, estados terminais e fatos
de presença; última observação não pode regredir e URL permanece evolutiva. O schema interno
`radar_integridade`, de owner postgres e search_path vazio, oferece somente à service role
quatro primitivas: `formar_baseline`, `finalizar_varredura`, `expirar_varredura` e
`registrar_presenca`. Helpers/triggers não recebem EXECUTE do backend. Clientes seguem sem
acesso; service role mantém SELECT, INSERT de universo/execução/oferta e os três UPDATEs
evolutivos da oferta, sem UPDATE direto de universo/execução nem INSERT direto de presença.

Baseline é operação explícita, única e transacional, separada da finalização. Exige success
terminal do próprio universo, aquisição completa, cobertura amostra/universo_comprovado e
contagem admitida positiva. Amostra não ganha semântica de completude. Zero admitidos é
recusado até contrato seguro de vazio legítimo em R6.2/R6.3. Success/partial exigem contagens
finais coerentes com presenças distintas e aquisição original temporalmente válida; cache
antigo não é rebatizado como aquisição nova. R6.2 decidirá se e quando ele admite presença.

A execução nasce running, tem prazo imutável e só termina uma vez; expiração é explícita e
não cria scheduler. Worker expirado não finaliza, forma baseline ou registra presença na
execução antiga. Retry final idêntico é leitura; divergente é conflito. Retry de expiração
reusa a referência original. Presença idempotente exige execução aberta e igualdade de TODOS
os campos observacionais, inclusive JSONB; após terminal, até o retry é recusado. Partial
preserva fatos positivos sem baseline ou promoção retroativa a Novo por execução posterior.

R6.1-C validará PostgreSQL/Supabase, RLS/ACL/PostgREST, locks e concorrência reais; PGlite
é complemento estrutural/sequencial, não prova desses gates. R6.1 completo não está encerrado.
R6.2 tratará writer/dual-write shadow/proveniência operacional; R6.3, scheduler/baseline;
R6.4, subscriptions/estado individual; R6.4-F1, filtro de portal; R6.7, retirada do legado;
R6.5/R6.6, agrupamento físico. Dados objetivos exigirão allowlist sanitizada no writer:
não armazenar telefone, e-mail, proprietário, contato, HTML bruto, cookie, token ou dado privado.

#### `api/cron/mercados` — coleta periódica de mercados monitorados

O cron diário é independente do Radar e usa o mesmo `CRON_SECRET`. O executor processa **um mercado
por rodada**, até quatro consultas amplas (uma por portal suportado), em duas ondas de concorrência
dois. Reutiliza os adaptadores, o Firecrawl básico (até 50 resultados/consulta) e a finalização
Central/Radar → `registrar_comparavel_mercado` → histórico. Não cria `radar_anuncios`, imóveis,
notificações ou tabelas de jobs. A Avaliação continua somente lendo comparáveis persistidos.

`claim_mercados_monitorados` usa `FOR UPDATE SKIP LOCKED`, teto absoluto de dois e lease de dez
minutos. Somente service role executa claim/conclusão; ambas são `SECURITY INVOKER` com search_path
vazio. O owner vem da linha reclamada, nunca da requisição. Conclusão exige ID + token ainda válido;
crash/timeout permite recuperação após expiração. Desativação não cancela a coleta já reclamada,
mas impede a próxima. Exclusão nunca é desfeita pelo worker. O trigger de proteção aceita o payload
legado inerte da 5A, mas recusa alteração de leases, contadores e datas operacionais pelo browser.

O planejador aceita somente locação residencial. OLX continua restrita a Londrina/PR e VivaReal ao
mapeamento do Paraná; Chaves na Mão/Wimoveis preservam o formato UF/cidade, ainda sujeito a smoke
em cada mercado novo. Não se inventam slugs regionais nem se promete cobertura nacional. Tipos
residenciais reconhecidos entram na finalização, com UF + cidade explícitas. Saldo Firecrawl é
consultado uma vez por execução útil; sem reserva para todas as consultas planejadas não há coleta.
Não há proxy reforçado, retry imediato ou paginação. Após 180 segundos não se inicia nova consulta.

A chave do cache representa portal + URL efetiva normalizada, não filtros ignorados pelo portal.
HTML comprimido é reutilizado antes do parsing/filtros de cada consumidor, evitando contaminação
entre Central, Radar e mercado. Envelope/HTML inválido e exceção de parser não entram no cache;
resultado do Firecrawl interpretado com zero anúncios continua válido; no fallback HTTP do Chaves, zero é indeterminado. TTL regional permanece 20 minutos.
O single-flight cobre somente
a mesma instância; não é um lock global entre instâncias/regiões ou deployments. Chamadas externas
simultâneas de outros domínios/instâncias ainda podem consumir crédito na mesma consulta.

No caminho saudável a aquisição faz 1 chamada Firecrawl. Central (inclusive monitor do navegador
e Verificar agora) e cron do Radar habilitam uma única segunda tentativa, nunca uma terceira, só
para falha transitória explícita da aquisição: 502/503/504 e erro de rede antes da resposta
(ECONNRESET, UND_ERR_SOCKET, EAI_AGAIN), com espera de 750–1250 ms, e 429 com `Retry-After` válido de
até 5 s. 500, demais 4xx, 408, timeout, ENOTFOUND, resposta inválida, portal com erro, parser com
zero ou exceção nunca repetem. A decisão é uma função pura única; a segunda tentativa só começa se
couberem a espera, uma aquisição inteira e a reserva de processamento do chamador (a rodada do cron
tem prazo próprio, o `maxDuration` da rota, também usado pelo fallback do Chaves). O retry fica dentro
da consulta do single-flight e antes do parser: quem aguarda compartilha as mesmas tentativas, o
cache recebe só o HTML final válido e a persistência ocorre uma vez. O Chaves não repete o Firecrawl:
o fallback HTTP é sua segunda via (teto de 1 Firecrawl + 1 HTTP); o cron de mercados não repete.
A telemetria marca `tentativa`, `retry_agendado` (motivo e espera) e `tentativas_firecrawl`, na mesma
execução e coleta.

Ao menos um comparável persistido torna a rodada útil; falha em outro portal gera diagnóstico
parcial e mantém os resultados, sem repetir chamadas pagas. Amostra vazia/sem anúncios utilizáveis
ou falha total agenda backoff de 1, 2, 4 e no máximo 7 dias. Sucesso zera falhas e agenda a frequência
a partir da observação concluída, sem catch-up de períodos perdidos. Logs agregados não armazenam
mensagens externas ou HTML. Reobservação/preço usam os eventos existentes; **ausência na amostra
nunca altera status nem gera observação artificial**. Métricas de inventário/frescor ficam fora.

#### `api/investigador-imoveis` — possíveis correspondências na web

O Investigador é uma superfície autenticada e sem persistência: recebe de 3 a 500 caracteres sobre
um imóvel, planeja até três pesquisas determinísticas e progressivas e chama o Firecrawl Search
(`POST https://api.firecrawl.dev/v2/search`, com `country: "BR"`, `location: "Brazil"`, `sources: [{ type: "web" }]` e sem `scrapeOptions`) sequencialmente, da mais restrita para a mais ampla: a referência exata (ou, sem ela, o
texto completo); o texto sem detalhes restritivos (área, quartos, vagas, unidade, bloco, código,
anúncio); e o mesmo núcleo sem o número do logradouro. Só há ampliação quando existe âncora explícita
— logradouro com número ou condomínio/edifício rotulado — e, na terceira etapa, contexto além do nome
da rua; texto sem âncora gera uma única pesquisa. Etapas que repetem uma consulta anterior não
existem. Depois de cada resposta, o núcleo normaliza e classifica os candidatos; uma
correspondência muito forte com ao menos duas evidências independentes e sem contradições encerra a
fila, enquanto resultado inconclusivo avança até o teto de três. Referência isolada não interrompe
as consultas seguintes. A chave `FIRECRAWL_API_KEY` existe somente em
`lib/servidor/investigadorImoveis.ts` (mesma chave do Radar); o browser conhece apenas a rota interna e envia o Bearer da
própria sessão. O host do provider é fixo (`api.firecrawl.dev`), com timeout
individual de até 22 s, tratamento específico de 429 e 402 e no máximo dez resultados web por consulta.
A rota tem `maxDuration` de 60 s e encerra as buscas até 42 s após a entrada: orçamento total de
52 s, dos quais 10 s são reservados para finalização e 8 s separam o orçamento do teto da plataforma.
Cada consulta usa o menor prazo entre 22 s e o tempo restante até essa reserva; com menos de 3,5 s,
a próxima não começa. O orçamento conserva cards anteriores e sinaliza resultado parcial, ou emite
erro terminal quando não há resultado útil.

`lib/calculo/investigadorImoveis.ts` é o contrato puro e independente do provider. Ele extrai
somente valores observáveis em título e descrição, não escolhe um número quando um resultado
agregado apresenta valores diferentes, canonicaliza URLs e remove repetições apenas por URL ou por
conteúdo quase idêntico dentro do mesmo domínio. Fontes em domínios diferentes são preservadas. A
correspondência não usa porcentagem nem soma arbitrária: combina identidade (referência/endereço),
contexto (empreendimento) e características comparáveis. Ausência é neutra; referência, endereço,
empreendimento, área, quartos ou vagas explicitamente divergentes viram contradições e limitam a
classificação. A UI usa níveis probabilísticos — muito forte, forte, possível e indício — e exibe
separadamente evidências favoráveis e contradições.

Sobre o conjunto deduplicado, um gate de relevância determinístico retira só o ruído com evidência
concreta, antes da regra de parada, da UI e da memória: endereço com número divergente (a mesma rua
com outro número, ou outra rua nomeada sem que a procurada apareça), UF brasileira explicitamente
divergente entre entrada e resultado (`localidade-divergente`), página genérica de busca/categoria
de portal com contagem plural de imóveis ou ofertas no título (`listagem-generica`), conteúdo sem
nenhum sinal imobiliário e com marcador explícito de outro assunto, ou sem nenhum sinal imobiliário
e sem nenhuma âncora da entrada (rua, empreendimento, referência). Referência, endereço ou
empreendimento iguais sempre mantêm o resultado; ausência de dado nunca descarta. O gate não pontua,
não reordena, não cria pesquisa além do plano e só expõe contagens e códigos no log.

Entre os mantidos, a ordem exibida é faixa → score → menos contradições → mais evidências → título
→ URL (esta só por determinismo). O score (versão `b3.1-v1`) soma pesos fixos sobre os sinais
estruturados que a análise já calcula: referência pública ou endereço idênticos +3, mesmo
empreendimento +2, área, quartos ou vagas compatíveis +1 cada; cada contradição grave −3 e cada
divergência de característica −1. Termos, domínio, preço, número de consultas e atalho de avaliação
valem zero. A faixa continua soberana: o score só ordena dentro dela e não muda faixa, evidências,
contradições, relevância, regra de parada nem o conjunto exibido. Ele não vai ao cliente nem à
memória, que continua recebendo a lista e a ordem do B2; no log aparecem só versão, distribuição,
motivos e quantas posições mudaram.

A resposta é NDJSON progressivo: gerar consultas, pesquisar, normalizar e cruzar informações são
eventos emitidos quando cada etapa realmente começa; a lista da UI contém apenas consultas de fato
executadas. EOF sem `resultado` ou `erro` encerra o andamento na UI com erro e permite nova tentativa.
Falha intermediária preserva os resultados anteriores. Um 429 interrompe novas chamadas,
mantém a resposta parcial quando houver dados úteis e registra somente status, tentativa, consulta,
duração, `Retry-After` e headers públicos de quota — nunca chave, Bearer, cookies ou resposta bruta.
O Investigador não cadastra, altera ou vincula imóveis, não chama o Assistente e não cria histórico
no banco nesta versão. Essa separação deixa uma futura ferramenta `buscar_imovel_na_web` reutilizar
a mesma fronteira sem duplicar o provider.

Pipeline, Radar e Central oferecem handoffs contextuais para essa superfície usando somente um UUID
persistido e tipado na URL: `imovel`, `radarAnuncio` ou `comparavel`. O UUID é validado e resolvido
novamente após cada abertura ou refresh por uma rota autenticada, sob RLS e filtro explícito pelo
`user_id` derivado da sessão. No Radar a referência é `radar_anuncios.id`; na Central o atalho só
aparece quando o resultado já possui `comparaveis_mercado.id`, sem persistir artificialmente anúncios
inelegíveis ou transitórios. A resposta traz apenas uma consulta inicial com campos objetivos e
públicos do imóvel ou anúncio, nunca dados do proprietário, preço ou descrição, e permanece editável.
O código interno do Angario (`codigo`, "LD-###") nunca entra na consulta nem é lido como referência
pelo extrator, porque não aparece em portal; a referência pública é a do CRM (`referencia_crm`);
a pesquisa só começa após o clique do usuário. ID inválido, inexistente, ambíguo ou inacessível não
revela outra conta e mantém o Investigador disponível para preenchimento manual.

Resultados do Investigador continuam transitórios. Quando a URL exata de um card já corresponde,
de forma única, a um `comparaveis_mercado.id` da conta, o card pode abrir a Avaliação Rápida com
`comparavel=<UUID>`; sem essa referência persistida, não há atalho nem persistência artificial.

Central e Radar usam o mesmo princípio para abrir a Avaliação Rápida: `comparaveis_mercado.id` na
Central e `radar_anuncios.id` no Radar. A resolução autenticada preenche apenas dados objetivos e
editáveis; o preço anunciado não ocupa o campo de expectativa do proprietário. Resultado transitório
sem referência persistida permanece sem atalho, e avaliações externas conservam `imovel_id = null`.

#### `api/admin/*` — o painel de quem opera

Oito rotas (`eu`, `corretores`, `logs`, `ia`, `instancia`, `cargo`, `conexao`, `ambiente`) e um
`_comum.ts` que não é rota. O
segredo que as justifica é a própria **service role** — e aqui ela é mais perigosa do que em
qualquer outro lugar do projeto: nas outras (webhook, envio, Google) ela ignora a RLS para
trabalhar dentro de UMA conta já identificada; aqui, para olhar TODAS. É exatamente o poder que o
cargo precisa ter, e por isso o que não pode escapar por descuido.

- **A identidade de quem pede nunca vem da requisição.** Sai de `auth.getUser()` sobre o Bearer, e
  só então é conferida contra `admins` com service role. Um `userId` no corpo é aceito só como
  **alvo** de uma ação ("libere a IA de fulano"), jamais como quem pede. `exigirAdmin` devolve a
  `Response` de erro em vez de um booleano de propósito: um `if` esquecido não compila em silêncio.
- **Toda rota reconfere.** Esconder o menu é conveniência — quem souber o endereço chama a rota
  direto, o mesmo raciocínio que já valia para `podeUsarIa`.
- **Nenhuma tabela foi afrouxada para o painel existir.** `ia_permissoes` e `whatsapp_instancias`
  continuam sem política de escrita; quem escreve é o servidor. Se um dia alguém "simplificar" isto
  criando uma política de update, o controle inteiro cai — qualquer usuário se autolibera com a
  anon key.
- `GET /api/admin/eu` responde `{admin:false}` em vez de 403, por duas razões: o boot da UI não
  pode quebrar por causa dele (igual ao `GET /api/ia`), e um 403 seria um oráculo dizendo "este
  endereço existe e você quase chegou". Ele devolve **dois** flags, e eles erram para lados
  OPOSTOS: `admin` é falso em toda dúvida (nega), `operaCarteira` é verdadeiro (libera). A
  assimetria é a de `aceitouVersaoAtual` — errar para `false` ali trancaria um corretor fora do
  próprio trabalho por causa de uma falha de rede nossa, enquanto errar para `true` só mostra um
  menu a mais a quem não ia usá-lo.
- **`cargo` é a única rota que muda quem manda no sistema**, e a trava dela é uma só: **ninguém
  remove o próprio cargo**. Não é paternalismo — é o que torna inalcançável o estado "sistema sem
  nenhum admin", sem precisar de uma contagem à parte: um admin só some por decisão de OUTRO, e
  para o último sumir alguém teria de removê-lo. Sem isso, um clique distraído deixaria o sistema
  num estado que só se conserta abrindo o banco, que é o que esta tela veio eliminar.
- **`conexao` tem duas formas, e a diferença não é conveniência**: sem `userId` varre todas SEM
  pedir QR; com `userId` devolve uma COM QR. Pedir o QR manda a Evolution começar a parear, então
  a varredura dispararia pareamento nas instâncias de todo mundo por causa de uma tela aberta.
  Ela também **não registra no log**, ao contrário da rota do corretor: lá o registro avisa que um
  número caiu sem esperar a reclamação; aqui quem olha é justamente quem leria o aviso, e N linhas
  por clique encheriam de ruído a tabela que este painel existe para deixar legível.
  A consulta é **sob demanda** (botão), nunca a cada abertura da tela — cada consulta ocupa a mesma
  instância que precisa estar livre para enviar.
- **A corretora fixa é a exceção administrativa mínima:** número-fonte `43 9653-4523`, forma
  normalizada `554396534523` (somente DDI 55, sem inventar dígito) e nome imutável `corretora`.
  `lib/servidor/evolution.ts` é o único cliente de ciclo de vida da Evolution 2.3.7. Antes de usar
  essa instância, ele faz `fetchInstances`; `open` reutiliza, `close` pede conexão/QR na mesma,
  lista vazia permite `POST /instance/create` com o mesmo nome. Qualquer erro de comunicação
  encerra a tentativa sem criar. Chamadas concorrentes compartilham a mesma promessa no processo;
  entre processos, a unicidade do nome na Evolution faz só uma criação vencer e as demais
  reconsultarem `corretora`. A linha e o token continuam na tabela existente
  `whatsapp_instancias`; `observacao` preserva número original e normalizado, sem migration nova.
- **`ambiente` devolve só booleanos.** Nunca o valor de uma variável, nunca um pedaço dele, nem
  mascarado — mesma regra do token da instância. A pergunta que a tela responde é "está lá?", não
  "qual é". Ela existe porque variável esquecida não falha no build e não aparece em log nenhum
  até alguém USAR aquilo: o sintoma chegava pela pessoa errada (o corretor), depois de o trabalho
  ser interrompido, e chegava igual para "faltou a variável" e "o serviço caiu".

**O teto de IA (`ia_permissoes.teto_usd`) AVISA, não bloqueia.** Cortar a IA no meio do mês
transformaria um estouro de conta num incidente para o corretor, que não escolheu o teto e não pode
mudá-lo; o painel acende a linha e quem decide é quem opera. Ele entra em `saudeDoCorretor` **depois
do erro e antes da inatividade**: erro é algo quebrado e pede mais rápido; e quem gasta acima do
teto obviamente não está parado.

**A conexão entra na saúde, e foi o buraco mais caro do painel.** `saudeDoCorretor` só conhecia a
falta de CADASTRO, então instância cadastrada com o WhatsApp caído — o efeito é idêntico, nenhuma
mensagem sai — aparecia como "Ok". Hoje `desconectado` é **bloqueado**, no mesmo degrau de não ter
número, e vence erro recente (o erro no log é quase sempre a consequência da queda; mostrar a
consequência esconderia a causa). Duas ressalvas que caem daí: sem varredura o estado é `undefined`
e **ninguém é acusado** — não saber não é o mesmo que estar quebrado —, e `conectando` não acusa
nada, porque é o estado de quem acabou de ler o QR e "consertar" isso derrubaria o pareamento.

As métricas de uso são calculadas em **TypeScript**, sobre as colunas jsonb, e não por função SQL —
somar no banco seria mais barato, mas exigiria reescrever em PL/pgSQL a regra de "o que é resposta
do proprietário" (`ehNotaDeResposta`, com a sutileza da nota de encerramento que também começa com
`wa:`). Este projeto já tem um par de gêmeas TS/SQL, o `telefoneCanonico`, e o aviso dele vale:
divergir faz o casamento falhar **em silêncio**. Não vale criar o segundo par para economizar bytes
num painel que uma pessoa abre por dia.

## Vendas: domínio puro do V1-A

O V1-A de Vendas existe somente em [web/lib/vendas/](web/lib/vendas/): tipos, matriz de transições,
validadores e operações puras, com testes de [domínio](web/tests/vendas-v1-a-dominio.test.ts)
e [fronteira](web/tests/vendas-v1-a-fronteira.test.ts).
O núcleo V1-A não realiza persistência, autenticação, API, interface ou integração; a fundação
estrutural B1 é descrita separadamente abaixo.
Esses contratos não tornam etapas posteriores disponíveis.

**Agregado.** OportunidadeVenda tem identidade própria e contatoId obrigatório.
IDs opacos e instantes são fornecidos pelo chamador; não há UUID, relógio, cadastro de comprador,
consulta de entidades nem unicidade contato–imóvel no domínio. Uma pessoa pode ter vários negócios
e um imóvel pode ter vários interessados. O papel de interessado pertence à oportunidade:
não é criado vínculo em imoveis_contatos, nem alterada a projeção de proprietário.

**Etapas.** A matriz é independente de Imovel.status, STATUS_FLOW e do Pipeline:

| Origem | Destinos permitidos |
| --- | --- |
| nova | em_atendimento, perdida |
| em_atendimento | em_negociacao, perdida |
| em_negociacao | ganha, perdida |
| ganha | nenhum |
| perdida | nenhum |

Não há salto direto para ganho, retorno, transição para a mesma etapa ou reabertura.
Perda pode ocorrer em qualquer etapa aberta. Uma tentativa posterior é outra oportunidade.
A matriz consulta somente estados; as operações também verificam pré-condições comerciais.

**Imóvel tratado.** Pode estar ausente em nova e em_atendimento. Para negociar/ganhar,
é obrigatório um dos modos explícitos: referencia com imovelId não vazio, ou manual
com endereço e/ou referência não vazios; unidade, bloco e descrição curta são opcionais.
Descrição ou unidade isoladas não identificam um imóvel. Misturar os modos é recusado.
A referência não comprova existência, tenant ou disponibilidade; a identificação manual é o
assunto do negócio, não outra carteira. Em negociação, é possível substituir a identificação
com evento, mas não removê-la. Após encerramento, imóvel e valores não são editados.

**Ganho.** Só parte de em_negociacao e exige imóvel identificado, confirmação literalmente
true, dia civil do fato e registro textual de formalização. É negócio formalizado
declarado manualmente pelo corretor; não comprova escritura, registro, comissão recebida,
repasse ou evento externo e não altera o imóvel. O valor fechado é opcional e não é
estimado a partir do previsto.

**Perda.** Exige dia do fato e um dos motivos desistencia_interessado,
condicoes_incompativeis, imovel_indisponivel, compra_outro_canal ou outro;
outro exige justificativa não vazia. Silêncio e passagem do tempo não encerram negócio.

**Valores e origem.** valorNegocioPrevisto, valorNegocioFechado e receitaPrevista
são números finitos não negativos ou null; desconhecido é diferente de zero.
Campos opcionais omitidos na criação/ganho viram null; retratos completos e edição
de valores exigem campos explícitos, sem undefined. Valor fechado só entra no ganho.
Receita prevista não representa recebimento, nem usa a comissão de locação.
Origem comercial é opcional, declarada explicitamente como indicacao, portal,
whatsapp, telefone, formulario, atendimento_presencial ou outro, com descrição
opcional. Não é derivada do imóvel, contato, canal, Radar ou Sophia.

**Responsabilidade e concorrência.** No V1, criadoPor e responsavelUsuarioId são o
mesmo userId fornecido na criação; o ator das mudanças deve coincidir com ele.
Não há operação de transferência, supervisão ou mudança de tenant/autoria.
Essas comparações são invariantes conceituais, não substituem Auth/RLS ou validação de
FKs futuras. A versão começa em 1; cada mudança efetiva exige versaoEsperada igual
ao retrato e produz a próxima versão com seus eventos. A persistência futura terá de
comparar/gravar atomicamente: o V1-A não fornece lock, CAS persistente ou deduplicação de IDs.

**Datas e eventos.** Instantes de registro são UTC canônico com milissegundos;
conversões usam somente funções determinísticas de lib/datas.ts. Registro não
retrocede perante a última versão. Datas de fato são dias civis válidos e não podem
ser futuras em Brasília em relação ao instante fornecido; podem anteceder o cadastro.
A validade civil usa formato estrito AAAA-MM-DD e calendário gregoriano por componentes,
sem converter o dia em instante nem depender do fuso local. O intervalo de anos permanece
de 0100 a 9999; a comparação com o dia de Brasília usa o instante explícito de registro.
Operações devolvem novo retrato e eventos conceituais, sem modificar os argumentos:
oportunidade_criada, etapa_alterada, imovel_alterado, valor_alterado,
oportunidade_ganha, oportunidade_perdida e oportunidade_arquivada.
Ganho/perda já representam a transição terminal, sem evento redundante de etapa.
Eventos não são log_eventos operacional; não há histórico persistido neste checkpoint.
Falhas usam códigos fechados de domínio, sem mensagens livres como contrato.

**Arquivamento.** Só oportunidades terminais podem ser arquivadas. Remove da futura
visão principal pela marca arquivadaEm, preservando estado, encerramento e eventos
já produzidos; não gera perda. Não há desarquivamento no V1. Arquivar novamente ou
repetir uma edição sem mudança não produz evento, timestamp ou versão adicional,
mas ainda exige contexto/versão coerentes.

O domínio importa apenas seus arquivos e as conversões de datas permitidas.
Não depende de banco, React, store, Pipeline, Agenda, WhatsApp, IA, Radar, Sophia,
locações ou repasses; essa fronteira tem teste estrutural com casos negativos.

## Vendas: fundação persistente do V1-B1

O modelo aditivo está em [supabase-schema.sql](supabase-schema.sql) e na migration
[20261005003257_vendas_v1_b1_estrutura.sql](supabase/migrations/20261005003257_vendas_v1_b1_estrutura.sql).
O B1 fecha a fronteira de escrita; não disponibiliza criação, transição, encerramento,
arquivamento, idempotência operacional, API ou interface. Os contratos de linhas brutas estão
em [web/lib/persistencia/vendasTipos.ts](web/lib/persistencia/vendasTipos.ts), fora do núcleo puro.

A oportunidade guarda o snapshot atual; eventos guardam histórico com unicidade
(oportunidade_id, versao). A referência auxiliar preserva UUID original, código/referência e
identificação mínima do imóvel. Sua FK composta para imoveis anula somente imovel_id na exclusão,
mantendo user_id, imovel_id_original e o snapshot; não copia proprietário, telefone ou conversa.
O modo referencia da oportunidade aponta para essa referência histórica, mesmo após a remoção
do imóvel vivo. O adaptador futuro deve mapear imovel_id_original ao imovelId do domínio.
Contato é obrigatório e protegido por FK (contato_id, user_id); sua exclusão física é bloqueada
enquanto houver oportunidade. Não há vínculo de interessado em imoveis_contatos.

Todas as associações entre entidades de Vendas usam FKs compostas por conta, inclusive
recibo–evento–oportunidade. No V1, user_id = criado_por = responsavel_usuario_id e
ator_usuario_id = user_id; isso não define a arquitetura futura de equipes.
O arquivamento preserva linhas/histórico. A remoção administrativa de auth.users continua
apagando os registros da própria conta em cascata; não é exclusão comercial oferecida ao usuário.

As três tabelas públicas têm RLS explícita e somente SELECT próprio para authenticated.
Não existem grants/policies de escrita direta, privilégios de anon ou concessões de service_role
para Vendas. private.vendas_comandos tem RLS sem policies e todos os privilégios de cliente
revogados; não altera exposição da Data API nem ACL global de private. O helper privado de texto
útil é imutável, usa search_path vazio e tem EXECUTE revogado para clientes. Somente o owner
conserva poder administrativo; a proteção histórica fecha os caminhos do navegador, sem
prometer imutabilidade contra administradores do banco.

Versão usa bigint entre 1 e 9007199254740991, sem default operacional. Valores usam numeric
sem precisão/escala declaradas, nullable, finitos e não negativos, sem arredondamento monetário
imposto. O banco pode representar magnitudes além de Number; conversão para o domínio precisa
validar finitude e preservar o contrato no B2. Dia comercial é date (0100–9999); instantes são
timestamptz(3). Casts do banco não validam a entrada da aplicação. O B2 deverá validar formato
civil/UTC estrito e não-futuro em Brasília antes dos casts, além de comparar snapshot anterior,
transições, CAS, no-op, terminalidade e atomicidade entre snapshot, evento e recibo.
O B1 garante envelope JSON objeto; construção/decodificação fechadas de payload e resposta
contratada ainda pertencem ao B2.

O [roteiro de validação](docs/VENDAS_V1_B1_VALIDACAO.md) distingue provas locais PostgreSQL
da integração completa com Supabase e lista as condições para uma aplicação futura.

## Vendas: operações transacionais locais do V1-B2

O B2 adiciona sete RPCs comerciais na migration
[20261005160044_vendas_v1_b2_operacoes.sql](supabase/migrations/20261005160044_vendas_v1_b2_operacoes.sql),
espelhada no schema após B1. Inclui CAS, recibo idempotente com replay exato,
fingerprint tipado no banco, numeric paritário com Number, datas estritas,
evento único e rollback entre snapshot, captura de imóvel, evento e recibo.
As portas são SECURITY DEFINER com owner postgres/search_path vazio e EXECUTE
somente authenticated; helpers privados não ficam disponíveis a clientes.
As ACLs de tabela B1 continuam fechadas para escrita direta.

[web/lib/persistencia/vendas.ts](web/lib/persistencia/vendas.ts) usa o cliente
Supabase autenticado e as portas específicas; os comandos e decoders fechados
ficam em vendasComandos.ts e vendasDecodificacao.ts. Não adiciona UI ou API Route,
nem altera o domínio V1-A. Valores numeric/versão trafegam como texto validado.

A [validação B2](docs/VENDAS_V1_B2_VALIDACAO.md) documenta contratos, vetores,
provas locais PostgreSQL descartáveis e o checkpoint Supabase preparado.
Esta rodada não aplica B2 nem executa fixtures/smoke na stack B1 existente.
Auth/PostgREST, concorrência com sessões reais e aplicação da migration ainda
aguardam revisão específica. Não há autorização de deploy ou B3.

## Vendas: contrato do interessado (V1-B3.1)

O interessado de uma oportunidade é sempre um `contatos.id`; não existe cadastro paralelo de
comprador. O contrato puro está em
[web/lib/persistencia/vendasInteressado.ts](web/lib/persistencia/vendasInteressado.ts), fora de
`lib/vendas/` porque usa o `telefoneCanonico` e a travessia de lápide já existentes. Ele não lê
banco; o adaptador de persistência (B3.3) usa a validação dele antes de enviar.

**Formas do `criar`.** Exatamente uma entre `contatoId` (legado B2, mesmo fingerprint) e
`interessado`, que é `{modo:"existente",contatoId}` ou `{modo:"novo",nome,telefone|null}`,
objetos fechados. No modo novo o nome é obrigatório (aparado, 1 a 200 pontos de código) mesmo
com telefone; telefone informado precisa canonizar e caber em 40 caracteres. Nome nunca identifica,
deduplica nem escolhe pessoa; busca por nome, se houver, só serve para o usuário escolher um id.

**Resolução por telefone**, sobre dados já filtrados pela conta, nesta ordem: inválido →
`telefone-invalido`; revisão `telefone-alterado-legado` pendente com esse número →
`em-revisao` (bloqueia contato novo); 0 canais ativos → `nao-encontrado`; 1 → `encontrado`
(segue a lápide até o sobrevivente); 2+ → `ambiguo`; cadeia quebrada, ciclo, profundidade
excedida ou sobrevivente anonimizado → `indisponivel`. O resultado carrega só ids e marcas
(`contato-arquivado`, `revisao-pendente`), nunca nome ou telefone. Dado de outra conta na entrada é
defeito do chamador e interrompe a decisão.

**Gravação.** Modo novo só cria pessoa quando a resolução refeita na gravação é `nao-encontrado`
(ou sem telefone); número conhecido volta como conflito, nunca é reaproveitado em silêncio. Modo
existente: inexistente e outra conta dão o mesmo `contato-invalido`; lápide é recusada
(`contato-fundido`), anonimizado também; arquivado é aceito com aviso. O B3 não funde, não renomeia
e não acrescenta telefone a contato existente. O contato da oportunidade é imutável no V1 e Vendas
guarda só `contato_id`. O fingerprint do legado é a árvore exata do B2; o do interessado troca o
primeiro argumento por `["existente",id]` ou `["novo",nome aparado,canônico|null]`.

**No banco (B3.2).** A migration
[20261006123603_vendas_v1_b3_2_interessado.sql](supabase/migrations/20261006123603_vendas_v1_b3_2_interessado.sql)
cria `public.vendas_resolver_interessado(p_consulta jsonb)`, **SECURITY INVOKER** e STABLE, que é a
única implementação da resolução: não usa `private` nem `auth.users`, e toda leitura filtra
`user_id = auth.uid()` (no navegador a RLS de contatos vale junto; dentro do executor, que roda
como owner, o filtro explícito é a barreira). `vendas_b2_normalizar`, `vendas_b2_executar` e
`vendas_b2_erro` são substituídos com as mesmas assinaturas: o legado `contatoId` mantém objeto
normalizado e fingerprint, mas passa a recusar lápide e anonimizado; o modo novo com telefone trava
`('vendas-b3-telefone-1', usuario, canônico)` depois da trava da chave e refaz a resolução antes de
criar; só a unicidade do número ativo vira `conflito-transitorio`. Contatos de Vendas nascem com
`origem = 'vendas'` (CHECK ampliado por último, sem mexer em trigger, policy ou view) e sem
`imoveis_contatos`; a resposta continua `vendas-b2-v1`. Detalhes e provas em
[docs/VENDAS_V1_B3_CONTRATO.md](docs/VENDAS_V1_B3_CONTRATO.md).

**Persistência (B3.3).** [web/lib/persistencia/vendas.ts](web/lib/persistencia/vendas.ts) segue
sendo a única ponte para as RPCs de Vendas, com o cliente autenticado do navegador.
`ComandosVenda["criar"]` é a união `contatoId` (legado, enviado exatamente como antes) ou
`interessado` (enviado como recebido, depois de passar pela validação do B3.1); as duas formas
juntas, nenhuma delas, ou `contatoId`/`interessado` em qualquer outra porta são recusados antes da
rede, porque o contato da oportunidade é imutável. A chave de idempotência é sempre a do chamador.
`consultarInteressadoVenda(telefone)` chama só `vendas_resolver_interessado` com `{telefone}`,
devolve a resolução decodificada por objeto fechado (`decodificarResolucaoInteressadoVenda`) e
não escolhe nada: `encontrado` é um candidato que a interface precisa confirmar pelo modo
existente. Resposta fora do contrato vira o erro local `resposta-invalida`, nunca um resultado.
A superfície B3.4a-R lê por um adaptador separado; nenhuma tela usa as operações ou a
resolução de interessado do B3.3. Criação (B3.4b) e operações (B3.4c) permanecem futuras.

## Vendas: superfície de leitura (B3.4a-R)

Superfície histórica B3.4a recuperada sobre `eb6705c` e reaplicada sobre `139cb51` (IV-4A),
sem integração de Vendas em Production.
Menu Vendas depois de Repasses, rota `/vendas`, lista com busca, etapa e arquivadas, e detalhe
com histórico comercial. Pipeline continua sendo a carteira de imóveis; Vendas acompanha
interessados e oportunidades. Criação B3.4b e operações B3.4c não estão implementadas na interface.

[vendasLeitura.ts](web/lib/persistencia/vendasLeitura.ts) usa somente SELECT com a sessão
autenticada, sob as policies existentes. Lê oportunidades, referências históricas, eventos e
contatos (`id,nome`), sem RPC, escrita, service role ou identificação de usuário do chamador.
Valores numeric e versões são lidos como texto e passam pelos decodificadores publicados.
O imóvel é apresentado pelo snapshot da negociação, inclusive quando saiu da carteira; não
se filtra histórico por finalidade ou status atual. O histórico comercial não é `status_history`.

[VendasView](web/components/vendas/VendasView.tsx) trata carregamento, erro com nova tentativa,
conta vazia e filtro vazio; recarrega pelo evento `vendas:atualizadas`, sem polling.
O [drawer](web/components/vendas/DrawerOportunidadeVenda.tsx) é um diálogo de leitura com
histórico, fechamento por Esc e preservação de foco. Os estilos são isolados em
[vendas.css](web/components/vendas/vendas.css), com tokens existentes e rolagem interna no mobile.
Não há controles comerciais mutantes, cadastro paralelo, seleção de candidatos ou elegibilidade.

## Imóvel de venda: finalidade no schema (IV-1)

O imóvel continua sendo um só na carteira e no Pipeline; venda e locação são uma **característica**
dele, não um segundo Pipeline nem um imóvel duplicado. As decisões de produto estão fechadas (IV-0,
lista em [docs/IMOVEL_VENDA_CONTRATO.md](docs/IMOVEL_VENDA_CONTRATO.md)). O IV-1 só preparou o
banco e entrou **inerte**. O IV-2 (cadastro e edição) é o primeiro a usar as colunas: só o
ModalImovel edita a finalidade e o valor de venda. O Pipeline já lê os campos para apresentar
os valores (IV-3A); guardas operacionais de locação (IV-4) e métricas de Dashboard, Relatórios
e Metas (IV-6) permanecem para as próximas fatias.

**Estado.** O IV-1 está em Production desde 2026-10-06: código na main em `43d863e` (deploy
`dpl_3LVGfqc3aS8K9TvkQYuLXZhdaYXq`) e migration `20261006200215_imoveis_finalidade_venda` aplicada
depois do deploy, levando o ledger a 81. No momento da aplicação havia 1044 imóveis, nenhum com
`finalidade`, `valor_venda` ou `vendido_em` preenchidos; isso é o retrato daquele dia, não uma
regra.

A migration
[20261006200215_imoveis_finalidade_venda.sql](supabase/migrations/20261006200215_imoveis_finalidade_venda.sql)
(uma transação, um único `ALTER TABLE`, espelhada no `supabase-schema.sql` entre
`BEGIN/END IMOVEL VENDA IV-1`) acrescenta em `imoveis`:

- `finalidade text`, nula e **sem default**, com `imoveis_finalidade_check`: `locacao`, `venda`
  ou `locacao_venda` (mesmo vocabulário de avaliações e mercados). `null` = não informado ou ainda
  não classificado, o estado de toda a carteira existente. Não existe default `locacao` e não houve
  backfill. Nada infere a finalidade: nem a origem "anúncio de venda" de uma importação vira
  `venda`.
- `valor_venda numeric`, nulo e sem default, com `imoveis_valor_venda_check` (sem negativo, NaN
  ou Infinity, o mesmo limite dos valores de Vendas). Independente de `valor_aluguel`; vazio é
  "não informado", diferente de R$ 0,00.
- `vendido_em date`, nulo, sem check nem relação com `status` por enquanto.

Sem backfill, índice, policy, trigger ou função: a RLS de dono de `imoveis` cobre as colunas, e a
publicação do Realtime (sem lista de colunas) já as transmite.

**No app** (`FINALIDADES_IMOVEL` em `constantes.ts`, campos opcionais `finalidade`, `valorVenda`,
`vendidoEm` no `Imovel`), com a persistência do IV-2B e a tela do IV-2C. A regra é **ausente não
é null**:

- `fromDbImovel` só cria `finalidade` e `valorVenda` quando a coluna veio na linha, como `estado`
  (finalidade desconhecida vira `null`, nunca `locacao`); `vendidoEm` segue lido como antes.
- `toDbImovel` grava `finalidade` e `valor_venda` **só quando o imóvel traz o campo**: ausente (ou
  `undefined`) fica fora do upsert e o banco mantém o que tem; null limpa; 0 é valor. Nenhum
  default. O ModalImovel (IV-2C) manda os dois sempre, porque os edita; quem não os conhece não
  os toca.
- **`vendido_em` nunca passa pelo save genérico**, nem no IV-2: quem o grava é a ação própria de
  Vendido (IV-5), como a retirada faz com `retirado_*`.
- `CAMPOS_IMOVEL_SEM_ESCRITA_GARANTIDA` (em `mapeadores.ts`) lista o que o `toDbImovel` não grava
  sempre: `finalidade`, `valor_venda`, `vendido_em` e os dados da retirada. O
  `reconciliarImovelRealtime` aplica o que veio no payload (inclusive null) e mantém o anterior no
  que não veio; o `salvarImovel` faz o mesmo no store, **depois** do upsert, para que a memória
  fique como o banco ficou sem transformar "não sei" em escrita. Sem isso, um payload parcial
  deixava null na memória e o próximo arrasto no Pipeline o gravaria. Para os dados da retirada é
  só preservação de estado; as regras de Retirados não mudam.
- Desdobramento: a unidade herda a `finalidade` do principal e nasce com `valorVenda` null (o valor
  do principal é o preço do todo). Pré-cadastro e importação não trazem o campo e gravam null;
  a importação continua lendo a coluna "valor"/"preco" como aluguel (dívida registrada).

**Fatias de implementação:**

- **IV-2, cadastro e edição:** persistência (IV-2B) e tela (IV-2C) publicadas em Production,
  assim como IV-3A e IV-3A.2, e presentes na base `df76ea2`. No
  ModalImovel, o campo Finalidade (Locação, Venda, Locação e venda) fica no fieldset "Dados do
  imóvel", antes dos valores. É obrigatório só ao criar (cadastro manual e promoção do Garimpo,
  aviso "Informe a finalidade do imóvel."); num cadastro novo nasce vazio, sem presumir locação.
  Imóvel existente sem finalidade (a carteira inteira, e a confirmação de pré-cadastro) aparece
  como "Não informado", mostra o aluguel como sempre e salva null se ninguém escolher; depois de
  classificado, "Não informado" some. Locação mostra o aluguel e o valor em caso de atraso, Venda o
  valor de venda, Locação e venda os três; o condomínio aparece sempre. Esconder um campo não apaga
  o valor, que continua salvo. Valor de venda vazio é
  null e 0 é 0; o aluguel mantém o `|| 0` histórico. `vendidoEm` não aparece nem é mandado.
- **IV-3, Pipeline:** valores por finalidade publicados (IV-3A/IV-3A.2). O IV-3B.1 acrescenta
  localmente um filtro client-side em Lista, Kanban e Retirados, sobre a carteira já carregada:
  Todas não restringe; Locação, Venda e Locação e venda são categorias exatas; Não informado
  inclui null ou campo ausente, sem inferência nem alteração dos imóveis. Combina em AND com os
  filtros atuais e preserva OR dentro de cada coluna. O estado segue `usePipelineUi`: persiste
  durante navegação interna, reinicia no reload e é zerado por `aplicarBusca` e
  `aplicarFiltroColuna`; selecionar Todas limpa somente finalidade. A Lista mostra o
  rótulo abaixo do endereço no mobile e tem coluna Finalidade própria no desktop,
  separada de Valor. O filtro tem rótulo visual Finalidade. O contrato e o limite da validação
  local estão em [docs/IMOVEL_VENDA_CONTRATO.md](docs/IMOVEL_VENDA_CONTRATO.md).
  **IV-3A** (`exibicaoValoresImovel` em `lib/calculo/valoresImovel.ts`, apresentado por
  `components/pipeline/ValoresImovelPipeline.tsx`): card do Kanban, lista e painel lateral usam
  a mesma regra. Locação mostra o aluguel; Venda, o valor de venda; Locação e venda, os dois
  (aluguel primeiro, um por linha, cada um com o nome na frente); imóvel sem finalidade mostra o
  aluguel sem rótulo, exatamente como antes, sem ser classificado por isso. O aluguel antigo de
  um imóvel de venda continua gravado, mas nunca aparece como preço da venda. Venda sem valor
  aparece como "—" e 0 como "R$ 0" (sem decidir por verdade/falsidade). O painel mostra
  "Finalidade" (ou "Não informado") e "Valor do aluguel"/"Valor de venda"; sem finalidade, o
  "Valor" de antes. O cabeçalho da coluna da lista virou "Valor" (a classe `col-aluguel`, que
  alinha a coluna, ficou). Os rótulos (`ROTULO_FINALIDADE_IMOVEL` em `constantes.ts`) são os
  mesmos no cadastro e no Pipeline. Na Lista, com Finalidade em coluna própria, um único
  preço aparece sem prefixo; dois preços mantêm os rótulos Aluguel e Venda. Kanban e painel
  lateral preservam seus rótulos. Só apresentação: nada é gravado.
  **IV-3A.2:** o texto de cada valor vem pronto de `fmtValorImovel` (mesmo arquivo), igual nas três
  superfícies: inteiro sem ",00" (500000 → "R$ 500.000"), centavos preservados quando existem
  (450000.55 → "R$ 450.000,55", nunca "R$ 450.001"), null → "—", 0 → "R$ 0". Depende do valor,
  não da finalidade (vale para aluguel e venda). A coluna Valor da lista tem 160px.
- **IV-4, guardas de finalidade nos fluxos existentes:** cada fluxo que hoje supõe locação passa a
  respeitar a finalidade. Integrações externas, como a Sophia, seguem as regras do Angario; o
  domínio não é desenhado em função delas. A regra de cada guarda mora no servidor; no app ela
  é repetida só em `lib/calculo/finalidadeOperacional.ts`, com teste amarrando TS e SQL. Imóvel
  sem finalidade (null) segue o comportamento legado em todos os fluxos: é compatibilidade, não
  classificação como locação. **IV-4A (Production):** o ledger de locação recusa
  `venda`. A migration `20261008150000_imoveis_finalidade_guarda_locacao` recria só
  `private.prever_locacoes`, ponto único da prévia (`prever_repasses_locacao`) e da confirmação
  (`locar_imoveis_em_lote`), com o erro por item `finalidade_venda` depois dos de retirado e
  locação ativa; o lote continua tudo-ou-nada, então nenhum item é gravado e nenhum lembrete de
  disponibilidade é apagado. `locacao`, `locacao_venda` e null passam como antes. Lista, Kanban
  e o modal de locação em lote não abrem nem confirmam o fluxo para venda
  (`podeParticiparFluxoLocacao`). As demais guardas (disponibilidade, encerramento automático,
  Sophia, modelos de mensagem e o `locacao_venda` depois de locado) seguem futuras.
- **IV-5, Vendido:** status Vendido, marco no `status_history` e `vendido_em`, só por ação humana
  explícita, nunca derivado de oportunidade ganha em Vendas.
- **IV-6, métricas e relatórios:** Locados e Vendidos separados, sem misturar as fórmulas
  financeiras de locação e de venda.

**Estado IV-4A.** Em Production na main `139cb51b62c0424a0d08475a9acbce05ed671cd6`,
com ledger 82 e última migration `20261008150000`. A regra de venda não participar do fluxo de
locação permanece no banco e na interface; a superfície B3.4a-R de Vendas ainda não está em Production.

**Relação com outras frentes.** Vendas B3.4a (lista e drawer só leitura) segue na branch
`codex/vendas-v1-b3-4a-leitura` (`c8a0494`, Preview `dpl_7ENX6mYPadjnbbuKQPz8j6fSGXsX`), sem
Production; sua reconciliação B3.4a-R está na base atual, somente leitura.
Criação B3.4b, elegibilidade e operações B3.4c seguem em checkpoints próprios. A migration antiga do Radar
`20261003233240_radar_r6_1_schema_global.sql` continua **não aplicada**; se a R6.1 for reemitida,
precisa de timestamp posterior a `20261006200215`.

Detalhes e provas em [docs/IMOVEL_VENDA_CONTRATO.md](docs/IMOVEL_VENDA_CONTRATO.md).

## Garimpo automatizado: decisões e limites

O garimpo — achar o imóvel antes de ele virar cliente de outra imobiliária — é a parte do trabalho
que mais parece pedir automação, e é onde mais se gastou esforço à toa. O que segue foi **medido**,
não estimado. A Central/Radar atual reabriu somente a **coleta assistida**, com filtros, revisão
humana, deduplicação e limites de custo; ela não invalida os descartes de enriquecimento inventado,
captura incompleta ou contato automático. Cada item existe para não ser reaberto sem dado novo.

**As fontes reais são três, e são dois problemas diferentes.** Marketplace e OLX (anúncio de
proprietário, contato pelo chat do próprio portal) de um lado; sites de imobiliária, ZAP, Chaves na
Mão e Wimóveis/ImovelWeb do outro (anúncio de imobiliária, o dono não aparece). Note que "grupo
zap" na fala do corretor é o **Grupo ZAP**, os portais — não grupo de WhatsApp. Não há fonte de
garimpo dentro do WhatsApp; os grupos dele são internos da imobiliária.

- **Central autônoma imaginada em 2026-07-10** — o desenho antigo, descrito em
  [RADAR_CAPTACAO.md](RADAR_CAPTACAO.md), foi descartado. A implementação atual é outra: consulta
  quatro portais sob demanda por rota autenticada, usa Firecrawl em produção, mantém fallbacks
  controlados, oferece sempre o link original e só transforma anúncio em pré-cadastro após ação
  humana. O Radar monitora buscas salvas, não aborda proprietários nem cria imóveis sozinho.
- **Extensão de navegador que lê a página aberta** — avaliada e descartada em 2026-07-27. O ganho
  que a justificava era parar de reler a lista todo dia, e isso o corretor já resolve com um
  favorito: na OLX o filtro "direto do proprietário" e a ordem por recente vivem na URL
  (`?sf=1&f=p`), e a data sai em cada card. Sobrava construir um artefato fora do Next, com três
  adaptadores de DOM para manter, em troca de um marcador de páginas. Some a isso que captura em
  massa encheria a base de registro sem endereço — que não geolocaliza, fica fora do mapa, é
  invisível para a duplicidade e ainda assim ocupa linha no pipeline disparando `isStale`.
- **Descobrir o NÚMERO do endereço por IA + busca na web** — testado e **reprovado** em 2026-07-27,
  com 16 casas reais da carteira e o número que o corretor já havia achado como gabarito:
  **1 acerto, 8 erros, 7 "não achei" — 11% de precisão quando arriscou responder.** Não é ajuste de
  prompt. Para PRÉDIO funciona (o empreendimento tem nome e a construtora publica o endereço), mas
  para **CASA o dado não existe na internet**: nada publicado diz qual casa daquela rua está
  anunciada. A busca então acha *alguma* casa da rua — em Jornal Oficial da Prefeitura, em PDF do
  Detran — e devolve com **confiança alta**. Erro com procedência verificável é pior que erro
  óbvio, e o custo dele não é a consulta: é o eemovel devolver o proprietário errado e a mensagem
  ir para um estranho. **O eemovel não tem API** (já verificado), então não há atalho por ali.
- **Geocodificar pelo nome do empreendimento (Nominatim/OSM)** — descartado no mesmo dia: 1 acerto
  em 4 prédios de Londrina, e nem um endereço sabidamente correto resolveu. O OSM não tem
  numeração de Londrina. O `lib/geo.ts` continua servindo para CEP, não para descobrir número.
- **Tela para o corretor contar as abordagens não cadastradas** — descartada. Corrigir o viés dos
  canais (acima) exige o denominador, mas é dado que se precisa **uma vez**, não para sempre; e em
  multiusuário um campo manual sem retorno visível decai, com cada corretor contando de um jeito.
  A correção certa, se um dia importar, é o contato passar pelo painel.
- **Ler a placa/print por FOTO (IA de visão)** — construída, usada e **removida em 2026-07-25**.
  Reprovou no uso real exatamente no campo que a justificava: em duas tentativas seguidas, com o
  número **bem visível** na imagem, não devolveu o telefone. O raciocínio da remoção: o que a foto
  tinha de melhor que o texto colado era só o telefone — a placa mostra, o portal esconde. Sem
  acertar isso, sobra preencher endereço e valor, que o texto colado faz melhor, sem OCR e por uma
  fração dos tokens. Era também o caminho mais caro do app na nossa conta da OpenAI, disparado pelo
  botão mais fácil de tocar sem querer (a câmera). **A captura por texto colado continua** — o que
  saiu foi a imagem. Se for reaberto, precisa de MEDIÇÃO antes, como se fez com a busca de endereço:
  N placas reais, o telefone certo como gabarito, taxa de acerto anotada. Trocar de modelo e torcer
  não conta.

**O fio solto**, para quem retomar: a busca por **texto exato do anúncio** em outro portal (onde o
número às vezes aparece) nunca foi testada — só a busca por rua e por nome de empreendimento.
Exigiria textos de anúncio reais, não endereços reconstruídos.

**E a conclusão que vale mais que qualquer uma dessas features:** OLX e garimpo em site convertem
quase igual (~3,5%), mas **custam muito diferente por tentativa** — abordar na OLX é escrever uma
mensagem; no garimpo é achar endereço, rodar o eemovel e cadastrar. A vantagem da OLX é custo por
tentativa, não conversão.

## Garimpo em Campo: contratos permanentes do módulo

O Garimpo em Campo é a memória longitudinal do que o corretor vê na rua: um lugar, as passagens por
ele, a foto e a localização de cada passagem, o que a IA sugeriu sobre cada texto e o que o humano
confirmou. Foi construído entre 2026-09-10 e 2026-09-15 em checkpoints (C0 a C10.1) sobre o plano
"Prospecção de Campo" (V7), que continua sendo a fonte arquitetural; o que segue é o sistema como
ficou, e vale sobre a V7 onde os dois divergirem. Nomes internos são históricos e não mudam:
`prospeccao` (rota `/api/prospeccao/*`, `lib/prospeccao.ts`, `components/prospeccao/*`),
`avistamento` (tabelas, RPCs, tipos) e `imovel_identificado`. O produto se chama **Garimpo em
Campo** e o termo público de avistamento é **passagem**; a tradução é responsabilidade da camada de
apresentação, nunca de rename técnico.

**Entidade separada do Pipeline.** O Garimpo mora em `imoveis_identificados` (mais
`_avistamentos`, `_fotos`, `_classificacoes`, `_etiquetas`); o Pipeline continua em `imoveis`, que
não ganhou coluna. O vínculo é o ponteiro `imoveis_identificados.imovel_id` (`on delete set null`:
apagar a oportunidade preserva a memória). O teste `prospeccao-fronteira` congela os cinco arquivos
do núcleo (`store.ts`, `carregarEstado.ts`, `tipos.ts`, `mapeadores.ts`, `motor.ts`) por pin de
conteúdo (SHA-256 com CRLF normalizado), não por commit; um pin só muda no mesmo commit que altera o
arquivo, com a justificativa na mensagem. Um identificado existe sem proprietário, sem telefone,
sem contato e sem Pipeline, por tempo indefinido, sendo enriquecido. O Garimpo não é um segundo
Pipeline: `situacao` é `identificado | investigando | promovendo | promovido | descartado | fundido`
(CHECK no banco; `investigando` está reservado no CHECK e nenhum código o escreve hoje), não há
badge no menu nem contagem de "pendências", e nada dele entra nos KPIs, no `isStale` ou no
`focoDia`.

**Memória longitudinal.** Uma passagem é evento: `observado_em`, localização, autoria e
`created_at` são imutáveis por trigger (`private.proteger_avistamento`, o único `before update` da
tabela). Nova passagem nunca sobrescreve a anterior; cada uma guarda data e hora, observação, foto,
localização com `acuracia_metros` e `precisao_localizacao` (`gps | mapa | geocodificado |
desconhecida`), classificação e proveniência. A identidade guarda só agregados derivados
(`primeiro_avistamento_em`, `ultimo_avistamento_em`, `avistamentos_total`,
`avistamento_corrente_id`, melhor localização), recalculados do zero, nunca incrementalmente, por
`private.recalcular_agregados_identificado` a cada insert, update ou delete de passagem.

**Passagem corrente.** `avistamento_corrente_id` é a passagem de maior `observado_em` (a data do
evento), com desempate por `created_at` e `id`. Não é o último insert: uma passagem antiga cadastrada
hoje não vira corrente nem move o estado atual. A melhor localização da identidade é a de menor
`acuracia_metros` (acurácia desconhecida por último; sem coordenada não concorre), então um fix de
±80 m nunca apaga um de ±7 m.

**Classificação é por passagem.** A IA classifica UMA passagem, nunca o imóvel: toda execução em
`_classificacoes` tem `avistamento_id`, estado (`processando | concluida | falhou | abandonada`),
`modo` (`modelo | reuso`), versão do catálogo e do classificador, e é obtida por claim no banco
(`iniciar_classificacao`, lease de 2 min, idempotente por revisão + fingerprint do conteúdo). Duas
passagens com o mesmo texto têm execuções e etiquetas próprias; o reuso (`modo='reuso'`) copia o
resultado de uma execução anterior sem chamar o modelo e sem linha em `ia_uso`, mas cria a execução
e as etiquetas da passagem nova. A rota é `POST /api/prospeccao/classificar` (Node, `no-store`), com
teto diário por usuário contado em `ia_uso`; a câmera e o upload nunca importam `lib/servidor/ia`.

**Snapshot temporal.** Só a classificação da passagem corrente pode escrever o estado atual da
identidade (`tipo*` inferido); reclassificar uma passagem antiga preserva o resultado histórico e não
reescreve o presente. `snapshot_aplicado` na execução registra se ela influenciou o estado atual
quando concluiu; é fato histórico e continua `true` depois que outra passagem vira corrente. A UI
cruza esse boolean com `avistamento_corrente_id` para dizer "reflete a passagem corrente" ou
"histórico"; o boolean sozinho não determina temporalidade.

**Revisão da observação.** `observacao` é a única mutabilidade deliberada da passagem, e o cliente só
tem `update (observacao)`. Corrigir o texto, em um único `update` e na mesma transação, incrementa
`observacao_revisao` (o gatilho sobrescreve o valor que vier do chamador), devolve a passagem a
`classificacao_estado='pendente'`, marca as etiquetas `inferida` daquela passagem como
`desatualizada` (a linha fica), zera o tipo inferido cuja evidência sumiu (manual e confirmado ficam
intactos) e, se havia etiqueta `confirmada`, grava `revisao_conflito_em` para o humano revisar. A
confirmação humana nunca é revogada pelo sistema. Tudo isso é do banco: a proteção não é
responsabilidade do front-end, e um `update` direto na tabela produz o mesmo estado final.

**Etiquetas.** Persistem-se só as não deriváveis: as de IA e as humanas, com origem (`manual |
ia-texto | ia-visao`, esta última reservada), confiança, passagem, execução, revisão e datas. Estados
gravados: `inferida`, `confirmada`, `contestada`, `desatualizada` (o texto que a embasava mudou) e
`substituida` (outra execução a trocou); **histórica** é derivada na leitura (vigente numa passagem
anterior, ausente na corrente; `vigenciaDasEtiquetas`). Etiquetas determinísticas
(`derivarEtiquetasProspeccao`: possível duplicata, já na carteira, etc.) continuam derivadas na
leitura e nunca são materializadas. Nenhuma etiqueta é escrita direto pelo cliente: só por RPC
(`aplicar_etiqueta_humana`, `definir_estado_etiqueta`, `concluir_classificacao`).

**Catálogo fechado.** `calculo/catalogoEtiquetas.ts` (`VERSAO_CATALOGO_ETIQUETAS`) é a única fonte
de códigos; o JSON Schema enviado ao modelo é gerado dele com `enum` e `strict`. Saída fora do
catálogo, abaixo do piso de confiança (70) ou sem evidência no texto é descartada e contada na
execução (`fora_do_catalogo`, `abaixo_do_piso`, `sem_evidencia`). Etiqueta nova entra por commit.

**Tipo canônico, três portas.** `tipo` da identidade tem `tipo_origem` (`manual | ia-texto |
carteira`) e `tipo_estado` (`declarado | inferido | confirmado`), com CHECKs que amarram os
metadados a cada origem. As portas: (1) manual, no `insert` da identidade ou por
`definir_tipo_manual`; (2) inferido pela IA, só por `concluir_classificacao` da passagem corrente e
só quando não há tipo manual ou confirmado; (3) confirmação humana da sugestão por
`confirmar_tipo_identificado`, que mantém a origem `ia-texto` e marca `confirmado`. O `update` direto
de `tipo` não existe no grant do cliente; nenhum trigger adivinha quem escreveu; a IA nunca
sobrescreve tipo manual ou confirmado.

**Autorização é grant, não trigger.** RLS por `user_id` em todas as tabelas; `revoke all` seguido
de grants explícitos e por coluna: identidade com `insert` e `update` só nas colunas de endereço,
origem e `ultima_investigacao_em`; passagem com `insert` e `update (observacao)`; fotos,
classificações e etiquetas `select` apenas; bucket com `select` e `insert` condicionados à reserva;
**nenhum `delete` de cliente** em tabela ou bucket do módulo. Trigger é derivação, bloqueio e
invalidação; CHECK é invariante de linha. As RPCs de servidor têm `grant execute` só para
`service_role`; as de navegador, para `authenticated`.

**Identidade das RPCs.** Duas famílias, nunca misturadas. RPC de navegador (foto, etiqueta, tipo,
situação, vínculo de promoção, fusão, cancelar exclusão) usa `(select auth.uid())` e não recebe
usuário; posse cruzada devolve o mesmo erro de inexistente. RPC de servidor (classificação e
exclusão) recebe `p_user_id`, que a rota descobre por `auth.getUser()` sobre o Bearer e nunca lê do
corpo; as de exclusão ainda recusam quando há JWT e ele difere de `p_user_id`.

**Fotos.** A foto pertence à passagem; no MVP é uma por passagem, garantida por índice único.
Ciclo: `reservar_foto_avistamento` cria a linha `reservada` e gera `caminho` e `caminho_miniatura`
(`{user_id}/{identificado}/{avistamento}/{foto}.jpg` e `_thumb.jpg`); o cliente reduz a imagem no
aparelho (EXIF removido, até 5 MB), sobe original e miniatura só nesses caminhos (a policy de
`insert` do bucket exige reserva viva do próprio usuário, fora de exclusão e fora de lápide);
`finalizar_foto_avistamento` confere em `storage.objects` que os dois objetos existem e só então
marca `ativa`, sem nunca rebaixar. Exibição por URL assinada curta. Remoção de foto é ato
deliberado e passa pela rota de exclusão.

**Storage e exclusão.** O objeto sai antes da linha, e os dois lados são do mesmo ator: `POST
/api/prospeccao/excluir` (`{ fotoId }`, `{ imovelIdentificadoId }` ou `{ tudo: true }`), que prova a
posse sob RLS com o cliente do chamador e só então usa a service role para `storage.remove()` e as
RPCs `iniciar_exclusao_*`, `confirmar_objeto_removido` (recusa apagar a linha se o objeto ainda
existir), `concluir_exclusao_*` e `apagar_prospeccao_do_usuario`. `exclusao_solicitada_em` congela o
registro (retomável ou cancelável, nunca mutável). A resposta é `{ removidos, pendentes,
prefixoVazio, concluido }`: falha de Storage nunca vira "concluído", tudo é idempotente e retomável
pelo humano, e a reconciliação do prefixo `{user_id}/` (`listar_objetos_do_usuario`) é o backstop
para objeto sem linha. `delete from storage.objects` não apaga arquivo e não é caminho de exclusão.
"Apagar todos os meus dados" passa por essa rota antes das tabelas antigas e só declara sucesso com
o prefixo vazio.

**Dedupe e merge.** A duplicidade avisa e nunca bloqueia: chave textual (`endereco_chave`,
`cidade_chave`, unidade e bloco) mais geografia (haversine com as acurácias declaradas), graus
`exata | provavel | possivel`, incerteza explícita quando os círculos do GPS se sobrepõem, e nunca
percentual. A união é a RPC `fundir_imoveis_identificados`, transacional: a origem vira lápide
`fundido` apontando o sobrevivente, as passagens são reparenteadas (o trigger só aceita
reparenteamento quando a lápide já aponta o destino), IDs, timestamps, fotos, classificações e
etiquetas são preservados, os agregados dos dois lados são recalculados, e a RPC recusa lados
`promovido`, `promovendo` ou em exclusão. Merge não promove, não escreve em `imoveis` e não
re-infere tipo.

**Promoção é ato humano.** Só o botão "Transformar em oportunidade" promove. Nunca promovem: IA,
etiquetas, Investigador, proprietário encontrado, dedupe, merge, cron, trigger, webhook ou qualquer
automação (provado por teste estrutural em `prospeccao-promocao`). O contrato de três passos: (1)
`definir_situacao_identificado('promovendo')` ANTES de abrir o `ModalImovel`; (2) o mesmo
`salvarImovel` do Pipeline cria o `Imovel` com endereço, unidade, bloco, edifício, bairro, cidade,
UF, tipo (quando conhecido; sem tipo o modal exige a escolha e não cai em "Apartamento"), origem
mapeada para `ORIGENS_IMOVEL` e a observação da passagem corrente; nasce em `Novo contato`,
`statusHistory` vazio e `data_angariacao` de hoje (a data em que foi visto fica no Garimpo); (3)
`vincular_promocao_imovel_identificado`, o único caminho de `imovel_id`, `promovido_em` e
`situacao='promovido'`, idempotente com o mesmo `imovel_id` e recusado com outro. Fotos, passagens e
etiquetas continuam no Garimpo, ligadas pelo vínculo.

**Promoção parcial.** Se o `Imovel` foi salvo e o vínculo falhou, o registro fica `promovendo`
(CHECK: sem `imovel_id`), a tela troca o botão por "Concluir vínculo" e nunca oferece criar outra
oportunidade. Na mesma sessão, o retry usa exatamente o id que o cadastro devolveu; depois de
recarregar, a tela lista as oportunidades da conta sem vínculo e com a mesma chave de endereço, e o
humano escolhe (nunca "a mais provável"). "Desistir do vínculo" devolve a `identificado` e a
oportunidade criada permanece no Pipeline. Nenhuma segunda oportunidade nasce em silêncio.

**Investigador.** "Investigar na web" abre o Investigador existente com a quarta origem
(`imovelIdentificado=<uuid>`), e o servidor seleciona só o que identifica o lugar: logradouro,
número, unidade, bloco, edifício, bairro, cidade, UF e tipo. A observação livre e qualquer dado
pessoal ficam de fora por construção (o tipo do recorte não tem o campo). Investigar é
enriquecimento: não muda `situacao`, não cria `Imovel`, não escreve no Pipeline; concluir a busca
grava só `ultima_investigacao_em`.

**Dados pessoais.** `imoveis_identificados` não tem coluna de nome, telefone, e-mail, CPF ou
WhatsApp, e não deve ganhar. Dado pessoal estruturado entra no regime jurídico de `imoveis`, e a
entrada dele exige promover; descobrir informação não causa promoção. A observação é texto livre
(2.000 caracteres) e a UI orienta a não registrar nome ou telefone ali, mas o texto vai ao
fornecedor de IA na classificação. A base do Garimpo **não é anônima**: foto de fachada, endereço
exato, coordenada e data permitem identificação indireta do morador; bucket privado, URL assinada e
ausência de caminho de exportação são as mitigações, e qualquer uso além do interno passa pelas
validações de §16 da V7. O fechamento do módulo (C11) auditou a política de privacidade: nenhum
fornecedor novo passou a receber dados, mas o texto afirmava que o sistema não coletava
localização do aparelho e omitia ViaCEP e Nominatim, já usados pelo Pipeline. A versão
`2026-09-15` corrige isso: declara a leitura única do GPS por registro, mediante permissão, com
latitude, longitude e precisão guardadas na passagem; os dados do Garimpo (endereço, passagens,
observação enviada ao provedor de IA, foto sem metadados); e os dois serviços de endereço com o que
cada um recebe. A versão `2026-09-24` acrescenta o G1: no primeiro registro, marcar o ponto no mapa
consulta o Nominatim reverso só com a coordenada desse ponto (nunca a do GPS) e sugere apenas o
logradouro, a partir de `address.road`. A coordenada da resposta é descartada (o ponto salvo é o
escolhido, com `precisao_localizacao='mapa'`); número, bairro e CEP do OSM não entram (o número é o
do prédio mais perto do pino, e o CEP costuma ser genérico); a sugestão só ocupa o campo vazio ou
ainda igual à sugestão anterior do mapa, então o que foi digitado ou escolhido no ViaCEP fica.

### UX de campo (C10.1): decisões de produto

Em uso real na rua o próprio criador do sistema ficou confuso com a tela. O diagnóstico não foi
falta de função, mas informação e decisão demais ao mesmo tempo; as decisões abaixo são de produto,
não de CSS, e valem para o mobile.

- **Mobile é fluxo de campo.** No celular a prioridade é registrar, ver que salvou e poder encerrar.
  A tela não obriga quem está em frente ao imóvel a entender a administração dele.
- **Captura curta.** Ordem: foto; localização e endereço; observação (opcional); tipo (opcional, "se
  souber", sem valor inventado); data e hora já preenchidas; o resto recolhido. Nenhum campo
  opcional vira obrigatório sem decisão de produto.
- **Confirmação pós-salvamento.** Depois de salvar, a primeira coisa na tela é "Imóvel registrado"
  ou "Passagem registrada", com endereço, quando, foto e localização registradas ou não, e as ações
  que já existem (concluir, ver detalhes, investigar). É estado transitório de apresentação
  (`ultimoRegistro` no `useProspeccao`, como `falhaAnalise`); não existe estado de domínio para
  isso no banco.
- **Gerenciamento não é captura.** No mobile, histórico de passagens, localização e textos auxiliares
  ficam recolhidos e a um toque; nada é removido. O detalhe abre com resumo (endereço, tipo,
  última passagem, quantas passagens) e "Próximas ações" (oportunidade, investigar, informar o tipo
  quando falta). Desktop continua mais informativo.
- **Mapa recolhido.** Com localização suficientemente resolvida, a captura mostra só a linha de
  status ("GPS · precisão aproximada: 12 m") e o mapa abre por toque; abre sozinho apenas quando
  precisa de decisão humana (GPS impreciso, GPS longe do endereço). A regra de qual localização
  vence não muda.
- **Endereço continua existindo com GPS.** GPS não substitui o endereço; os dois coexistem, e o
  endereço segue sendo identidade, chave de dedupe, consulta do Investigador e preenchimento da
  promoção. Não introduzir fluxo excludente "GPS ou endereço" sem nova decisão.
- **Formulário de captura não é endereço pessoal.** Os campos de endereço carregam
  `autocomplete="off"` para o navegador não oferecer "salvar endereço"; o autocomplete do ViaCEP é
  do sistema e não passa por aí.

### IA e ambiente

A classificação do Garimpo lê a rota `classificacao` compartilhada com o classificador do webhook,
com configuração padrão (`CONFIGURACAO_IA_PADRAO`), configuração recomendada e versão publicada
pelo `/admin`; o Garimpo não tem nem deve ganhar configuração própria, e a hipótese antiga de trocar
o default global de `classificacao` por outro modelo foi descartada. IA real continua travada fora
dos ambientes autorizados (`docs/IA-AMBIENTES.md`): Preview e desenvolvimento não ganham segredo
real para testar o Garimpo (a análise cai em "indisponível" e o registro funciona inteiro), e
Production usa a configuração autorizada. Nenhuma tela do corretor mostra modelo, token ou custo;
`/admin` mostra o consumo do tipo `classificar-imovel-identificado` e os eventos declarados.

### Visão computacional

Análise de fachada por visão continua fora do MVP. O protótipo `mapillary-facade-test` é isolado
(`PROTOTIPOS_LOCAIS.md`) e não é funcionalidade; `origem='ia-visao'` existe no CHECK apenas como
reserva. Qualquer retomada depende do protocolo de medição da V7 (§9.1) e de autorização explícita,
e é a Fase 4 abaixo.

### Como a memória responde (critérios de aceite)

- **O que sabíamos em determinada data?** Passagens com `observado_em` até a data, mais as etiquetas
  com `created_at` até a data cujo `substituida_em`/`desatualizada_em` é posterior ou nulo.
- **Quando uma característica apareceu?** Menor `observado_em` entre as etiquetas daquele código.
- **Quantas vezes o imóvel foi observado?** `avistamentos_total`, conferível pela lista de passagens.
- **Qual era a foto anterior?** A foto da passagem anterior, ainda no bucket e na linha de tempo.
- **Quando foi investigado?** `ultima_investigacao_em` (por execução, só na Fase 3).
- **Qual classificação influenciou o estado atual?** A execução com `snapshot_aplicado` da passagem
  corrente; as demais são histórico.
- **Quando virou oportunidade?** `promovido_em` e `imovel_id`.

### Fases fora do MVP

Preservadas como futuras, sem código, placeholder ou migration: **Fase 2** (camada no `/mapa`
global e calor; classificação em lote por cron sobre passagens pendentes; varredura de exclusões e
reservas abandonadas; decisão persistida de "não é duplicata"; piso de confiança no `/admin`);
**Fase 3** (investigações persistidas como evento e atributos append-only com hipótese, evidência,
contradição e fonte; vigente derivado na leitura; continua sem promover); **Fase 4** (visão sobre a
fachada, após o protocolo e autorização); **Fase 5** (score de oportunidade derivado de histórico
real, com no mínimo 200 registros com desfecho; nenhuma fórmula de prioridade antes disso); **Fase
6** (inteligência de mercado agregada, respeitando as validações de privacidade).

### Riscos permanentes

- Foto, endereço exato e coordenada não são "anônimos"; a base não pode ser tratada como vendável.
- Storage exige exclusão coordenada pelo servidor; service role e SQL editor continuam podendo
  orfanar objeto, e a reconciliação de prefixo é o conserto.
- Promoção parcial: `promovendo` sem vínculo é estado esperado e recuperável, nunca motivo para
  criar outra oportunidade.
- Unidades de prédio: sem unidade, o dedupe de tipo vertical não passa de "possível"; unidade
  diferente é veto.
- Inferência de IA não é fato: `inferida` por padrão, vocabulário "aparenta", confirmação humana
  separada; a confiança é apoio no texto, não probabilidade calibrada.
- O Garimpo não pode virar segundo Pipeline: nada dele entra em KPI, foco ou contagem de pendências.
- A UX de campo não deve voltar a ser um relatório completo no mobile.

### Garimpo em Campo: a tela fala a língua da rua (C9.1)

O módulo guarda `avistamento`, `classificacao`, `snapshot_aplicado`, `inferida/confirmada/contestada/
desatualizada/substituida` no banco, nos tipos, nas RPCs e nos nomes de arquivo, e **nada disso
aparece para o corretor**. A camada de apresentação (`components/prospeccao/*`) traduz, em duas
camadas: a primeira diz o que o sistema percebeu, se ainda vale, o que mudou, se há algo a fazer e
quando foi; a segunda, atrás de "Ver detalhes" (`<details>` nativo, fechado por padrão), guarda a
auditoria: origem, análise nova × reaproveitada, apoio no texto, data, revisão, passagem de origem.

Vocabulário público, e o que ele NÃO muda: **passagem** (= avistamento; "visita" foi rejeitado por
colidir com visita de cliente; `aria-label` é interface, então também diz passagem); marcas de
etiqueta **sugestão / confirmado / incorreta / texto mudou / substituída / visto antes / manual**
(= inferida / confirmada / contestada / desatualizada / substituida / histórica / manual); **Analisado
pela IA** e **Já tínhamos analisado uma observação igual** (= `modo` modelo / reuso, sem falar em
token, custo ou chamada); **Estas informações refletem a passagem mais recente** / **Registro
anterior; as informações atuais vêm da passagem mais recente** (= `snapshot_aplicado` cruzado com
"é a passagem corrente"; a coluna não muda e nunca é dita); **apoio no texto: forte (92 de 100)** (=
`confianca`, faixas de apresentação ≥ 90 / 70–89 / < 70, sem porcentagem, sempre com a nota de que
não é probabilidade de acerto; o piso 70 das etiquetas segue no cálculo). Confirmar uma sugestão de
tipo continua sendo confirmar a sugestão: a origem `ia-texto` não vira manual.

O painel segue a ordem da leitura em campo: cabeçalho, **Precisa de atenção** (só quando há:
conflito de revisão, falha da análise com motivo, texto corrigido aguardando análise, sugestões não
confirmadas; nível declarado em atributo e em texto, nunca só na cor), **Próximas ações** (desde o
C10.1: oportunidade, investigar, informar o tipo quando falta), **O que sabemos agora**, **Memória
do imóvel** (desde o C13C; ver abaixo), ações recolhidas (corrigir o texto, corrigir o endereço,
informar o tipo), **Visto anteriormente**, **Histórico de passagens** e localização (recolhidos no
celular), duplicatas, **Detalhes da análise**, e só no fim descartar/excluir. O
motivo de uma falha de análise é estado transitório de tela (`falhaAnalise` no `useProspeccao`):
só o código fechado da rota, preso ao avistamento em que falhou, apagado na próxima tentativa, no
sucesso, ao trocar de imóvel e ao limpar a seleção; a tradução para frase humana é um mapa fechado
(`textosAnalise.ts`), e mensagem bruta de fornecedor nunca chega à tela. Limitação conhecida: os
chips e o indicador "N sugestões a confirmar" do card só existem para o imóvel selecionado, porque
só ele tem as etiquetas carregadas; o card não promete o que não tem.

### Memória de identidade do imóvel (C13)

A memória é o que o Garimpo sabe de um imóvel identificado a partir de fora do campo, com
procedência. Núcleo (C13A, migration `20260915190000_prospeccao_memoria_identidade.sql`): duas
tabelas aditivas ligadas a `imoveis_identificados.id` — `imoveis_identificados_investigacoes` (uma
execução concluída do Investigador = um evento, nunca sobrescrito) e `imoveis_identificados_atributos`
(uma afirmação estruturada por linha, **append-only**, com `fonte_url`, `fonte_dominio`,
`observado_em`; a única mutação é a confirmação humana). Catálogo fechado de seis atributos, no
CHECK e no código: `area_m2`, `quartos`, `vagas`, `valor_anunciado`, `condominio`,
`referencia_anuncio`. **Vigente é derivado na leitura** (`derivarMemoriaAtual`): confirmada vence
qualquer hipótese, mesmo mais nova (entre confirmadas, a de confirmação mais recente); sem confirmada,
vale a hipótese da investigação mais recente. Dentro da mesma investigação os instantes empatam, e aí
vence a primeira afirmação inserida (B3-M2): a RPC grava em sequência, na ordem do B2, melhor
correspondência primeiro. Esse desempate não é score do B3.1 nem confiança factual. Valores distintos
no histórico viram "divergente" e ficam todos visíveis — nunca média, nunca escolha automática.
Ausência é neutra: sem linha, sem afirmação, sem placeholder. Duas RPCs: `registrar_investigacao_identificado`
(só `service_role`; idempotente por execução, o id da execução nasce no servidor; grava evento,
afirmações e `ultima_investigacao_em` na mesma transação) e `confirmar_atributo_identificado`
(`authenticated`, só o dono; muda `estado`, `confirmado_por`, `confirmado_em` e nada mais).
Merge reparenteia a memória do absorvido; exclusão é cascata por FK; RLS de leitura própria e
nenhuma escrita direta pelo navegador.

O que NÃO entra na memória (C13B): a consulta digitada pela pessoa (texto livre; não há coluna nem
parâmetro), título, descrição, evidências e endereço dos resultados (texto livre da web), qualquer
campo curto com cara de dado pessoal (telefone, e-mail, CPF/CNPJ; recusado e contado), e
`valor_anunciado` enquanto o Investigador não distinguir venda de locação (reservado no catálogo:
R$ 450.000 e R$ 2.500 do mesmo imóvel não são contradição, e gravá-los fabricaria uma). A faixa
de correspondência do anúncio (`muito-forte/forte/possivel/indicio`) mede anúncio ↔ imóvel, não
veracidade do atributo: toda afirmação do Investigador sai com `confianca = null`, e a tela não
mostra percentual, faixa nem score. A faixa só decide quem pode afirmar (B3-M1): somente resultados
`muito-forte` e `forte` geram novas hipóteses; `possivel` e `indicio` continuam visíveis na
investigação e contados em `resultados_total`, mas não alimentam a memória persistente (ficar de
fora por faixa não é recusa). A memória é gravada uma única vez, depois de a pesquisa concluir
e antes do evento final; falha de memória é explícita na tela e nunca apaga a pesquisa.

Na tela (C13C), a memória vive na seção **Memória do imóvel** do detalhe existente — sem página,
rota, item de menu ou modal próprios — logo depois de "O que sabemos agora", recolhida no celular
com o resumo no título ("3 informações · 1 confirmada"). É camada de leitura + confirmação humana:
o componente não decide vigência nem conflito (isso é do núcleo puro, e o read model
`leituraMemoria.ts` só formata), carrega investigações e atributos sob RLS pelo store somente
quando o detalhe abre (`carregarMemoria`; falha é local, com "Tentar de novo", e o resto do painel
segue de pé), e **Confirmar informação** chama a RPC de confirmação pelo store (`confirmarAtributo`)
depois de `window.confirm` — origem, fonte, valor e data de observação não mudam; a tela relê em vez
de supor. Rótulos amigáveis e formatação determinística (`82 m²`, `3`, texto); **Hipótese** e
**Confirmado** em texto e em atributo, nunca só em cor; fonte como domínio, link em nova aba só para
http(s), "Fonte registrada" quando não há domínio. **Histórico** próprio da memória (primeiro/último
avistamento derivados de colunas existentes, tipo, investigações com contagem e fontes, confirmações,
divergências, "Transformado em oportunidade" a partir de `promovido_em`) sem repetir fotos nem cada
passagem. Zero IA ao abrir, confirmar ou ler; zero escrita por visualizar; nada promove nem muda
situação.

**Rejeição humana (B3-M3, migration `20260924210000_prospeccao_memoria_rejeicao.sql`).** Além de
confirmar, a pessoa pode **Marcar como incorreta** uma hipótese (RPC `rejeitar_atributo_identificado`,
só `authenticated`, só o dono, idempotente, recusa com exclusão pendente). Estados: `hipotese`,
`confirmada`, `rejeitada`; confirmada e rejeitada são decisões finais — nenhuma volta a hipótese nem
vira a outra (as duas RPCs devolvem `decisao_existente`). A linha rejeitada fica no banco com valor,
fonte, investigação e `observado_em` intactos (`rejeitado_por`/`rejeitado_em`; FK sem cascata própria:
a linha já some com a conta pelo `user_id`, e excluir um autor que não seja o dono é recusado). Ela
nunca é vigente nem divergência ativa (`divergente` olha só confirmadas e hipóteses;
`valoresDistintos` segue histórico); atributo só com rejeitadas sai de "O que sabemos" para
`atributosSemVigente`, e a tela mostra as incorretas recolhidas, com "Incorreta" em texto. A lista de
estados utilizáveis é fechada (`ESTADOS_CANDIDATOS_VIGENCIA`): estado desconhecido é descartado na
leitura, e nenhum consumidor futuro da memória pode usar uma rejeitada.

**Contexto confirmado no Investigador (B3.2a).** Somente no Garimpo e após a persistência
normal da investigação, a rota lê sob a sessão autenticada as afirmações confirmadas do mesmo
usuário e imóvel identificado. Uma projeção pura agrupa todas as confirmações por atributo:
valores canônicos equivalentes dão um contexto, mas confirmações incompatíveis retiram o atributo
da comparação, sem escolher a vigente. A comparação exata com campos já extraídos da web é metadado
separado da resposta para a UI; campo ausente é neutro e valor anunciado segue sem equivalente.
Hipóteses, rejeitadas e estados desconhecidos não entram. O contexto não altera consulta, buscas,
B2, faixa, score B3.1, parada, ordem ou escrita da memória. O log B3.2a guarda só contagens e
estado da leitura, sem valores ou fontes.

**Estado.** O C13 está publicado em Production desde 2026-09-15 (migration aplicada antes do merge
em `main`) e foi comprovado de ponta a ponta na conta de teste: C13C em 2026-09-15 (leitura e
confirmação humana) e C13B em 2026-09-16 (uma investigação real persistindo investigação e
atributos, sem `valor_anunciado`, com `confianca` nula e sem consulta livre), com limpeza sem
órfãos. O registro factual e o roteiro estão na seção S de
[docs/GARIMPO_EM_CAMPO_SMOKE.md](docs/GARIMPO_EM_CAMPO_SMOKE.md). Com ele fecha a série C1 → C13
do Garimpo em Campo; o que vier depois é fase nova, não checkpoint desta.

## O super admin: operar o sistema ≠ usar o sistema

Tudo acima é o painel do **corretor**, e cada linha do banco pertence a um `user_id`. O que faltava
era a outra cadeira — a de quem **opera** o sistema para vários corretores. Ela nasceu de um
levantamento de "o que falta para começar a oferecer", em 2026-08-01, e ataca as duas coisas que
travavam a resposta: **conta nova não se destrava sozinha** e **quando quebra, ninguém fica sabendo**.

Antes disto, liberar a IA de alguém era inserir linha em `ia_permissoes` pelo Table Editor, e
cadastrar o número era inserir em `whatsapp_instancias` do mesmo jeito. Com um usuário isso
funciona. Com dez, o corretor novo entra, aperta "Enviar agora" e lê *"fale com o responsável pelo
sistema"* — uma frase que só faz sentido se o responsável tiver por onde responder. E o que quebra
(instância caída, token do Google expirado, transcrição falhando) ia para o `console.error` da
Vercel: um fluxo único, sem dono, que ninguém lê.

Três tabelas novas em [supabase-schema.sql](supabase-schema.sql), a view `/admin`, o núcleo puro em
`lib/calculo/admin.ts` + `lib/calculo/custoIa.ts`, e `lib/servidor/registro.ts` escrevendo de dentro
das rotas que já existiam.

- **`admins`** — quem tem o cargo. RLS ligada e **nenhuma política, nem de select** — e essa é a
  diferença para `ia_permissoes`, que deixa o dono ler o próprio flag. Lá é inofensivo (saber que
  você tem IA não dá IA a ninguém). Aqui, uma política de select devolveria ao browser a LISTA de
  quem manda no sistema, que é reconhecimento gratuito para quem quiser atacar a conta certa; e uma
  de escrita, ainda que "só na própria linha", seria autopromoção a administrador com a anon key.
  A UI pergunta ao servidor (`GET /api/admin/eu`). **O primeiro admin entra à mão** pelo Table
  Editor — não há admin para promovê-lo (ver [DEPLOY.md](DEPLOY.md)); do segundo em diante quem
  promove é a tela (`POST /api/admin/cargo`).
- **`ia_uso`** — o gasto, chamada a chamada. Grava o FATO (modelo + tokens, como a API devolveu) e
  **nunca o preço**: preço muda por decisão da OpenAI, e gravá-lo congelaria as linhas antigas em
  valores de meses atrás. A conta é feita na LEITURA, em `custoIa.ts` — mesma disciplina de
  `resultadoObservado.ts`, e é o que faz corrigir um preço errado ser a edição de uma constante,
  sem migração. `on delete set null`: conta encerrada não apaga a contabilidade do mês em que ela
  existiu.
- **`log_eventos`** — o que quebrou e na conta de quem. **Não** é trilha de auditoria: só o que
  alguém precisaria AGIR para consertar, mais os envios (o volume que explica a fatura). Registrar
  tudo encheria a tabela de ruído, e log que ninguém consegue ler é o mesmo que não ter log — o
  erro exato que matou a faixa de "imóvel parado" no termômetro.
  **Falha do provedor de IA (`ia-chamada-falhou`).** Quando o executor comum
  (`lib/servidor/ia/executor-openai.ts`) inicia a chamada e ela falha, ele grava um único evento
  `ia-chamada-falhou` (categoria `ia`, nível `aviso`) e relança a mesma exceção, sem mudar nada no
  fluxo que chamou. O `detalhe` é um JSON de lista fechada: `tipo`, `execucao_id`, `rota`,
  `esforco`, `config_origem`, `config_versao`, `modelo` (o pedido), `categoria`, `status_http`,
  `requisicao_provedor_id` e `duracao_ms`. Nunca leva mensagem, stack, corpo ou cabeçalho do erro.
  As categorias são `cancelada`, `timeout`, `conexao`, `limite-de-taxa`, `autenticacao`,
  `requisicao-recusada`, `erro-do-provedor` e `desconhecida`. O nível é `aviso` porque o fluxo já
  registra a sua própria falha (`ia-falhou`, `ia-atendimento-bloqueado`, `ia-classificacao-falhou`),
  e o painel do admin conta os eventos de nível `erro`: a mesma falha não pode contar duas vezes. A
  trava de ambiente (`ChamadaOpenAIRealNaoAutorizadaError`) não gera o evento, porque ali a
  aplicação decidiu não chamar. Falha nunca vira linha em `ia_uso`: uma linha ali significa só "o
  provedor respondeu com usage", e o `execucao_id` liga a falha às chamadas bem-sucedidas da mesma
  execução.
  **Resposta rejeitada pela aplicação (`ia-resposta-rejeitada`).** É o terceiro fato, separado dos
  outros dois: a linha em `ia_uso` diz que o provedor respondeu, `ia-chamada-falhou` diz que ele
  falhou, e `ia-resposta-rejeitada` diz que ele respondeu mas a aplicação não usou a resposta. Sai
  um evento (categoria `ia`, nível `aviso`, pelo mesmo motivo do anterior) por chamada rejeitada,
  emitido por quem leu a resposta (`lib/servidor/ia/rejeicao.ts`), no ponto em que ela é recusada e
  sem mudar retorno, status, exceção ou log do fluxo. Cobre a classificação da resposta do
  proprietário, as operações de `/api/ia` e a análise aprofundada; o atendimento já registra as
  próprias rejeições e só ganha o `execucao_id` nos detalhes dos eventos `ia-atendimento-*`. O
  `detalhe` é um JSON de lista fechada: `tipo`, `execucao_id`, `requisicao_provedor_id`,
  `tentativa`, `categoria`, `motivo` e `codigos`. As categorias e os motivos são fechados:
  `resposta-invalida` (`sem-choices`, `recusa`, `truncada`, `vazia`, `json-invalido`),
  `fora-do-contrato` (`fora-do-vocabulario`, `campo-obrigatorio-ausente`, `lista-vazia`,
  `estrutura-invalida`) e `reprovada-pela-validacao` (`validacao-reprovada`, com `codigos` vindos só
  do vocabulário da validação da análise aprofundada). Nunca leva a resposta, o prompt, a mensagem
  ou qualquer texto do erro. Rota, modelo e configuração não se repetem no evento: estão na linha de
  `ia_uso` com o mesmo `execucao_id`. Como o evento é por chamada, uma execução pode ter sucesso e
  ainda assim um evento: na análise aprofundada, uma 1ª tentativa rejeitada seguida de uma 2ª aceita
  deixa um evento com `tentativa` 1. Uma falha posterior à aceitação (por exemplo, gravar a
  sugestão no banco) não é rejeição da resposta.
  **Chat do Assistente na Responses API (`assistente-chat`).** O chat do Assistente não passa pelo
  executor, e os metadados das suas linhas de uso são lidos da resposta da Responses API
  (`lib/servidor/ia/metadados-responses.ts`). Um turno é uma execução: todas as rodadas dele (a
  chamada inicial e as rodadas de ferramenta, até cinco) gravam cada uma a sua linha em `ia_uso`,
  com o mesmo `execucao_id`, e o mesmo id vai como chave extra no `detalhe` do
  `ia-assistente-respondido` do turno (null no caminho que responde pelo catálogo de capacidades,
  sem chamar o modelo). O id nunca vai no corpo enviado ao provedor. A rota é `assistente`, e o
  esforço, a origem e a versão vêm da configuração carregada; `modelo_servido` e
  `requisicao_provedor_id` seguem o saneamento das outras linhas; `duracao_ms` mede só a chamada; e
  `tokens_raciocinio` vem de `usage.output_tokens_details.reasoning_tokens`. A Responses API não tem
  `finish_reason`, e `motivo_fim` usa o vocabulário da coluna, nesta ordem: saída com chamada de
  ferramenta é `tool_calls`; `completed` é `stop`; `incomplete` por `max_output_tokens` é `length`;
  por `content_filter` é `content_filter`; qualquer outro caso é null. `recusa` é true quando algum
  item da saída é uma recusa, false quando há saída sem recusa e null sem saída observável; o texto
  da recusa nunca é gravado. Esse fluxo não gera `ia-resposta-rejeitada`: texto vazio segue com o
  texto de fallback de sempre, e truncamento e recusa aparecem em `motivo_fim` e `recusa`. Quando
  `responses.create` lança, sai um `ia-chamada-falhou` com o contrato do executor comum (as mesmas
  11 chaves, nível `aviso`, `tipo` `assistente-chat`, rota `assistente`, o modelo pedido e a
  configuração do turno) e o `execucao_id` do turno: uma falha na terceira rodada deixa duas linhas
  em `ia_uso` e um evento, todos com o mesmo id. A chamada que falhou não grava uso, a mesma exceção
  sobe e a rota devolve o mesmo 502. O nível continua `aviso`; como o turno não grava evento de erro
  próprio, essa falha segue fora da contagem de erros do admin, como já estava. Só a chamada ao
  provedor gera o evento: a trava de ambiente, a configuração, o contexto, a montagem do corpo, as
  ferramentas e a leitura da resposta ficam fora dele. Os dois logs de falha da rota
  `/api/assistente` (o do chat e o da análise aprofundada) não levam nada do erro: o catch recebe
  falhas do provedor, das ferramentas, do Supabase e da aplicação, e o log diz só qual operação
  falhou (`{ operacao, codigo: "falha_ia" }`). Quem afirma que a falha foi do provedor é o evento,
  não o log.
  **Embeddings de imóveis (`embedding-comparavel-mercado`, `embedding-consulta-avaliacao`).** Uma
  chamada de `gerarEmbeddingsDeImoveis` (`lib/servidor/embeddingsImoveis.ts`) é uma execução: cada
  lote de até 100 textos grava a sua linha em `ia_uso`, como antes, e todos os lotes da chamada
  levam o mesmo `execucao_id`, que nunca vai no corpo enviado. A Embeddings API só informa o modelo
  servido e o request id, que entram saneados como nas outras linhas (`modelo_servido` vem só do
  `model` da resposta, sem cair no modelo pedido); `duracao_ms` mede só o `embeddings.create`; rota,
  esforço, configuração, motivo de fim, recusa e raciocínio ficam null, porque não existem nesse
  fluxo e o banco só aceita as rotas de `ia_configuracoes`. Quando o `embeddings.create` lança, sai
  um `ia-chamada-falhou` com o contrato do executor comum (as mesmas 11 chaves, nível `aviso`, o
  `tipo` da chamada, o modelo pedido, rota e esforço null) e o mesmo `execucao_id`; o lote que
  falhou não grava uso, os anteriores ficam e a mesma exceção sobe. Os retries internos do SDK não
  geram eventos à parte. Só o create gera o evento: a trava, a montagem do corpo, o lote incompleto
  (que segue como erro da aplicação), a leitura da resposta e o registro de uso ficam fora dele.
  **Transcrição de áudio (`transcricao`).** Um áudio é uma execução: as até três tentativas de
  `transcreverAudio` (`app/api/whatsapp/_transcricao.ts`) compartilham o `execucao_id`, que nasce
  depois da trava e do download da Evolution. A tentativa que volta com `usage` grava a sua linha em
  `ia_uso` como antes, agora com `duracao_ms` (do `fetch` até ler o corpo) e o `x-request-id`
  saneado; `modelo_servido` fica null, porque a transcrição não informa o modelo, e rota, esforço,
  configuração, motivo de fim, recusa e raciocínio também. Cada tentativa que falha (o `fetch`
  lançou ou o status não é ok) gera um `ia-chamada-falhou` com o contrato do executor comum e o
  mesmo `execucao_id`: um 403 seguido de sucesso deixa um evento e uma linha de uso; três falhas
  deixam três eventos e nenhuma linha. Como o F2 chama a OpenAI por `fetch` direto, a classificação
  é feita a partir do próprio fetch e entregue pronta ao registrador: status não-ok segue o
  mapeamento HTTP do M1c-B, `TimeoutError` é `timeout`, `TypeError` de rede é `conexao` e o resto é
  `desconhecida`; o registrador recebe só categoria, status e request id, nunca o erro ou a
  resposta. A taxonomia funcional do F2 não muda (para ele um 403 é `limite-de-taxa` e repete; na
  telemetria é `autenticacao`), nem o retorno, o retry, as esperas, o timeout ou o "nunca lança". O
  download, a trava, o texto vazio, o JSON ilegível e o registro de uso não geram o evento. Dívida
  conhecida: uma falha ao ler o corpo depois dos cabeçalhos continua engolida pelo `.catch` e sai
  como `vazio`, sem evento.

### Cargo ≠ carteira (`admins.opera_carteira`)

O cargo e a carteira eram tratados como a mesma coisa, e o custo apareceu em 2026-08-06, quando a
conta de operação foi olhada por dentro: **1 imóvel, 0 tentativas, 0 abordagens, 0 protocolos e
nenhuma instância de WhatsApp**, com as dez telas do corretor no menu. Elas não abriam só vazias —
elas **mentiam**: uma caixa de respostas em branco diz "nada chegou" quando o que há é uma conta
que, por construção, nunca vai receber mensagem nenhuma. É a mesma morte da faixa de "imóvel
parado" no termômetro, aplicada ao app inteiro.

**A regra oposta ("admin não vê o painel do corretor") também está errada**, e é o erro fácil de
cometer: na mesma medição, o outro admin era o corretor real, com 201 imóveis — cortar por cargo
tiraria o Pipeline de quem trabalha a própria carteira. São dois eixos independentes, e por isso
duas colunas de significado e não uma.

- **Default `true`.** Quem já era admin quando a coluna nasceu estava usando o painel inteiro, e um
  default `false` o trancaria fora do próprio trabalho no primeiro deploy. A exceção se declara.
- **Quem não é admin opera carteira por definição** — o painel do corretor é o app inteiro para
  ele, e só a linha de `admins` pode dizer o contrário. Por isso mexer nisto para um não-admin é
  pedido inválido, e não um no-op silencioso que criaria a linha de admin como efeito colateral.
- **Os dois flags entram no store JUNTOS** (`setCargo`). Separados, um render pegaria `ehAdmin` já
  verdadeiro com `operaCarteira` ainda no padrão, e o menu do operador nasceria com as dez telas do
  corretor antes de se corrigir sozinho.
- **O corte tem três camadas, e nenhuma é controle de acesso**: a `BarraLateral` esconde os itens, o
  layout do painel redireciona a URL digitada para `/admin`, e a Topbar tira o sino (que contaria
  resposta de proprietário e evento do Sistema Principal — as duas coisas chegam a uma CARTEIRA).
  A única tela comum é `/cerebro-ia`, porque explica o produto sem consultar a carteira. Não há o
  que proteger: as views do corretor são a carteira DELE, vazia.

Quatro regras ao mexer nisto:

- **`prompt_tokens` da OpenAI JÁ INCLUI os tokens cacheados.** O cache de entrada custa dez vezes
  menos ($0,075 contra $0,75 no `gpt-5.4-mini`), então `ia_uso` guarda as duas colunas — o total e
  a parte cacheada — e `custoDaChamada` **subtrai** uma da outra. Quem somar as duas parcelas
  fatura o mesmo token duas vezes, e o resultado continua parecendo plausível. Medido em
  01/08/2026 com duas extrações idênticas: a segunda chamada veio com **1.280 dos 1.814 tokens de
  entrada servidos do cache**, e ignorar isso inflaria aquela chamada em 55%. Guardar o total (e
  não um valor já líquido) é o que preserva o que a API disse e deixa a correção de preço ser a
  edição de uma constante.
- **GPT-5.6 separa também a gravação do cache.** `tokens_entrada_cache_gravacao` guarda essa parte
  observada da resposta e `custoDaChamada` a subtrai da entrada cheia antes de cobrar a faixa de
  1,25x. Sem a terceira parcela, habilitar um GPT-5.6 pelo ADM subestimaria justamente as chamadas
  que aquecem o cache. Leitura e gravação de cache nunca são somadas por cima do total: ambas já
  pertencem aos tokens de entrada reportados.
- **`custoDaChamada` devolve `null` para modelo sem preço, nunca zero.** Zero somaria em silêncio e
  a tela exibiria um custo menor que o real com cara de exato. É a mesma lição da busca de endereço
  por IA: número com procedência aparente, e errado, é pior que a ausência do número — e aqui ele
  apareceria numa tela de dinheiro, que é onde menos se confere. Pelo mesmo motivo cada preço tem
  `conferidoEm`, e a tela avisa enquanto for `null`: sem isso a tabela envelhece sem ninguém notar,
  porque os números continuam plausíveis e a diferença só aparece na fatura.
- **A lista abre por quem PRECISA de você**, nunca por volume (`ordenarCorretores`). Ordenar por
  qualquer outra coisa deixa a maioria — que está bem — enterrar as duas linhas que pedem ação. É a
  armadilha da `rodadaDia` e do termômetro, de novo.
- **Nunca gravar no log o conteúdo da conversa nem o telefone do proprietário.** O log é lido por
  quem opera o sistema, que **não é o dono daquela carteira**. Motivo classificado
  (`sem-whatsapp`, `instancia-desconectada`) basta para agir e não expõe dado pessoal de terceiro
  que nunca aceitou nada. Pelo mesmo motivo o **token da instância nunca volta** ao browser — nem
  mascarado —, e salvar com o campo em branco MANTÉM o que já está gravado (limpar o token ao
  corrigir só o nome da instância deixaria a conta sem poder enviar, em silêncio).
- **O registro nunca lança e nunca atrasa.** `lib/servidor/registro.ts` escreve por `after()`,
  depois da resposta ir embora, e engole a própria falha. O chamador está sempre no meio de algo
  mais importante — mandar a mensagem, gravar a nota do proprietário —, e o mesmo contrato da
  transcrição vale aqui: log é o que se perde primeiro.

`lib/servidor/registro.ts` mora junto de `servidor/ia.ts` e **não** em `lib/calculo/`: lê a service
role e importa `next/server`, então é só-de-servidor por contrato. Nunca importe dele em componente
ou store.

## Termos, privacidade e o aceite

O sistema guarda dado pessoal de **terceiros que nunca aceitaram nada**: nome, telefone e endereço
do proprietário, mais o conteúdo das conversas de WhatsApp — inclusive áudios que saem da nossa
infra e vão para a OpenAI ser transcritos. Enquanto era uma pessoa usando o próprio sistema, isso
era um detalhe. Vendendo para outra imobiliária, deixa de ser.

Vivem em `web/lib/legal/`: `identidade.ts` (quem responde, e a `VERSAO_TERMOS`), `conteudo.ts` (o
texto dos dois documentos, estruturado) e `aceite.ts` (leitura e gravação). As páginas
`/termos` e `/privacidade` ficam **fora do grupo `(painel)`** — precisam ser lidas antes de existir
conta, e um proprietário que queira saber quem trata seus dados não tem (nem deve ter) login aqui.

> **Os textos precisam de revisão jurídica antes de contrato com cliente pagante.** Eles descrevem
> com precisão o que o sistema faz — a parte que um advogado não escreveria sozinho —, mas descrever
> o produto não é responder pela adequação à LGPD.

**A camada inteira está em STAND BY, e liga sozinha** (`legalPublicavel`). Enquanto faltar CNPJ,
endereço ou contato do encarregado, o portão não bloqueia, a caixa não aparece no cadastro e os
links somem do rodapé — as páginas seguem legíveis por URL direta, com o aviso de "não publicável".
O gatilho é derivado da própria identidade de propósito, e não um `LEGAL_ATIVO = false` que alguém
precisa lembrar de virar: a precondição e o interruptor são a mesma coisa. Exigir aceite de um texto
que não identifica quem responde é colher um "eu aceito" que não vale — e ainda trancaria o corretor
no meio do expediente por causa disso.

**A decisão que dá forma a tudo: são DOIS papéis, não um.** Os dados da conta do corretor (nome,
e-mail, senha, acessos, consumo de IA) têm a plataforma como **controladora**. Os dados do
proprietário têm o **corretor** como controlador e a plataforma como **operadora** — porque foi ele
quem obteve o contato e decidiu abordar aquela pessoa. Escrever os dois como se fossem um só é o
erro que faria a responsabilidade padrão sobrar para quem hospeda; por isso os termos atribuem
explicitamente ao corretor a base legal do dado que ele cadastra.

Quatro regras ao mexer:

- **Ligou integração nova que recebe dados? Declare na política.** Há teste falhando até que
  Supabase, Vercel, Evolution, OpenAI e Google apareçam nomeados — política que esquece um
  fornecedor não é texto incompleto, é informação errada ao titular.
- **Mudou o que se faz com os dados? Suba a `VERSAO_TERMOS`.** É ela que faz o aceite significar
  algo: sem versão, "o usuário aceitou" é uma afirmação sobre um texto que pode ter mudado três
  vezes. Subir a versão faz todo mundo reencontrar o `PortaoTermos` no próximo acesso.
- **O aceite não se edita nem se apaga.** `aceites_termos` tem select e insert, e **nem update nem
  delete**; uma linha POR VERSÃO, porque sobrescrever apagaria a prova de que a pessoa aceitou a
  anterior enquanto ela valia. Sem IP nem user agent de propósito — seriam mais dado pessoal para
  proteger num sistema cujo problema já é ter dado pessoal demais.
- **Falha ao CONSULTAR o aceite libera o app** (`aceitouVersaoAtual` devolve `true` em erro). É o
  oposto de `podeUsarIa`, que nega na dúvida, e a diferença é o que está em jogo: lá o erro
  permissivo gasta token de quem não devia; aqui o erro restritivo trancaria do lado de fora, no
  meio do expediente, um corretor que já aceitou — por causa de uma falha de rede nossa.

O aceite do **cadastro** viaja em `user_metadata.termos_versao`, e não numa inserção direta, por uma
limitação real: com confirmação por e-mail ligada, `signUp` não devolve sessão, e sem sessão o RLS
barra o insert. A linha durável nasce no primeiro acesso autenticado, em silêncio — quem marcou a
caixa há trinta segundos não pode ser recebido com um pedido para aceitar de novo.

## Convenções e regras (o que sempre / nunca fazer)

- **Tudo em pt-BR** — strings de UI, comentários, toasts, labels, mensagens de validação.
- **Invariante do `statusHistory`** — mudanças do cliente passam por `aplicarMudancaDeStatus()`;
  integrações usam o helper equivalente e nunca tentam contornar o trigger protetor do banco.
- **Datas só via `lib/datas.ts`** — proibido `new Date(` fora dele (regra de ESLint ativa).
- **Sem `dangerouslySetInnerHTML`** (regra do checklist; o escape do JSX é a defesa de XSS).
  Para HTML fora do React — ex.: popup do Leaflet — montar com nós do DOM e `textContent`.
- **Escritas primeiro no Supabase, depois no estado local.** O app chama o Supabase e só atualiza
  o store se a escrita deu certo; em falha, mostra `toast` de erro e o estado não muda. (Isto **não**
  é o otimismo com rollback que versões antigas da doc descreviam — ver achado A1 na §15 do
  MIGRATION_NEXT.) Estado central passa por `web/lib/mutacoes.ts`; features isoladas mantêm uma
  fronteira de escrita própria e explícita.
- **Novo dado user-scoped = RLS + tipo + adaptação banco/domínio** (ver "Modelo de RLS").
- **Cor sempre por token, nunca literal** — são DOIS temas dividindo o mesmo CSS (ver `lib/tema.ts`).
  Literal só quando a cor é a mesma nos dois: o que fica por cima do mapa (as telhas do OSM são
  claras sempre), o véu escuro atrás dos modais e o bloco `@media print`. Três consequências
  práticas ao mexer no `app/style.css`:
  - **Token novo entra em TRÊS lugares**: o valor escuro no `:root`, o valor claro no
    `--claro-*` e o mapeamento nos **blocos gêmeos** (o de `[data-tema="claro"]` e o do
    `@media (prefers-color-scheme: light)`). Esquecer um dos gêmeos deixa metade dos usuários com
    a cor do outro tema, e é invisível para quem testa só um caminho.
  - **Cor derivada de outra sai por `color-mix`/`currentColor`**, não por hex com alfa: as pílulas
    de status declaram só a cor do texto e o fundo cai dela (ver `.badge`), então não existe pílula
    com fundo de um status e texto de outro.
  - **O que não contrasta com fundo branco tem versão própria no claro.** O dourado da marca é o
    caso: como FUNDO de botão com texto branco ele precisou escurecer (o tom do tema escuro dá
    3,8:1, abaixo do legível). Ao criar acento novo, confira o contraste nos dois temas.
- **Núcleo sem dependências** — módulos de cálculo e contratos puros não importam
  React/Next/Supabase/store. `lib/servidor`, persistência, mutações e stores são fronteiras explícitas,
  não exceções escondidas. É o que mantém as views concordando e permite testar o domínio puro.
- **Chart.js / Leaflet** — instanciar em `useEffect` com cleanup; testar navegação repetida (sem
  `canvas` órfão nem `.leaflet-container` sobrando).
- **Novo modal** — encapsular o próprio estado e registrar no `ModalOverlay`/`uiModal.ts`; garantir
  que reabrir não herde estado do uso anterior.
- **Bibliotecas novas via npm** em `web/`, fixando a mesma major das existentes quando fizer sentido
  (Chart.js 4, Leaflet 1.9, Supabase JS 2, Zustand 5).
- **Sem segredo no cliente além da anon key.** Segredo mora no servidor (é o caso de credenciais da
  Evolution/Google, `OPENAI_API_KEY`, `JEV_API_KEY`, `FIRECRAWL_API_KEY`, `CRON_SECRET` e
  `SUPABASE_SERVICE_ROLE_KEY`); código que chega ao browser, nunca. Na prática: variável com
  `NEXT_PUBLIC_` é pública — se é segredo, não leva o prefixo.
- **IA tipada JEV (`lib/servidor/jev.ts`, `jevGarimpo.ts`, `jevAtendimentoShadow.ts`).** Motor de
  perguntas fechadas (`Choice`, `jev-1.14.0`, sem geração de texto livre) usado exclusivamente no
  servidor sob a mesma política fail-closed de `docs/IA-AMBIENTES.md` (Production na Vercel ou
  `ALLOW_REAL_JEV=1` somente local; Preview/CI/Codex sempre bloqueados). Atua em duas fronteiras:
  (1) classificação do catálogo fechado de etiquetas e tipo no Garimpo em Campo
  (`POST /api/prospeccao/classificar`), preservando validação determinística e fallback automático
  para a OpenAI; (2) auditoria paralela em modo shadow na validação de `rascunhar-resposta`
  (fail-open, timeout de 6 s, sem impacto na resposta entregue ao corretor, registrando apenas
  telemetria comparativa sem PII em `log_eventos`).
- **A service role é a exceção mais perigosa do projeto.** Ela ignora a RLS por completo e só pode
  existir em código exclusivo do servidor. A regra que a segura: o dono/ator nunca é aceito de uma
  requisição não confiável. No webhook do WhatsApp nasce da instância; no envio, de `auth.getUser()`;
  no Sophia, da linha encontrada; em crons, da própria linha user-scoped reclamada. Toda consulta
  posterior é filtrada por esse id. A busca inicial do Sophia é a exceção deliberada porque existe
  justamente para descobrir o dono; ações administrativas podem receber um `userId` apenas como
  alvo, depois de autenticar e autorizar o admin que pediu.

## Validação

Depois de qualquer mudança: `npm test`, `npx tsc --noEmit`, `npm run lint` e `npm run build` verdes,
e validar exercitando a UI no browser com o console limpo. Para mudanças de cálculo/KPIs, conferir
que Dashboard, Metas, Insights e Relatórios continuam concordando entre si (divergência entre eles é
sinal de bug) e comparar com o [BASELINE_ETAPA0.md](BASELINE_ETAPA0.md) — que é também um teste
executável (`web/tests/baseline-etapa0.test.ts`).

Escolha também os testes direcionados do domínio alterado; há suítes específicas para Assistente,
IA/atendimento, WhatsApp bidirecional, Sophia, mensagens agendadas, marcos históricos, Central/Radar,
Foco do dia e segurança estrutural. Se a alteração for somente em Markdown, não é necessário rodar a
suíte: confira links/referências e execute `git diff --check`.
