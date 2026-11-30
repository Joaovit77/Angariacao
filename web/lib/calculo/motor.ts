/* ================================================================
   MOTOR DE CÁLCULO
   Port literal da seção 4 do app.js original. Todas as métricas
   derivadas dos imóveis vivem aqui, para que Dashboard, Metas,
   Insights e Relatórios usem a mesma fonte de verdade e nunca
   divirjam entre si.

   Diferença de FORMA (não de lógica) vs. o original: as funções
   não leem mais o STATE global — recebem os imóveis e o
   comissaoPercent por parâmetro, o que mantém o módulo puro e
   testável (decisão registrada no MIGRATION_NEXT.md, Etapa 2).

   A verdade sobre o progresso de um imóvel mora no statusHistory,
   não no campo status atual nem na existência do registro.

   Por isso a REGRA de como o histórico cresce também mora aqui
   (`historicoComStatus`), e não junto das escritas: o webhook do
   WhatsApp precisa dela no servidor, e `mutacoes.ts` importa store e
   Supabase. Duas cópias da regra é o caminho mais curto para o
   histórico divergir dependendo de quem mexeu no status.
   ================================================================ */
import {
  MAX_TENTATIVAS_SEM_RETORNO,
  MOTIVO_PERDA_LOCADO_FORA,
  STATUS_AUTORIZACAO_ASSINADA,
  STATUS_PERDA_DECIDIDA,
  STATUS_TERMINAL_NEGATIVE,
  STALE_DAYS_THRESHOLD,
  STALE_DAYS_THRESHOLD_POS_ANGARIACAO,
  STATUS_STALE_LENTO,
} from "../constantes";
import { daysBetween, monthKey, todayISO } from "../datas";
import type { Imovel, StatusHistoryEntry } from "../tipos";
import { dataUltimaResposta } from "./notas";

/**
 * O histórico depois de uma mudança de status — a REGRA, num só lugar.
 *
 * Não duplica quando a última entrada já é o status novo: reabrir e salvar um
 * imóvel sem mexer na etapa não deve criar transição, senão "dias parado" e
 * tempo médio contariam a partir do último clique em Salvar.
 *
 * Devolve novo array em vez de mutar o recebido: quem escreve precisa poder
 * montar o histórico ANTES de saber se a escrita deu certo — mutar o objeto do
 * store mudaria a tela mesmo com o Supabase recusando.
 */
export function historicoComStatus(
  historico: StatusHistoryEntry[] | null | undefined,
  novoStatus: string,
  statusAnterior: string | null,
  hoje: string,
  autoria: Pick<StatusHistoryEntry, "userId" | "authorName" | "source"> = {},
): StatusHistoryEntry[] {
  const hist = [...(historico || [])];
  if (statusAnterior !== null && statusAnterior === novoStatus) return hist;
  if (hist.length === 0 || hist[hist.length - 1].status !== novoStatus) {
    hist.push({
      status: novoStatus,
      date: hoje,
      ...(autoria.userId ? { userId: autoria.userId } : {}),
      ...(autoria.authorName ? { authorName: autoria.authorName } : {}),
      ...(autoria.source ? { source: autoria.source } : {}),
    });
  }
  return hist;
}

// Retorna a data (ISO) em que o imóvel entrou em determinado status,
// usando o histórico de transições. Cai para dataAngariacao se não
// houver histórico (compatibilidade com registros antigos).
export function dateEnteredStatus(imovel: Imovel, status: string): string | null {
  const hist = imovel.statusHistory || [];
  const entry = hist.find((h) => h.status === status);
  return entry ? entry.date : (status === "Novo contato" ? imovel.dataAngariacao ?? null : null);
}

/** Primeiro marco permanente de uma etapa. O histórico completo continua
    guardando reentradas; consultas de "primeiro/último imóvel que atingiu a
    etapa" usam esta ocorrência inicial e nunca o status atual. */
export function marcoDoStatus(imovel: Imovel, status: string): StatusHistoryEntry | null {
  return (imovel.statusHistory || []).find((entrada) => entrada.status === status) || null;
}

/** Publicação ainda nasce no funil do painel; não há evento equivalente na
    integração Sophia. Sem uma entrada confiável, o legado permanece nulo. */
