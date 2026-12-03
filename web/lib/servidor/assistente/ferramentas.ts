import type { SupabaseClient } from "@supabase/supabase-js";
import { fromDbAgenda, fromDbImovel, type DbAgendaRow, type DbImovelRow } from "@/lib/persistencia/mapeadores";
import { rotuloAutomacaoLembrete } from "@/lib/calculo/agenda";
import { explicarMensagemAgendada } from "@/lib/calculo/explicacaoMensagemAgendada";
import { fromDbMensagem, type DbMensagemAgendada } from "@/lib/mensagensAgendadas";
import {
  dataAngariadoEfetiva,
  dataLocadoEfetiva,
  dataPublicadoEfetiva,
  diasSemMovimento,
  imoveisAngariadosNoPeriodo,
  isStale,
  marcoDoStatus,
} from "@/lib/calculo/motor";
import { selecionarFollowUp, textoMotivoExclusao } from "@/lib/calculo/followup";
import { kpisDashboard } from "@/lib/calculo/dashboard";
import { addDaysISO, agoraISOString, currentMonthKey, inicioDoDiaOperacionalISO, primeiroDiaDoMes, todayISO, ultimoDiaDoMes } from "@/lib/datas";
import { focoInteligenteDoDia } from "@/lib/calculo/focoDia";
import { conversasDosImoveis } from "@/lib/calculo/conversas";
import {
  DIFERENCIAIS_AVALIACAO,
  avaliarImovel,
  compararPretensao,
  entradaDeImovel,
  internalComparablesProvider,
  type ConservacaoAvaliacao,
  type DiferencialAvaliacao,
  type EntradaAvaliacao,
  type FinalidadeAvaliacao,
} from "@/lib/calculo/avaliacao";
import { normalizarUf, ufValida } from "@/lib/calculo/geografia";
import { resolverCidadePadrao } from "@/lib/configuracaoUsuario";
import {
  analisarImoveisEncalhados,
  montarMensagemAjustePreco,
} from "@/lib/calculo/imoveisEncalhados";
import {
  carregarComparaveisMercadoComCliente,
  mapearComparaveisMercado,
} from "@/lib/persistencia/comparaveisMercado";
import { rotuloPortal, type AnuncioCentralAngariacao } from "@/lib/calculo/centralAngariacao";
import { qualidadeLocalizacaoRadar } from "@/lib/calculo/localizacaoRadar";
import { classificarRelevanciaRadarOlx } from "@/lib/calculo/relevanciaRadarOlx";
import {
  situacaoRepeticaoCentral,
  urlsDosImoveis,
} from "@/lib/calculo/repeticaoCentralAngariacao";
import { chaveNormalizada } from "@/lib/normalizacao";
import type { BlocoAssistente, ContextoAssistente, ItemAnuncioRadarAssistente, ItemConversaRespondidaAssistente, ItemHistoricoAssistente, ItemImovelAssistente } from "@/lib/assistente/tipos";
import { resolverReferenciaImovelHistorico, type ReferenciaImovelResolvida } from "@/lib/assistente/referencias";

