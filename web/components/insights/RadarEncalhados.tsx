"use client";

import { useEffect, useMemo, useState } from "react";
import { useRouter } from "next/navigation";
import { useAppStore } from "@/lib/store";
import { useSessao } from "@/components/SessaoProvider";
import { useCidadePadraoDaConta } from "@/lib/useCidadePadraoDaConta";
import { getSupabase } from "@/lib/persistencia/supabase";
import { mapearComparaveisMercado } from "@/lib/persistencia/comparaveisMercado";
import type { ComparavelAvaliacao } from "@/lib/calculo/avaliacao";
import {
  analisarImoveisEncalhados,
  type ItemImovelEncalhado,
} from "@/lib/calculo/imoveisEncalhados";
import { fmtMoney } from "@/lib/formatadores";
import { toast } from "@/lib/toast";
import { IconeInsight } from "./icones";

const JANELAS_DIAS = [30, 45, 60] as const;

function rotuloPosicao(item: ItemImovelEncalhado): { texto: string; classe: string } {
  if (item.situacaoPreco === "acima_mercado") {
    return {
      texto: item.percentualDesvio != null ? `+${item.percentualDesvio}% acima` : "Acima do mercado",
      classe: "insight-health warn",
    };
  }
  if (item.situacaoPreco === "alinhado") {
    return { texto: "Alinhado", classe: "insight-health pos" };
  }
  if (item.situacaoPreco === "abaixo_mercado") {
    return {
      texto: item.percentualDesvio != null ? `${item.percentualDesvio}% abaixo` : "Abaixo do mercado",
      classe: "insight-health pos",
    };
  }
  return { texto: "Sem referência", classe: "cell-dim" };
}

