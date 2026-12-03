import type { SupabaseClient } from "@supabase/supabase-js";
import { agoraISOComHora, inicioDoDiaOperacionalISO } from "@/lib/datas";
import { selecionarMensagensAtendimento } from "@/lib/ia/atendimento";
import { fromDbImovel, type DbImovelRow } from "@/lib/persistencia/mapeadores";
import type {
  AcaoAssistente,
  BaseAcaoAssistente,
  BlocoAssistente,
  ComandoUiAssistente,
  ContextoAssistente,
  EstadoAcaoAssistente,
  ItemHistoricoAssistente,
} from "@/lib/assistente/tipos";
import {
  politicaDaAcaoAssistente,
  type TipoAcaoOperacionalAssistente,
} from "@/lib/assistente/politicas";
import { executarFerramenta } from "./ferramentas";

export const FERRAMENTA_PREPARAR_AGENDAMENTO_VISITA = "preparar_agendamento_visita";
export const FERRAMENTA_PREPARAR_CRIACAO_COMPROMISSO = "preparar_criacao_compromisso";
export const FERRAMENTA_ABRIR_REVISAO_FOLLOWUP_LOTE = "abrir_revisao_followup_lote";
export const FERRAMENTA_PREPARAR_RASCUNHO_RESPOSTA = "preparar_rascunho_resposta";
export const FERRAMENTA_PREPARAR_STATUS_SEM_RESPOSTA = "preparar_alteracao_status_sem_resposta";
export const FERRAMENTA_PREPARAR_ARQUIVAMENTO_LEADS = "preparar_arquivamento_leads";
export const FERRAMENTA_PREPARAR_REATIVACAO_LEADS = "preparar_reativacao_leads";
export const FERRAMENTA_PREPARAR_RETIRADA_IMOVEL = "preparar_retirada_imovel";
export const FERRAMENTA_PREPARAR_NOTA_IMOVEL = "preparar_nota_imovel";
export const FERRAMENTA_PREPARAR_ATUALIZACAO_ALUGUEL = "preparar_atualizacao_aluguel";
export const FERRAMENTA_REGISTRAR_TENTATIVA = "registrar_tentativa_contato";
export const FERRAMENTA_CRIAR_FOLLOWUP = "criar_followup";
export const FERRAMENTA_REAGENDAR_FOLLOWUP = "reagendar_followup";
export const FERRAMENTA_CONCLUIR_FOLLOWUP = "concluir_followup";

export const DEFINICAO_FERRAMENTA_ABRIR_REVISAO_FOLLOWUP_LOTE = {
  type: "function" as const,
  name: FERRAMENTA_ABRIR_REVISAO_FOLLOWUP_LOTE,
  description: "Abre a revisao segura do follow-up em lote ja existente no Angario. Use somente quando o usuario pedir explicitamente para criar ou enviar follow-ups para varios proprietarios. Esta ferramenta nao envia mensagens: ela consulta a fila atual e abre a tela em que o usuario revisa destinatarios e textos antes de confirmar o envio.",
  strict: true,
  parameters: {
    type: "object",
    properties: {},
    required: [],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_AGENDAR_VISITA = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_AGENDAMENTO_VISITA,
  description: "Prepara, mas nao executa, o agendamento de uma visita. Use somente quando o usuario pedir explicitamente para agendar uma visita e houver imovel, data e horario definidos. O backend valida e devolve um preview que ainda exige confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato, por exemplo LD-152." },
      imovel_id: { type: ["string", "null"], description: "ID interno somente quando veio do contexto visual ou de uma ferramenta anterior." },
      data: { type: "string", description: "Data ISO YYYY-MM-DD ja resolvida." },
      hora: { type: "string", description: "Horario de 24 horas no formato HH:MM." },
    },
    required: ["imovel_codigo", "imovel_id", "data", "hora"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_CRIAR_COMPROMISSO = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_CRIACAO_COMPROMISSO,
  description: "Prepara, mas nao executa, um compromisso generico na Agenda. Use quando o usuario pedir para criar um compromisso que nao seja uma visita e titulo, tipo e data estiverem definidos. Horario, observacao e imovel sao opcionais. Nunca invente campos ausentes: pergunte somente pelos obrigatorios antes de chamar.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      titulo: { type: "string", description: "Titulo literal confirmado pelo usuario." },
      tipo_compromisso: { type: "string", description: "Tipo literal do compromisso, sem inventar uma categoria." },
      data: { type: "string", description: "Data ISO YYYY-MM-DD ja resolvida no fuso America/Sao_Paulo." },
      hora: { type: ["string", "null"], description: "Horario de 24 horas HH:MM, ou null quando nao informado." },
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato, apenas se o usuario vinculou um imovel." },
      imovel_id: { type: ["string", "null"], description: "ID interno somente quando veio do contexto visual ou de ferramenta anterior." },
      observacao: { type: ["string", "null"], description: "Observacao literal do usuario, ou null." },
    },
    required: ["titulo", "tipo_compromisso", "data", "hora", "imovel_codigo", "imovel_id", "observacao"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_RASCUNHO_RESPOSTA = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_RASCUNHO_RESPOSTA,
  description: "Prepara um rascunho de resposta personalizado a uma conversa existente e abre a revisao humana. Use somente quando o usuario pedir uma abordagem/resposta para um proprietario especifico, identificado por codigo ou por ID vindo de ferramenta/contexto. Nunca envia a mensagem.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato, por exemplo LD-152." },
      imovel_id: { type: ["string", "null"], description: "ID interno somente quando veio do contexto visual ou de uma ferramenta anterior." },
    },
    required: ["imovel_codigo", "imovel_id"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_STATUS_SEM_RESPOSTA = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_STATUS_SEM_RESPOSTA,
  description: "Prepara, sem executar, a alteracao para Sem resposta dos imoveis em Novo contato que possuem pelo menos 3 tentativas registradas e nenhuma resposta observada do proprietario. Use somente para esse pedido operacional especifico. O backend consulta a carteira real, congela os alvos e exige confirmacao explicita antes de qualquer mudanca.",
  strict: true,
  parameters: {
    type: "object",
    properties: {},
    required: [],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_ARQUIVAMENTO_LEADS = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_ARQUIVAMENTO_LEADS,
  description: "Prepara, sem executar, o arquivamento de leads nao angariados da carteira, mantendo status, notas e historico intactos no banco. Nunca inclui imoveis que chegaram a Angariado, Autorizacao assinada, Publicado, Locado ou Retirados. Passe imovel_codigos como null para arquivar todos os leads nao angariados, ou uma lista de codigos visiveis exatos (ex.: ['LD-10', 'LD-12']) se o usuario especificou imoveis. O backend consulta a carteira real, congela os alvos e exige confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigos: {
        type: ["array", "null"],
        items: { type: "string" },
        description: "Lista opcional de codigos visiveis exatos dos imoveis a arquivar, ou null para todos os leads nao angariados.",
      },
    },
    required: ["imovel_codigos"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_REATIVACAO_LEADS = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_REATIVACAO_LEADS,
  description: "Prepara, sem executar, a reativacao de leads arquivados de volta para o Pipeline ativo, mantendo status e historico intactos. Passe imovel_codigos como null para todos os leads arquivados ou uma lista de codigos visiveis exatos. Exige confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigos: {
        type: ["array", "null"],
        items: { type: "string" },
        description: "Lista opcional de codigos visiveis exatos dos leads arquivados a reativar, ou null para todos.",
      },
    },
    required: ["imovel_codigos"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_RETIRADA_IMOVEL = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_RETIRADA_IMOVEL,
  description: "Prepara, sem executar, a retirada de UM imovel captado (Angariado, Autorizacao assinada ou Publicado) da carteira ativa para a aba Retirados, encerrando compromissos pendentes dele na Agenda. Exige codigo ou ID do imovel e motivo da lista fechada. Se motivo for 'outro', observacao e obrigatoria. Nunca executa sem confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato do imovel, ex.: LD-152." },
      imovel_id: { type: ["string", "null"], description: "ID interno somente quando veio do contexto ou de uma ferramenta." },
      motivo: {
        type: "string",
        enum: [
          "locado-proprietario",
          "locado-outra-imobiliaria",
          "reservado-outra-imobiliaria",
          "vendido",
          "desistiu",
          "nao-e-mais-proprietario",
          "outro",
        ],
      },
      observacao: { type: ["string", "null"], description: "Observacao opcional (obrigatoria quando motivo for 'outro')." },
    },
    required: ["imovel_codigo", "imovel_id", "motivo", "observacao"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_NOTA_IMOVEL = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_NOTA_IMOVEL,
  description: "Prepara, sem executar, o registro de uma nota datada no historico de um imovel da carteira do usuario. Exige codigo ou ID do imovel e o texto da nota. Nunca executa sem confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato do imovel (ex.: LD-211), ou null." },
      imovel_id: { type: ["string", "null"], description: "ID interno do imovel, ou null." },
      texto: { type: "string", description: "Texto objetivo da nota a ser salva no historico (ate 500 caracteres)." },
    },
    required: ["imovel_codigo", "imovel_id", "texto"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_PREPARAR_ATUALIZACAO_ALUGUEL = {
  type: "function" as const,
  name: FERRAMENTA_PREPARAR_ATUALIZACAO_ALUGUEL,
  description: "Prepara, sem executar, a atualizacao do valor de aluguel de um imovel da carteira do usuario (tambem registra nota de auditoria com valor anterior e novo). Exige codigo ou ID do imovel e novo valor em reais. Nunca executa sem confirmacao explicita.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      imovel_codigo: { type: ["string", "null"], description: "Codigo visivel exato do imovel (ex.: LD-361), ou null." },
      imovel_id: { type: ["string", "null"], description: "ID interno do imovel, ou null." },
      valor_aluguel: { type: "number", description: "Novo valor de aluguel mensal em reais (ex.: 2900)." },
      motivo: { type: ["string", "null"], description: "Motivo breve do ajuste (opcional), ou null." },
    },
    required: ["imovel_codigo", "imovel_id", "valor_aluguel", "motivo"],
    additionalProperties: false,
  },
} as const;

