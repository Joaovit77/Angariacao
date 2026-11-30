import { describe, expect, it, vi } from "vitest";
import type { SupabaseClient } from "@supabase/supabase-js";
import {
  ehImovelAngariadoOuCarteira,
  leadsElegiveisParaArquivamento,
  podeArquivarLead,
  podeReativarLeadArquivado,
  resumoArquivamento,
} from "@/lib/calculo/arquivamentoCarteira";
import {
  filtrarImoveis,
  filtrosPipelineVazios,
  pipelineColFiltersVazios,
} from "@/lib/calculo/filtros";
import { selecionarFollowUp, selecionarVerificacaoDisponibilidade } from "@/lib/calculo/followup";
import { isStale } from "@/lib/calculo/motor";
import { linhaTemperatura } from "@/lib/calculo/temperatura";
import { motivoInelegibilidadeSemResposta } from "@/lib/calculo/statusSemResposta";
import { imovelBloqueiaMensagemLivre } from "@/lib/calculo/mensagemLivreImovel";
import { negociacaoAtiva } from "@/lib/calculo/conversas";
import { encerramentoPorResposta } from "@/lib/calculo/webhookWhatsapp";
import { notificacoesDaCentral } from "@/lib/calculo/notificacoes";
import { focoInteligenteDoDia } from "@/lib/calculo/focoDia";
import {
  fromDbImovel,
  preservarCamposSemEscritaGarantida,
  toDbImovel,
  type DbImovelRow,
} from "@/lib/persistencia/mapeadores";
import { POLITICAS_ACOES_ASSISTENTE } from "@/lib/assistente/politicas";
import { CATALOGO_CAPACIDADES_ASSISTENTE } from "@/lib/assistente/capacidades";
import { textoResultadoConfirmacao } from "@/lib/assistente/confirmacao";
import {
  normalizarAcao,
  prepararArquivamentoLeads,
} from "@/lib/servidor/assistente/acoes";
import type { Imovel } from "@/lib/tipos";

function imovelBase(parcial: Partial<Imovel> = {}): Imovel {
  return {
    id: "11111111-1111-4111-8111-111111111111",
    codigo: "LD-100",
    endereco: "Rua das Flores, 100",
    bairro: "Centro",
    cidade: "Londrina",
    tipo: "Apartamento",
    valorAluguel: 2000,
    valorCondominio: 400,
    proprietarioNome: "Maria Silva",
    proprietarioTelefone: "(43) 99999-1111",
    dataAngariacao: "2026-09-01",
    status: "Novo contato",
    statusHistory: [{ status: "Novo contato", date: "2026-09-01" }],
    notas: [],
    tentativas: [],
    retirado: false,
    arquivado: false,
    arquivadoEm: null,
    ...parcial,
  };
}

