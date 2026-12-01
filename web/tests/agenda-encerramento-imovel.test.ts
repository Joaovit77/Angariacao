import { describe, expect, it } from "vitest";
import {
  aplicarEncerramentoAgendaLocal,
  MOTIVO_AGENDA_DISPONIBILIDADE_CONFIRMADA,
  MOTIVO_AGENDA_IMOVEL_ARQUIVADO,
  MOTIVO_AGENDA_IMOVEL_CANCELADO,
  MOTIVO_AGENDA_IMOVEL_LOCADO,
  MOTIVO_AGENDA_IMOVEL_PERDIDO,
  MOTIVO_AGENDA_IMOVEL_RETIRADO,
  motivoEncerramentoAgendaDoImovel,
  rotuloAutomacaoAgenda,
} from "@/lib/calculo/agenda";
import type { AgendaItem } from "@/lib/tipos";

function itemBase(parcial: Partial<AgendaItem> = {}): AgendaItem {
  return {
    id: "ag-1",
    title: "Follow-up — LD-10",
    type: "Follow-up",
    date: "2026-12-05",
    hora: "10:00",
    imovelId: "im-1",
    notes: "",
    done: false,
    isVerificacaoDisponibilidade: false,
    ...parcial,
  };
}

describe("Encerramento automático de compromissos da Agenda ao sair imóvel", () => {
  it("classifica corretamente o motivo de encerramento conforme o estado do imóvel", () => {
    expect(motivoEncerramentoAgendaDoImovel({ status: "Angariado", retirado: true, arquivado: false })).toBe(MOTIVO_AGENDA_IMOVEL_RETIRADO);
    expect(motivoEncerramentoAgendaDoImovel({ status: "Novo contato", retirado: false, arquivado: true })).toBe(MOTIVO_AGENDA_IMOVEL_ARQUIVADO);
    expect(motivoEncerramentoAgendaDoImovel({ status: "Perdido", retirado: false, arquivado: false })).toBe(MOTIVO_AGENDA_IMOVEL_PERDIDO);
    expect(motivoEncerramentoAgendaDoImovel({ status: "Cancelado", retirado: false, arquivado: false })).toBe(MOTIVO_AGENDA_IMOVEL_CANCELADO);
    expect(motivoEncerramentoAgendaDoImovel({ status: "Locado", retirado: false, arquivado: false })).toBe(MOTIVO_AGENDA_IMOVEL_LOCADO);

    expect(motivoEncerramentoAgendaDoImovel({ status: "Novo contato", retirado: false, arquivado: false })).toBeNull();
    expect(motivoEncerramentoAgendaDoImovel({ status: "Angariado", retirado: false, arquivado: false })).toBeNull();
    expect(motivoEncerramentoAgendaDoImovel({ status: "Publicado", retirado: false, arquivado: false })).toBeNull();
  });

  it("em imóvel retirado, perdido ou cancelado, conclui todos os compromissos pendentes comuns daquele imóvel", () => {
    const agenda: AgendaItem[] = [
      itemBase({ id: "a1", imovelId: "im-1", type: "Follow-up", done: false }),
      itemBase({ id: "a2", imovelId: "im-1", type: "Visita", done: false }),
      itemBase({ id: "a3", imovelId: "im-1", type: "Retorno ao proprietário", done: false }),
      itemBase({ id: "a4", imovelId: "im-1", type: "Follow-up", done: true, motivoConclusao: "manual" }),
      itemBase({ id: "a5", imovelId: "im-2", type: "Visita", done: false }),
      itemBase({ id: "a6", imovelId: null, type: "Pendência", done: false }),
    ];

    const depois = aplicarEncerramentoAgendaLocal(agenda, ["im-1"], MOTIVO_AGENDA_IMOVEL_RETIRADO);

    expect(depois.find((x) => x.id === "a1")).toMatchObject({
      done: true,
      origemConclusao: "automacao",
      motivoConclusao: MOTIVO_AGENDA_IMOVEL_RETIRADO,
    });
    expect(depois.find((x) => x.id === "a2")?.done).toBe(true);
    expect(depois.find((x) => x.id === "a3")?.done).toBe(true);
    // Já concluído manualmente não tem motivo sobrescrito
    expect(depois.find((x) => x.id === "a4")?.motivoConclusao).toBe("manual");
    // Outros imóveis e compromissos sem imóvel permanecem intactos
    expect(depois.find((x) => x.id === "a5")?.done).toBe(false);
    expect(depois.find((x) => x.id === "a6")?.done).toBe(false);
  });

  it("em imóvel Locado, conclui apenas Follow-up e Visita, preservando compromissos manuais pós-locação", () => {
    const agenda: AgendaItem[] = [
      itemBase({ id: "l1", imovelId: "im-1", type: "Follow-up", done: false }),
      itemBase({ id: "l2", imovelId: "im-1", type: "Visita", done: false }),
      itemBase({ id: "l3", imovelId: "im-1", type: "Documentação", title: "Assinar contrato e entrega de chaves", done: false }),
      itemBase({ id: "l4", imovelId: "im-1", type: "Vistoria", title: "Vistoria de entrada", done: false }),
    ];

    const depois = aplicarEncerramentoAgendaLocal(agenda, ["im-1"], MOTIVO_AGENDA_IMOVEL_LOCADO);

    expect(depois.find((x) => x.id === "l1")).toMatchObject({
      done: true,
      motivoConclusao: MOTIVO_AGENDA_IMOVEL_LOCADO,
    });
    expect(depois.find((x) => x.id === "l2")?.done).toBe(true);
    expect(depois.find((x) => x.id === "l3")?.done).toBe(false);
    expect(depois.find((x) => x.id === "l4")?.done).toBe(false);
  });

  it("exibe rótulo operacional claro na Agenda para compromissos encerrados automaticamente", () => {
    expect(
      rotuloAutomacaoAgenda(
        itemBase({ done: true, origemConclusao: "automacao", motivoConclusao: MOTIVO_AGENDA_IMOVEL_RETIRADO }),
      ),
    ).toBe("Encerrado automaticamente — imóvel retirado da carteira");

    expect(
      rotuloAutomacaoAgenda(
        itemBase({ done: true, origemConclusao: "automacao", motivoConclusao: MOTIVO_AGENDA_IMOVEL_PERDIDO }),
      ),
    ).toBe("Encerrado automaticamente — imóvel marcado como Perdido");

    expect(
      rotuloAutomacaoAgenda(
        itemBase({ done: true, origemConclusao: "automacao", motivoConclusao: MOTIVO_AGENDA_IMOVEL_ARQUIVADO }),
      ),
    ).toBe("Encerrado automaticamente — lead arquivado");

    expect(
      rotuloAutomacaoAgenda(
        itemBase({
          done: true,
          isVerificacaoDisponibilidade: true,
          motivoConclusao: MOTIVO_AGENDA_DISPONIBILIDADE_CONFIRMADA,
        }),
      ),
    ).toBe("Concluído por confirmação de disponibilidade");

    expect(rotuloAutomacaoAgenda(itemBase({ done: true, motivoConclusao: null }))).toBeNull();
  });
});
