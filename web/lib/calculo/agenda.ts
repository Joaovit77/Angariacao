/* ================================================================
   AGENDA — helpers puros
   Port literal de agendaTypeIcon / isAgendaAngariacaoVencida /
   isAgendaAngariacaoMonitorada / agendaVencimentoInfo /
   mensagemRenovacaoAngariacao / telefoneWhatsapp (app.js, seção 5D).
   ================================================================ */
import { AGENDA_TYPES } from "../constantes";
import { daysBetween, todayISO } from "../datas";
import type { AgendaItem, Imovel } from "../tipos";

// Lista de tipos oferecida ao usuário: os fixos do app + os personalizados
// salvos no config, sem duplicar e preservando a ordem (fixos primeiro).
export function tiposAgendaDisponiveis(agendaTipos: string[] | null | undefined): string[] {
  const base = AGENDA_TYPES as readonly string[];
  const extras = (agendaTipos || [])
    .map((t) => t.trim())
    .filter((t) => t !== "" && !base.includes(t));
  return [...base, ...Array.from(new Set(extras))];
}

// Ordena por data e, no mesmo dia, por hora — compromissos sem hora
// ("dia inteiro") vêm antes dos com hora (string vazia < "HH:MM").
export function compararAgenda(a: AgendaItem, b: AgendaItem): number {
  return a.date.localeCompare(b.date) || (a.hora || "").localeCompare(b.hora || "");
}

/** Um dia partido em duas listas: o que tem hora marcada e o que é só "hoje".
    São dois modos de trabalho diferentes e misturá-los apaga os dois — a visita
    das 10h vira mais uma linha no meio de sete follow-ups, e a lista de tarefas
    ganha uma ordem que não significa nada. */
export interface DiaAgenda {
  /** Com hora, em ordem cronológica — é a faixa de horários do dia. */
  comHora: AgendaItem[];
  /** Sem hora: resolve quando der. Mantém a ordem em que já vieram. */
  semHora: AgendaItem[];
}

export function separarPorHorario(itens: AgendaItem[]): DiaAgenda {
  const comHora = itens.filter((i) => !!(i.hora || "").trim());
  const semHora = itens.filter((i) => !(i.hora || "").trim());
  comHora.sort((a, b) => (a.hora || "").localeCompare(b.hora || ""));
  return { comHora, semHora };
}

// Janela de "perto o suficiente" para aparecer na aba Pendentes — atrasados,
// hoje, e o que vence nos próximos 15 dias. O resto (não concluído, mas
// distante) fica escondido dessa aba para não afogar o que precisa de ação
// agora, mas continua contando no Resumo e visível na aba Todas.
export const AGENDA_PENDENTES_JANELA_DIAS = 15;

export function agendaTypeIcon(type: string, isVerificacao: boolean): string {
  if (isVerificacao) return "🔔";
  const icons: Record<string, string> = {
    "Retorno ao proprietÃ¡rio": "☎",
    "Retorno ao proprietário": "☎",
    Visita: "⌂",
    "PendÃªncia": "!",
    "Pendência": "!",
    "DocumentaÃ§Ã£o": "§",
    "Documentação": "§",
    "Follow-up": "↻",
  };
  return icons[type] || "•";
}

export function isAgendaAngariacaoVencida(a: AgendaItem | null | undefined): boolean {
  if (!a || a.done || !a.imovelId || a.date > todayISO()) return false;
  if (a.isVerificacaoDisponibilidade) return true;
  const text = `${a.type || ""} ${a.title || ""} ${a.notes || ""}`.toLowerCase();
  return (
    a.type === "Follow-up" ||
    text.includes("verificar disponibilidade") ||
    text.includes("vencimento") ||
    text.includes("angaria")
  );
}

export function isAgendaAngariacaoMonitorada(a: AgendaItem | null | undefined): boolean {
  if (!a || a.done || !a.imovelId) return false;
  if (a.isVerificacaoDisponibilidade) return true;
  const text = `${a.type || ""} ${a.title || ""} ${a.notes || ""}`.toLowerCase();
  return (
    a.type === "Follow-up" ||
    text.includes("verificar disponibilidade") ||
    text.includes("vencimento") ||
    text.includes("angaria")
  );
}

export interface VencimentoInfo {
  tone: "expired" | "soon" | "warning" | "ok";
  label: string;
}

/** Motivo estruturado que a transição de disponibilidade grava nos lembretes
    (`reason_code` do lembrete novo, `completion_reason` do concluído). É o
    único sinal usado: um lembrete concluído ou criado à mão continua sem rótulo. */
export const MOTIVO_AGENDA_DISPONIBILIDADE_CONFIRMADA = "disponibilidade-confirmada";

export const MOTIVO_AGENDA_IMOVEL_RETIRADO = "imovel_retirado";
export const MOTIVO_AGENDA_IMOVEL_ARQUIVADO = "imovel_arquivado";
export const MOTIVO_AGENDA_IMOVEL_PERDIDO = "imovel_perdido";
export const MOTIVO_AGENDA_IMOVEL_CANCELADO = "imovel_cancelado";
export const MOTIVO_AGENDA_IMOVEL_LOCADO = "imovel_locado";

export const TIPOS_AGENDA_ENCERRADOS_EM_LOCADO: readonly string[] = ["Follow-up", "Visita"];