export function dataPublicadoEfetiva(imovel: Imovel): string | null {
  return marcoDoStatus(imovel, "Publicado")?.date || null;
}

/** A Sophia conhece a data real da locação. Quando ela não existe (transição
    manual), a primeira entrada em Locado é a melhor fonte disponível. */
export function dataLocadoEfetiva(imovel: Imovel): string | null {
  return imovel.locadoEm || marcoDoStatus(imovel, "Locado")?.date || null;
}

/** Para totais sem período, o estado atual Locado ainda prova o acontecimento
    em legados sem data. Consultas temporais continuam exigindo uma data real. */
export function foiLocado(imovel: Imovel): boolean {
  return dataLocadoEfetiva(imovel) !== null || imovel.status === "Locado";
}

export function currentStatusSince(imovel: Imovel): string | null {
  const hist = imovel.statusHistory || [];
  if (hist.length === 0) return imovel.dataAngariacao ?? null;
  return hist[hist.length - 1].date;
}

export function isPausado(imovel: Imovel, referencia = todayISO()): boolean {
  return !!(imovel.pausadoAte && imovel.pausadoAte >= referencia);
}

// Prazo (em dias) até um imóvel nesse status contar como "parado".
// Angariado/Publicado já estão captados e aguardando locação — ficam
// semanas/meses no mesmo status por natureza, então usam um prazo bem
// mais longo do que as etapas de perseguição ativa do funil.
export function limiteStaleParaStatus(status: string): number {
  return (STATUS_STALE_LENTO as readonly string[]).includes(status)
    ? STALE_DAYS_THRESHOLD_POS_ANGARIACAO
    : STALE_DAYS_THRESHOLD;
}

/* --- "Parado" é ausência de MOVIMENTO, não de mudança de status -------------
   `isStale` contava dias desde a última mudança de status, e só. Enquanto o
   app era cego para o que acontecia entre uma etapa e outra, dava no mesmo.
   Deixou de dar quando passaram a existir tentativas registradas e respostas
   chegando pelo webhook: o status não se move sozinho — nada o move —, então
   um imóvel podia levar follow-up ontem, ter o proprietário respondendo hoje,
   e ainda assim aparecer como "parado há 14 dias".

   Foi um caso real (LD-55, 28/07/2026): o filho respondeu passando o telefone
   do pai, o pai respondeu confirmando ser o proprietário, e o card continuava
   cobrando estagnação. Na carteira daquele dia, 11 dos 46 imóveis marcados
   como parados tinham tido contato depois da última mudança de status, e 2
   tinham resposta do próprio proprietário.

   Movimento é qualquer uma das três coisas que o app sabe datar: mudança de
   status, tentativa enviada e resposta recebida. As três, e não só a última,
   porque cada uma cobre um buraco das outras — o corretor que trabalha o lead
   sem mexer na etapa, e o proprietário que reage sem ninguém confirmar nada.

   O que isto NÃO é: um jeito de esconder imóvel que não anda. Quem não avança
   continua parado assim que passa o prazo sem NADA acontecer — só que agora
   "nada acontecer" quer dizer o que a frase diz. E o funil continua medido por
   status: `daysInCurrentStatus`, coortes e tempo médio não mudam, porque ali a
   pergunta é mesmo sobre a etapa. */

/** A mais recente entre duas datas ISO, ignorando as ausentes. */
function maisRecente(a: string | null, b: string | null): string | null {
  if (!a) return b;
  if (!b) return a;
  return a > b ? a : b;
}

/** Dia (YYYY-MM-DD) do último movimento do imóvel: mudança de status,
    tentativa de contato ou resposta do proprietário — o que veio por último. */
export function ultimoMovimentoISO(imovel: Imovel): string | null {
  let ultimo = currentStatusSince(imovel);
  for (const t of imovel.tentativas || []) {
    const dia = (t.data || "").slice(0, 10);
    if (dia) ultimo = maisRecente(ultimo, dia);
  }
  return maisRecente(ultimo, dataUltimaResposta(imovel.notas));
}

/** Dias desde o último movimento. É o número que acompanha a palavra "parado"
    na tela — mostrar `daysInCurrentStatus` ao lado do selo diria "parado há 20
    dias" para um imóvel cujo prazo foi contado a partir de ontem. */