const PARAMETROS_IMOVEL = {
  imovel_codigo: { type: ["string", "null"], description: "Código visível exato do imóvel." },
  imovel_id: { type: ["string", "null"], description: "ID interno somente quando veio do contexto ou de uma ferramenta." },
} as const;

export const DEFINICAO_FERRAMENTA_REGISTRAR_TENTATIVA = {
  type: "function" as const,
  name: FERRAMENTA_REGISTRAR_TENTATIVA,
  description: "Prepara o registro de uma tentativa real no histórico do imóvel. Use somente após pedido explícito do usuário. A ação é de alto risco e nunca executa sem confirmação.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      ...PARAMETROS_IMOVEL,
      canal: { type: "string", enum: ["Ligação telefônica", "WhatsApp", "Visita presencial", "Indicação", "Panfletagem", "E-mail", "Rede social", "Outro"] },
      resultado: { type: "string", enum: ["sem-resposta", "respondeu", "vai-retornar", "agendou", "recusou", "outro-contato", "numero-errado"] },
      observacao: { type: ["string", "null"], description: "Observação literal do usuário, ou null." },
    },
    required: ["imovel_codigo", "imovel_id", "canal", "resultado", "observacao"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_CRIAR_FOLLOWUP = {
  type: "function" as const,
  name: FERRAMENTA_CRIAR_FOLLOWUP,
  description: "Cria automaticamente um follow-up interno de baixo risco na Agenda. Use somente quando o usuário pedir explicitamente um novo acompanhamento para um imóvel e informar a data. Não envia mensagens.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      ...PARAMETROS_IMOVEL,
      data: { type: "string", description: "Data ISO YYYY-MM-DD já resolvida." },
      hora: { type: ["string", "null"], description: "Horário HH:MM, ou null." },
    },
    required: ["imovel_codigo", "imovel_id", "data", "hora"],
    additionalProperties: false,
  },
} as const;

const PARAMETROS_FOLLOWUP_EXISTENTE = {
  followup_id: { type: ["string", "null"], description: "ID do follow-up retornado por ferramenta ou contexto." },
  ...PARAMETROS_IMOVEL,
} as const;

export const DEFINICAO_FERRAMENTA_REAGENDAR_FOLLOWUP = {
  type: "function" as const,
  name: FERRAMENTA_REAGENDAR_FOLLOWUP,
  description: "Reagenda automaticamente um único follow-up interno pendente. Exige referência inequívoca e pedido explícito; não escolhe entre várias tarefas.",
  strict: true,
  parameters: {
    type: "object",
    properties: {
      ...PARAMETROS_FOLLOWUP_EXISTENTE,
      data: { type: "string", description: "Nova data ISO YYYY-MM-DD." },
      hora: { type: ["string", "null"], description: "Novo horário HH:MM, ou null." },
    },
    required: ["followup_id", "imovel_codigo", "imovel_id", "data", "hora"],
    additionalProperties: false,
  },
} as const;

export const DEFINICAO_FERRAMENTA_CONCLUIR_FOLLOWUP = {
  type: "function" as const,
  name: FERRAMENTA_CONCLUIR_FOLLOWUP,
  description: "Conclui automaticamente um único follow-up interno pendente. Exige referência inequívoca e pedido explícito. Não exclui a tarefa e não envia mensagens.",
  strict: true,
  parameters: {
    type: "object",
    properties: PARAMETROS_FOLLOWUP_EXISTENTE,
    required: ["followup_id", "imovel_codigo", "imovel_id"],
    additionalProperties: false,
  },
} as const;

/** Registro único das ferramentas de ação disponibilizadas ao orquestrador. */
export const DEFINICOES_FERRAMENTAS_ACOES = [
  DEFINICAO_FERRAMENTA_AGENDAR_VISITA,
  DEFINICAO_FERRAMENTA_CRIAR_COMPROMISSO,
  DEFINICAO_FERRAMENTA_ABRIR_REVISAO_FOLLOWUP_LOTE,
  DEFINICAO_FERRAMENTA_PREPARAR_RASCUNHO_RESPOSTA,
  DEFINICAO_FERRAMENTA_PREPARAR_STATUS_SEM_RESPOSTA,
  DEFINICAO_FERRAMENTA_PREPARAR_ARQUIVAMENTO_LEADS,
  DEFINICAO_FERRAMENTA_PREPARAR_REATIVACAO_LEADS,
  DEFINICAO_FERRAMENTA_PREPARAR_RETIRADA_IMOVEL,
  DEFINICAO_FERRAMENTA_PREPARAR_NOTA_IMOVEL,
  DEFINICAO_FERRAMENTA_PREPARAR_ATUALIZACAO_ALUGUEL,
  DEFINICAO_FERRAMENTA_REGISTRAR_TENTATIVA,
  DEFINICAO_FERRAMENTA_CRIAR_FOLLOWUP,
  DEFINICAO_FERRAMENTA_REAGENDAR_FOLLOWUP,
  DEFINICAO_FERRAMENTA_CONCLUIR_FOLLOWUP,
] as const;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const DATA = /^\d{4}-\d{2}-\d{2}$/;
const HORA = /^([01]\d|2[0-3]):[0-5]\d$/;
const ESTADOS = new Set<EstadoAcaoAssistente>([
  "ready_for_confirmation",
  "succeeded",
  "cancelled",
  "expired",
  "failed",
]);

export interface ParametrosAgendarVisita {
  imovelId: string;
  data: string;
  hora: string;
  sessaoId: string;
}

export interface ParametrosCriarCompromisso {
  titulo: string;
  tipo: string;
  data: string;
  hora: string | null;
  imovelId: string | null;
  observacao: string | null;
  sessaoId: string;
}

export interface ParametrosAlterarStatusSemResposta {
  sessaoId: string;
}

export type ResultadoOperacaoAcao =
  | { ok: true; acao: AcaoAssistente; repetida?: boolean }
  | { ok: false; erro: string; codigo: string };

interface RespostaRpc {
  ok?: unknown;
  acao?: unknown;
  erro?: unknown;
  codigo?: unknown;
  repetida?: unknown;
}

