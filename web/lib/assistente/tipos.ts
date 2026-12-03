import type { NivelAutonomiaAssistente, TipoAcaoOperacionalAssistente } from "./politicas";
import type { PedidoAnaliseAprofundada, RelatorioAnaliseAprofundada } from "./analiseAprofundada";
import type { EntradaAvaliacao, ResultadoAvaliacao } from "../calculo/avaliacao";

export type PapelAssistente = "usuario" | "assistente";

export type EstadoAcaoAssistente =
  | "ready_for_confirmation"
  | "succeeded"
  | "cancelled"
  | "expired"
  | "failed";

export type OrigemAcaoAssistente = "assistente" | "automacao" | "evento_whatsapp";

export interface MotivoAcaoAssistente {
  codigo: string;
  descricao: string;
  dados?: Record<string, string | number | boolean | null>;
}

export interface BaseAcaoAssistente {
  id: string;
  tipo: TipoAcaoOperacionalAssistente;
  estado: EstadoAcaoAssistente;
  expiraEm: string | null;
  operacao: string;
  impacto: string;
  origem: OrigemAcaoAssistente;
  nivelAutonomia: NivelAutonomiaAssistente;
  requerConfirmacao: boolean;
  motivo: MotivoAcaoAssistente;
  erro?: string;
}

export interface AcaoAgendarVisitaAssistente extends BaseAcaoAssistente {
  tipo: "agendar_visita";
  operacao: "Agendar visita";
  entidade: {
    imovelId: string;
    codigo: string;
    endereco: string;
    responsavel: string;
  };
  dados: {
    data: string;
    hora: string;
  };
  resultado?: {
    agendaId: string;
  };
}

export interface AcaoCriarCompromissoAssistente extends BaseAcaoAssistente {
  tipo: "criar_compromisso";
  operacao: "Criar compromisso";
  entidade: {
    imovelId: string | null;
    codigo: string | null;
    endereco: string | null;
    responsavel: string | null;
  };
  dados: {
    titulo: string;
    tipo: string;
    data: string;
    hora: string | null;
    observacao: string | null;
  };
  resultado?: {
    agendaId: string;
  };
}

export interface ImovelAcaoStatusSemResposta {
  id: string;
  codigo: string;
  endereco: string;
  statusPreparado: "Novo contato";
  tentativas: number;
}

export interface ImovelIgnoradoAcaoStatusSemResposta {
  id: string;
  codigo: string;
  motivo: "status_alterado" | "nao_elegivel" | "imovel_indisponivel";
}

export interface AcaoAlterarStatusSemRespostaAssistente extends BaseAcaoAssistente {
  tipo: "alterar_status_sem_resposta_em_lote";
  operacao: "Alterar status em lote";
  entidade: {
    imoveis: ImovelAcaoStatusSemResposta[];
  };
  dados: {
    statusDestino: "Sem resposta";
    quantidade: number;
  };
  resultado?: {
    alterados: Array<Pick<ImovelAcaoStatusSemResposta, "id" | "codigo">>;
    ignorados: ImovelIgnoradoAcaoStatusSemResposta[];
    totalAlterados: number;
    totalIgnorados: number;
  };
}

export interface ImovelAcaoArquivarLead {
  id: string;
  codigo: string;
  endereco: string;
  statusPreparado: string;
}

export interface ImovelIgnoradoAcaoArquivarLead {
  id: string;
  codigo: string;
  motivo: "nao_elegivel" | "imovel_indisponivel";
}

export interface AcaoArquivarLeadsAssistente extends BaseAcaoAssistente {
  tipo: "arquivar_leads_em_lote";
  operacao: "Arquivar leads em lote";
  entidade: {
    imoveis: ImovelAcaoArquivarLead[];
  };
  dados: {
    quantidade: number;
  };
  resultado?: {
    arquivados: Array<Pick<ImovelAcaoArquivarLead, "id" | "codigo">>;
    ignorados: ImovelIgnoradoAcaoArquivarLead[];
    totalArquivados: number;
    totalIgnorados: number;
  };
}