export function diasSemMovimento(imovel: Imovel, referencia = todayISO()): number | null {
  return daysBetween(ultimoMovimentoISO(imovel), referencia);
}

/**
 * O imóvel já foi TRABALHADO aqui dentro, em vez de só ter sido importado?
 *
 * Importar uma planilha traz datas de meses ou anos atrás. Elas são história,
 * não inatividade: ninguém deixou o lead parado no painel, o painel é que
 * acabou de conhecê-lo. Sem esta distinção uma carteira importada abre com
 * tudo marcado como parado — foi o caso real da conta que recebeu 583
 * captações de 2023 a 2026 e viu 581 selos de estagnação no primeiro acesso.
 * Card que nasce cheio ninguém lê, e é assim que a faixa de "imóvel parado"
 * morreu no termômetro.
 *
 * Atividade é o que aconteceu DEPOIS da importação, e as três formas são as
 * mesmas de `ultimoMovimentoISO`. A entrada de status conta pela DATA e não
 * pela existência: a importação escreve o histórico carimbado com a data
 * antiga da planilha, enquanto `aplicarMudancaDeStatus` carimba hoje — então
 * comparar com `dataAngariacao` separa as duas sem precisar guardar quando a
 * importação rodou.
 */
export function teveAtividadeAposImportacao(imovel: Imovel): boolean {
  if ((imovel.tentativas || []).length > 0) return true;
  if (dataUltimaResposta(imovel.notas) !== null) return true;
  return (imovel.statusHistory || []).some((h) => h.date > (imovel.dataAngariacao || ""));
}

export function isStale(imovel: Imovel, referencia = todayISO()): boolean {
  if (imovel.arquivado === true) return false;
  if ((STATUS_TERMINAL_NEGATIVE as readonly string[]).includes(imovel.status) || imovel.status === "Locado") return false;
  if (isPausado(imovel, referencia)) return false;
  // Importado e ainda não trabalhado: não há estagnação a cobrar de quem
  // nunca teve a primeira ação neste sistema.
  if (imovel.importado && !teveAtividadeAposImportacao(imovel)) return false;
  const d = diasSemMovimento(imovel, referencia);
  return d !== null && d >= limiteStaleParaStatus(imovel.status);
}

export function daysInCurrentStatus(imovel: Imovel): number | null {
  const since = currentStatusSince(imovel);
  return daysBetween(since, todayISO());
}

export function comissaoEstimada(imovel: Imovel, comissaoPercent: number): number {
  return (imovel.valorAluguel || 0) * (comissaoPercent / 100);
}

export function comissaoRecebidaValor(imovel: Imovel, comissaoPercent: number): number {
  return foiLocado(imovel) && imovel.comissaoRecebida ? (imovel.comissaoRecebidaValor ?? comissaoEstimada(imovel, comissaoPercent)) : 0;
}

export function tempoAteLocacao(imovel: Imovel): number | null {
  const dLocado = dataLocadoEfetiva(imovel);
  if (!dLocado) return null;
  return daysBetween(imovel.dataAngariacao, dLocado);
}

export interface MetricsForRange {
  total: number;
  locados: number;
  perdidosCancelados: number;
  conversaoGeral: number;
  conversaoFechados: number;
  tempoMedio: number | null;
  comissaoEst: number;
  comissaoRec: number;
  valorMedioAluguel: number;
}