function texto(valor: unknown): string {
  return typeof valor === "string" ? valor.trim() : "";
}

function baseDaAcao<Tipo extends TipoAcaoOperacionalAssistente>(
  acao: Record<string, unknown>,
  tipo: Tipo,
  estado: EstadoAcaoAssistente,
): Omit<BaseAcaoAssistente, "operacao" | "impacto" | "tipo"> & { tipo: Tipo } {
  const politica = politicaDaAcaoAssistente(tipo);
  const motivoBruto = acao.motivo && typeof acao.motivo === "object" ? acao.motivo as Record<string, unknown> : {};
  const dadosMotivo = motivoBruto.dados && typeof motivoBruto.dados === "object"
    ? motivoBruto.dados as Record<string, string | number | boolean | null>
    : undefined;
  return {
    id: texto(acao.id),
    tipo,
    estado,
    expiraEm: texto(acao.expiraEm) || null,
    origem: acao.origem === "automacao" || acao.origem === "evento_whatsapp" ? acao.origem : "assistente" as const,
    nivelAutonomia: acao.nivelAutonomia === "low" || acao.nivelAutonomia === "medium" || acao.nivelAutonomia === "critical"
      ? acao.nivelAutonomia
      : politica.nivel,
    requerConfirmacao: typeof acao.requerConfirmacao === "boolean"
      ? acao.requerConfirmacao
      : politica.modo === "confirmacao",
    motivo: {
      codigo: texto(motivoBruto.codigo) || "pedido_explicito_usuario",
      descricao: texto(motivoBruto.descricao) || "Ação solicitada explicitamente pelo usuário.",
      ...(dadosMotivo ? { dados: dadosMotivo } : {}),
    },
    ...(texto(acao.erro) ? { erro: texto(acao.erro) } : {}),
  };
}