export const DEFINICOES_FERRAMENTAS = [
  {
    type: "function" as const,
    name: "buscar_imoveis",
    description: "Busca imoveis do usuario por filtros. Use para perguntas sobre carteira, leads e pipeline.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo: { type: ["string", "null"], description: "Codigo visivel do imovel, por exemplo LD-225. Nao e o id interno." },
        status: { type: ["string", "null"] },
        bairro: { type: ["string", "null"] },
        responsavel: { type: ["string", "null"] },
        termo_endereco: { type: ["string", "null"] },
        data_inicio: { type: ["string", "null"], description: "Data inicial de cadastro, ISO YYYY-MM-DD." },
        data_fim: { type: ["string", "null"], description: "Data final de cadastro, ISO YYYY-MM-DD." },
        ordenar_por: { type: ["string", "null"], enum: ["data_cadastro", "codigo", null], description: "Use data_cadastro para mais recentes ou mais antigos." },
        direcao: { type: ["string", "null"], enum: ["asc", "desc", null] },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["codigo", "status", "bairro", "responsavel", "termo_endereco", "data_inicio", "data_fim", "ordenar_por", "direcao", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "contar_imoveis",
    description: "Conta imoveis por filtros sem retornar a carteira. Use sempre que a pergunta pedir quantos imoveis existem.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo: { type: ["string", "null"] },
        status: { type: ["string", "null"] },
        bairro: { type: ["string", "null"] },
        responsavel: { type: ["string", "null"] },
        termo_endereco: { type: ["string", "null"] },
        data_inicio: { type: ["string", "null"], description: "Data inicial de cadastro, ISO YYYY-MM-DD." },
        data_fim: { type: ["string", "null"], description: "Data final de cadastro, ISO YYYY-MM-DD." },
      },
      required: ["codigo", "status", "bairro", "responsavel", "termo_endereco", "data_inicio", "data_fim"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "contar_angariacoes",
    description: "Conta angariacoes efetivamente conquistadas usando a mesma regra de metricas do sistema, sem devolver os imoveis ao modelo.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        periodo: { type: "string", enum: ["hoje", "mes_atual", "intervalo"] },
        data_inicio: { type: ["string", "null"], description: "Obrigatoria somente para intervalo, ISO YYYY-MM-DD." },
        data_fim: { type: ["string", "null"], description: "Obrigatoria somente para intervalo, ISO YYYY-MM-DD." },
      },
      required: ["periodo", "data_inicio", "data_fim"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "buscar_marcos_imoveis",
    description: "Consulta fatos historicos permanentes, independentemente do status atual. Use para ultima angariacao, ultimo publicado, ultimo locado e contagens por data do acontecimento. Nao use para perguntas sobre quem esta em um status agora.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        marco: { type: "string", enum: ["angariado", "publicado", "locado"] },
        data_inicio: { type: ["string", "null"], description: "Data inicial inclusiva do marco, ISO YYYY-MM-DD." },
        data_fim: { type: ["string", "null"], description: "Data final inclusiva do marco, ISO YYYY-MM-DD." },
        somente_contagem: { type: "boolean", description: "true para perguntas quantitativas; nesse caso nao retorna cards." },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["marco", "data_inicio", "data_fim", "somente_contagem", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_imovel",
    description: "Consulta detalhes e historico de um imovel (status, notas, tentativas, ultimo contato) por codigo visivel (ex. LD-225) ou id interno. Use codigo para referencias naturais do usuario. Nao informa o estado das mensagens programadas (enviada, cancelada, reprogramada, incluida em outra) nem a proxima verificacao de disponibilidade: para isso use consultar_mensagens_agendadas e buscar_agenda com codigo_imovel, combinando com esta ferramenta quando precisar de contexto.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo: { type: ["string", "null"], description: "Codigo visivel exato, por exemplo LD-225." },
        id: { type: ["string", "null"], description: "Id interno somente quando ele veio de outra ferramenta." },
      },
      required: ["codigo", "id"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_entidade_atual",
    description: "Consulta o imovel ou compromisso atualmente aberto no drawer/modal.",
    strict: true,
    parameters: { type: "object", properties: {}, required: [], additionalProperties: false },
  },
  {
    type: "function" as const,
    name: "buscar_agenda",
    description: "Busca compromissos da agenda por intervalo, estado de conclusao e, opcionalmente, por imovel (codigo_imovel). Inclui os lembretes de verificacao de disponibilidade: para 'quando sera a proxima verificacao do LD-X' use codigo_imovel com concluido=false, sem datas. Cada item diz se e verificacao de disponibilidade e se foi programado ou concluido automaticamente.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo_imovel: { type: ["string", "null"], description: "Codigo visivel do imovel, por exemplo LD-225, para ver somente os compromissos e lembretes desse imovel. Nao e o id interno." },
        data_inicio: { type: ["string", "null"], description: "Data ISO YYYY-MM-DD" },
        data_fim: { type: ["string", "null"], description: "Data ISO YYYY-MM-DD" },
        concluido: { type: ["boolean", "null"] },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["codigo_imovel", "data_inicio", "data_fim", "concluido", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_mensagens_agendadas",
    description: "Consulta mensagens programadas (WhatsApp agendado) e o que aconteceu com cada uma: enviada, cancelada e por que, reprogramada e para quando, incluida em outra mensagem (consolidacao), verificacao de disponibilidade. E a fonte estruturada para qualquer pergunta sobre as mensagens de um imovel, por exemplo 'o que aconteceu com a mensagem do LD-340' ou 'a mensagem do LD-344 foi enviada separadamente?': informe codigo_imovel e nao deduza o estado pelo historico do imovel. Nao confundir com compromissos da agenda. Pendente significa status agendada; para a proxima, use agendada, somente_futuras=true, ordem=asc e limite=1.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo_imovel: { type: ["string", "null"], description: "Codigo visivel do imovel, por exemplo LD-225, para ver somente as mensagens desse imovel. Nao e o id interno." },
        data_inicio: { type: ["string", "null"], description: "Primeiro dia no fuso operacional, ISO YYYY-MM-DD." },
        data_fim: { type: ["string", "null"], description: "Ultimo dia inclusivo no fuso operacional, ISO YYYY-MM-DD." },
        status: { type: ["string", "null"], enum: ["agendada", "processando", "enviada", "erro", "cancelada", null] },
        somente_futuras: { type: "boolean" },
        ordem: { type: "string", enum: ["asc", "desc"] },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["codigo_imovel", "data_inicio", "data_fim", "status", "somente_futuras", "ordem", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "buscar_followups",
    description: "Consulta follow-ups segundo as regras atuais. Use referencia para um codigo explicito ou imovel inequivocamente resolvido na conversa; entidade_atual para o imovel visual aberto; global somente para perguntas da carteira.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        escopo: { type: "string", enum: ["global", "entidade_atual", "referencia"] },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["escopo", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "buscar_conversas_respondidas",
    description: "Identifica proprietarios que responderam e suas conversas em andamento. Use para saber quem respondeu, quem aguarda retorno do corretor e qual foi a ultima resposta recebida. Nao gera nem envia mensagem.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        somente_aguardando_corretor: { type: "boolean", description: "true quando o usuario pedir apenas conversas em que a ultima fala foi do proprietario." },
        limite: { type: "integer", minimum: 1, maximum: 20 },
      },
      required: ["somente_aguardando_corretor", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "buscar_estagnados",
    description: "Lista imoveis estagnados segundo os limiares e status do sistema. Use limite=1 para perguntas globais superlativas como 'Qual imovel esta ha mais tempo sem contato?'; essa pergunta nao exige codigo nem referencia conversacional.",
    strict: true,
    parameters: { type: "object", properties: { limite: { type: "integer", minimum: 1, maximum: 20 } }, required: ["limite"], additionalProperties: false },
  },
  {
    type: "function" as const,
    name: "consultar_foco_do_dia",
    description: "Retorna a fila oficial de prioridades do sistema, na ordem exata do painel Quem esta quente agora, com motivos calculados pelo motor.",
    strict: true,
    parameters: { type: "object", properties: { limite: { type: "integer", minimum: 1, maximum: 20 } }, required: ["limite"], additionalProperties: false },
  },
  {
    type: "function" as const,
    name: "obter_metricas",
    description: "Calcula os principais indicadores atuais da carteira do usuario.",
    strict: true,
    parameters: { type: "object", properties: {}, required: [], additionalProperties: false },
  },
  {
    type: "function" as const,
    name: "consultar_mercado_comparaveis",
    description: "Consulta comparaveis de mercado ja persistidos na base do usuario (comparaveis_mercado) por bairro, cidade, tipo ou quartos, devolvendo estatisticas reais (quantidade, mediana, minimo e maximo de valor anunciado). Nunca inventa precos; se nao houver comparaveis salvos para o filtro, informa explicitamente.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        bairro: { type: ["string", "null"], description: "Bairro para filtrar, ou null." },
        cidade: { type: ["string", "null"], description: "Cidade para filtrar, ou null." },
        tipo: { type: ["string", "null"], description: "Tipo do imovel (ex.: Apartamento, Casa), ou null." },
        quartos: { type: ["integer", "null"], description: "Numero exato de quartos, ou null." },
        limite: { type: ["integer", "null"], description: "Quantidade maxima de amostras listadas (padrao 10, max 20)." },
      },
      required: ["bairro", "cidade", "tipo", "quartos", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "fazer_avaliacao_rapida",
    description: "Executa o motor deterministico oficial de Avaliacao Rapida do Angario usando os imoveis da carteira e os comparaveis de mercado ja salvos na conta. Aceita um codigo de imovel cadastrado (ex.: LD-211) e/ou parametros informados pelo usuario (tipo, bairro, cidade, estado, area_m2, quartos, banheiros, vagas, conservacao, diferenciais, valor_proprietario). Nunca inventa preco quando a amostra e insuficiente.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        codigo_imovel: { type: ["string", "null"], description: "Codigo visivel de um imovel ja cadastrado (ex.: LD-211), ou null para avaliacao avulsa." },
        finalidade: { type: ["string", "null"], enum: ["locacao", "venda", null], description: "Finalidade da avaliacao (padrao locacao)." },
        tipo: { type: ["string", "null"], description: "Tipo do imovel (ex.: Apartamento, Casa, Sobrado, Kitnet/Studio, Casa de Condominio, Sala Comercial, Galpao), ou null." },
        endereco: { type: ["string", "null"], description: "Endereco ou rua do imovel, ou null." },
        bairro: { type: ["string", "null"], description: "Bairro do imovel, ou null." },
        cidade: { type: ["string", "null"], description: "Cidade do imovel, ou null para usar a cidade padrao da conta." },
        estado: { type: ["string", "null"], description: "UF com 2 letras (ex.: PR, SP), ou null para usar a UF padrao da conta." },
        area_m2: { type: ["number", "null"], description: "Area util/privativa em m2, ou null." },
        area_total_m2: { type: ["number", "null"], description: "Area total em m2 (opcional), ou null." },
        quartos: { type: ["integer", "null"], description: "Quantidade de quartos, ou null." },
        banheiros: { type: ["integer", "null"], description: "Quantidade de banheiros, ou null." },
        vagas: { type: ["integer", "null"], description: "Quantidade de vagas de garagem, ou null." },
        conservacao: { type: ["string", "null"], enum: ["Regular", "Bom", "Excelente", null], description: "Estado de conservacao (padrao Bom)." },
        diferenciais: {
          type: ["array", "null"],
          items: {
            type: "string",
            enum: ["moveis-planejados", "box-banheiros", "ar-condicionado", "cozinha-equipada", "sacada", "area-lazer"],
          },
          description: "Diferenciais do imovel, ou null.",
        },
        valor_proprietario: { type: ["number", "null"], description: "Pretensao de valor do proprietario em reais para comparar com a avaliacao, ou null." },
      },
      required: [
        "codigo_imovel",
        "finalidade",
        "tipo",
        "endereco",
        "bairro",
        "cidade",
        "estado",
        "area_m2",
        "area_total_m2",
        "quartos",
        "banheiros",
        "vagas",
        "conservacao",
        "diferenciais",
        "valor_proprietario",
      ],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_imoveis_encalhados",
    description: "Identifica imoveis ativos com status Publicado ha mais de X dias (padrao 30) sem locar e cruza o aluguel anunciado com o motor oficial de Avaliacao Rapida para apontar quais estao acima do mercado e precisam de revisao de preco com o proprietario.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        dias_minimos: { type: ["integer", "null"], description: "Minimo de dias publicado para considerar encalhado (padrao 30)." },
        limite: { type: ["integer", "null"], description: "Quantidade maxima de imoveis retornados (padrao 10, max 20)." },
      },
      required: ["dias_minimos", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_radar_oportunidades",
    description: "Consulta anuncios ja coletados no Radar do usuario (radar_anuncios) filtrando oportunidades com endereco completo (logradouro + numero confiavel) e/ou anuncios da OLX direto com o proprietario, retornando link direto (url), endereco, bairro e preco. Por padrao ignora anuncios que ja estao no Pipeline e anuncios que parecem quarto/vaga individual.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        modo: {
          type: ["string", "null"],
          enum: ["ambos", "endereco_completo", "olx_proprietario", null],
          description: "ambos (padrao: endereco completo OU OLX direto com proprietario), endereco_completo, ou olx_proprietario.",
        },
        bairro: { type: ["string", "null"], description: "Filtro opcional por bairro, ou null." },
        portal: {
          type: ["string", "null"],
          enum: ["olx", "chaves-na-mao", "wimoveis", "viva-real", "zap", null],
          description: "Filtro opcional por portal, ou null.",
        },
        somente_nao_vistos: { type: ["boolean", "null"], description: "Se true, retorna apenas anuncios ainda nao vistos no Radar." },
        excluir_ja_no_pipeline: { type: ["boolean", "null"], description: "Se false, inclui anuncios ja cadastrados no Pipeline. Padrao true." },
        dias_recentes: { type: ["integer", "null"], description: "Janela maxima em dias desde encontrado_em para evitar anuncios antigos/indisponiveis (padrao 14, max 90)." },
        limite: { type: ["integer", "null"], description: "Quantidade maxima de anuncios retornados (padrao 10, max 20)." },
      },
      required: ["modo", "bairro", "portal", "somente_nao_vistos", "excluir_ja_no_pipeline", "dias_recentes", "limite"],
      additionalProperties: false,
    },
  },
  {
    type: "function" as const,
    name: "consultar_metas_e_repasses",
    description: "Consulta o progresso das metas do mes (angariacoes, locacoes e comissao) e a lista de repasses de angariacao (pendentes, previstos no mes e recebidos) da conta do usuario.",
    strict: true,
    parameters: {
      type: "object",
      properties: {
        mes: { type: ["string", "null"], description: "Mes de referencia no formato YYYY-MM, ou null para o mes atual." },
        status_repasse: {
          type: ["string", "null"],
          enum: ["todos", "pendente", "recebido", null],
          description: "Filtro de status dos repasses listados (padrao todos).",
        },
      },
      required: ["mes", "status_repasse"],
      additionalProperties: false,
    },
  },
] as const;

interface ResultadoFerramenta {
  dados: unknown;
  bloco?: BlocoAssistente;
}

type Args = Record<string, unknown>;
const texto = (v: unknown) => (typeof v === "string" && v.trim() ? v.trim() : null);
const limite = (v: unknown) => Math.max(1, Math.min(20, Number.isInteger(v) ? Number(v) : 10));
const padraoIlike = (v: string) => `%${v.replace(/[%_]/g, "")}%`;

export function resolverEscopoFollowUp(
  solicitado: unknown,
  contexto: ContextoAssistente,
  pergunta: string,
): "global" | "entidade_atual" {
  const temImovelAtivo = (contexto.superficie === "drawer" || contexto.superficie === "modal") && contexto.entidade?.tipo === "imovel";
  if (!temImovelAtivo) return "global";
  const textoPergunta = pergunta.trim().toLocaleLowerCase("pt-BR");
  const explicitamenteGlobal = /\b(carteira|global|globais|todos|todas)\b/.test(textoPergunta)
    || /\b(quais|liste|listar|mostre|mostrar)\b.*\bfollow[ -]?ups?\b/.test(textoPergunta)
    || /\bfollow[ -]?ups?\b.*\b(hoje|semana|mes|mês)\b/.test(textoPergunta);
  if (explicitamenteGlobal) return "global";
  if (pergunta.trim()) return "entidade_atual";
  return solicitado === "entidade_atual" ? "entidade_atual" : "global";
}

type AlvoFollowUp =
  | { tipo: "global" }
  | { tipo: "entidade_atual" }
  | { tipo: "referencia"; referencia: Extract<ReferenciaImovelResolvida, { estado: "resolvida" }> }
  | { tipo: "referencia_ambigua"; candidatos: Array<{ id: string; codigo: string }> };

function perguntaGlobalFollowUp(pergunta: string): boolean {
  const valor = pergunta.trim().toLocaleLowerCase("pt-BR");
  return /\b(carteira|global|globais|todos|todas|eleg[ií]ve(?:l|is))\b/.test(valor)
    || /\b(quais|liste|listar|mostre|mostrar|quantos?|total)\b.*\bfollow[ -]?ups?\b/.test(valor)
    || /\bfollow[ -]?ups?\b.*\b(hoje|semana|mes|mês)\b/.test(valor);
}

function perguntaReferenciaSingular(pergunta: string): boolean {
  return /\b(ele|ela|dele|dela|desse|dessa|este|esta|esse|essa|aquele|aquela|im[oó]vel|propriet[aá]ri[oa]|primeir[oa]|segund[oa]|terceir[oa]|quart[oa]|quint[oa])\b/i.test(pergunta);
}