export const ROTULO_MOTIVO_ENCERRAMENTO_IMOVEL: Record<string, string> = {
  [MOTIVO_AGENDA_IMOVEL_RETIRADO]: "Encerrado automaticamente — imóvel retirado da carteira",
  [MOTIVO_AGENDA_IMOVEL_ARQUIVADO]: "Encerrado automaticamente — lead arquivado",
  [MOTIVO_AGENDA_IMOVEL_PERDIDO]: "Encerrado automaticamente — imóvel marcado como Perdido",
  [MOTIVO_AGENDA_IMOVEL_CANCELADO]: "Encerrado automaticamente — imóvel cancelado",
  [MOTIVO_AGENDA_IMOVEL_LOCADO]: "Encerrado automaticamente — imóvel locado",
};

/** Rótulo operacional de um lembrete de verificação tocado pela automação;
    `null` para qualquer outro compromisso. */
export function rotuloAutomacaoLembrete(a: AgendaItem): string | null {
  if (!a.isVerificacaoDisponibilidade) return null;
  if (a.done) {
    return a.motivoConclusao === MOTIVO_AGENDA_DISPONIBILIDADE_CONFIRMADA
      ? "Concluído por confirmação de disponibilidade"
      : null;
  }
  return a.motivoCodigo === MOTIVO_AGENDA_DISPONIBILIDADE_CONFIRMADA
    ? "Próxima verificação programada automaticamente"
    : null;
}

/** Rótulo operacional de qualquer compromisso tocado pela automação — cobre
    tanto lembretes de disponibilidade quanto compromissos encerrados quando o
    imóvel saiu da carteira. */
export function rotuloAutomacaoAgenda(a: AgendaItem): string | null {
  const deLembrete = rotuloAutomacaoLembrete(a);
  if (deLembrete) return deLembrete;
  if (a.done && a.motivoConclusao && ROTULO_MOTIVO_ENCERRAMENTO_IMOVEL[a.motivoConclusao]) {
    return ROTULO_MOTIVO_ENCERRAMENTO_IMOVEL[a.motivoConclusao];
  }
  return null;
}

/** Motivo de encerramento automático para um imóvel que saiu da fila ativa;
    espelha `private.motivo_encerramento_agenda_imovel` no banco. */
export function motivoEncerramentoAgendaDoImovel(
  imovel: Pick<Imovel, "status" | "retirado" | "arquivado">,
): string | null {
  if (imovel.retirado === true) return MOTIVO_AGENDA_IMOVEL_RETIRADO;
  if (imovel.arquivado === true) return MOTIVO_AGENDA_IMOVEL_ARQUIVADO;
  if (imovel.status === "Perdido") return MOTIVO_AGENDA_IMOVEL_PERDIDO;
  if (imovel.status === "Cancelado") return MOTIVO_AGENDA_IMOVEL_CANCELADO;
  if (imovel.status === "Locado") return MOTIVO_AGENDA_IMOVEL_LOCADO;
  return null;
}

/** O compromisso pendente deve ser concluído automaticamente para este motivo? */
export function agendaDeveSerEncerradaPorMotivo(
  item: Pick<AgendaItem, "done" | "isVerificacaoDisponibilidade" | "type">,
  motivo: string,
): boolean {
  if (item.done) return false;
  if (motivo === MOTIVO_AGENDA_IMOVEL_LOCADO) {
    return !item.isVerificacaoDisponibilidade && TIPOS_AGENDA_ENCERRADOS_EM_LOCADO.includes(item.type);
  }
  if (motivo === MOTIVO_AGENDA_IMOVEL_ARQUIVADO) {
    return true;
  }
  return !item.isVerificacaoDisponibilidade;
}

/** Espelha localmente o encerramento automático feito pelo trigger do banco
    para atualizar a Agenda e o badge imediatamente sem depender de refresh. */
export function aplicarEncerramentoAgendaLocal(
  agenda: AgendaItem[],
  imovelIds: readonly string[],
  motivo: string,
): AgendaItem[] {
  if (imovelIds.length === 0) return agenda;
  const alvos = new Set(imovelIds);
  let mudou = false;
  const proxima = agenda.map((item) => {
    if (!item.imovelId || !alvos.has(item.imovelId)) return item;
    if (!agendaDeveSerEncerradaPorMotivo(item, motivo)) return item;
    mudou = true;
    return {
      ...item,
      done: true,
      origemConclusao: "automacao" as const,
      motivoConclusao: motivo,
    };
  });
  return mudou ? proxima : agenda;
}

export function agendaVencimentoInfo(a: AgendaItem): VencimentoInfo | null {
  if (!isAgendaAngariacaoMonitorada(a)) return null;
  const days = daysBetween(todayISO(), a.date);
  if (days == null) return null;
  if (days < 0) return { tone: "expired", label: "Vencido" };
  if (days < 7) return { tone: "soon", label: days === 0 ? "Vence hoje" : "Menos de 7 dias" };
  if (days <= 15) return { tone: "warning", label: "Entre 7 e 15 dias" };
  return { tone: "ok", label: "Mais de 15 dias" };
}

export function mensagemRenovacaoAngariacao(imovel: Imovel | null | undefined): string {
  const nome = imovel && imovel.proprietarioNome ? imovel.proprietarioNome.trim() : "";
  const saudacao = nome ? `Olá, ${nome}! Tudo bem?` : "Olá! Tudo bem?";
  return `${saudacao}

Percebemos que o período de angariação do seu imóvel chegou ao vencimento.

Gostaríamos de saber se você deseja renovar a parceria conosco para continuarmos trabalhando na divulgação e comercialização do imóvel.

Caso tenha interesse, estamos à disposição para dar continuidade ao atendimento.

Atenciosamente,
Equipe da imobiliária.`;
}

export function telefoneWhatsapp(telefone: string | null | undefined): string {
  const digits = String(telefone || "").replace(/\D/g, "");
  if (!digits) return "";
  if (digits.startsWith("55")) return digits;
  if (digits.length === 10 || digits.length === 11) return `55${digits}`;
  return digits;
}