export function normalizarAcao(valor: unknown): AcaoAssistente | null {
  if (!valor || typeof valor !== "object") return null;
  const acao = valor as Record<string, unknown>;
  const entidade = acao.entidade && typeof acao.entidade === "object"
    ? acao.entidade as Record<string, unknown>
    : {};
  const dados = acao.dados && typeof acao.dados === "object"
    ? acao.dados as Record<string, unknown>
    : {};
  const resultado = acao.resultado && typeof acao.resultado === "object"
    ? acao.resultado as Record<string, unknown>
    : null;
  const estado = texto(acao.estado) as EstadoAcaoAssistente;
  if (!UUID.test(texto(acao.id)) || !ESTADOS.has(estado)) return null;
  const tipo = texto(acao.tipo) as TipoAcaoOperacionalAssistente;

  if (acao.tipo === "alterar_status_sem_resposta_em_lote") {
    const imoveisBrutos = Array.isArray(entidade.imoveis) ? entidade.imoveis : [];
    const imoveis = imoveisBrutos.flatMap((item) => {
      if (!item || typeof item !== "object") return [];
      const imovel = item as Record<string, unknown>;
      const id = texto(imovel.id);
      const tentativas = Number(imovel.tentativas);
      if (!UUID.test(id) || imovel.statusPreparado !== "Novo contato" || !Number.isInteger(tentativas) || tentativas < 3) return [];
      return [{
        id,
        codigo: texto(imovel.codigo) || "Sem código",
        endereco: texto(imovel.endereco) || "Endereço não informado",
        statusPreparado: "Novo contato" as const,
        tentativas,
      }];
    });
    const quantidade = Number(dados.quantidade);
    if (dados.statusDestino !== "Sem resposta" || !Number.isInteger(quantidade) || quantidade !== imoveis.length) return null;

    const alterados = Array.isArray(resultado?.alterados)
      ? resultado.alterados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          return UUID.test(id) ? [{ id, codigo: texto(registro.codigo) || "Sem código" }] : [];
        })
      : [];
    const motivosIgnorados = new Set(["status_alterado", "nao_elegivel", "imovel_indisponivel"]);
    const ignorados = Array.isArray(resultado?.ignorados)
      ? resultado.ignorados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          const motivo = texto(registro.motivo);
          return UUID.test(id) && motivosIgnorados.has(motivo)
            ? [{ id, codigo: texto(registro.codigo) || "Sem código", motivo: motivo as "status_alterado" | "nao_elegivel" | "imovel_indisponivel" }]
            : [];
        })
      : [];
    const temResultado = resultado !== null;
    if (temResultado && (
      Number(resultado.totalAlterados) !== alterados.length
      || Number(resultado.totalIgnorados) !== ignorados.length
    )) return null;

    return {
      ...baseDaAcao(acao, "alterar_status_sem_resposta_em_lote", estado),
      operacao: "Alterar status em lote",
      impacto: texto(acao.impacto) || (quantidade === 1
        ? "1 imóvel terá o status alterado para Sem resposta."
        : `${quantidade} imóveis terão o status alterado para Sem resposta.`),
      entidade: { imoveis },
      dados: { statusDestino: "Sem resposta", quantidade },
      ...(temResultado ? {
        resultado: {
          alterados,
          ignorados,
          totalAlterados: alterados.length,
          totalIgnorados: ignorados.length,
        },
      } : {}),
    };
  }

  if (acao.tipo === "arquivar_leads_em_lote") {
    const imoveisBrutos = Array.isArray(entidade.imoveis) ? entidade.imoveis : [];
    const imoveis = imoveisBrutos.flatMap((item) => {
      if (!item || typeof item !== "object") return [];
      const imovel = item as Record<string, unknown>;
      const id = texto(imovel.id);
      const statusPreparado = texto(imovel.statusPreparado);
      if (!UUID.test(id) || !statusPreparado) return [];
      return [{
        id,
        codigo: texto(imovel.codigo) || "Sem código",
        endereco: texto(imovel.endereco) || "Endereço não informado",
        statusPreparado,
      }];
    });
    const quantidade = Number(dados.quantidade);
    if (!Number.isInteger(quantidade) || quantidade !== imoveis.length) return null;

    const arquivados = Array.isArray(resultado?.arquivados)
      ? resultado.arquivados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          return UUID.test(id) ? [{ id, codigo: texto(registro.codigo) || "Sem código" }] : [];
        })
      : [];
    const motivosIgnorados = new Set(["nao_elegivel", "imovel_indisponivel"]);
    const ignorados = Array.isArray(resultado?.ignorados)
      ? resultado.ignorados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          const motivo = texto(registro.motivo);
          return UUID.test(id) && motivosIgnorados.has(motivo)
            ? [{ id, codigo: texto(registro.codigo) || "Sem código", motivo: motivo as "nao_elegivel" | "imovel_indisponivel" }]
            : [];
        })
      : [];
    const temResultado = resultado !== null;
    if (temResultado && (
      Number(resultado.totalArquivados) !== arquivados.length
      || Number(resultado.totalIgnorados) !== ignorados.length
    )) return null;

    return {
      ...baseDaAcao(acao, "arquivar_leads_em_lote", estado),
      operacao: "Arquivar leads em lote",
      impacto: texto(acao.impacto) || (quantidade === 1
        ? "1 lead não angariado será arquivado, mantendo status e histórico no banco."
        : `${quantidade} leads não angariados serão arquivados, mantendo status e histórico no banco.`),
      entidade: { imoveis },
      dados: { quantidade },
      ...(temResultado ? {
        resultado: {
          arquivados,
          ignorados,
          totalArquivados: arquivados.length,
          totalIgnorados: ignorados.length,
        },
      } : {}),
    };
  }

  if (acao.tipo === "reativar_leads_em_lote") {
    const imoveisBrutos = Array.isArray(entidade.imoveis) ? entidade.imoveis : [];
    const imoveis = imoveisBrutos.flatMap((item) => {
      if (!item || typeof item !== "object") return [];
      const imovel = item as Record<string, unknown>;
      const id = texto(imovel.id);
      const statusPreparado = texto(imovel.statusPreparado);
      if (!UUID.test(id) || !statusPreparado) return [];
      return [{
        id,
        codigo: texto(imovel.codigo) || "Sem código",
        endereco: texto(imovel.endereco) || "Endereço não informado",
        statusPreparado,
      }];
    });
    const quantidade = Number(dados.quantidade);
    if (!Number.isInteger(quantidade) || quantidade !== imoveis.length) return null;

    const reativados = Array.isArray(resultado?.reativados)
      ? resultado.reativados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          return UUID.test(id) ? [{ id, codigo: texto(registro.codigo) || "Sem código" }] : [];
        })
      : [];
    const motivosIgnorados = new Set(["nao_elegivel", "imovel_indisponivel"]);
    const ignorados = Array.isArray(resultado?.ignorados)
      ? resultado.ignorados.flatMap((item) => {
          if (!item || typeof item !== "object") return [];
          const registro = item as Record<string, unknown>;
          const id = texto(registro.id);
          const motivo = texto(registro.motivo);
          return UUID.test(id) && motivosIgnorados.has(motivo)
            ? [{ id, codigo: texto(registro.codigo) || "Sem código", motivo: motivo as "nao_elegivel" | "imovel_indisponivel" }]
            : [];
        })
      : [];
    const temResultado = resultado !== null;
    if (temResultado && (
      Number(resultado.totalReativados) !== reativados.length
      || Number(resultado.totalIgnorados) !== ignorados.length
    )) return null;

    return {
      ...baseDaAcao(acao, "reativar_leads_em_lote", estado),
      operacao: "Reativar leads arquivados",
      impacto: texto(acao.impacto) || (quantidade === 1
        ? "1 lead arquivado voltará para o Pipeline ativo no mesmo status."
        : `${quantidade} leads arquivados voltarão para o Pipeline ativo nos mesmos status.`),
      entidade: { imoveis },
      dados: { quantidade },
      ...(temResultado ? {
        resultado: {
          reativados,
          ignorados,
          totalReativados: reativados.length,
          totalIgnorados: ignorados.length,
        },
      } : {}),
    };
  }

  if (acao.tipo === "retirar_imovel_da_carteira") {
    const imovelId = texto(entidade.imovelId);
    const motivo = texto(dados.motivo);
    if (!UUID.test(imovelId) || !motivo) return null;
    return {
      ...baseDaAcao(acao, "retirar_imovel_da_carteira", estado),
      operacao: "Retirar imóvel da carteira",
      impacto: texto(acao.impacto) || "O imóvel sairá do Pipeline ativo para a aba Retirados e compromissos pendentes dele serão encerrados automaticamente.",
      entidade: {
        imovelId,
        codigo: texto(entidade.codigo) || "Sem código",
        endereco: texto(entidade.endereco) || "Endereço não informado",
        responsavel: texto(entidade.responsavel) || "Não informado",
      },
      dados: {
        motivo,
        observacao: texto(dados.observacao) || null,
      },
      ...(resultado && UUID.test(texto(resultado.imovelId))
        ? {
            resultado: {
              imovelId: texto(resultado.imovelId),
              retiradoEm: texto(resultado.retiradoEm),
              motivo: texto(resultado.motivo) || motivo,
            },
          }
        : {}),
    };
  }

  if (acao.tipo === "registrar_nota_imovel") {
    const imovelId = texto(entidade.imovelId);
    const textoNota = texto(dados.texto);
    if (!UUID.test(imovelId) || !textoNota) return null;
    return {
      ...baseDaAcao(acao, "registrar_nota_imovel", estado),
      operacao: "Registrar nota no imóvel",
      impacto: texto(acao.impacto) || "Uma nota real será adicionada ao histórico do imóvel após confirmação.",
      entidade: {
        imovelId,
        codigo: texto(entidade.codigo) || "Sem código",
        endereco: texto(entidade.endereco) || "Endereço não informado",
        responsavel: texto(entidade.responsavel) || "Não informado",
      },
      dados: {
        notaId: texto(dados.notaId),
        texto: textoNota,
      },
      ...(resultado && UUID.test(texto(resultado.imovelId))
        ? { resultado: { imovelId: texto(resultado.imovelId), notaId: texto(resultado.notaId) } }
        : {}),
    };
  }

  if (acao.tipo === "atualizar_valor_aluguel") {
    const imovelId = texto(entidade.imovelId);
    const valorNovo = Number(dados.valorNovo);
    if (!UUID.test(imovelId) || !Number.isFinite(valorNovo) || valorNovo <= 0) return null;
    const valorAnteriorBruto = dados.valorAnterior == null ? null : Number(dados.valorAnterior);
    const valorAnterior = valorAnteriorBruto != null && Number.isFinite(valorAnteriorBruto) ? valorAnteriorBruto : null;
    return {
      ...baseDaAcao(acao, "atualizar_valor_aluguel", estado),
      operacao: "Atualizar valor de aluguel",
      impacto: texto(acao.impacto) || "O valor de aluguel do imóvel será atualizado e a alteração ficará registrada no histórico.",
      entidade: {
        imovelId,
        codigo: texto(entidade.codigo) || "Sem código",
        endereco: texto(entidade.endereco) || "Endereço não informado",
        responsavel: texto(entidade.responsavel) || "Não informado",
      },
      dados: {
        valorAnterior,
        valorNovo,
        motivo: texto(dados.motivo) || null,
      },
      ...(resultado && UUID.test(texto(resultado.imovelId))
        ? {
            resultado: {
              imovelId: texto(resultado.imovelId),
              valorAnterior: resultado.valorAnterior == null ? null : Number(resultado.valorAnterior),
              valorNovo: Number(resultado.valorNovo),
            },
          }
        : {}),
    };
  }

  const baseAcompanhamento = tipo === "registrar_tentativa"
    || tipo === "criar_followup"
    || tipo === "reagendar_followup"
    || tipo === "concluir_followup";
  if (baseAcompanhamento) {
    const imovelId = texto(entidade.imovelId);
    if (!UUID.test(imovelId)) return null;
    const entidadeBase = {
      imovelId,
      codigo: texto(entidade.codigo) || "Sem código",
      endereco: texto(entidade.endereco) || "Endereço não informado",
      responsavel: texto(entidade.responsavel) || "Não informado",
    };
    if (tipo === "registrar_tentativa") {
      const tentativaId = texto(dados.tentativaId);
      if (!UUID.test(tentativaId) || !texto(dados.canal) || !texto(dados.resultado)) return null;
      return {
        ...baseDaAcao(acao, tipo, estado),
        operacao: "Registrar tentativa de contato",
        impacto: texto(acao.impacto) || "Uma tentativa real será adicionada ao histórico do imóvel após confirmação.",
        entidade: entidadeBase,
        dados: {
          tentativaId,
          canal: texto(dados.canal),
          resultado: texto(dados.resultado),
          observacao: texto(dados.observacao) || null,
        },
        ...(UUID.test(texto(resultado?.tentativaId)) ? { resultado: { tentativaId: texto(resultado?.tentativaId), imovelId } } : {}),
      };
    }
    const agendaEntidadeId = texto(entidade.agendaId) || texto(resultado?.agendaId);
    const data = texto(dados.data);
    const hora = texto(dados.hora);
    if (!UUID.test(agendaEntidadeId) || !DATA.test(data) || (hora && !HORA.test(hora))) return null;
    const entidadeFollowup = { ...entidadeBase, agendaId: agendaEntidadeId };
    if (tipo === "reagendar_followup") {
      const dataAnterior = texto(dados.dataAnterior);
      const horaAnterior = texto(dados.horaAnterior);
      if (!DATA.test(dataAnterior) || (horaAnterior && !HORA.test(horaAnterior))) return null;
      return {
        ...baseDaAcao(acao, tipo, estado),
        operacao: "Reagendar follow-up",
        impacto: texto(acao.impacto) || "A data do follow-up interno será atualizada automaticamente.",
        entidade: entidadeFollowup,
        dados: { titulo: texto(dados.titulo) || "Follow-up", dataAnterior, horaAnterior: horaAnterior || null, data, hora: hora || null },
        resultado: { agendaId: agendaEntidadeId },
      };
    }
    if (tipo === "criar_followup") {
      return {
        ...baseDaAcao(acao, tipo, estado),
        operacao: "Criar follow-up",
        impacto: texto(acao.impacto) || "Um follow-up interno será criado automaticamente na agenda.",
        entidade: entidadeFollowup,
        dados: { titulo: texto(dados.titulo) || "Follow-up", data, hora: hora || null },
        resultado: { agendaId: agendaEntidadeId },
      };
    }
    return {
      ...baseDaAcao(acao, "concluir_followup", estado),
      operacao: "Concluir follow-up",
      impacto: texto(acao.impacto) || "O follow-up interno será marcado como concluído automaticamente.",
      entidade: entidadeFollowup,
      dados: { titulo: texto(dados.titulo) || "Follow-up", data, hora: hora || null },
      resultado: { agendaId: agendaEntidadeId },
    };
  }

  if (!DATA.test(texto(dados.data))) return null;
  const agendaId = texto(resultado?.agendaId);
  if (acao.tipo === "criar_compromisso") {
    const imovelId = texto(entidade.imovelId);
    const hora = texto(dados.hora);
    if (!texto(dados.titulo) || !texto(dados.tipo) || (hora && !HORA.test(hora)) || (imovelId && !UUID.test(imovelId))) return null;
    return {
      ...baseDaAcao(acao, "criar_compromisso", estado),
      operacao: "Criar compromisso",
      impacto: texto(acao.impacto) || "Será criado um compromisso real na agenda.",
      entidade: {
        imovelId: imovelId || null,
        codigo: texto(entidade.codigo) || null,
        endereco: texto(entidade.endereco) || null,
        responsavel: texto(entidade.responsavel) || null,
      },
      dados: {
        titulo: texto(dados.titulo),
        tipo: texto(dados.tipo),
        data: texto(dados.data),
        hora: hora || null,
        observacao: texto(dados.observacao) || null,
      },
      ...(agendaId && UUID.test(agendaId) ? { resultado: { agendaId } } : {}),
    };
  }
  if (acao.tipo !== "agendar_visita" || !UUID.test(texto(entidade.imovelId)) || !HORA.test(texto(dados.hora))) return null;
  return {
    ...baseDaAcao(acao, "agendar_visita", estado),
    operacao: "Agendar visita",
    impacto: texto(acao.impacto) || "Será criado um compromisso real na agenda.",
    entidade: {
      imovelId: texto(entidade.imovelId),
      codigo: texto(entidade.codigo) || "Sem código",
      endereco: texto(entidade.endereco) || "Endereço não informado",
      responsavel: texto(entidade.responsavel) || "Não informado",
    },
    dados: { data: texto(dados.data), hora: texto(dados.hora) },
    ...(agendaId && UUID.test(agendaId) ? { resultado: { agendaId } } : {}),
  };
}