export interface AcaoReativarLeadsAssistente extends BaseAcaoAssistente {
  tipo: "reativar_leads_em_lote";
  operacao: "Reativar leads arquivados";
  entidade: {
    imoveis: ImovelAcaoArquivarLead[];
  };
  dados: {
    quantidade: number;
  };
  resultado?: {
    reativados: Array<Pick<ImovelAcaoArquivarLead, "id" | "codigo">>;
    ignorados: ImovelIgnoradoAcaoArquivarLead[];
    totalReativados: number;
    totalIgnorados: number;
  };
}

export interface AcaoRetirarImovelAssistente extends BaseAcaoAssistente {
  tipo: "retirar_imovel_da_carteira";
  operacao: "Retirar imóvel da carteira";
  entidade: EntidadeAcompanhamentoAssistente;
  dados: {
    motivo: string;
    observacao: string | null;
  };
  resultado?: {
    imovelId: string;
    retiradoEm: string;
    motivo: string;
  };
}

export interface AcaoRegistrarNotaImovelAssistente extends BaseAcaoAssistente {
  tipo: "registrar_nota_imovel";
  operacao: "Registrar nota no imóvel";
  entidade: EntidadeAcompanhamentoAssistente;
  dados: {
    notaId: string;
    texto: string;
  };
  resultado?: {
    imovelId: string;
    notaId: string;
  };
}

export interface AcaoAtualizarValorAluguelAssistente extends BaseAcaoAssistente {
  tipo: "atualizar_valor_aluguel";
  operacao: "Atualizar valor de aluguel";
  entidade: EntidadeAcompanhamentoAssistente;
  dados: {
    valorAnterior: number | null;
    valorNovo: number;
    motivo: string | null;
  };
  resultado?: {
    imovelId: string;
    valorAnterior: number | null;
    valorNovo: number;
  };
}

export interface EntidadeAcompanhamentoAssistente {
  imovelId: string;
  codigo: string;
  endereco: string;
  responsavel: string;
}

export interface AcaoRegistrarTentativaAssistente extends BaseAcaoAssistente {
  tipo: "registrar_tentativa";
  operacao: "Registrar tentativa de contato";
  entidade: EntidadeAcompanhamentoAssistente;
  dados: {
    tentativaId: string;
    canal: string;
    resultado: string;
    observacao: string | null;
  };
  resultado?: {
    tentativaId: string;
    imovelId: string;
  };
}

export interface AcaoCriarFollowUpAssistente extends BaseAcaoAssistente {
  tipo: "criar_followup";
  operacao: "Criar follow-up";
  entidade: EntidadeAcompanhamentoAssistente & { agendaId: string };
  dados: {
    titulo: string;
    data: string;
    hora: string | null;
  };
  resultado?: { agendaId: string };
}

export interface AcaoReagendarFollowUpAssistente extends BaseAcaoAssistente {
  tipo: "reagendar_followup";
  operacao: "Reagendar follow-up";
  entidade: EntidadeAcompanhamentoAssistente & { agendaId: string };
  dados: {
    titulo: string;
    dataAnterior: string;
    horaAnterior: string | null;
    data: string;
    hora: string | null;
  };
  resultado?: { agendaId: string };
}

export interface AcaoConcluirFollowUpAssistente extends BaseAcaoAssistente {
  tipo: "concluir_followup";
  operacao: "Concluir follow-up";
  entidade: EntidadeAcompanhamentoAssistente & { agendaId: string };
  dados: {
    titulo: string;
    data: string;
    hora: string | null;
  };
  resultado?: { agendaId: string };
}

export type AcaoAssistente =
  | AcaoAgendarVisitaAssistente
  | AcaoCriarCompromissoAssistente
  | AcaoAlterarStatusSemRespostaAssistente
  | AcaoArquivarLeadsAssistente
  | AcaoReativarLeadsAssistente
  | AcaoRetirarImovelAssistente
  | AcaoRegistrarNotaImovelAssistente
  | AcaoAtualizarValorAluguelAssistente
  | AcaoRegistrarTentativaAssistente
  | AcaoCriarFollowUpAssistente
  | AcaoReagendarFollowUpAssistente
  | AcaoConcluirFollowUpAssistente;

