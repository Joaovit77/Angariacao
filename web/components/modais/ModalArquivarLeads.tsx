"use client";

/* ================================================================
   MODAL DE ARQUIVAMENTO DE LEADS NÃO ANGARIADOS

   Permite arquivar de uma vez todos os leads que nunca chegaram a
   Angariado/Autorização assinada (ou apenas um subconjunto selecionado
   na Lista). Imóveis angariados, publicados, locados e retirados nunca
   entram na seleção. Status e histórico permanecem intactos no banco.
   ================================================================ */
import { useMemo, useState } from "react";
import { leadsElegiveisParaArquivamento, podeArquivarLead } from "@/lib/calculo/arquivamentoCarteira";
import { arquivarLeadsEmLote } from "@/lib/mutacoes";
import { useAppStore } from "@/lib/store";
import { useUiModal } from "@/lib/uiModal";

interface Props {
  /** Se informado, restringe aos IDs selecionados na Lista. Caso contrário,
      mostra todos os leads não angariados da carteira. */
  imovelIds?: string[];
}

export default function ModalArquivarLeads({ imovelIds }: Props) {
  const imoveis = useAppStore((s) => s.imoveis);
  const fecharModal = useUiModal((s) => s.fecharModal);
  const [salvando, setSalvando] = useState(false);

  const selecionadosExplicito = Boolean(imovelIds && imovelIds.length > 0);
  const elegiveis = useMemo(() => {
    if (selecionadosExplicito && imovelIds) {
      const conjunto = new Set(imovelIds);
      return imoveis.filter((i) => conjunto.has(i.id) && podeArquivarLead(i));
    }
    return leadsElegiveisParaArquivamento(imoveis);
  }, [imoveis, imovelIds, selecionadosExplicito]);

  const ignoradosPorProtecao = useMemo(() => {
    if (!selecionadosExplicito || !imovelIds) return 0;
    return Math.max(0, imovelIds.length - elegiveis.length);
  }, [imovelIds, selecionadosExplicito, elegiveis.length]);

  const porStatus = useMemo(() => {
    const mapa = new Map<string, number>();
    for (const imovel of elegiveis) {
      const chave = imovel.status || "Sem status";
      mapa.set(chave, (mapa.get(chave) ?? 0) + 1);
    }
    return [...mapa.entries()].sort((a, b) => b[1] - a[1]);
  }, [elegiveis]);

  async function confirmar() {
    if (salvando || elegiveis.length === 0) return;
    setSalvando(true);
    const resultado = await arquivarLeadsEmLote(elegiveis.map((i) => i.id));
    setSalvando(false);
    if (resultado.ok) {
      window.dispatchEvent(new Event("imoveis:arquivados"));
      fecharModal();
    }
  }

  return (
    <>
      <div className="modal-head">
        <h2>{selecionadosExplicito ? "Arquivar leads selecionados" : "Arquivar leads não angariados"}</h2>
        <button type="button" className="modal-close" aria-label="Fechar" onClick={fecharModal}>
          ✕
        </button>
      </div>
      <div className="modal-body">
        <p className="section-note" style={{ marginBottom: "14px" }}>
          Os leads arquivados saem do Pipeline ativo, do follow-up em lote e do Foco do dia, mas{" "}
          <strong>permanecem salvos no banco de dados</strong> com o status, notas e histórico intactos.
          Você pode consultar e reativar qualquer um deles na aba <strong>Arquivados</strong>.
        </p>

        <p className="section-note" style={{ marginBottom: "14px" }}>
          Imóveis que já chegaram a <strong>Angariado</strong>, <strong>Autorização assinada</strong>,{" "}
          <strong>Publicado</strong> ou <strong>Locado</strong>, além dos <strong>Retirados</strong>, nunca são
          arquivados por esta ação.
        </p>

        {ignoradosPorProtecao > 0 && (
          <p className="section-note" style={{ marginBottom: "14px" }}>
            {ignoradosPorProtecao === 1
              ? "1 imóvel selecionado foi mantido fora do arquivamento por já ser angariado, retirado ou arquivado."
              : `${ignoradosPorProtecao} imóveis selecionados foram mantidos fora do arquivamento por já serem angariados, retirados ou arquivados.`}
          </p>
        )}

        {elegiveis.length === 0 ? (
          <p className="section-note">
            Não há leads não angariados elegíveis para arquivamento neste momento.
          </p>
        ) : (
          <div style={{ display: "grid", gap: "10px" }}>
            <div>
              <strong>
                {elegiveis.length === 1
                  ? "1 lead será arquivado:"
                  : `${elegiveis.length} leads serão arquivados:`}
              </strong>
            </div>
            <ul style={{ margin: 0, paddingLeft: "18px", display: "grid", gap: "4px" }}>
              {porStatus.map(([status, quantidade]) => (
                <li key={status}>
                  {status}: <strong>{quantidade}</strong>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
      <div className="modal-foot">
        <button type="button" className="btn btn-ghost" onClick={fecharModal} disabled={salvando}>
          Cancelar
        </button>
        <button
          type="button"
          className="btn btn-primary"
          onClick={() => void confirmar()}
          disabled={salvando || elegiveis.length === 0}
        >
          {salvando
            ? "Arquivando…"
            : elegiveis.length === 1
              ? "Arquivar 1 lead"
              : `Arquivar ${elegiveis.length} leads`}
        </button>
      </div>
    </>
  );
}