function resultadoRpc(data: unknown, mensagemPadrao: string): ResultadoOperacaoAcao {
  const resposta = data && typeof data === "object" ? data as RespostaRpc : {};
  if (resposta.ok === true) {
    const acao = normalizarAcao(resposta.acao);
    if (acao) return { ok: true, acao, ...(resposta.repetida === true ? { repetida: true } : {}) };
  }
  return {
    ok: false,
    erro: texto(resposta.erro) || mensagemPadrao,
    codigo: texto(resposta.codigo) || "acao_invalida",
  };
}

export function validarParametrosAgendarVisita(
  parametros: ParametrosAgendarVisita,
): { ok: true } | { ok: false; erro: string; codigo: string } {
  if (!UUID.test(parametros.imovelId)) return { ok: false, erro: "Selecione um imóvel válido.", codigo: "imovel_invalido" };
  if (!UUID.test(parametros.sessaoId)) return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  if (!DATA.test(parametros.data) || !inicioDoDiaOperacionalISO(parametros.data) || parametros.data < agoraISOComHora().slice(0, 10)) {
    return { ok: false, erro: "Escolha uma data válida que não esteja no passado.", codigo: "data_invalida" };
  }
  if (!HORA.test(parametros.hora)) return { ok: false, erro: "Informe um horário válido no formato HH:MM.", codigo: "hora_invalida" };
  return { ok: true };
}

export function validarParametrosCriarCompromisso(
  parametros: ParametrosCriarCompromisso,
): { ok: true } | { ok: false; erro: string; codigo: string } {
  if (!UUID.test(parametros.sessaoId)) return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  if (!parametros.titulo.trim()) return { ok: false, erro: "Informe o título do compromisso.", codigo: "titulo_invalido" };
  if (!parametros.tipo.trim()) return { ok: false, erro: "Informe o tipo do compromisso.", codigo: "tipo_invalido" };
  if (!DATA.test(parametros.data) || !inicioDoDiaOperacionalISO(parametros.data) || parametros.data < agoraISOComHora().slice(0, 10)) return { ok: false, erro: "Escolha uma data válida que não esteja no passado.", codigo: "data_invalida" };
  if (parametros.hora !== null && !HORA.test(parametros.hora)) return { ok: false, erro: "Informe um horário válido no formato HH:MM.", codigo: "hora_invalida" };
  if (parametros.imovelId !== null && !UUID.test(parametros.imovelId)) return { ok: false, erro: "Selecione um imóvel válido.", codigo: "imovel_invalido" };
  return { ok: true };
}