export interface ContextoEntidade {
  tipo: "imovel" | "agenda";
  id: string;
}

export interface ContextoAssistente {
  rota: string;
  pagina: string;
  superficie?: "pagina" | "drawer" | "modal";
  entidade?: ContextoEntidade;
}

export interface ItemImovelAssistente {
  id: string;
  codigo: string;
  endereco: string;
  bairro: string;
  status: string;
  responsavel: string;
  diasSemMovimento?: number | null;
  /** Preenchidos apenas em consultas históricas de marco. O status acima
      continua sendo o estado atual exibido no card. */
  marco?: "angariado" | "publicado" | "locado";
  marcoEm?: string | null;
}

export interface ItemAgendaAssistente {
  id: string;
  titulo: string;
  tipo: string;
  data: string;
  hora: string;
  concluido: boolean;
  imovelId?: string | null;
  /** Código humano do imóvel, presente quando a consulta foi filtrada por ele. */
  codigoImovel?: string | null;
  /** Lembrete de verificação de disponibilidade (flag estruturada, não o título). */
  verificacaoDisponibilidade?: boolean;
  /** Rótulo da automação que programou ou concluiu o lembrete; `null` quando foi manual. */
  automacao?: string | null;
}

export interface ItemMensagemAgendadaAssistente {
  id: string;
  imovelId?: string | null;
  nomeProprietario: string;
  resumoMensagem: string;
  dataEnvio: string;
  status: string;
  /** Código humano do imóvel da mensagem; `null` quando não resolvido na conta. */
  codigoImovel?: string | null;
  /** `livre` ou `verificacao-disponibilidade`; só a segunda tem regras automáticas. */
  tipo: string;
  /** Rótulo operacional do estado (ex.: "Incluída em outra mensagem"). */
  situacao: string;
  /** Explicação humana derivada só de campos estruturados; vazia quando não há o que explicar. */
  explicacao: string;
  /** Quantos imóveis a mensagem consultou; `null` quando o dado não existe. */
  imoveisConsultados: number | null;
  /** Não foi enviada separadamente: saiu dentro de outra mensagem ao proprietário. */
  incluidaEmOutraMensagem: boolean;
  /** Reprogramação automática comprovada (datas civis), quando houve. */
  reprogramada: { de: string; para: string } | null;
}

export interface ItemConversaRespondidaAssistente {
  imovelId: string;
  codigo: string;
  proprietario: string;
  status: string;
  ultimaResposta: string;
  ultimaRespostaEm: string;
  aguardandoCorretor: boolean;
  naoLidas: number;
  rascunhoDisponivel: boolean;
}

export interface DadosBlocoAvaliacaoRapida {
  entrada: EntradaAvaliacao;
  resultado: ResultadoAvaliacao;
  valorProprietario: number | null;
  imovelId: string | null;
  codigoImovel: string | null;
  mensagemProprietario: string | null;
}

export interface ItemAnuncioRadarAssistente {
  id: string;
  portal: string;
  portalRotulo: string;
  titulo: string;
  descricao?: string | null;
  tipo?: string | null;
  endereco: string | null;
  bairro: string | null;
  cidade?: string | null;
  estado?: string | null;
  preco: number | null;
  quartos: number | null;
  areaM2: number | null;
  url: string;
  imagem?: string | null;
  diretoProprietario: boolean;
  enderecoCompleto: boolean;
  visto: boolean;
  encontradoEm: string;
}