/**
 * Este processo foi DECIDIDO contra nós?
 *
 * Não confundir com "está fechado?", que é `STATUS_TERMINAL_NEGATIVE`. O app
 * respondia as duas perguntas com a mesma lista, e o preço aparecia na
 * conversão: em 31/07/2026 a captação marcava 13,7% porque 29 imóveis em "Sem
 * resposta" contavam como derrota no denominador. Sem eles, 19,7%.
 *
 * "Sem resposta" é silêncio, e silêncio não é decisão de ninguém — é
 * literalmente o público que o follow-up em lote trabalha
 * (`FOLLOWUP_STATUS_ALVO`). Dar por perdido quem a outra metade do app manda
 * cutucar hoje é o mesmo erro que a seção "Onde perdemos" do relatório
 * cometia, onde diluía "chegamos tarde" de 58% para 37%.
 *
 * **Mas o silêncio não fica em aberto para sempre**, e essa ressalva é o que
 * impede a taxa de virar otimismo silencioso. Passadas
 * `MAX_TENTATIVAS_SEM_RETORNO` tentativas sem retorno, o próprio app desistiu
 * de cutucar (é o corte do lote), e aí o silêncio É a resposta. O limite é o
 * mesmo dos dois lados de propósito: a conversão passa a considerar perdido
 * exatamente quem o follow-up parou de trabalhar, então não há um imóvel que
 * seja "em disputa" para uma tela e "perdido" para a outra.
 *
 * Medido em 31/07/2026: nenhum dos 29 silêncios tinha sequer 2 tentativas
 * (vieram de backfill e marcação manual), então a ressalva não mudou nenhum
 * número no dia em que nasceu. Ela passa a valer conforme a fila roda.
 */
export function ehPerdaDecidida(imovel: Imovel): boolean {
  if ((STATUS_PERDA_DECIDIDA as readonly string[]).includes(imovel.status)) return true;
  if (imovel.status !== "Sem resposta") return false;
  return (imovel.tentativas || []).length >= MAX_TENTATIVAS_SEM_RETORNO;
}

export function metricsForRange(imoveis: Imovel[], comissaoPercent: number): MetricsForRange {
  const total = imoveis.length;
  const locados = imoveis.filter(foiLocado);
  // Processos DECIDIDOS, não apenas fechados — ver `ehPerdaDecidida`.
  const perdidosCancelados = imoveis.filter(ehPerdaDecidida);
  const fechados = locados.length + perdidosCancelados.length;
  const conversaoGeral = total ? (locados.length / total) * 100 : 0;
  const conversaoFechados = fechados ? (locados.length / fechados) * 100 : 0;
  const tempos = locados.map(tempoAteLocacao).filter((t): t is number => t != null && t >= 0);
  const tempoMedio = tempos.length ? tempos.reduce((a, b) => a + b, 0) / tempos.length : null;
  // Comissão estimada só sobre os locados — a comissão só é recebida quando o
  // imóvel é locado.
  const comissaoEst = locados.reduce((s, i) => s + comissaoEstimada(i, comissaoPercent), 0);
  const comissaoRec = imoveis.reduce((s, i) => s + comissaoRecebidaValor(i, comissaoPercent), 0);
  const valorMedioAluguel = total ? imoveis.reduce((s, i) => s + (i.valorAluguel || 0), 0) / total : 0;
  return { total, locados: locados.length, perdidosCancelados: perdidosCancelados.length, conversaoGeral, conversaoFechados, tempoMedio, comissaoEst, comissaoRec, valorMedioAluguel };
}

/** A mesma pergunta de `foiAngariado`, feita ao HISTÓRICO sozinho.
 *
 *  Existe para quem não tem o imóvel montado em mãos — hoje só o webhook, que
 *  trabalha sobre a linha crua do banco. Sem ela aquele arquivo escreveria o
 *  seu próprio `some(h => h.status === "Angariado")`, e duas leituras soltas da
 *  mesma regra divergem em silêncio (a lição das gêmeas `telefoneCanonico`). */
export function passouPorAngariado(historico: StatusHistoryEntry[] | null | undefined): boolean {
  return (historico || []).some((h) => h.status === "Angariado");
}

/**
 * Os motivos de perda que mudam de significado conforme a FASE em que a perda
 * acontece. Ver {@link motivoPerdaPelaFase}.
 *
 * "Imóvel já vendido" fica de fora: venda é venda em qualquer fase.
 *
 * A lista é EXPORTADA porque a correção só funciona enquanto estes rótulos
 * forem os mesmos de `MOTIVOS_PERDA_IA` (senão o webhook nunca dispara) e de
 * `MOTIVOS_CHEGAMOS_TARDE` (senão ela move um imóvel de um balde onde ele nem
 * estava). São três listas que precisam concordar sobre uma string, exatamente
 * o arranjo que `MOTIVO_PERDA_NUMERO_NAO_ENCONTRADO` documenta como o caminho
 * mais curto para divergir sem ninguém notar — e é por isso que há teste
 * amarrando as três.
 */