export function resolverAlvoFollowUp(
  solicitado: unknown,
  contexto: ContextoAssistente,
  pergunta: string,
  referencia: ReferenciaImovelResolvida,
): AlvoFollowUp {
  if (referencia.estado === "resolvida" && referencia.origem === "explicita") {
    return { tipo: "referencia", referencia };
  }
  if (perguntaGlobalFollowUp(pergunta)) return { tipo: "global" };

  const temImovelAtivo = (contexto.superficie === "drawer" || contexto.superficie === "modal") && contexto.entidade?.tipo === "imovel";
  if (temImovelAtivo && (solicitado === "entidade_atual" || perguntaReferenciaSingular(pergunta))) {
    return { tipo: "entidade_atual" };
  }
  if (referencia.estado === "resolvida") return { tipo: "referencia", referencia };
  if (referencia.estado === "ambigua") return { tipo: "referencia_ambigua", candidatos: referencia.candidatos };
  if (solicitado === "referencia" || perguntaReferenciaSingular(pergunta)) return { tipo: "referencia_ambigua", candidatos: [] };
  return { tipo: "global" };
}

export function intencaoGlobalFollowUp(pergunta: string): "quantidade_hoje" | "fila_hoje" | "elegiveis" {
  const valor = pergunta.trim().toLocaleLowerCase("pt-BR");
  if (/\b(quantos?|quantidade|total)\b/.test(valor)) return "quantidade_hoje";
  if (/\beleg[ií]ve(?:l|is)\b/.test(valor)) return "elegiveis";
  return "fila_hoje";
}

export function limiteConformeIntencao(
  pergunta: string,
  solicitado: unknown,
  tipo: "imoveis" | "marcos" | "agenda" | "mensagens" | "estagnados" | "foco",
): number {
  const informado = pergunta.match(/\b([1-9]|1\d|20)\b/)?.[1];
  if (informado) return Math.min(limite(solicitado), Number(informado));
  const valor = pergunta.toLocaleLowerCase("pt-BR");
  const singular = tipo === "agenda"
    ? /\b(pr[oó]ximo|primeiro)\b.*\b(compromisso|agenda)\b|\bqual\b.*\bcompromisso\b/.test(valor)
      : tipo === "marcos"
        ? /\b([uú]ltim[ao]|mais recent[ei])\b/.test(valor)
      : tipo === "mensagens"
      ? /\b(pr[oó]xim[ao]|primeir[ao])\b.*\bmensagem\b|\bqual\b.*\bmensagem\b/.test(valor)
      : tipo === "estagnados"
        ? /\bqual\b.*\bim[oó]vel\b|\bmais tempo sem (contato|movimento)\b/.test(valor)
        : tipo === "foco"
          ? /\b(primeir[oa]|agora)\b/.test(valor) && /\b(quem|qual)\b/.test(valor)
          : /\bqual\b.*\b(mais recente|mais antigo)\b/.test(valor);
  return singular ? 1 : limite(solicitado);
}

function limiteDeMarcoComContexto(
  pergunta: string,
  solicitado: unknown,
  historico: ItemHistoricoAssistente[],
): number {
  const direto = limiteConformeIntencao(pergunta, solicitado, "marcos");
  if (direto === 1) return 1;
  const elipse = /^\s*e\b/i.test(pergunta);
  const perguntaAnterior = [...historico].reverse().find((item) => item.papel === "usuario")?.texto || "";
  return elipse && /\b([uú]ltim[ao]|mais recent[ei])\b/i.test(perguntaAnterior) ? 1 : direto;
}

/** Codigo humano curto, nao uma expressao livre do PostgREST. */
export function normalizarCodigoImovel(v: unknown): string | null {
  const valor = texto(v)?.toUpperCase();
  return valor && /^[A-Z0-9][A-Z0-9._/-]{0,39}$/.test(valor) ? valor : null;
}

type ImovelResolvido = { id: string; codigo: string };

/** Resolve o codigo humano dentro da conta autenticada. O modelo nunca
    fornece o id: o codigo e consultado sob o user_id e devolve `null` quando
    nao existe nessa carteira, sem olhar outra conta. */
async function resolverImovelPorCodigo(
  supabase: SupabaseClient,
  userId: string,
  codigo: string,
): Promise<ImovelResolvido | null> {
  const { data, error } = await supabase.from("imoveis").select("id,codigo").eq("user_id", userId).ilike("codigo", codigo).maybeSingle();
  if (error) throw new Error(`Falha ao resolver o codigo do imovel: ${error.message}`);
  return data ? { id: String(data.id), codigo: String(data.codigo || codigo) } : null;
}

/** Codigos humanos dos ids informados, sempre sob o user_id; ids de fora da
    conta simplesmente nao aparecem no mapa. */
async function codigosDosImoveis(
  supabase: SupabaseClient,
  userId: string,
  ids: readonly string[],
): Promise<Map<string, string>> {
  const unicos = [...new Set(ids.filter((id) => !!id))];
  if (!unicos.length) return new Map();
  const { data, error } = await supabase.from("imoveis").select("id,codigo").eq("user_id", userId).in("id", unicos);
  if (error) throw new Error(`Falha ao consultar codigos dos imoveis: ${error.message}`);
  return new Map((data || []).flatMap((row) => (row.codigo ? [[String(row.id), String(row.codigo)] as const] : [])));
}

const SEM_IMOVEL_NA_CARTEIRA = "Nenhum imovel com esse codigo na sua carteira.";

function itemImovel(row: DbImovelRow): ItemImovelAssistente {
  const imovel = fromDbImovel(row);
  return {
    id: imovel.id,
    codigo: imovel.codigo || "Sem codigo",
    endereco: imovel.endereco,
    bairro: imovel.bairro || "",
    status: imovel.status,
    responsavel: imovel.responsavel || "",
    diasSemMovimento: diasSemMovimento(imovel),
  };
}

type MarcoImovel = "angariado" | "publicado" | "locado";

const STATUS_DO_MARCO: Record<MarcoImovel, string> = {
  angariado: "Angariado",
  publicado: "Publicado",
  locado: "Locado",
};

function marcoValido(valor: unknown): MarcoImovel | null {
  return valor === "angariado" || valor === "publicado" || valor === "locado" ? valor : null;
}

function dadosDoMarco(row: DbImovelRow, marco: MarcoImovel) {
  const imovel = fromDbImovel(row);
  const status = STATUS_DO_MARCO[marco];
  const entrada = marcoDoStatus(imovel, status);
  const data = marco === "angariado"
    ? dataAngariadoEfetiva(imovel)
    : marco === "publicado"
      ? dataPublicadoEfetiva(imovel)
      : dataLocadoEfetiva(imovel);
  return {
    data,
    userId: entrada?.userId || null,
    authorName: entrada?.authorName || null,
    source: entrada?.source || null,
  };
}

export interface CacheLeiturasAssistente {
  imoveis?: Promise<DbImovelRow[]>;
  acertos: number;
}

async function todosImoveis(
  supabase: SupabaseClient,
  userId: string,
  cache?: CacheLeiturasAssistente,
) {
  if (cache?.imoveis) {
    cache.acertos += 1;
    return cache.imoveis;
  }
  const leitura = (async () => {
    const { data, error } = await supabase.from("imoveis").select("*").eq("user_id", userId);
    if (error) throw new Error(`Falha ao consultar imoveis: ${error.message}`);
    return (data || []) as DbImovelRow[];
  })();
  if (cache) cache.imoveis = leitura;
  return leitura;
}

async function detalharImovel(
  row: DbImovelRow,
  supabase: SupabaseClient,
  userId: string,
  cache?: CacheLeiturasAssistente,
): Promise<ResultadoFerramenta> {
  const imovel = fromDbImovel(row);
  const itensHistorico = [
    ...(imovel.statusHistory || []).map((x) => ({ data: x.date, tipo: "Status", texto: x.status })),
    ...(imovel.notas || []).map((x) => ({ data: x.data, tipo: "Nota", texto: x.texto })),
    ...(imovel.tentativas || []).map((x) => ({ data: x.data, tipo: "Tentativa", texto: [x.canal, x.resultado, x.observacao].filter(Boolean).join(" - ") })),
  ].sort((a, b) => b.data.localeCompare(a.data)).slice(0, 12);
  const contatos = [
    ...(imovel.notas || []).map((x) => x.data),
    ...(imovel.tentativas || []).map((x) => x.data),
  ].filter(Boolean).sort((a, b) => b.localeCompare(a));
  const carteira = (await todosImoveis(supabase, userId, cache)).map(fromDbImovel);
  const followups = selecionarFollowUp(carteira, todayISO());
  return {
    dados: {
      ...itemImovel(row),
      proprietario: imovel.proprietarioNome || null,
      ultimoContato: contatos[0] || null,
      followUpPendente: followups.elegiveis.some((item) => item.id === imovel.id),
      historico: itensHistorico,
    },
    bloco: { tipo: "historico", titulo: `Historico de ${imovel.codigo || imovel.endereco}`, itens: itensHistorico },
  };
}