describe("Arquivamento de leads não angariados", () => {
  it("protege imóveis angariados, publicados, locados, retirados e já arquivados", () => {
    const novo = imovelBase({ id: "1", status: "Novo contato" });
    const semResposta = imovelBase({ id: "2", status: "Sem resposta", statusHistory: [{ status: "Novo contato", date: "2026-09-01" }, { status: "Sem resposta", date: "2026-09-05" }] });
    const perdidoNuncaAngariado = imovelBase({ id: "3", status: "Perdido", statusHistory: [{ status: "Novo contato", date: "2026-09-01" }, { status: "Perdido", date: "2026-09-10" }] });
    const angariado = imovelBase({ id: "4", status: "Angariado", statusHistory: [{ status: "Angariado", date: "2026-09-02" }] });
    const autorizacao = imovelBase({ id: "5", status: "Autorização assinada", statusHistory: [{ status: "Autorização assinada", date: "2026-09-02" }] });
    const publicado = imovelBase({ id: "6", status: "Publicado", statusHistory: [{ status: "Publicado", date: "2026-09-02" }] });
    const locado = imovelBase({ id: "7", status: "Locado", statusHistory: [{ status: "Locado", date: "2026-09-02" }] });
    const perdidoMasJaAngariado = imovelBase({
      id: "8",
      status: "Perdido",
      statusHistory: [
        { status: "Novo contato", date: "2026-09-01" },
        { status: "Angariado", date: "2026-09-03" },
        { status: "Perdido", date: "2026-09-10" },
      ],
    });
    const retirado = imovelBase({ id: "9", status: "Angariado", retirado: true });
    const jaArquivado = imovelBase({ id: "10", status: "Novo contato", arquivado: true, arquivadoEm: "2026-11-30" });

    expect(podeArquivarLead(novo)).toBe(true);
    expect(podeArquivarLead(semResposta)).toBe(true);
    expect(podeArquivarLead(perdidoNuncaAngariado)).toBe(true);

    expect(ehImovelAngariadoOuCarteira(angariado)).toBe(true);
    expect(podeArquivarLead(angariado)).toBe(false);
    expect(podeArquivarLead(autorizacao)).toBe(false);
    expect(podeArquivarLead(publicado)).toBe(false);
    expect(podeArquivarLead(locado)).toBe(false);
    expect(podeArquivarLead(perdidoMasJaAngariado)).toBe(false);
    expect(podeArquivarLead(retirado)).toBe(false);
    expect(podeArquivarLead(jaArquivado)).toBe(false);

    expect(podeReativarLeadArquivado(jaArquivado)).toBe(true);
    expect(podeReativarLeadArquivado(novo)).toBe(false);
    expect(resumoArquivamento(jaArquivado)).toContain("30/11/2026");

    const elegiveis = leadsElegiveisParaArquivamento([
      novo, semResposta, perdidoNuncaAngariado, angariado, autorizacao,
      publicado, locado, perdidoMasJaAngariado, retirado, jaArquivado,
    ]);
    expect(elegiveis.map((i) => i.id)).toEqual(["1", "2", "3"]);
  });

  it("remove arquivados do Pipeline ativo (Lista e Kanban) e exibe apenas na aba Arquivados", () => {
    const ativo = imovelBase({ id: "a", codigo: "LD-1" });
    const retirado = imovelBase({ id: "r", codigo: "LD-2", status: "Angariado", retirado: true });
    const arquivado = imovelBase({ id: "q", codigo: "LD-3", arquivado: true, arquivadoEm: "2026-11-30" });
    const todos = [ativo, retirado, arquivado];
    const filtros = filtrosPipelineVazios();
    const col = pipelineColFiltersVazios();

    expect(filtrarImoveis(todos, filtros, "lista", col).map((i) => i.id)).toEqual(["a"]);
    expect(filtrarImoveis(todos, filtros, "kanban", col).map((i) => i.id)).toEqual(["a"]);
    expect(filtrarImoveis(todos, filtros, "retirados", col).map((i) => i.id)).toEqual(["r"]);
    expect(filtrarImoveis(todos, filtros, "arquivados", col).map((i) => i.id)).toEqual(["q"]);
  });

  it("exclui leads arquivados de follow-up, disponibilidade, estagnação, termômetro, sem resposta e mensagem livre", () => {
    const arq = imovelBase({
      status: "Sem resposta",
      arquivado: true,
      arquivadoEm: "2026-11-30",
      tentativas: [
        { id: "t1", data: "2026-09-02T10:00", canal: "WhatsApp", resultado: "sem-resposta" },
        { id: "t2", data: "2026-09-10T10:00", canal: "WhatsApp", resultado: "sem-resposta" },
        { id: "t3", data: "2026-09-20T10:00", canal: "WhatsApp", resultado: "sem-resposta" },
      ],
    });

    expect(selecionarFollowUp([arq], "2026-11-30").elegiveis).toHaveLength(0);
    expect(selecionarVerificacaoDisponibilidade([arq], "2026-11-30").elegiveis).toHaveLength(0);
    expect(isStale(imovelBase({ arquivado: true, status: "Novo contato" }), "2026-11-30")).toBe(false);
    expect(linhaTemperatura(imovelBase({ arquivado: true, status: "Novo contato" }), "2026-11-30")).toBeNull();
    expect(motivoInelegibilidadeSemResposta(imovelBase({ arquivado: true, status: "Novo contato" }))).toBe("imovel_arquivado");
    expect(imovelBloqueiaMensagemLivre(arq)).toBe(true);
    expect(negociacaoAtiva(imovelBase({ arquivado: true, status: "Em negociação" }))).toBe(false);
  });

  it("no WhatsApp, não encerra automaticamente lead arquivado e emite aviso de que o lead arquivado respondeu", () => {
    const arqRespondido = imovelBase({
      arquivado: true,
      arquivadoEm: "2026-11-29",
      notas: [
        {
          id: "wa:msg-1",
          data: "2026-11-30T10:00",
          texto: "Oi, ainda tenho interesse em alugar!",
          origem: "webhook-evolution",
          direcao: "recebida",
        },
      ],
    });

    expect(
      encerramentoPorResposta(
        { status: arqRespondido.status, statusHistory: arqRespondido.statusHistory, retirado: false, arquivado: true },
        "Imóvel já alugado por conta própria",
        "2026-11-30",
      ),
    ).toBeNull();

    const notifs = notificacoesDaCentral([arqRespondido]);
    expect(notifs).toHaveLength(1);
    expect(notifs[0].titulo).toBe("Maria Silva (lead arquivado) respondeu");

    const foco = focoInteligenteDoDia([arqRespondido], [], [], "2026-11-30");
    expect(foco.imoveisParados).toBe(0);
    expect(foco.respostasPendentes).toBe(1);
    expect(foco.acoes[0].motivo).toContain("Lead arquivado respondeu");
  });

  it("não envia arquivado no toDbImovel e preserva o campo em payloads parciais", () => {
    const arq = imovelBase({ arquivado: true, arquivadoEm: "2026-11-30" });
    const dbPayload = toDbImovel(arq, "user-1") as Record<string, unknown>;
    expect("arquivado" in dbPayload).toBe(false);
    expect("arquivado_em" in dbPayload).toBe(false);

    const linha = {
      id: arq.id,
      user_id: "user-1",
      endereco: arq.endereco,
      status: arq.status,
      arquivado: true,
      arquivado_em: "2026-11-30",
    } as unknown as DbImovelRow;
    const mapeado = fromDbImovel(linha);
    expect(mapeado.arquivado).toBe(true);
    expect(mapeado.arquivadoEm).toBe("2026-11-30");

    const parcial = fromDbImovel({ id: arq.id, user_id: "user-1", endereco: "Nova Rua", status: arq.status } as unknown as DbImovelRow);
    const preservado = preservarCamposSemEscritaGarantida(parcial, mapeado, (c) => c.coluna === "finalidade");
    expect(preservado.arquivado).toBe(true);
    expect(preservado.arquivadoEm).toBe("2026-11-30");
  });

  it("expõe controle do Assistente com confirmação obrigatória e normaliza a ação arquivar_leads_em_lote", async () => {
    expect(POLITICAS_ACOES_ASSISTENTE.arquivar_leads_em_lote).toEqual({
      nivel: "high",
      modo: "confirmacao",
      reversivel: true,
    });
    expect(
      CATALOGO_CAPACIDADES_ASSISTENTE.some(
        (c) => c.id === "arquivar_leads_em_lote" && c.ferramentas.includes("preparar_arquivamento_leads"),
      ),
    ).toBe(true);

    const acaoBruta = {
      id: "22222222-2222-4222-8222-222222222222",
      tipo: "arquivar_leads_em_lote",
      estado: "ready_for_confirmation",
      expiraEm: "2026-11-30T14:00:00Z",
      entidade: {
        imoveis: [
          {
            id: "11111111-1111-4111-8111-111111111111",
            codigo: "LD-100",
            endereco: "Rua das Flores, 100",
            statusPreparado: "Novo contato",
          },
        ],
      },
      dados: { quantidade: 1 },
    };
    const normalizada = normalizarAcao(acaoBruta);
    expect(normalizada?.tipo).toBe("arquivar_leads_em_lote");
    expect(normalizada?.requerConfirmacao).toBe(true);

    const concluida = normalizarAcao({
      ...acaoBruta,
      estado: "succeeded",
      resultado: {
        arquivados: [{ id: "11111111-1111-4111-8111-111111111111", codigo: "LD-100" }],
        ignorados: [],
        totalArquivados: 1,
        totalIgnorados: 0,
      },
    });
    expect(concluida && textoResultadoConfirmacao(concluida)).toContain("1 lead foi arquivado");

    const rpc = vi.fn().mockResolvedValue({ data: { ok: true, acao: acaoBruta }, error: null });
    const supabaseMock = { rpc } as unknown as SupabaseClient;
    const sessaoId = "33333333-3333-4333-8333-333333333333";
    const resp = await prepararArquivamentoLeads(supabaseMock, { sessaoId, imovelIds: null });
    expect(resp.ok).toBe(true);
    expect(rpc).toHaveBeenCalledWith("preparar_acao_assistente_arquivar_leads", {
      p_sessao_id: sessaoId,
      p_imovel_ids: null,
    });
  });
});