export const MOTIVOS_QUE_DEPENDEM_DA_FASE: readonly string[] = [
  "Imóvel já alugado por conta própria",
  "Optou por outra imobiliária",
];

/**
 * O motivo da perda, corrigido pela fase do imóvel.
 *
 * "Já aluguei" e "estou com outra imobiliária" são, palavra por palavra, a
 * mesma mensagem em duas situações opostas: de um lead que nunca foi captado,
 * é "chegamos tarde"; de um imóvel JÁ ANGARIADO, é a locação que perdemos
 * depois de ter ganhado a captação. Quem sabe a diferença é o `statusHistory`.
 *
 * **Roda na LEITURA, e é aí que ela vale de verdade.** Nasceu no webhook, onde
 * a IA lê uma frase solta e não tem como saber onde o imóvel está no funil —
 * mas o caminho que a carteira real usou foi o outro: o LD-123 foi encerrado à
 * MÃO, no seletor do cadastro, onde os dois rótulos antigos continuam
 * disponíveis e são os que mais se parecem com o que o proprietário escreveu.
 * Corrigir só na escrita deixaria o relatório errado pelo caminho mais comum, e
 * ainda exigiria migração para consertar o que já está gravado. Derivando na
 * leitura, um clique errado de ontem sai certo no documento de hoje — a mesma
 * disciplina de `resultadoObservado.ts`.
 *
 * O webhook continua chamando na escrita de propósito: lá o motivo vai para o
 * banco e aparece no cadastro, e gravar "chegamos tarde" num imóvel captado
 * mostraria ao corretor um rótulo que contradiz a própria tela.
 */
export function motivoPerdaPelaFase(
  historico: StatusHistoryEntry[] | null | undefined,
  motivoPerda: string,
): string {
  if (!passouPorAngariado(historico)) return motivoPerda;
  return MOTIVOS_QUE_DEPENDEM_DA_FASE.includes(motivoPerda) ? MOTIVO_PERDA_LOCADO_FORA : motivoPerda;
}

// Um imóvel só conta como "angariado" quando o funil realmente marca
// a passagem pela etapa "Angariado" — simplesmente cadastrar o imóvel
// ou fazer o primeiro contato NÃO conta como angariação concluída.
export function foiAngariado(imovel: Imovel): boolean {
  return passouPorAngariado(imovel.statusHistory);
}

export function dataAngariadoEfetiva(imovel: Imovel): string | null {
  return marcoDoStatus(imovel, "Angariado")?.date || null;
}

/**
 * Os status que PROVAM a captação ganha mesmo sem a etapa "Angariado" no
 * histórico — a ressalva que antes valia só para "Locado", agora nomeada.
 *
 * A lógica é a mesma nos dois: não se aluga o que não se captou, e não se
 * assina a Autorização de Locação de um imóvel que o proprietário não
 * entregou. Sem isso o desfecho mais positivo que existe cairia em "ainda em
 * disputa".
 *
 * Com a integração isso deixou de ser um caso de borda e virou o caminho
 * comum: quem escreve "Autorização assinada" é o Sistema Principal, e ele não
 * sabe nem se importa se o corretor chegou a arrastar o card para "Angariado"
 * antes. O painel vê a assinatura de um imóvel que, para ele, ainda estava em
 * "Documentação" — e sem esta lista a conversão de captação contaria como
 * pendência um negócio já formalizado em cartório alheio.
 *
 * "Publicado" fica de FORA de propósito: nenhum evento externo o escreve, e
 * chegar lá pelo painel exige passar por "Angariado", que já entra no
 * histórico. Incluí-lo mudaria a leitura de dado antigo sem nada em troca.
 */
export const STATUS_POS_CAPTACAO = [STATUS_AUTORIZACAO_ASSINADA, "Locado"] as const;

/**
 * A captação deste imóvel foi ganha?
 *
 * Fonte única de `conversaoCaptacao` e do balde do mapa. Existiam duas
 * escritas da mesma regra — uma com a ressalva do "Locado", outra sem —, e a
 * do mapa era a que estava errada.
 */