export default function RadarEncalhados() {
  const router = useRouter();
  const { usuario } = useSessao();
  const imoveis = useAppStore((s) => s.imoveis);
  const cidadePadrao = useCidadePadraoDaConta(usuario?.id);
  const [diasMinimos, setDiasMinimos] = useState<number>(30);
  const [comparaveisExternos, setComparaveisExternos] = useState<ComparavelAvaliacao[]>([]);
  const [carregado, setCarregado] = useState(false);
  const [copiadoId, setCopiadoId] = useState<string | null>(null);

  const temPublicados = useMemo(
    () => imoveis.some((i) => i.status === "Publicado" && !i.arquivado && !i.retiradoEm),
    [imoveis],
  );

  useEffect(() => {
    if (!temPublicados) return;
    let ativo = true;
    void (async () => {
      try {
        const { data, error } = await getSupabase()
          .from("comparaveis_mercado")
          .select("id, portal, id_externo, url, url_canonica, fingerprint_forte, titulo, tipo, endereco, bairro, cidade, estado, cidade_chave, regiao, area_m2, area_privativa_m2, area_total_m2, quartos, banheiros, vagas, valor_anunciado, publicado_em, primeiro_visto_em, ultimo_visto_em, status_anuncio")
          .eq("finalidade", "locacao")
          .order("ultimo_visto_em", { ascending: false })
          .limit(500);
        if (!ativo) return;
        if (!error && Array.isArray(data)) {
          setComparaveisExternos(
            mapearComparaveisMercado(data as Parameters<typeof mapearComparaveisMercado>[0]),
          );
        }
      } finally {
        if (ativo) setCarregado(true);
      }
    })();
    return () => {
      ativo = false;
    };
  }, [temPublicados]);
  const carregando = temPublicados && !carregado;

  const analise = useMemo(
    () =>
      analisarImoveisEncalhados(imoveis, comparaveisExternos, {
        diasMinimos,
        cidadePadrao: cidadePadrao.origem !== "nenhuma" ? cidadePadrao.cidade : null,
        ufPadrao: cidadePadrao.origem !== "nenhuma" ? cidadePadrao.uf : null,
      }),
    [imoveis, comparaveisExternos, diasMinimos, cidadePadrao],
  );

  if (!temPublicados) return null;

  async function copiarMensagem(item: ItemImovelEncalhado) {
    if (!item.mensagemAjuste) return;
    try {
      await navigator.clipboard.writeText(item.mensagemAjuste);
      setCopiadoId(item.imovelId);
      toast(`Mensagem de ajuste copiada para ${item.codigo}.`, "success");
      setTimeout(() => setCopiadoId((atual) => (atual === item.imovelId ? null : atual)), 2500);
    } catch {
      toast("Não foi possível copiar a mensagem automaticamente.", "error");
    }
  }

  return (
    <section className={`insight-group${analise.totalAcimaMercado > 0 ? " insight-group-attention" : ""}`}>
      <div className="insight-group-head">
        <span className="insight-group-icon">
          <IconeInsight nome="relogio" />
        </span>
        <div className="insight-group-headtext">
          <h2 className="insight-group-title">Radar de imóveis encalhados vs. mercado</h2>
          <p className="insight-group-sub">
            Imóveis publicados há {diasMinimos}+ dias cruzados com a Avaliação Rápida para identificar ajustes de preço
          </p>
        </div>
        {analise.totalAcimaMercado > 0 && (
          <span className="insight-attention-label">
            {analise.totalAcimaMercado} acima do mercado
          </span>
        )}
        <span className="insight-group-count">{analise.totalEncalhados}</span>
      </div>

      <div style={{ display: "flex", gap: "8px", flexWrap: "wrap", alignItems: "center", marginBottom: "12px" }}>
        {JANELAS_DIAS.map((dias) => (
          <button
            key={dias}
            type="button"
            className={diasMinimos === dias ? "btn btn-sm btn-primary" : "btn btn-sm"}
            onClick={() => setDiasMinimos(dias)}
          >
            {dias}+ dias publicados
          </button>
        ))}
        {carregando && <span className="cell-dim" style={{ fontSize: "12px" }}>Atualizando comparáveis...</span>}
      </div>

      {analise.itens.length === 0 ? (
        <p className="section-note">
          Nenhum imóvel ativo está publicado há {diasMinimos} dias ou mais sem locar.
        </p>
      ) : (
        <div className="card table-scroll" style={{ padding: 0 }}>
          <table>
            <thead>
              <tr>
                <th>Imóvel</th>
                <th>Tempo publicado</th>
                <th>Aluguel atual</th>
                <th>Referência de mercado</th>
                <th>Posição</th>
                <th>Ações</th>
              </tr>
            </thead>
            <tbody>
              {analise.itens.map((item) => {
                const pos = rotuloPosicao(item);
                return (
                  <tr key={item.imovelId}>
                    <td>
                      <div className="cell-strong">{item.codigo}</div>
                      <div className="cell-dim" style={{ fontSize: "12px" }}>
                        {item.bairro || item.endereco || "Sem endereço"}
                      </div>
                    </td>
                    <td className="cell-strong">{item.diasPublicado} dias</td>
                    <td>{item.valorAtual != null ? fmtMoney(item.valorAtual) : <span className="cell-dim">—</span>}</td>
                    <td>
                      {item.valorRecomendado != null ? (
                        <div>
                          <div className="cell-strong">{fmtMoney(item.valorRecomendado)}</div>
                          <div className="cell-dim" style={{ fontSize: "12px" }}>
                            {item.valorMinimo != null && item.valorMaximo != null
                              ? `${fmtMoney(item.valorMinimo)} a ${fmtMoney(item.valorMaximo)}`
                              : ""}
                            {item.nivelConfianca ? ` · ${item.nivelConfianca}` : ""}
                          </div>
                        </div>
                      ) : (
                        <span className="cell-dim" style={{ fontSize: "12px" }}>
                          {item.motivoSemReferencia || "Sem referência suficiente"}
                        </span>
                      )}
                    </td>
                    <td>
                      <span className={pos.classe}>{pos.texto}</span>
                    </td>
                    <td>
                      <div style={{ display: "flex", gap: "6px", flexWrap: "wrap" }}>
                        <button
                          type="button"
                          className="btn btn-sm"
                          onClick={() => router.push(`/avaliacao?imovel=${encodeURIComponent(item.imovelId)}`)}
                        >
                          Avaliar
                        </button>
                        {item.mensagemAjuste && (
                          <button
                            type="button"
                            className="btn btn-sm"
                            onClick={() => copiarMensagem(item)}
                          >
                            {copiadoId === item.imovelId ? "Copiada ✓" : "Copiar msg"}
                          </button>
                        )}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}