export async function executarFerramenta(
  nome: string,
  args: Args,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  perguntaUsuario = "",
  historico: ItemHistoricoAssistente[] = [],
  cache?: CacheLeiturasAssistente,
): Promise<ResultadoFerramenta> {
  if (nome === "buscar_imoveis") {
    let q = supabase.from("imoveis").select("*", { count: "exact" }).eq("user_id", userId);
    const codigo = normalizarCodigoImovel(args.codigo);
    const status = texto(args.status);
    const bairro = texto(args.bairro);
    const responsavel = texto(args.responsavel);
    const termo = texto(args.termo_endereco);
    const dataInicio = texto(args.data_inicio);
    const dataFim = texto(args.data_fim);
    if (codigo) q = q.ilike("codigo", codigo);
    if (status) q = q.eq("status", status);
    if (bairro) q = q.ilike("bairro", padraoIlike(bairro));
    if (responsavel) q = q.ilike("responsavel", padraoIlike(responsavel));
    if (termo) q = q.ilike("endereco", padraoIlike(termo));
    if (dataInicio) q = q.gte("data_angariacao", dataInicio);
    if (dataFim) q = q.lte("data_angariacao", dataFim);
    const colunaOrdenacao = args.ordenar_por === "codigo" ? "codigo" : "data_angariacao";
    q = q.order(colunaOrdenacao, { ascending: args.direcao === "asc", nullsFirst: false });
    const { data, error, count } = await q.limit(limiteConformeIntencao(perguntaUsuario, args.limite, "imoveis"));
    if (error) throw new Error(`Falha ao buscar imoveis: ${error.message}`);
    const itens = ((data || []) as DbImovelRow[]).map(itemImovel);
    return {
      dados: { totalEncontrado: count ?? itens.length, itensRetornados: itens.length, itens },
      bloco: { tipo: "imoveis", titulo: "Imoveis encontrados", itens },
    };
  }

  if (nome === "contar_imoveis") {
    let q = supabase.from("imoveis").select("id", { count: "exact", head: true }).eq("user_id", userId);
    const codigo = normalizarCodigoImovel(args.codigo);
    const status = texto(args.status);
    const bairro = texto(args.bairro);
    const responsavel = texto(args.responsavel);
    const termo = texto(args.termo_endereco);
    const dataInicio = texto(args.data_inicio);
    const dataFim = texto(args.data_fim);
    if (codigo) q = q.ilike("codigo", codigo);
    if (status) q = q.eq("status", status);
    if (bairro) q = q.ilike("bairro", padraoIlike(bairro));
    if (responsavel) q = q.ilike("responsavel", padraoIlike(responsavel));
    if (termo) q = q.ilike("endereco", padraoIlike(termo));
    if (dataInicio) q = q.gte("data_angariacao", dataInicio);
    if (dataFim) q = q.lte("data_angariacao", dataFim);
    const { error, count } = await q;
    if (error) throw new Error(`Falha ao contar imoveis: ${error.message}`);
    return { dados: { totalEncontrado: count ?? 0, itensRetornados: 0 } };
  }

  if (nome === "contar_angariacoes") {
    const hoje = todayISO();
    const mesAtual = currentMonthKey();
    const inicioInformado = texto(args.data_inicio);
    const fimInformado = texto(args.data_fim);
    const inicio = args.periodo === "hoje" ? hoje : args.periodo === "mes_atual" ? primeiroDiaDoMes(mesAtual) : inicioInformado;
    const fim = args.periodo === "hoje" ? hoje : args.periodo === "mes_atual" ? ultimoDiaDoMes(mesAtual) : fimInformado;
    if (!inicio || !fim) return { dados: { totalEncontrado: 0, itensRetornados: 0, erro: "Intervalo de datas invalido." } };
    const totalEncontrado = imoveisAngariadosNoPeriodo((await todosImoveis(supabase, userId, cache)).map(fromDbImovel), inicio, fim).length;
    return { dados: { totalEncontrado, itensRetornados: 0, dataInicio: inicio, dataFim: fim } };
  }

  if (nome === "buscar_marcos_imoveis") {
    const marco = marcoValido(args.marco);
    if (!marco) {
      return { dados: { totalEncontrado: 0, itensRetornados: 0, itens: [], erro: "Marco historico invalido." } };
    }
    const inicio = texto(args.data_inicio);
    const fim = texto(args.data_fim);
    const encontrados = (await todosImoveis(supabase, userId, cache))
      .map((row) => ({ row, marco: dadosDoMarco(row, marco) }))
      .filter((item) => item.marco.data != null)
      .filter((item) => !inicio || item.marco.data! >= inicio)
      .filter((item) => !fim || item.marco.data! <= fim)
      .sort((a, b) => {
        const porData = b.marco.data!.localeCompare(a.marco.data!);
        return porData || String(a.row.codigo || a.row.id).localeCompare(String(b.row.codigo || b.row.id));
      });
    const perguntaQuantitativa = /\b(quantos?|quantidade|total)\b/i.test(perguntaUsuario);
    const semCards = args.somente_contagem === true || perguntaQuantitativa;
    const selecionados = semCards
      ? []
      : encontrados.slice(0, limiteDeMarcoComContexto(perguntaUsuario, args.limite, historico));
    const itens = selecionados.map(({ row, marco: fato }) => ({
      ...itemImovel(row),
      marco,
      marcoEm: fato.data,
      marcoPorUserId: fato.userId,
      marcoPorNome: fato.authorName,
      fonteMarco: fato.source,
    }));
    return {
      dados: {
        marco,
        totalEncontrado: encontrados.length,
        itensRetornados: itens.length,
        dataInicio: inicio,
        dataFim: fim,
        itens,
      },
      bloco: itens.length ? {
        tipo: "imoveis",
        titulo: marco === "angariado" ? "Angariacoes" : marco === "publicado" ? "Publicacoes" : "Locacoes",
        itens,
      } : undefined,
    };
  }

  if (nome === "consultar_imovel") {
    const codigo = normalizarCodigoImovel(args.codigo);
    const id = texto(args.id);
    if (!codigo && !id) return { dados: { encontrado: false, motivo: "Informe um codigo ou id valido." } };
    let q = supabase.from("imoveis").select("*").eq("user_id", userId);
    if (codigo) q = q.ilike("codigo", codigo);
    if (id) q = q.eq("id", id);
    const { data, error } = await q.maybeSingle();
    if (error) throw new Error(`Falha ao consultar imovel: ${error.message}`);
    if (!data) return { dados: { encontrado: false } };
    return detalharImovel(data as DbImovelRow, supabase, userId, cache);
  }

  if (nome === "consultar_entidade_atual") {
    if (!contexto.entidade) return { dados: { encontrado: false, motivo: "Nenhuma entidade esta aberta." } };
    if (contexto.entidade.tipo === "agenda") {
      const { data, error } = await supabase.from("agenda").select("id,title,type,date,hora,done,imovel_id").eq("user_id", userId).eq("id", contexto.entidade.id).maybeSingle();
      if (error) throw new Error(`Falha ao consultar agenda: ${error.message}`);
      const itens = data ? [{ id: data.id, titulo: data.title, tipo: data.type, data: data.date, hora: data.hora || "", concluido: !!data.done, imovelId: data.imovel_id }] : [];
      return { dados: itens[0] || null, bloco: { tipo: "agenda", titulo: "Compromisso aberto", itens } };
    }
    const { data, error } = await supabase.from("imoveis").select("*").eq("user_id", userId).eq("id", contexto.entidade.id).maybeSingle();
    if (error) throw new Error(`Falha ao consultar imovel: ${error.message}`);
    if (!data) return { dados: null };
    return detalharImovel(data as DbImovelRow, supabase, userId, cache);
  }

  if (nome === "buscar_agenda") {
    // Filtro opcional por imovel: o codigo humano e resolvido na conta
    // autenticada e vira filtro em agenda.imovel_id; codigo inexistente
    // devolve vazio, nunca consulta outra conta.
    const codigoImovel = normalizarCodigoImovel(args.codigo_imovel);
    if (texto(args.codigo_imovel) && !codigoImovel) return { dados: { itens: [], erro: "Codigo de imovel invalido." } };
    const imovelFiltro = codigoImovel ? await resolverImovelPorCodigo(supabase, userId, codigoImovel) : null;
    if (codigoImovel && !imovelFiltro) {
      return { dados: { imovel: { codigo: codigoImovel, encontrado: false }, itens: [], motivo: SEM_IMOVEL_NA_CARTEIRA } };
    }
    let q = supabase
      .from("agenda")
      .select("id,title,type,date,hora,done,imovel_id,is_verificacao_disponibilidade,origin,reason_code,completed_at,completion_reason,completion_origin")
      .eq("user_id", userId)
      .order("date", { ascending: true });
    if (imovelFiltro) q = q.eq("imovel_id", imovelFiltro.id);
    const inicio = texto(args.data_inicio);
    const fim = texto(args.data_fim);
    if (inicio) q = q.gte("date", inicio);
    if (fim) q = q.lte("date", fim);
    if (typeof args.concluido === "boolean") q = q.eq("done", args.concluido);
    const { data, error } = await q.limit(limiteConformeIntencao(perguntaUsuario, args.limite, "agenda"));
    if (error) throw new Error(`Falha ao buscar agenda: ${error.message}`);
    // O "por que" de um lembrete de verificacao vem do mesmo rotulo que a
    // Agenda mostra (programado/concluido automaticamente), nunca do titulo.
    const itens = ((data || []) as DbAgendaRow[]).map((x) => {
      const compromisso = fromDbAgenda(x);
      return {
        id: x.id,
        titulo: x.title,
        tipo: x.type,
        data: x.date,
        hora: x.hora || "",
        concluido: !!x.done,
        imovelId: x.imovel_id,
        ...(imovelFiltro ? { codigoImovel: imovelFiltro.codigo } : {}),
        verificacaoDisponibilidade: compromisso.isVerificacaoDisponibilidade,
        automacao: rotuloAutomacaoLembrete(compromisso),
      };
    });
    const titulo = imovelFiltro ? `Agenda de ${imovelFiltro.codigo}` : "Agenda";
    return {
      dados: imovelFiltro ? { imovel: { codigo: imovelFiltro.codigo, encontrado: true }, itens } : itens,
      bloco: { tipo: "agenda", titulo, itens },
    };
  }

  if (nome === "consultar_mensagens_agendadas") {
    // Filtro opcional por imovel, com a mesma disciplina da Agenda: codigo
    // humano resolvido na conta, filtro em mensagens_agendadas.imovel_id.
    const codigoImovel = normalizarCodigoImovel(args.codigo_imovel);
    if (texto(args.codigo_imovel) && !codigoImovel) {
      return { dados: { totalEncontrado: 0, itensRetornados: 0, itens: [], erro: "Codigo de imovel invalido." } };
    }
    const imovelFiltro = codigoImovel ? await resolverImovelPorCodigo(supabase, userId, codigoImovel) : null;
    if (codigoImovel && !imovelFiltro) {
      return { dados: { imovel: { codigo: codigoImovel, encontrado: false }, totalEncontrado: 0, itensRetornados: 0, itens: [], motivo: SEM_IMOVEL_NA_CARTEIRA } };
    }
    let q = supabase
      .from("mensagens_agendadas")
      .select(
        "id,imovel_id,nome_proprietario,mensagem,data_envio,status,tipo,erro,cancelamento_motivo,cancelamento_origem,cancelada_em,reagendada_em,reagendamento_motivo,data_envio_original,imoveis_consultados,consolidada_em_mensagem_id,reservada_para_mensagem_id",
        { count: "exact" },
      )
      .eq("user_id", userId);
    const dataInicio = texto(args.data_inicio);
    const dataFim = texto(args.data_fim);
    const inicio = dataInicio ? inicioDoDiaOperacionalISO(dataInicio) : null;
    const diaDepoisDoFim = dataFim ? addDaysISO(dataFim, 1) : null;
    const fimExclusivo = diaDepoisDoFim ? inicioDoDiaOperacionalISO(diaDepoisDoFim) : null;
    const status = texto(args.status);
    if ((dataInicio && !inicio) || (dataFim && !fimExclusivo)) {
      return { dados: { totalEncontrado: 0, itensRetornados: 0, itens: [], erro: "Intervalo de datas invalido." } };
    }
    if (status && !["agendada", "processando", "enviada", "erro", "cancelada"].includes(status)) {
      return { dados: { totalEncontrado: 0, itensRetornados: 0, itens: [], erro: "Status de mensagem invalido." } };
    }
    if (imovelFiltro) q = q.eq("imovel_id", imovelFiltro.id);
    if (inicio) q = q.gte("data_envio", inicio);
    if (fimExclusivo) q = q.lt("data_envio", fimExclusivo);
    if (status) q = q.eq("status", status);
    if (args.somente_futuras === true) q = q.gte("data_envio", agoraISOString());
    q = q.order("data_envio", { ascending: args.ordem !== "desc" });
    const { data, error, count } = await q.limit(limiteConformeIntencao(perguntaUsuario, args.limite, "mensagens"));
    if (error) throw new Error(`Falha ao consultar mensagens agendadas: ${error.message}`);
    // O que aconteceu com cada mensagem vem dos campos estruturados, pelo
    // mesmo módulo que a tela usa; o assistente explica, nunca infere pelo
    // texto nem executa nada. Os codigos humanos (do imovel da linha e dos
    // imoveis consultados pela mensagem conjunta) substituem qualquer UUID.
    const linhas = (data || []) as DbMensagemAgendada[];
    const codigos = await codigosDosImoveis(
      supabase,
      userId,
      linhas.flatMap((item) => [item.imovel_id || "", ...(item.imoveis_consultados || [])]),
    );
    const codigoDoImovel = (id: string) => codigos.get(id) ?? null;
    const itens = linhas.map((item) => {
      const mensagem = fromDbMensagem(item);
      const explicacao = explicarMensagemAgendada(mensagem, { codigoDoImovel });
      return {
        id: item.id,
        imovelId: item.imovel_id,
        codigoImovel: item.imovel_id ? codigoDoImovel(item.imovel_id) : null,
        nomeProprietario: item.nome_proprietario || "Proprietario nao informado",
        resumoMensagem: String(item.mensagem || "").trim().slice(0, 160),
        dataEnvio: item.data_envio,
        status: item.status,
        tipo: mensagem.tipo,
        situacao: explicacao.rotulo,
        explicacao: explicacao.detalhes.join(" "),
        imoveisConsultados: explicacao.imoveisConsultados,
        incluidaEmOutraMensagem: explicacao.incluidaEmOutraMensagem,
        reprogramada: explicacao.reprogramada,
      };
    });
    return {
      dados: {
        ...(imovelFiltro ? { imovel: { codigo: imovelFiltro.codigo, encontrado: true } } : {}),
        totalEncontrado: count ?? itens.length,
        itensRetornados: itens.length,
        itens,
      },
      bloco: itens.length ? { tipo: "mensagens_agendadas", titulo: imovelFiltro ? `Mensagens de ${imovelFiltro.codigo}` : "Mensagens agendadas", itens } : undefined,
    };
  }

  if (nome === "buscar_followups") {
    const referencia = resolverReferenciaImovelHistorico(perguntaUsuario, historico);
    const alvo = resolverAlvoFollowUp(args.escopo, contexto, perguntaUsuario, referencia);
    if (alvo.tipo === "referencia_ambigua") {
      return {
        dados: {
          escopo: "referencia",
          encontrado: false,
          referenciaAmbigua: true,
          candidatos: alvo.candidatos.map((item) => item.codigo),
          motivo: "Nao foi possivel determinar com seguranca qual imovel foi referido. Peca o codigo ao usuario.",
        },
      };
    }
    if (alvo.tipo === "entidade_atual" || alvo.tipo === "referencia") {
      const escopo = alvo.tipo === "entidade_atual" ? "entidade_atual" : "referencia";
      if (contexto.superficie !== "drawer" && contexto.superficie !== "modal") {
        if (alvo.tipo === "entidade_atual") {
          return { dados: { escopo, encontrado: false, motivo: "Nenhum imovel esta aberto." } };
        }
      }
      if (alvo.tipo === "entidade_atual" && contexto.entidade?.tipo !== "imovel") {
        return { dados: { escopo, encontrado: false, motivo: "A entidade aberta nao e um imovel." } };
      }
      let consulta = supabase.from("imoveis").select("*").eq("user_id", userId);
      if (alvo.tipo === "entidade_atual") consulta = consulta.eq("id", contexto.entidade!.id);
      else if (alvo.referencia.id) consulta = consulta.eq("id", alvo.referencia.id);
      else consulta = consulta.ilike("codigo", alvo.referencia.codigo);
      const { data, error } = await consulta.maybeSingle();
      if (error) throw new Error(`Falha ao consultar follow-up do imovel: ${error.message}`);
      if (!data) return { dados: { escopo, encontrado: false } };
      const rows = await todosImoveis(supabase, userId, cache);
      const selecao = selecionarFollowUp(rows.map(fromDbImovel), todayISO());
      const imovel = fromDbImovel(data as DbImovelRow);
      const elegivel = selecao.elegiveis.some((item) => item.id === imovel.id);
      const exclusao = selecao.excluidos.find((item) => item.imovel.id === imovel.id);
      return {
        dados: {
          escopo,
          encontrado: true,
          followUpPendente: elegivel,
          item: itemImovel(data as DbImovelRow),
          motivo: elegivel ? selecao.sinais[imovel.id] || "Imovel elegivel conforme a cadencia de follow-up." : exclusao ? textoMotivoExclusao(exclusao.motivo) : "O status atual nao entra na fila de follow-up.",
          detalhe: exclusao?.detalhe || null,
        },
      };
    }
    const rows = await todosImoveis(supabase, userId, cache);
    const selecao = selecionarFollowUp(rows.map(fromDbImovel), todayISO());
    const rowsPorId = new Map(rows.map((row) => [row.id, row]));
    const intencao = intencaoGlobalFollowUp(perguntaUsuario);
    const totalElegiveis = selecao.elegiveis.length;
    const totalFilaHoje = Math.min(totalElegiveis, selecao.limite);
    const limiteExibicao = intencao === "quantidade_hoje"
      ? 0
      : intencao === "fila_hoje"
        ? Math.min(totalFilaHoje, limite(args.limite))
        : limite(args.limite);
    const itens = selecao.elegiveis.slice(0, limiteExibicao).flatMap((imovel) => {
      const row = rowsPorId.get(imovel.id);
      return row ? [itemImovel(row)] : [];
    });
    return {
      dados: {
        escopo: "global",
        intencao,
        totalElegiveis,
        totalEncontrado: totalElegiveis,
        limiteHoje: selecao.limite,
        totalFilaHoje,
        itensRetornados: itens.length,
        itens,
      },
      bloco: itens.length ? {
        tipo: "imoveis",
        titulo: intencao === "elegiveis" ? "Imoveis elegiveis para follow-up" : "Fila de follow-up de hoje",
        itens,
      } : undefined,
    };
  }

  if (nome === "buscar_conversas_respondidas") {
    const conversas = conversasDosImoveis(
      (await todosImoveis(supabase, userId, cache)).map(fromDbImovel),
      todayISO(),
    ).filter((conversa) => conversa.emAndamento);
    const aguardando = args.somente_aguardando_corretor === true;
    const candidatas = aguardando
      ? conversas.filter((conversa) => conversa.ultima.direcao === "recebida")
      : conversas;
    const itens: ItemConversaRespondidaAssistente[] = candidatas
      .slice(0, limite(args.limite))
      .flatMap((conversa) => {
        const ultimaResposta = [...conversa.mensagens]
          .reverse()
          .find((mensagem) => mensagem.direcao === "recebida");
        if (!ultimaResposta) return [];
        return [{
          imovelId: conversa.imovel.id,
          codigo: conversa.imovel.codigo || "Sem código",
          proprietario: conversa.imovel.proprietarioNome || "Proprietário não informado",
          status: conversa.imovel.status,
          ultimaResposta: ultimaResposta.texto.trim().slice(0, 200) || "Conteúdo sem texto",
          ultimaRespostaEm: ultimaResposta.data,
          aguardandoCorretor: conversa.ultima.direcao === "recebida",
          naoLidas: conversa.naoLidas,
          rascunhoDisponivel: !ultimaResposta.soMidia && !!ultimaResposta.texto.trim(),
        }];
      });
    return {
      dados: {
        totalEncontrado: candidatas.length,
        itensRetornados: itens.length,
        somenteAguardandoCorretor: aguardando,
        itens,
      },
      bloco: itens.length ? {
        tipo: "conversas_respondidas",
        titulo: aguardando ? "Proprietários aguardando sua resposta" : "Proprietários que responderam",
        itens,
      } : undefined,
    };
  }

  if (nome === "buscar_estagnados") {
    const itens = (await todosImoveis(supabase, userId, cache)).filter((x) => isStale(fromDbImovel(x))).map(itemImovel).sort((a, b) => (b.diasSemMovimento || 0) - (a.diasSemMovimento || 0)).slice(0, limiteConformeIntencao(perguntaUsuario, args.limite, "estagnados"));
    return { dados: itens, bloco: { tipo: "imoveis", titulo: "Imoveis estagnados", itens } };
  }

  if (nome === "consultar_foco_do_dia") {
    const [rows, agendaResultado, configResultado] = await Promise.all([
      todosImoveis(supabase, userId, cache),
      supabase.from("agenda").select("*").eq("user_id", userId),
      supabase.from("user_config").select("origens_extras").eq("user_id", userId).maybeSingle(),
    ]);
    if (agendaResultado.error) throw new Error(`Falha ao consultar agenda para o foco: ${agendaResultado.error.message}`);
    if (configResultado.error) throw new Error(`Falha ao consultar configuracao para o foco: ${configResultado.error.message}`);
    const origensExtras = Array.isArray(configResultado.data?.origens_extras)
      ? configResultado.data.origens_extras.filter((origem): origem is string => typeof origem === "string" && origem.trim() !== "")
      : [];
    const foco = focoInteligenteDoDia(
      rows.map(fromDbImovel),
      ((agendaResultado.data || []) as DbAgendaRow[]).map(fromDbAgenda),
      origensExtras,
      todayISO(),
    );
    const acoes = foco.acoes.slice(0, limiteConformeIntencao(perguntaUsuario, args.limite, "foco"));
    return {
      dados: {
        totalEncontrado: foco.totalAcoes,
        itensRetornados: acoes.length,
        respostasPendentes: foco.respostasPendentes,
        compromissosVencidos: foco.compromissosVencidos,
        compromissosHoje: foco.compromissosHoje,
        imoveisParados: foco.imoveisParados,
        acoes,
      },
    };
  }

  if (nome === "obter_metricas") {
    const rows = await todosImoveis(supabase, userId, cache);
    const { data: config, error } = await supabase.from("user_config").select("comissao_percent").eq("user_id", userId).maybeSingle();
    if (error) throw new Error(`Falha ao consultar configuracao: ${error.message}`);
    const kpis = kpisDashboard(rows.map(fromDbImovel), Number(config?.comissao_percent) || 0);
    const itens = [
      { rotulo: "Contatos no mes", valor: String(kpis.contatosThisMonth) },
      { rotulo: "Angariacoes no mes", valor: String(kpis.angariacoesThisMonth) },
      { rotulo: "Locados no mes", valor: String(kpis.locadosThisMonth) },
      { rotulo: "Em andamento", valor: String(kpis.emAndamento) },
    ];
    return { dados: { ...kpis, overall: undefined }, bloco: { tipo: "metricas", titulo: "Indicadores da carteira", itens } };
  }

  if (nome === "consultar_mercado_comparaveis") {
    const bairro = texto(args.bairro);
    const cidade = texto(args.cidade);
    const tipo = texto(args.tipo);
    const quartos = Number.isInteger(args.quartos) ? Number(args.quartos) : null;
    const lim = limite(args.limite);

    let consulta = supabase
      .from("comparaveis_mercado")
      .select("titulo,tipo,bairro,cidade,quartos,area_m2,valor_anunciado,valor_condominio,portal,ultimo_visto_em")
      .eq("user_id", userId)
      .order("ultimo_visto_em", { ascending: false })
      .limit(100);
    if (bairro) consulta = consulta.ilike("bairro", padraoIlike(bairro));
    if (cidade) consulta = consulta.ilike("cidade", padraoIlike(cidade));
    if (tipo) consulta = consulta.ilike("tipo", padraoIlike(tipo));
    if (quartos !== null) consulta = consulta.eq("quartos", quartos);

    const { data, error } = await consulta;
    if (error) throw new Error(`Falha ao consultar comparaveis de mercado: ${error.message}`);
    const linhas = (data || []) as Array<{
      titulo: string | null;
      tipo: string | null;
      bairro: string | null;
      cidade: string | null;
      quartos: number | null;
      area_m2: number | string | null;
      valor_anunciado: number | string | null;
      valor_condominio: number | string | null;
      portal: string | null;
      ultimo_visto_em: string | null;
    }>;
    const valores = linhas
      .map((l) => Number(l.valor_anunciado))
      .filter((v) => Number.isFinite(v) && v > 0)
      .sort((a, b) => a - b);

    if (valores.length === 0) {
      return {
        dados: {
          totalEncontrado: 0,
          filtros: { bairro, cidade, tipo, quartos },
          aviso: "Nenhum comparavel de mercado salvo corresponde a esses filtros na sua conta.",
        },
      };
    }

    const meio = Math.floor(valores.length / 2);
    const mediana = valores.length % 2 ? valores[meio] : Math.round((valores[meio - 1] + valores[meio]) / 2);
    const minimo = valores[0];
    const maximo = valores[valores.length - 1];
    const fmt = (n: number) => `R$ ${Math.round(n).toLocaleString("pt-BR")}`;

    return {
      dados: {
        totalEncontrado: linhas.length,
        totalComValor: valores.length,
        filtros: { bairro, cidade, tipo, quartos },
        medianaValorAnunciado: mediana,
        minimoValorAnunciado: minimo,
        maximoValorAnunciado: maximo,
        amostras: linhas.slice(0, lim).map((l) => ({
          titulo: l.titulo,
          tipo: l.tipo,
          bairro: l.bairro,
          cidade: l.cidade,
          quartos: l.quartos,
          areaM2: l.area_m2 == null ? null : Number(l.area_m2),
          valorAnunciado: l.valor_anunciado == null ? null : Number(l.valor_anunciado),
          valorCondominio: l.valor_condominio == null ? null : Number(l.valor_condominio),
          portal: l.portal,
        })),
      },
      bloco: {
        tipo: "metricas",
        titulo: `Comparáveis de mercado${bairro ? ` — ${bairro}` : ""}`,
        itens: [
          { rotulo: "Comparáveis encontrados", valor: String(linhas.length) },
          { rotulo: "Mediana anunciada", valor: fmt(mediana) },
          { rotulo: "Mínimo anunciado", valor: fmt(minimo) },
          { rotulo: "Máximo anunciado", valor: fmt(maximo) },
        ],
      },
    };
  }

  if (nome === "fazer_avaliacao_rapida") {
    const finalidade: FinalidadeAvaliacao = args.finalidade === "venda" ? "venda" : "locacao";
    const codigoSolicitado = texto(args.codigo_imovel);
    const codigoNormalizado = codigoSolicitado ? normalizarCodigoImovel(codigoSolicitado) : null;
    if (codigoSolicitado && !codigoNormalizado) {
      return { dados: { erro: "Codigo de imovel invalido." } };
    }

    const rows = await todosImoveis(supabase, userId, cache);
    const imoveis = rows.map(fromDbImovel);

    const imovelAlvo = codigoNormalizado
      ? imoveis.find((item) => (item.codigo || "").toUpperCase() === codigoNormalizado) ?? null
      : null;
    if (codigoNormalizado && !imovelAlvo) {
      return {
        dados: {
          imovel: { codigo: codigoNormalizado, encontrado: false },
          motivo: SEM_IMOVEL_NA_CARTEIRA,
        },
      };
    }

    const baseImovel = imovelAlvo ? entradaDeImovel(imovelAlvo, finalidade) : {};
    const numPositivo = (v: unknown) => (typeof v === "number" && Number.isFinite(v) && v > 0 ? v : null);
    const intNaoNeg = (v: unknown) => (typeof v === "number" && Number.isInteger(v) && v >= 0 ? v : null);

    let cidade = texto(args.cidade) ?? baseImovel.cidade ?? null;
    let estado = normalizarUf(texto(args.estado) ?? baseImovel.estado ?? "");
    if (!cidade || !ufValida(estado)) {
      const { data: config } = await supabase
        .from("user_config")
        .select("cidade_padrao,uf_padrao")
        .eq("user_id", userId)
        .maybeSingle();
      const padrao = resolverCidadePadrao(
        config ? { cidadePadrao: config.cidade_padrao, ufPadrao: config.uf_padrao } : null,
        imoveis,
      );
      if (padrao.origem !== "nenhuma") {
        if (!cidade) cidade = padrao.cidade;
        if (!ufValida(estado)) estado = padrao.uf;
      }
    }

    const tipo = texto(args.tipo) ?? baseImovel.tipo ?? null;
    const areaM2 = numPositivo(args.area_m2) ?? (baseImovel.areaM2 && baseImovel.areaM2 > 0 ? baseImovel.areaM2 : null);
    const areaTotalM2 = numPositivo(args.area_total_m2) ?? baseImovel.areaTotalM2 ?? null;
    const bairro = texto(args.bairro) ?? baseImovel.bairro ?? null;
    const endereco = texto(args.endereco) ?? baseImovel.endereco ?? bairro ?? "";
    const quartos = intNaoNeg(args.quartos) ?? baseImovel.quartos ?? 0;
    const banheiros = intNaoNeg(args.banheiros) ?? baseImovel.banheiros ?? null;
    const vagas = intNaoNeg(args.vagas) ?? baseImovel.vagas ?? 0;
    const conservacao: ConservacaoAvaliacao =
      args.conservacao === "Regular" || args.conservacao === "Excelente" ? args.conservacao : "Bom";
    const idsDiferenciaisValidos = new Set<string>(DIFERENCIAIS_AVALIACAO.map((d) => d.id));
    const diferenciais = Array.isArray(args.diferenciais)
      ? args.diferenciais.filter((d): d is DiferencialAvaliacao => typeof d === "string" && idsDiferenciaisValidos.has(d))
      : [];
    const valorProprietario =
      numPositivo(args.valor_proprietario)
      ?? (imovelAlvo && (imovelAlvo.valorAluguel || 0) > 0 && finalidade === "locacao" ? Number(imovelAlvo.valorAluguel) : null);

    const camposFaltando: string[] = [];
    if (!tipo) camposFaltando.push("tipo do imóvel");
    if (!areaM2) camposFaltando.push("área útil em m²");
    if (!cidade) camposFaltando.push("cidade");
    if (!ufValida(estado)) camposFaltando.push("estado (UF)");
    if (camposFaltando.length > 0) {
      return {
        dados: {
          dadosInsuficientes: true,
          camposFaltando,
          aviso: `Faltam dados mínimos para rodar a Avaliação Rápida: ${camposFaltando.join(", ")}.`,
        },
      };
    }

    const entrada: EntradaAvaliacao = {
      imovelId: imovelAlvo?.id ?? null,
      finalidade,
      endereco,
      bairro,
      cidade,
      estado,
      edificio: baseImovel.edificio ?? null,
      tipo: tipo!,
      areaM2: areaM2!,
      areaTotalM2,
      quartos,
      banheiros,
      vagas,
      conservacao,
      diferenciais,
      latitude: baseImovel.latitude ?? null,
      longitude: baseImovel.longitude ?? null,
    };

    const internos = await internalComparablesProvider.buscar(entrada, { imoveis });
    const externos = await carregarComparaveisMercadoComCliente(supabase, userId, entrada);
    const resultado = avaliarImovel(entrada, [...internos, ...externos], todayISO());
    const comparacao = compararPretensao(valorProprietario, resultado.valorRecomendado);
    const mensagemProprietario = montarMensagemAjustePreco({
      nomeProprietario: imovelAlvo?.proprietarioNome ?? null,
      codigoImovel: imovelAlvo?.codigo ?? null,
      bairro: entrada.bairro ?? null,
      tipo: entrada.tipo,
      valorAtual: valorProprietario,
      valorMinimo: resultado.valorMinimo,
      valorRecomendado: resultado.valorRecomendado,
      valorMaximo: resultado.valorMaximo,
      comparaveisUsados: resultado.comparaveis.length,
      direcao: comparacao?.direcao ?? null,
      percentual: comparacao?.percentual ?? null,
    });
    const fmt = (n: number) => `R$ ${Math.round(n).toLocaleString("pt-BR")}`;

    const itensBloco = resultado.valorRecomendado != null
      ? [
          { rotulo: "Valor recomendado", valor: fmt(resultado.valorRecomendado) },
          {
            rotulo: "Faixa sugerida",
            valor: `${fmt(resultado.valorMinimo ?? resultado.valorRecomendado)} a ${fmt(resultado.valorMaximo ?? resultado.valorRecomendado)}`,
          },
          { rotulo: "Confiança", valor: `${resultado.nivelConfianca} (${resultado.scoreConfianca}/100)` },
          { rotulo: "Comparáveis usados", valor: String(resultado.comparaveis.length) },
          ...(comparacao && valorProprietario
            ? [{
                rotulo: "Pretensão vs. mercado",
                valor: `${fmt(valorProprietario)} (${comparacao.direcao === "alinhada" ? "alinhada" : `${comparacao.percentual}% ${comparacao.direcao}`})`,
              }]
            : []),
        ]
      : [
          { rotulo: "Situação", valor: "Dados insuficientes" },
          { rotulo: "Comparáveis candidatos", valor: String(resultado.metodologia.comparaveisCandidatos) },
        ];

    return {
      dados: {
        ...(imovelAlvo ? { imovel: { codigo: imovelAlvo.codigo, endereco: imovelAlvo.endereco, bairro: imovelAlvo.bairro } } : {}),
        entrada: {
          finalidade: entrada.finalidade,
          tipo: entrada.tipo,
          bairro: entrada.bairro,
          cidade: entrada.cidade,
          estado: entrada.estado,
          areaM2: entrada.areaM2,
          quartos: entrada.quartos,
          vagas: entrada.vagas,
          conservacao: entrada.conservacao,
          diferenciais: entrada.diferenciais,
        },
        situacao: resultado.situacao,
        valorMinimo: resultado.valorMinimo,
        valorRecomendado: resultado.valorRecomendado,
        valorMaximo: resultado.valorMaximo,
        nivelConfianca: resultado.nivelConfianca,
        scoreConfianca: resultado.scoreConfianca,
        estrategias: resultado.estrategias,
        valorProprietario,
        comparacaoPretensao: comparacao,
        mensagemProprietario,
        explicacao: resultado.explicacao,
        metodologia: {
          modoAmostra: resultado.metodologia.modoAmostra,
          comparaveisCandidatos: resultado.metodologia.comparaveisCandidatos,
          comparaveisAprovados: resultado.metodologia.comparaveisAprovados,
          comparaveisLocaisAprovados: resultado.metodologia.comparaveisLocaisAprovados,
          medianaValorM2: resultado.metodologia.medianaValorM2,
        },
        comparaveisUsados: resultado.comparaveis.slice(0, 6).map((c) => ({
          origem: c.origem,
          codigoOuPortal: c.codigo ?? null,
          bairro: c.bairro ?? null,
          tipo: c.tipo,
          areaM2: c.areaM2 ?? null,
          quartos: c.quartos ?? null,
          vagas: c.vagas ?? null,
          valorAnunciado: c.valorAnunciado,
          valorAjustado: c.valorAjustado,
          similaridade: c.similaridade,
        })),
      },
      bloco: {
        tipo: "avaliacao_rapida",
        titulo: `Avaliação Rápida${imovelAlvo ? ` — ${imovelAlvo.codigo}` : bairro ? ` — ${bairro}` : ""}`,
        itens: itensBloco,
        avaliacao: {
          entrada,
          resultado,
          valorProprietario,
          imovelId: imovelAlvo?.id ?? null,
          codigoImovel: imovelAlvo?.codigo ?? null,
          mensagemProprietario,
        },
      },
    };
  }

  if (nome === "consultar_imoveis_encalhados") {
    const diasMinimos = typeof args.dias_minimos === "number" && Number.isInteger(args.dias_minimos) && args.dias_minimos >= 1
      ? Math.min(365, args.dias_minimos)
      : 30;
    const lim = limite(args.limite);

    const rows = await todosImoveis(supabase, userId, cache);
    const imoveis = rows.map(fromDbImovel);
    const { data: config } = await supabase
      .from("user_config")
      .select("cidade_padrao,uf_padrao")
      .eq("user_id", userId)
      .maybeSingle();
    const padrao = resolverCidadePadrao(
      config ? { cidadePadrao: config.cidade_padrao, ufPadrao: config.uf_padrao } : null,
      imoveis,
    );

    const { data: comparaveisRows, error: erroComp } = await supabase
      .from("comparaveis_mercado")
      .select("id, portal, id_externo, url, url_canonica, fingerprint_forte, titulo, tipo, endereco, bairro, cidade, estado, cidade_chave, regiao, area_m2, area_privativa_m2, area_total_m2, quartos, banheiros, vagas, valor_anunciado, publicado_em, primeiro_visto_em, ultimo_visto_em, status_anuncio")
      .eq("user_id", userId)
      .eq("finalidade", "locacao")
      .order("ultimo_visto_em", { ascending: false })
      .limit(500);
    if (erroComp) throw new Error(`Falha ao consultar comparaveis de mercado: ${erroComp.message}`);

    const comparaveisExternos = mapearComparaveisMercado(
      (comparaveisRows || []) as Parameters<typeof mapearComparaveisMercado>[0],
    );
    const analise = analisarImoveisEncalhados(imoveis, comparaveisExternos, {
      diasMinimos,
      hoje: todayISO(),
      cidadePadrao: padrao.origem !== "nenhuma" ? padrao.cidade : null,
      ufPadrao: padrao.origem !== "nenhuma" ? padrao.uf : null,
    });

    const selecionados = analise.itens.slice(0, lim);
    const blocoItens: ItemImovelAssistente[] = selecionados.map((item) => ({
      id: item.imovelId,
      codigo: item.codigo,
      endereco: item.endereco,
      bairro: item.bairro,
      status: item.situacaoPreco === "acima_mercado" && item.percentualDesvio != null
        ? `Publicado (+${item.percentualDesvio}% acima)`
        : item.situacaoPreco === "alinhado"
          ? "Publicado (preço alinhado)"
          : "Publicado",
      responsavel: item.proprietario || "Sem proprietário",
      diasSemMovimento: item.diasPublicado,
    }));

    return {
      dados: {
        diasMinimos: analise.diasMinimos,
        totalPublicadosAtivos: analise.totalPublicadosAtivos,
        totalEncalhados: analise.totalEncalhados,
        totalAcimaMercado: analise.totalAcimaMercado,
        totalAlinhados: analise.totalAlinhados,
        totalSemReferencia: analise.totalSemReferencia,
        itens: selecionados,
      },
      bloco: blocoItens.length
        ? {
            tipo: "imoveis",
            titulo: `Imóveis publicados há ${diasMinimos}+ dias (${analise.totalEncalhados})`,
            itens: blocoItens,
          }
        : undefined,
    };
  }

  if (nome === "consultar_radar_oportunidades") {
    const modo =
      args.modo === "endereco_completo" || args.modo === "olx_proprietario"
        ? args.modo
        : "ambos";
    const bairroFiltro = texto(args.bairro);
    const bairroChave = bairroFiltro ? chaveNormalizada(bairroFiltro) : null;
    const portalFiltro = texto(args.portal);
    const somenteNaoVistos = args.somente_nao_vistos === true;
    const excluirPipeline = args.excluir_ja_no_pipeline !== false;
    const diasRecentes =
      typeof args.dias_recentes === "number" && Number.isInteger(args.dias_recentes) && args.dias_recentes >= 1
        ? Math.min(90, args.dias_recentes)
        : 14;
    const dataCorteDia = addDaysISO(todayISO(), -diasRecentes);
    const dataCorteIso = dataCorteDia ? inicioDoDiaOperacionalISO(dataCorteDia) : null;
    const lim = limite(args.limite);

    let consulta = supabase
      .from("radar_anuncios")
      .select("id,portal,id_externo,url,dados,visto,encontrado_em")
      .eq("user_id", userId)
      .order("encontrado_em", { ascending: false })
      .limit(500);
    if (dataCorteIso) consulta = consulta.gte("encontrado_em", dataCorteIso);
    if (portalFiltro) consulta = consulta.eq("portal", portalFiltro);
    if (somenteNaoVistos) consulta = consulta.eq("visto", false);

    const { data, error } = await consulta;
    if (error) throw new Error(`Falha ao consultar anuncios do Radar: ${error.message}`);

    const imoveisCarteira = excluirPipeline
      ? (await todosImoveis(supabase, userId, cache)).map(fromDbImovel)
      : [];
    const urlsPipeline = excluirPipeline ? urlsDosImoveis(imoveisCarteira) : new Set<string>();

    const vistosChave = new Set<string>();
    const candidatos: Array<{ item: ItemAnuncioRadarAssistente; prioridade: number }> = [];

    for (const row of (data || []) as Array<{
      id: string;
      portal: string;
      id_externo: string;
      url: string;
      dados: Partial<AnuncioCentralAngariacao> | null;
      visto: boolean | null;
      encontrado_em: string;
    }>) {
      const chave = `${row.portal}:${row.id_externo}`;
      if (vistosChave.has(chave)) continue;
      vistosChave.add(chave);

      const dados = row.dados || {};
      const url = String(row.url || dados.url || "").trim();
      if (!url) continue;

      const bairroAnuncio = dados.bairro ? String(dados.bairro).trim() : null;
      const enderecoAnuncio = dados.endereco ? String(dados.endereco).trim() : null;
      if (excluirPipeline) {
        const repeticao = situacaoRepeticaoCentral(
          {
            url,
            titulo: String(dados.titulo || ""),
            descricao: dados.descricao ?? null,
            endereco: enderecoAnuncio,
            cidade: dados.cidade ?? null,
          },
          imoveisCarteira,
          urlsPipeline,
        );
        if (repeticao.ocultar) continue;
      }
      if (bairroChave) {
        const alvoBairro = chaveNormalizada([bairroAnuncio, enderecoAnuncio, dados.titulo].filter(Boolean).join(" "));
        if (!alvoBairro.includes(bairroChave)) continue;
      }

      const qualidadeLoc = qualidadeLocalizacaoRadar({
        endereco: enderecoAnuncio,
        bairro: bairroAnuncio,
        cidade: dados.cidade ?? null,
        descricao: dados.descricao ?? null,
      });
      const enderecoCompleto = qualidadeLoc.categoria === "logradouro_numero";
      const diretoProprietario =
        row.portal === "olx"
        && dados.anunciante === "proprietario"
        && classificarRelevanciaRadarOlx(dados.titulo).classe !== "parece_quarto";

      const entra =
        modo === "endereco_completo"
          ? enderecoCompleto
          : modo === "olx_proprietario"
            ? diretoProprietario
            : enderecoCompleto || diretoProprietario;
      if (!entra) continue;

      const precoNum = typeof dados.preco === "number" && Number.isFinite(dados.preco) && dados.preco > 0
        ? dados.preco
        : null;
      const quartosNum = typeof dados.quartos === "number" && Number.isInteger(dados.quartos)
        ? dados.quartos
        : null;
      const areaNum = typeof dados.areaM2 === "number" && Number.isFinite(dados.areaM2) && dados.areaM2 > 0
        ? dados.areaM2
        : null;

      // Prioridade: 0 = OLX proprietário + endereço completo, 1 = OLX proprietário, 2 = endereço completo;
      // dentro do mesmo grupo, não vistos vêm antes e mais recentes primeiro.
      const grupo = diretoProprietario && enderecoCompleto ? 0 : diretoProprietario ? 1 : 2;
      const prioridade = grupo * 2 + (row.visto ? 1 : 0);

      candidatos.push({
        prioridade,
        item: {
          id: row.id,
          portal: row.portal,
          portalRotulo: rotuloPortal(row.portal as AnuncioCentralAngariacao["portal"]),
          titulo: String(dados.titulo || "Anúncio sem título").trim(),
          descricao: typeof dados.descricao === "string" && dados.descricao.trim() ? dados.descricao.trim().slice(0, 400) : null,
          tipo: typeof dados.tipo === "string" && dados.tipo.trim() ? dados.tipo.trim() : null,
          endereco: enderecoAnuncio,
          bairro: bairroAnuncio,
          cidade: typeof dados.cidade === "string" && dados.cidade.trim() ? dados.cidade.trim() : null,
          estado: typeof dados.estado === "string" && dados.estado.trim() ? dados.estado.trim() : null,
          preco: precoNum,
          quartos: quartosNum,
          areaM2: areaNum,
          url,
          imagem: typeof dados.imagem === "string" && dados.imagem.trim() ? dados.imagem.trim() : null,
          diretoProprietario,
          enderecoCompleto,
          visto: Boolean(row.visto),
          encontradoEm: row.encontrado_em,
        },
      });
    }

    candidatos.sort((a, b) => a.prioridade - b.prioridade || b.item.encontradoEm.localeCompare(a.item.encontradoEm));

    const totalOlxProprietario = candidatos.filter((c) => c.item.diretoProprietario).length;
    const totalEnderecoCompleto = candidatos.filter((c) => c.item.enderecoCompleto).length;

    let selecionados: ItemAnuncioRadarAssistente[];
    if (modo === "ambos" && totalOlxProprietario > 0 && totalEnderecoCompleto > 0) {
      const cotaProp = Math.ceil(lim / 2);
      const cotaEnd = lim - cotaProp;
      const grupoProp = candidatos.filter((c) => c.item.diretoProprietario).map((c) => c.item);
      const grupoEnd = candidatos.filter((c) => c.item.enderecoCompleto && !c.item.diretoProprietario).map((c) => c.item);
      const escolhidos = [...grupoProp.slice(0, cotaProp), ...grupoEnd.slice(0, cotaEnd)];
      const idsEscolhidos = new Set(escolhidos.map((i) => i.id));
      for (const c of candidatos) {
        if (escolhidos.length >= lim) break;
        if (!idsEscolhidos.has(c.item.id)) {
          escolhidos.push(c.item);
          idsEscolhidos.add(c.item.id);
        }
      }
      selecionados = escolhidos;
    } else {
      selecionados = candidatos.slice(0, lim).map((c) => c.item);
    }
    const itens = selecionados;

    const tituloBloco =
      modo === "olx_proprietario"
        ? `Radar · OLX direto com proprietário (${candidatos.length})`
        : modo === "endereco_completo"
          ? `Radar · Endereço completo (${candidatos.length})`
          : `Oportunidades do Radar · últimos ${diasRecentes} dias (${candidatos.length})`;

    return {
      dados: {
        modo,
        diasRecentes,
        filtros: { bairro: bairroFiltro, portal: portalFiltro, somenteNaoVistos, excluirPipeline, diasRecentes },
        totalEncontrado: candidatos.length,
        totalOlxProprietario,
        totalEnderecoCompleto,
        itensRetornados: itens.length,
        itens,
      },
      bloco: itens.length
        ? {
            tipo: "anuncios_radar",
            titulo: tituloBloco,
            itens,
          }
        : undefined,
    };
  }

  if (nome === "consultar_metas_e_repasses") {
    const mesInformado = texto(args.mes);
    const mes = mesInformado && /^\d{4}-\d{2}$/.test(mesInformado) ? mesInformado : currentMonthKey();
    const statusRepasse =
      args.status_repasse === "pendente" || args.status_repasse === "recebido"
        ? args.status_repasse
        : "todos";

    const [rowsImoveis, metaRes, configRes, repassesRes] = await Promise.all([
      todosImoveis(supabase, userId, cache),
      supabase
        .from("metas")
        .select("month_key,angariacoes,locados,comissao,faturamento")
        .eq("user_id", userId)
        .eq("month_key", mes)
        .maybeSingle(),
      supabase
        .from("user_config")
        .select("comissao_percent")
        .eq("user_id", userId)
        .maybeSingle(),
      supabase
        .from("repasses")
        .select("id,imovel_id,primeiro_vencimento,data_prevista,status,valor_previsto,data_recebimento,valor_recebido")
        .eq("user_id", userId)
        .neq("status", "cancelado")
        .order("data_prevista", { ascending: true })
        .limit(100),
    ]);

    if (metaRes.error) throw new Error(`Falha ao consultar metas: ${metaRes.error.message}`);
    if (configRes.error) throw new Error(`Falha ao consultar configuracao: ${configRes.error.message}`);
    if (repassesRes.error) throw new Error(`Falha ao consultar repasses: ${repassesRes.error.message}`);

    const imoveis = rowsImoveis.map(fromDbImovel);
    const imovelPorId = new Map(imoveis.map((i) => [i.id, i]));
    const comissaoPercent = Number(configRes.data?.comissao_percent) || 0;
    const kpis = kpisDashboard(imoveis, comissaoPercent);

    const metaRow = metaRes.data as {
      angariacoes: number | null;
      locados: number | null;
      comissao: number | string | null;
      faturamento: number | string | null;
    } | null;

    const angariacoesAlvo = Number(metaRow?.angariacoes) || 0;
    const locadosAlvo = Number(metaRow?.locados) || 0;
    const comissaoAlvo = Number(metaRow?.comissao) || 0;
    const metaDefinida = angariacoesAlvo > 0 || locadosAlvo > 0 || comissaoAlvo > 0;

    const linhasRepasses = (repassesRes.data || []) as Array<{
      id: string;
      imovel_id: string;
      primeiro_vencimento: string;
      data_prevista: string;
      status: "pendente" | "recebido";
      valor_previsto: number | string | null;
      data_recebimento: string | null;
      valor_recebido: number | string | null;
    }>;

    const estimativaComissao = (imovelId: string, valorSalvo: number | string | null): number | null => {
      const salvo = valorSalvo == null ? null : Number(valorSalvo);
      if (salvo != null && Number.isFinite(salvo) && salvo > 0) return salvo;
      const imv = imovelPorId.get(imovelId);
      if (imv?.valorAluguel && comissaoPercent > 0) {
        return Math.round(Number(imv.valorAluguel) * (comissaoPercent / 100));
      }
      return null;
    };

    const todosRepasses = linhasRepasses.map((r) => {
      const imv = imovelPorId.get(r.imovel_id);
      return {
        id: r.id,
        codigo: imv?.codigo || "Sem código",
        bairro: imv?.bairro || "",
        primeiroVencimento: r.primeiro_vencimento,
        dataPrevista: r.data_prevista,
        status: r.status,
        valorPrevisto: estimativaComissao(r.imovel_id, r.valor_previsto),
        dataRecebimento: r.data_recebimento,
        valorRecebido: r.valor_recebido == null ? null : Number(r.valor_recebido),
      };
    });

    const pendentes = todosRepasses.filter((r) => r.status === "pendente");
    const pendentesNoMes = pendentes.filter((r) => r.dataPrevista.startsWith(mes));
    const recebidosNoMes = todosRepasses.filter(
      (r) => r.status === "recebido" && (r.dataRecebimento || r.dataPrevista).startsWith(mes),
    );
    const filtrados = statusRepasse === "todos"
      ? todosRepasses
      : todosRepasses.filter((r) => r.status === statusRepasse);

    const somaPendente = pendentes.reduce((acc, r) => acc + (r.valorPrevisto || 0), 0);
    const somaRecebidoMes = recebidosNoMes.reduce((acc, r) => acc + (r.valorRecebido ?? r.valorPrevisto ?? 0), 0);
    const fmt = (n: number) => `R$ ${Math.round(n).toLocaleString("pt-BR")}`;

    return {
      dados: {
        mes,
        meta: {
          definida: metaDefinida,
          angariacoesAlvo,
          angariacoesRealizadasMesAtual: kpis.angariacoesThisMonth,
          locadosAlvo,
          locadosRealizadosMesAtual: kpis.locadosThisMonth,
          comissaoAlvo,
        },
        repasses: {
          totalPendentes: pendentes.length,
          totalPendentesNoMes: pendentesNoMes.length,
          totalRecebidosNoMes: recebidosNoMes.length,
          valorPendenteEstimado: somaPendente,
          valorRecebidoNoMes: somaRecebidoMes,
          itens: filtrados.slice(0, 20),
        },
      },
      bloco: {
        tipo: "metricas",
        titulo: `Metas e Repasses (${mes})`,
        itens: [
          {
            rotulo: "Angariações no mês",
            valor: angariacoesAlvo > 0 ? `${kpis.angariacoesThisMonth} / ${angariacoesAlvo}` : String(kpis.angariacoesThisMonth),
          },
          {
            rotulo: "Locações no mês",
            valor: locadosAlvo > 0 ? `${kpis.locadosThisMonth} / ${locadosAlvo}` : String(kpis.locadosThisMonth),
          },
          {
            rotulo: "Repasses pendentes",
            valor: somaPendente > 0 ? `${pendentes.length} (${fmt(somaPendente)})` : String(pendentes.length),
          },
          {
            rotulo: "Recebido no mês",
            valor: somaRecebidoMes > 0 ? `${recebidosNoMes.length} (${fmt(somaRecebidoMes)})` : String(recebidosNoMes.length),
          },
        ],
      },
    };
  }

  throw new Error(`Ferramenta desconhecida: ${nome}`);
}