export function captacaoGanha(imovel: Imovel): boolean {
  const pos: readonly string[] = STATUS_POS_CAPTACAO;
  return foiAngariado(imovel) || pos.includes(imovel.status);
}

/* ----------------------------------------------------------------
   CAPTAÇÃO vs. CARTEIRA — as unidades desdobradas

   Um espaço captado pode virar VÁRIAS linhas: o proprietário aceita
   dividir o galpão em salas, e cada sala tem aluguel, contrato e
   comissão próprios. Sem as linhas extras o dinheiro não fecha; com
   elas contando como angariações, uma conversa ganha viraria quatro.

   O corte é este: quem tem `imovelPrincipalId` entra em TUDO que é
   carteira, locação e dinheiro (esses cálculos leem a lista inteira),
   e fica de fora só das quatro funções abaixo — as que medem ESFORÇO
   de captação. É delas que descendem o KPI de angariações, a meta do
   mês, as coortes e o relatório, então o corte num lugar só mantém
   Dashboard, Metas, Insights e Relatórios concordando.

   Consequência deliberada: a meta de angariação passa a significar
   "negociações ganhas". Quantas unidades saem de cada uma é decisão
   do proprietário, não trabalho do corretor.
   ---------------------------------------------------------------- */

/** O imóvel é uma unidade de um espaço já captado (não uma captação nova). */
export function ehUnidadeDesdobrada(imovel: Imovel): boolean {
  return !!imovel.imovelPrincipalId;
}

/** As unidades desdobradas a partir de um imóvel. */
export function unidadesDesdobradas(imoveis: Imovel[], principalId: string): Imovel[] {
  return imoveis.filter((i) => i.imovelPrincipalId === principalId);
}

/** Só o que representa uma captação própria — a base de toda métrica de
    esforço. Ver o bloco acima. */
export function imoveisDeCaptacao(imoveis: Imovel[]): Imovel[] {
  return imoveis.filter((i) => !ehUnidadeDesdobrada(i));
}

export function imoveisAngariadosNoMes(imoveis: Imovel[], key: string): Imovel[] {
  return imoveisDeCaptacao(imoveis).filter((i) => foiAngariado(i) && monthKey(dataAngariadoEfetiva(i)) === key);
}

export function imoveisAngariadosNoPeriodo(imoveis: Imovel[], start: string, end: string): Imovel[] {
  return imoveisDeCaptacao(imoveis).filter((i) => {
    const d = dataAngariadoEfetiva(i);
    return d != null && d >= start && d <= end;
  });
}

// "Contato" é o topo do funil: todo imóvel que entrou no pipeline,
// independente de já ter sido efetivamente angariado ou não.
export function imoveisContatadosNoMes(imoveis: Imovel[], key: string): Imovel[] {
  return imoveisDeCaptacao(imoveis).filter((i) => monthKey(i.dataAngariacao) === key);
}

export function imoveisContatadosNoPeriodo(imoveis: Imovel[], start: string, end: string): Imovel[] {
  return imoveisDeCaptacao(imoveis).filter(
    (i) => i.dataAngariacao != null && i.dataAngariacao >= start && i.dataAngariacao <= end,
  );
}

export function imoveisLocadosNoMes(imoveis: Imovel[], key: string): Imovel[] {
  return imoveis.filter((i) => monthKey(dataLocadoEfetiva(i)) === key);
}

// "Faturamento em contratos": soma dos aluguéis dos imóveis que entraram em
// "Locado" no mês — os contratos efetivamente fechados no período.
export function faturamentoContratosNoMes(imoveis: Imovel[], key: string): number {
  return imoveisLocadosNoMes(imoveis, key).reduce((s, i) => s + (i.valorAluguel || 0), 0);
}

// Comissão efetivamente recebida no mês, pela data de recebimento — só os
// locados marcados como recebidos contam. Fonte única para Metas e Início.
export function comissaoRecebidaNoMes(imoveis: Imovel[], key: string, comissaoPercent: number): number {
  return imoveis.reduce(
    (s, i) =>
      i.status === "Locado" && i.comissaoRecebida && monthKey(i.comissaoRecebidaData) === key
        ? s + comissaoRecebidaValor(i, comissaoPercent)
        : s,
    0,
  );
}