export type BlocoAssistente =
  | { tipo: "imoveis"; titulo: string; itens: ItemImovelAssistente[] }
  | { tipo: "agenda"; titulo: string; itens: ItemAgendaAssistente[] }
  | { tipo: "mensagens_agendadas"; titulo: string; itens: ItemMensagemAgendadaAssistente[] }
  | { tipo: "conversas_respondidas"; titulo: string; itens: ItemConversaRespondidaAssistente[] }
  | { tipo: "metricas"; titulo: string; itens: Array<{ rotulo: string; valor: string; detalhe?: string }> }
  | { tipo: "avaliacao_rapida"; titulo: string; itens: Array<{ rotulo: string; valor: string; detalhe?: string }>; avaliacao: DadosBlocoAvaliacaoRapida }
  | { tipo: "anuncios_radar"; titulo: string; itens: ItemAnuncioRadarAssistente[] }
  | { tipo: "historico"; titulo: string; itens: Array<{ data: string; tipo: string; texto: string }> }
  | { tipo: "analise_aprofundada"; titulo: string; itens: []; relatorio: RelatorioAnaliseAprofundada };

export interface MensagemAssistente {
  id: string;
  papel: PapelAssistente;
  texto: string;
  blocos?: BlocoAssistente[];
  acao?: AcaoAssistente;
  comandoUi?: ComandoUiAssistente;
}

export type ComandoUiAssistente =
  | { tipo: "abrir_followup_lote" }
  | {
      tipo: "rascunhar_resposta";
      imovelId: string;
      codigo: string;
      proprietario: string;
    };

export type ResultadoHistoricoAssistente =
  | { tipo: "imoveis"; itens: Array<{
      id: string;
      codigo: string;
      bairro: string;
      status: string;
      marco?: "angariado" | "publicado" | "locado";
      marcoEm?: string | null;
    }> }
  | { tipo: "agenda"; itens: Array<{ id: string; titulo: string; data: string; imovelId?: string | null }> }
  | { tipo: "mensagens_agendadas"; itens: Array<{ id: string; nomeProprietario: string; dataEnvio: string; status: string; imovelId?: string | null; tipo?: string; situacao?: string }> }
  | { tipo: "conversas_respondidas"; itens: Array<{ imovelId: string; codigo: string; proprietario: string; ultimaRespostaEm: string; aguardandoCorretor: boolean }> }
  | { tipo: "metricas"; itens: Array<{ rotulo: string; valor: string }> };

export type AcaoHistoricoAssistente = {
  [Tipo in AcaoAssistente["tipo"]]: Pick<
    Extract<AcaoAssistente, { tipo: Tipo }>,
    "id" | "tipo" | "estado" | "entidade" | "dados"
  >;
}[AcaoAssistente["tipo"]];

export interface ItemHistoricoAssistente {
  papel: PapelAssistente;
  texto: string;
  resultados?: ResultadoHistoricoAssistente[];
  acao?: AcaoHistoricoAssistente;
}

export interface PedidoAssistente {
  mensagem: string;
  contexto: ContextoAssistente;
  historico: ItemHistoricoAssistente[];
  /** Identifica apenas a conversa aberta neste navegador. Serve para
      substituir previews anteriores sem criar memória permanente. */
  sessaoId?: string;
}

export interface PedidoPrepararAcaoAssistente {
  tipo: "preparar_acao";
  acao: "agendar_visita";
  sessaoId: string;
  parametros: {
    imovelId: string;
    data: string;
    hora: string;
  };
}

export interface PedidoConfirmarAcaoAssistente {
  tipo: "confirmar_acao";
  acaoId: string;
  sessaoId: string;
}

export interface PedidoCancelarAcaoAssistente {
  tipo: "cancelar_acao";
  acaoId: string;
  sessaoId: string;
}

export type PedidoApiAssistente =
  | PedidoAssistente
  | PedidoPrepararAcaoAssistente
  | PedidoConfirmarAcaoAssistente
  | PedidoCancelarAcaoAssistente
  | PedidoAnaliseAprofundada;

export type RespostaAssistente =
  | { ok: true; mensagem: MensagemAssistente; modelo: string }
  | { ok: false; erro: string; codigo?: string };