export async function prepararAgendamentoVisita(
  supabase: SupabaseClient,
  parametros: ParametrosAgendarVisita,
): Promise<ResultadoOperacaoAcao> {
  const validacao = validarParametrosAgendarVisita(parametros);
  if (!validacao.ok) return validacao;
  const { data, error } = await supabase.rpc("preparar_acao_assistente_agendar_visita", {
    p_imovel_id: parametros.imovelId,
    p_data: parametros.data,
    p_hora: parametros.hora,
    p_sessao_id: parametros.sessaoId,
  });
  if (error) {
    console.error("Assistente: falha ao preparar agendamento:", error.message);
    return { ok: false, erro: "Não foi possível preparar a visita agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar a visita.");
}

export async function prepararCriacaoCompromisso(
  supabase: SupabaseClient,
  parametros: ParametrosCriarCompromisso,
): Promise<ResultadoOperacaoAcao> {
  const normalizados: ParametrosCriarCompromisso = {
    ...parametros,
    titulo: parametros.titulo.trim(),
    tipo: parametros.tipo.trim(),
    hora: parametros.hora?.trim() || null,
    observacao: parametros.observacao?.trim() || null,
  };
  const validacao = validarParametrosCriarCompromisso(normalizados);
  if (!validacao.ok) return validacao;
  const { data, error } = await supabase.rpc("preparar_acao_assistente_criar_compromisso", {
    p_titulo: normalizados.titulo,
    p_tipo: normalizados.tipo,
    p_data: normalizados.data,
    p_hora: normalizados.hora,
    p_imovel_id: normalizados.imovelId,
    p_observacao: normalizados.observacao,
    p_sessao_id: normalizados.sessaoId,
  });
  if (error) {
    console.error("Assistente: falha ao preparar compromisso:", error.message);
    return { ok: false, erro: "Não foi possível preparar o compromisso agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar o compromisso.");
}

export async function prepararAlteracaoStatusSemResposta(
  supabase: SupabaseClient,
  parametros: ParametrosAlterarStatusSemResposta,
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  const { data, error } = await supabase.rpc("preparar_acao_assistente_status_sem_resposta", {
    p_sessao_id: parametros.sessaoId,
  });
  if (error) {
    console.error("Assistente: falha ao preparar alteração de status:", error.message);
    return { ok: false, erro: "Não foi possível preparar a alteração de status agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar a alteração de status.");
}

export async function prepararArquivamentoLeads(
  supabase: SupabaseClient,
  parametros: { sessaoId: string; imovelIds?: string[] | null },
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  const idsValidos = parametros.imovelIds?.filter((id) => UUID.test(id)) || null;
  const { data, error } = await supabase.rpc("preparar_acao_assistente_arquivar_leads", {
    p_sessao_id: parametros.sessaoId,
    p_imovel_ids: idsValidos && idsValidos.length > 0 ? idsValidos : null,
  });
  if (error) {
    console.error("Assistente: falha ao preparar arquivamento de leads:", error.message);
    return { ok: false, erro: "Não foi possível preparar o arquivamento de leads agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar o arquivamento de leads.");
}

export async function prepararReativacaoLeads(
  supabase: SupabaseClient,
  parametros: { sessaoId: string; imovelIds?: string[] | null },
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  const idsValidos = parametros.imovelIds?.filter((id) => UUID.test(id)) || null;
  const { data, error } = await supabase.rpc("preparar_acao_assistente_reativar_leads", {
    p_sessao_id: parametros.sessaoId,
    p_imovel_ids: idsValidos && idsValidos.length > 0 ? idsValidos : null,
  });
  if (error) {
    console.error("Assistente: falha ao preparar reativação de leads:", error.message);
    return { ok: false, erro: "Não foi possível preparar a reativação de leads agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar a reativação de leads.");
}

export async function prepararRetiradaImovel(
  supabase: SupabaseClient,
  parametros: { sessaoId: string; imovelId: string; motivo: string; observacao: string | null },
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  if (!UUID.test(parametros.imovelId)) {
    return { ok: false, erro: "Selecione um imóvel válido.", codigo: "imovel_invalido" };
  }
  const { data, error } = await supabase.rpc("preparar_acao_assistente_retirar_imovel", {
    p_sessao_id: parametros.sessaoId,
    p_imovel_id: parametros.imovelId,
    p_motivo: parametros.motivo,
    p_observacao: parametros.observacao,
  });
  if (error) {
    console.error("Assistente: falha ao preparar retirada de imóvel:", error.message);
    return { ok: false, erro: "Não foi possível preparar a retirada do imóvel agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar a retirada do imóvel.");
}

export async function confirmarAcaoAssistente(
  supabase: SupabaseClient,
  acaoId: string,
  sessaoId: string,
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(acaoId)) return { ok: false, erro: "A ação informada é inválida.", codigo: "acao_invalida" };
  if (!UUID.test(sessaoId)) return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  const { data, error } = await supabase.rpc("confirmar_acao_assistente", { p_acao_id: acaoId, p_sessao_id: sessaoId });
  if (error) {
    console.error("Assistente: falha ao confirmar ação:", error.message);
    return { ok: false, erro: "Não foi possível concluir a ação. Nenhuma alteração adicional foi realizada.", codigo: "falha_execucao" };
  }
  return resultadoRpc(data, "Não foi possível concluir a ação.");
}

export async function cancelarAcaoAssistente(
  supabase: SupabaseClient,
  acaoId: string,
  sessaoId: string,
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(acaoId)) return { ok: false, erro: "A ação informada é inválida.", codigo: "acao_invalida" };
  if (!UUID.test(sessaoId)) return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  const { data, error } = await supabase.rpc("cancelar_acao_assistente", { p_acao_id: acaoId, p_sessao_id: sessaoId });
  if (error) {
    console.error("Assistente: falha ao cancelar ação:", error.message);
    return { ok: false, erro: "Não foi possível cancelar a ação agora.", codigo: "falha_cancelamento" };
  }
  return resultadoRpc(data, "Não foi possível cancelar a ação.");
}

async function resolverImovelOpcional(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
): Promise<{ ok: true; imovelId: string | null } | { ok: false; motivo: string }> {
  const codigo = texto(args.imovel_codigo);
  const idInformado = texto(args.imovel_id);
  if (idInformado && !UUID.test(idInformado) && !codigo) {
    return { ok: false, motivo: "O imóvel informado não possui uma identificação válida." };
  }
  let imovelId = UUID.test(idInformado) ? idInformado : "";
  if (!imovelId && codigo) {
    const { data, error } = await supabase.from("imoveis").select("id").eq("user_id", userId).ilike("codigo", codigo).maybeSingle();
    if (error) return { ok: false, motivo: "Não foi possível resolver o imóvel com segurança." };
    imovelId = texto(data?.id);
    if (!UUID.test(imovelId)) return { ok: false, motivo: "Não encontrei o imóvel informado na sua carteira." };
  }
  return { ok: true, imovelId: UUID.test(imovelId) ? imovelId : null };
}

export async function executarPreparacaoCriacaoCompromisso(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  _contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const imovel = await resolverImovelOpcional(args, supabase, userId);
  if (!imovel.ok) return { dados: { preparada: false, motivo: imovel.motivo } };
  const resultado = await prepararCriacaoCompromisso(supabase, {
    titulo: texto(args.titulo),
    tipo: texto(args.tipo_compromisso),
    data: texto(args.data),
    hora: texto(args.hora) || null,
    imovelId: imovel.imovelId,
    observacao: texto(args.observacao) || null,
    sessaoId: sessaoId || "",
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "criar_compromisso") return { dados: { preparada: false, motivo: "A ação preparada não corresponde ao compromisso solicitado." } };
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      operacao: resultado.acao.operacao,
      titulo: resultado.acao.dados.titulo,
      tipo: resultado.acao.dados.tipo,
      data: resultado.acao.dados.data,
      hora: resultado.acao.dados.hora,
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoAgendamentoVisita(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const codigo = texto(args.imovel_codigo);
  const idInformado = texto(args.imovel_id);
  const idContexto = contexto.entidade?.tipo === "imovel" ? contexto.entidade.id : "";
  let imovelId = UUID.test(idInformado) ? idInformado : UUID.test(idContexto) ? idContexto : "";

  if (!imovelId && codigo) {
    const { data, error } = await supabase
      .from("imoveis")
      .select("id")
      .eq("user_id", userId)
      .ilike("codigo", codigo)
      .maybeSingle();
    if (error) {
      return { dados: { preparada: false, motivo: "Não foi possível resolver o imóvel com segurança." } };
    }
    imovelId = texto(data?.id);
  }
  if (!UUID.test(imovelId)) {
    return { dados: { preparada: false, motivo: "Informe o código exato do imóvel antes de preparar a visita." } };
  }

  const resultado = await prepararAgendamentoVisita(supabase, {
    imovelId,
    data: texto(args.data),
    hora: texto(args.hora),
    sessaoId: sessaoId || "",
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "agendar_visita") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à visita solicitada." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      operacao: resultado.acao.operacao,
      imovel: resultado.acao.entidade.codigo,
      data: resultado.acao.dados.data,
      hora: resultado.acao.dados.hora,
      exigeConfirmacaoVisual: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoStatusSemResposta(
  supabase: SupabaseClient,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const resultado = await prepararAlteracaoStatusSemResposta(supabase, { sessaoId: sessaoId || "" });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "alterar_status_sem_resposta_em_lote") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à alteração solicitada." } };
  }
  if (resultado.acao.dados.quantidade === 0) {
    return {
      dados: {
        preparada: false,
        totalElegiveis: 0,
        motivo: "Não encontrei imóveis elegíveis: é preciso estar em Novo contato, ter pelo menos 3 tentativas registradas e continuar sem resposta do proprietário.",
      },
    };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      statusDestino: resultado.acao.dados.statusDestino,
      quantidade: resultado.acao.dados.quantidade,
      imoveis: resultado.acao.entidade.imoveis.map((imovel) => ({
        id: imovel.id,
        codigo: imovel.codigo,
        endereco: imovel.endereco,
        tentativas: imovel.tentativas,
      })),
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoArquivamentoLeads(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const codigosBrutos = Array.isArray(args.imovel_codigos)
    ? args.imovel_codigos.map((item) => texto(item)).filter(Boolean)
    : [];
  let imovelIds: string[] | null = null;

  if (codigosBrutos.length > 0) {
    const codigosUnicos = [...new Set(codigosBrutos.map((c) => c.toUpperCase()))];
    const { data, error } = await supabase
      .from("imoveis")
      .select("id, codigo")
      .eq("user_id", userId);
    if (error) {
      return { dados: { preparada: false, motivo: "Não foi possível consultar os imóveis informados com segurança." } };
    }
    const encontrados = ((data || []) as Array<{ id: string; codigo: string | null }>).filter(
      (item) => item.codigo && codigosUnicos.includes(item.codigo.trim().toUpperCase()),
    );
    imovelIds = encontrados.map((item) => item.id);
    if (imovelIds.length === 0) {
      return { dados: { preparada: false, motivo: "Não encontrei os imóveis informados na sua carteira." } };
    }
  }

  const resultado = await prepararArquivamentoLeads(supabase, {
    sessaoId: sessaoId || "",
    imovelIds,
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "arquivar_leads_em_lote") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde ao arquivamento solicitado." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      quantidade: resultado.acao.dados.quantidade,
      imoveis: resultado.acao.entidade.imoveis.slice(0, 50).map((imovel) => ({
        id: imovel.id,
        codigo: imovel.codigo,
        endereco: imovel.endereco,
        status: imovel.statusPreparado,
      })),
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoReativacaoLeads(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const codigosBrutos = Array.isArray(args.imovel_codigos)
    ? args.imovel_codigos.map((item) => texto(item)).filter(Boolean)
    : [];
  let imovelIds: string[] | null = null;

  if (codigosBrutos.length > 0) {
    const codigosUnicos = [...new Set(codigosBrutos.map((c) => c.toUpperCase()))];
    const { data, error } = await supabase
      .from("imoveis")
      .select("id, codigo")
      .eq("user_id", userId)
      .eq("arquivado", true);
    if (error) {
      return { dados: { preparada: false, motivo: "Não foi possível consultar os leads arquivados informados." } };
    }
    const encontrados = ((data || []) as Array<{ id: string; codigo: string | null }>).filter(
      (item) => item.codigo && codigosUnicos.includes(item.codigo.trim().toUpperCase()),
    );
    imovelIds = encontrados.map((item) => item.id);
    if (imovelIds.length === 0) {
      return { dados: { preparada: false, motivo: "Não encontrei os códigos informados na aba Arquivados." } };
    }
  }

  const resultado = await prepararReativacaoLeads(supabase, {
    sessaoId: sessaoId || "",
    imovelIds,
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "reativar_leads_em_lote") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à reativação solicitada." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      quantidade: resultado.acao.dados.quantidade,
      imoveis: resultado.acao.entidade.imoveis.slice(0, 50).map((imovel) => ({
        id: imovel.id,
        codigo: imovel.codigo,
        endereco: imovel.endereco,
        status: imovel.statusPreparado,
      })),
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoRetiradaImovel(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const resolvido = await resolverImovelAcompanhamento(args, supabase, userId, contexto);
  if (!resolvido.ok) return { dados: { preparada: false, motivo: resolvido.motivo } };

  const resultado = await prepararRetiradaImovel(supabase, {
    sessaoId: sessaoId || "",
    imovelId: resolvido.imovelId,
    motivo: texto(args.motivo),
    observacao: texto(args.observacao) || null,
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "retirar_imovel_da_carteira") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à retirada solicitada." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      imovel: resultado.acao.entidade.codigo,
      motivo: resultado.acao.dados.motivo,
      observacao: resultado.acao.dados.observacao,
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function prepararNotaImovel(
  supabase: SupabaseClient,
  parametros: { sessaoId: string; imovelId: string; texto: string },
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  if (!UUID.test(parametros.imovelId)) {
    return { ok: false, erro: "Identifique um imóvel válido.", codigo: "imovel_invalido" };
  }
  const limpo = parametros.texto.trim();
  if (!limpo) {
    return { ok: false, erro: "Informe o texto da nota.", codigo: "texto_obrigatorio" };
  }
  const { data, error } = await supabase.rpc("preparar_acao_assistente_registrar_nota", {
    p_sessao_id: parametros.sessaoId,
    p_imovel_id: parametros.imovelId,
    p_texto: limpo.slice(0, 500),
  });
  if (error) {
    console.error("Assistente: falha ao preparar nota:", error.message);
    return { ok: false, erro: "Não foi possível preparar o registro da nota agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar o registro da nota.");
}

export async function prepararAtualizacaoAluguel(
  supabase: SupabaseClient,
  parametros: { sessaoId: string; imovelId: string; valorAluguel: number; motivo?: string | null },
): Promise<ResultadoOperacaoAcao> {
  if (!UUID.test(parametros.sessaoId)) {
    return { ok: false, erro: "A sessão da conversa é inválida.", codigo: "sessao_invalida" };
  }
  if (!UUID.test(parametros.imovelId)) {
    return { ok: false, erro: "Identifique um imóvel válido.", codigo: "imovel_invalido" };
  }
  if (!Number.isFinite(parametros.valorAluguel) || parametros.valorAluguel <= 0) {
    return { ok: false, erro: "Informe um valor de aluguel válido maior que zero.", codigo: "valor_invalido" };
  }
  const { data, error } = await supabase.rpc("preparar_acao_assistente_atualizar_aluguel", {
    p_sessao_id: parametros.sessaoId,
    p_imovel_id: parametros.imovelId,
    p_valor_aluguel: Math.round(parametros.valorAluguel * 100) / 100,
    p_motivo: parametros.motivo?.trim() || null,
  });
  if (error) {
    console.error("Assistente: falha ao preparar atualização de aluguel:", error.message);
    return { ok: false, erro: "Não foi possível preparar a atualização do aluguel agora.", codigo: "falha_preparacao" };
  }
  return resultadoRpc(data, "Não foi possível preparar a atualização do aluguel.");
}

export async function executarPreparacaoNotaImovel(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const resolvido = await resolverImovelAcompanhamento(args, supabase, userId, contexto);
  if (!resolvido.ok) return { dados: { preparada: false, motivo: resolvido.motivo } };

  const resultado = await prepararNotaImovel(supabase, {
    sessaoId: sessaoId || "",
    imovelId: resolvido.imovelId,
    texto: texto(args.texto),
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "registrar_nota_imovel") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à nota solicitada." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      imovel: resultado.acao.entidade.codigo,
      texto: resultado.acao.dados.texto,
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

export async function executarPreparacaoAtualizacaoAluguel(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const resolvido = await resolverImovelAcompanhamento(args, supabase, userId, contexto);
  if (!resolvido.ok) return { dados: { preparada: false, motivo: resolvido.motivo } };

  const resultado = await prepararAtualizacaoAluguel(supabase, {
    sessaoId: sessaoId || "",
    imovelId: resolvido.imovelId,
    valorAluguel: Number(args.valor_aluguel),
    motivo: texto(args.motivo) || null,
  });
  if (!resultado.ok) return { dados: { preparada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  if (resultado.acao.tipo !== "atualizar_valor_aluguel") {
    return { dados: { preparada: false, motivo: "A ação preparada não corresponde à atualização de aluguel solicitada." } };
  }
  return {
    dados: {
      preparada: true,
      acaoId: resultado.acao.id,
      imovel: resultado.acao.entidade.codigo,
      valorAnterior: resultado.acao.dados.valorAnterior,
      valorNovo: resultado.acao.dados.valorNovo,
      motivo: resultado.acao.dados.motivo,
      exigeConfirmacao: true,
      executada: false,
    },
    acao: resultado.acao,
  };
}

type NomeFerramentaAcompanhamento =
  | typeof FERRAMENTA_REGISTRAR_TENTATIVA
  | typeof FERRAMENTA_CRIAR_FOLLOWUP
  | typeof FERRAMENTA_REAGENDAR_FOLLOWUP
  | typeof FERRAMENTA_CONCLUIR_FOLLOWUP;

const OPERACAO_POR_FERRAMENTA: Record<NomeFerramentaAcompanhamento, "registrar_tentativa" | "criar_followup" | "reagendar_followup" | "concluir_followup"> = {
  [FERRAMENTA_REGISTRAR_TENTATIVA]: "registrar_tentativa",
  [FERRAMENTA_CRIAR_FOLLOWUP]: "criar_followup",
  [FERRAMENTA_REAGENDAR_FOLLOWUP]: "reagendar_followup",
  [FERRAMENTA_CONCLUIR_FOLLOWUP]: "concluir_followup",
};

export function ehFerramentaAcompanhamento(nome: string): nome is NomeFerramentaAcompanhamento {
  return Object.hasOwn(OPERACAO_POR_FERRAMENTA, nome);
}

async function resolverImovelAcompanhamento(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
): Promise<{ ok: true; imovelId: string } | { ok: false; motivo: string }> {
  const argsComContexto = {
    ...args,
    imovel_id: texto(args.imovel_id)
      || (contexto.entidade?.tipo === "imovel" ? contexto.entidade.id : null),
  };
  const resultado = await resolverImovelOpcional(argsComContexto, supabase, userId);
  return resultado.ok && resultado.imovelId
    ? { ok: true, imovelId: resultado.imovelId }
    : { ok: false, motivo: resultado.ok ? "Informe o imóvel deste acompanhamento." : resultado.motivo };
}

async function resolverFollowUpPendente(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
): Promise<{ ok: true; agendaId: string; imovelId: string } | { ok: false; motivo: string }> {
  const informado = texto(args.followup_id)
    || (contexto.entidade?.tipo === "agenda" ? contexto.entidade.id : "");
  if (informado) {
    if (!UUID.test(informado)) return { ok: false, motivo: "O follow-up informado não possui uma identificação válida." };
    const { data, error } = await supabase
      .from("agenda")
      .select("id,imovel_id")
      .eq("user_id", userId)
      .eq("id", informado)
      .eq("type", "Follow-up")
      .eq("done", false)
      .maybeSingle();
    if (error) return { ok: false, motivo: "Não foi possível consultar o follow-up com segurança." };
    const imovelId = texto(data?.imovel_id);
    return data && UUID.test(imovelId)
      ? { ok: true, agendaId: informado, imovelId }
      : { ok: false, motivo: "O follow-up não existe, já foi concluído ou não está vinculado a um imóvel." };
  }

  const imovel = await resolverImovelAcompanhamento(args, supabase, userId, contexto);
  if (!imovel.ok) return imovel;
  const { data, error } = await supabase
    .from("agenda")
    .select("id,imovel_id")
    .eq("user_id", userId)
    .eq("imovel_id", imovel.imovelId)
    .eq("type", "Follow-up")
    .eq("done", false)
    .order("date", { ascending: true })
    .limit(2);
  if (error) return { ok: false, motivo: "Não foi possível consultar os follow-ups com segurança." };
  if (!data?.length) return { ok: false, motivo: "Não encontrei follow-up pendente para este imóvel." };
  if (data.length > 1) return { ok: false, motivo: "Há mais de um follow-up pendente. Mostre a agenda e escolha um item específico." };
  return { ok: true, agendaId: texto(data[0].id), imovelId: imovel.imovelId };
}

export async function executarAcaoAcompanhamento(
  nome: NomeFerramentaAcompanhamento,
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  sessaoId?: string,
): Promise<{ dados: unknown; bloco?: undefined; acao?: AcaoAssistente }> {
  const operacao = OPERACAO_POR_FERRAMENTA[nome];
  let imovelId = "";
  let agendaId: string | null = null;
  if (operacao === "reagendar_followup" || operacao === "concluir_followup") {
    const followup = await resolverFollowUpPendente(args, supabase, userId, contexto);
    if (!followup.ok) return { dados: { executada: false, motivo: followup.motivo } };
    imovelId = followup.imovelId;
    agendaId = followup.agendaId;
  } else {
    const imovel = await resolverImovelAcompanhamento(args, supabase, userId, contexto);
    if (!imovel.ok) return { dados: { executada: false, motivo: imovel.motivo } };
    imovelId = imovel.imovelId;
  }

  const { data, error } = await supabase.rpc("operar_acao_assistente_acompanhamento", {
    p_operacao: operacao,
    p_sessao_id: sessaoId || "",
    p_imovel_id: imovelId,
    p_agenda_id: agendaId,
    p_data: texto(args.data) || null,
    p_hora: texto(args.hora) || null,
    p_canal: texto(args.canal) || null,
    p_resultado: texto(args.resultado) || null,
    p_observacao: texto(args.observacao) || null,
  });
  if (error) {
    console.error("Assistente: falha na ação de acompanhamento:", error.message);
    return { dados: { executada: false, motivo: "Não foi possível executar a ação de acompanhamento agora." } };
  }
  const resultado = resultadoRpc(data, "Não foi possível executar a ação de acompanhamento.");
  if (!resultado.ok) return { dados: { executada: false, motivo: resultado.erro, codigo: resultado.codigo } };
  return {
    dados: {
      executada: resultado.acao.estado === "succeeded",
      preparada: resultado.acao.estado === "ready_for_confirmation",
      acaoId: resultado.acao.id,
      operacao: resultado.acao.operacao,
      nivelAutonomia: resultado.acao.nivelAutonomia,
      exigeConfirmacao: resultado.acao.requerConfirmacao,
      motivo: resultado.acao.motivo,
    },
    acao: resultado.acao,
  };
}

export async function prepararRevisaoFollowUpLote(
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
  perguntaUsuario: string,
  historico: ItemHistoricoAssistente[],
): Promise<{
  dados: unknown;
  bloco?: BlocoAssistente;
  comandoUi?: ComandoUiAssistente;
}> {
  const consulta = await executarFerramenta(
    "buscar_followups",
    { escopo: "global", limite: 10 },
    supabase,
    userId,
    contexto,
    perguntaUsuario,
    historico,
  );
  const dados = consulta.dados && typeof consulta.dados === "object"
    ? consulta.dados as Record<string, unknown>
    : {};
  const totalFilaHoje = typeof dados.totalFilaHoje === "number" ? dados.totalFilaHoje : 0;

  return {
    dados: {
      ...dados,
      revisaoDisponivel: totalFilaHoje > 0,
      envioExecutado: false,
      exigeConfirmacaoNaRevisao: true,
    },
    bloco: consulta.bloco,
    ...(totalFilaHoje > 0
      ? { comandoUi: { tipo: "abrir_followup_lote" } as const }
      : {}),
  };
}

export async function prepararRascunhoResposta(
  args: Record<string, unknown>,
  supabase: SupabaseClient,
  userId: string,
  contexto: ContextoAssistente,
): Promise<{
  dados: unknown;
  bloco?: undefined;
  comandoUi?: ComandoUiAssistente;
}> {
  const codigo = texto(args.imovel_codigo);
  const idInformado = texto(args.imovel_id);
  const idContexto = contexto.entidade?.tipo === "imovel" ? contexto.entidade.id : "";
  const id = UUID.test(idInformado) ? idInformado : !codigo && UUID.test(idContexto) ? idContexto : "";
  if (!codigo && !id) {
    return {
      dados: {
        preparada: false,
        motivo: "Informe o código exato do imóvel ou escolha uma conversa identificada antes de preparar a resposta.",
      },
    };
  }

  let consulta = supabase
    .from("imoveis")
    .select("*")
    .eq("user_id", userId);
  consulta = id ? consulta.eq("id", id) : consulta.ilike("codigo", codigo);
  const { data, error } = await consulta.maybeSingle();
  if (error) {
    return { dados: { preparada: false, motivo: "Não foi possível consultar essa conversa com segurança." } };
  }
  if (!data) {
    return { dados: { preparada: false, motivo: "Não encontrei esse imóvel na sua carteira." } };
  }

  const imovel = fromDbImovel(data as DbImovelRow);
  const selecao = selecionarMensagensAtendimento(imovel);
  if (!selecao.mensagemAtual) {
    return {
      dados: {
        preparada: false,
        imovel: imovel.codigo || "Sem código",
        motivo: "A conversa não possui uma resposta textual suficiente para montar um rascunho seguro.",
      },
    };
  }

  return {
    dados: {
      preparada: true,
      imovel: imovel.codigo || "Sem código",
      proprietario: imovel.proprietarioNome || "Proprietário não informado",
      historicoRelidoNoServidor: true,
      envioExecutado: false,
      exigeRevisaoHumana: true,
    },
    comandoUi: {
      tipo: "rascunhar_resposta",
      imovelId: imovel.id,
      codigo: imovel.codigo || "Sem código",
      proprietario: imovel.proprietarioNome || "Proprietário não informado",
    },
  };
}