/* ----------------------------------------------------------------
   CONVERSÃO DE CAPTAÇÃO — o eixo que faltava

   `metricsForRange` mede LOCAÇÃO: locados ÷ processos fechados. É o
   funil inteiro, e é a régua certa para dinheiro. Só que este painel
   é de ANGARIAÇÃO, e o trabalho do corretor termina uma etapa antes:
   o "sim" do proprietário. Medir só locação num painel de captação
   tem dois efeitos ruins ao mesmo tempo —

   - a amostra fica pequena demais para dizer qualquer coisa (locação
     é o fim de um funil longo, então há poucas), e
   - o que o corretor controla desaparece da leitura: se um imóvel
     angariado não aluga por causa do preço, isso não diz nada sobre a
     qualidade da captação.

   Daí esta função, com a MESMA forma da conversão de locação (uma
   taxa sobre desfechos decididos, não sobre a carteira toda) para as
   duas serem comparáveis e para nenhuma delas inflar sozinha quando
   entram leads novos.

   Duas regras que caem do invariante do statusHistory:

   - **Angariado-e-depois-perdido conta como angariado.** A captação
     foi ganha; a perda veio depois, em outra etapa. Quem lê o campo
     `status` atual em vez do histórico contaria a mesma conversa como
     derrota e apagaria o trabalho que deu certo.
   - **Quem ainda está em jogo não entra na taxa.** Um lead em "Novo
     contato" não é fracasso, é pendência — e como a maioria da
     carteira vive aí, incluí-lo faria a taxa despencar a cada dia de
     prospecção bem-feita, exatamente ao contrário do que deveria.
   - **Os status pós-captação contam como captação ganha mesmo sem a
     etapa no histórico** (`STATUS_POS_CAPTACAO`, via `captacaoGanha`).
     Não se aluga o que não se captou, nem se assina a autorização de
     um imóvel que o proprietário não entregou. Quando o corretor
     arrasta o imóvel direto para Locado — ou quando o Sistema
     Principal escreve "Autorização assinada" sobre um imóvel que aqui
     ainda estava em "Documentação" — o histórico não registra a
     passagem por "Angariado", e sem esta ressalva o caso mais positivo
     que existe cairia em "ainda em disputa", diluindo a taxa
     justamente com os melhores desfechos. `imoveisAngariadosNoMes`
     segue exigindo a entrada no histórico, e deve: lá a pergunta é
     "em que MÊS isso aconteceu", e sem a data não há resposta.
   ---------------------------------------------------------------- */

export interface ConversaoCaptacao {
  /** Captações com desfecho: angariadas + encerradas sem angariar. */
  decididos: number;
  angariados: number;
  /** Encerradas (terminal negativo) sem nunca ter chegado em "Angariado". */
  perdidosAntesDeAngariar: number;
  /** Nem angariadas nem encerradas — ainda em disputa. Fora da taxa. */
  emAberto: number;
  /** angariados ÷ decididos × 100; null quando nada foi decidido ainda. */
  taxa: number | null;
}

export function conversaoCaptacao(imoveis: Imovel[]): ConversaoCaptacao {
  const captacoes = imoveisDeCaptacao(imoveis);
  let angariados = 0;
  let perdidosAntesDeAngariar = 0;
  let emAberto = 0;
  for (const imovel of captacoes) {
    if (captacaoGanha(imovel)) angariados++;
    // Decidido, não apenas fechado: o silêncio que o follow-up ainda trabalha
    // é pendência, e cai em `emAberto` junto com quem está no meio do funil.
    else if (ehPerdaDecidida(imovel)) perdidosAntesDeAngariar++;
    else emAberto++;
  }
  const decididos = angariados + perdidosAntesDeAngariar;
  return {
    decididos,
    angariados,
    perdidosAntesDeAngariar,
    emAberto,
    taxa: decididos ? (angariados / decididos) * 100 : null,
  };
}

export function groupCount(imoveis: Imovel[], keyFn: (i: Imovel) => string | null | undefined): Record<string, number> {
  const map: Record<string, number> = {};
  imoveis.forEach((i) => {
    const k = keyFn(i) || "Não informado";
    map[k] = (map[k] || 0) + 1;
  });
  return map;
}
