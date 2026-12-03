"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import type {
  BlocoAssistente,
  DadosBlocoAvaliacaoRapida,
  ItemAnuncioRadarAssistente,
} from "@/lib/assistente/tipos";
import { blocosComItens } from "@/lib/assistente/historico";
import { useSessao } from "@/components/SessaoProvider";
import { registrarAvaliacao } from "@/lib/persistencia/avaliacoes";
import { montarAbordagemAnuncioRadar } from "@/lib/calculo/abordagemRadar";
import { textoParaPreCadastro, type AnuncioCentralAngariacao } from "@/lib/calculo/centralAngariacao";
import { ORIGEM_GARIMPO_SITE } from "@/lib/constantes";
import { useAppStore } from "@/lib/store";
import { toast } from "@/lib/toast";
import { usePipelineUi } from "@/lib/uiPipeline";
import { useUiModal } from "@/lib/uiModal";
import styles from "./Assistente.module.css";
import RelatorioAnaliseAprofundadaView from "./RelatorioAnaliseAprofundada";

function CardAvaliacaoRapidaAssistente({
  itens,
  avaliacao,
}: {
  itens: Array<{ rotulo: string; valor: string; detalhe?: string }>;
  avaliacao: DadosBlocoAvaliacaoRapida;
}) {
  const router = useRouter();
  const { usuario } = useSessao();
  const [salvando, setSalvando] = useState(false);
  const [salva, setSalva] = useState(false);
  const [copiada, setCopiada] = useState(false);

  const podeSalvar = Boolean(usuario?.id) && avaliacao.resultado.valorRecomendado != null;

  async function salvarNoHistorico() {
    if (!usuario?.id || salvando || salva) return;
    setSalvando(true);
    try {
      await registrarAvaliacao(
        usuario.id,
        avaliacao.entrada,
        avaliacao.valorProprietario,
        avaliacao.resultado,
      );
      setSalva(true);
      toast("Avaliação salva no histórico.", "success");
    } catch {
      toast("Não foi possível salvar a avaliação no histórico.", "error");
    } finally {
      setSalvando(false);
    }
  }

  async function copiarMensagem() {
    if (!avaliacao.mensagemProprietario) return;
    try {
      await navigator.clipboard.writeText(avaliacao.mensagemProprietario);
      setCopiada(true);
      toast("Argumento copiado para o WhatsApp.", "success");
      setTimeout(() => setCopiada(false), 2500);
    } catch {
      toast("Não foi possível copiar automaticamente.", "error");
    }
  }

  function abrirTelaAvaliacao() {
    router.push(avaliacao.imovelId ? `/avaliacao?imovel=${encodeURIComponent(avaliacao.imovelId)}` : "/avaliacao");
  }

  return (
    <div className={styles.avaliacaoCard}>
      <div className={styles.metricas}>
        {itens.map((item) => (
          <div key={item.rotulo}>
            <span>{item.rotulo}</span>
            <b>{item.valor}</b>
          </div>
        ))}
      </div>
      {avaliacao.mensagemProprietario && (
        <details className={styles.avaliacaoMensagem}>
          <summary>Ver argumento pronto para o proprietário (WhatsApp)</summary>
          <p>{avaliacao.mensagemProprietario}</p>
        </details>
      )}
      <div className={styles.avaliacaoAcoes}>
        {podeSalvar && (
          <button
            type="button"
            className={salva ? styles.avaliacaoBtnSalvo : styles.avaliacaoBtnPrimario}
            onClick={salvarNoHistorico}
            disabled={salvando || salva}
          >
            {salva ? "Salva no histórico ✓" : salvando ? "Salvando..." : "Salvar no histórico"}
          </button>
        )}
        {avaliacao.mensagemProprietario && (
          <button type="button" className={styles.avaliacaoBtnSecundario} onClick={copiarMensagem}>
            {copiada ? "Mensagem copiada ✓" : "Copiar mensagem WhatsApp"}
          </button>
        )}
        <button type="button" className={styles.avaliacaoBtnSecundario} onClick={abrirTelaAvaliacao}>
          Abrir na Avaliação Rápida
        </button>
      </div>
    </div>
  );
}

function urlExternaSegura(url: string): string | null {
  try {
    const parsed = new URL(url);
    return parsed.protocol === "https:" || parsed.protocol === "http:" ? parsed.toString() : null;
  } catch {
    return null;
  }
}

function CardAnuncioRadarAssistente({ item }: { item: ItemAnuncioRadarAssistente }) {
  const router = useRouter();
  const abrirPreCadastro = useUiModal((s) => s.abrirPreCadastro);
  const empresa = useAppStore((s) => s.config.empresa);
  const [fotoFalhou, setFotoFalhou] = useState(false);
  const [abordagemCopiada, setAbordagemCopiada] = useState(false);
  const href = urlExternaSegura(item.url);
  const urlImagemSegura = item.imagem ? urlExternaSegura(item.imagem) : null;
  const srcFoto = urlImagemSegura && !fotoFalhou
    ? `/api/central-angariacao/imagem?url=${encodeURIComponent(urlImagemSegura)}`
    : null;
  const dataCurta = item.encontradoEm
    ? `${item.encontradoEm.slice(8, 10)}/${item.encontradoEm.slice(5, 7)}`
    : null;
  const detalhes = [
    item.quartos != null ? `${item.quartos} qto${item.quartos === 1 ? "" : "s"}` : null,
    item.areaM2 != null ? `${Math.round(item.areaM2)} m²` : null,
    item.bairro,
    dataCurta ? `Radar ${dataCurta}` : null,
  ].filter(Boolean).join(" · ");

  function levarParaPipeline() {
    const anuncioBase: AnuncioCentralAngariacao = {
      idExterno: item.id,
      portal: item.portal as AnuncioCentralAngariacao["portal"],
      titulo: item.titulo,
      descricao: item.descricao ?? null,
      preco: item.preco,
      endereco: item.endereco,
      bairro: item.bairro,
      cidade: item.cidade ?? null,
      estado: item.estado ?? null,
      url: item.url,
      anunciante: item.diretoProprietario ? "proprietario" : "incerto",
    };
    abrirPreCadastro({
      endereco: item.endereco || "",
      bairro: item.bairro || "",
      cidade: item.cidade || "",
      estado: item.estado || "",
      origemImovel: item.portal === "olx" ? "OLX / Canal Pro" : ORIGEM_GARIMPO_SITE,
      valorAluguel: item.preco,
      textoAnuncio: textoParaPreCadastro(anuncioBase),
    });
  }

  async function copiarAbordagem() {
    const msg = montarAbordagemAnuncioRadar(item, empresa);
    try {
      await navigator.clipboard.writeText(msg);
      setAbordagemCopiada(true);
      toast("Mensagem de abordagem copiada para o WhatsApp.", "success");
      setTimeout(() => setAbordagemCopiada(false), 2500);
    } catch {
      toast("Não foi possível copiar a mensagem automaticamente.", "error");
    }
  }

  return (
    <div className={srcFoto ? `${styles.radarItem} ${styles.radarItemComFoto}` : styles.radarItem}>
      {srcFoto && (
        <a
          href={href || undefined}
          target={href ? "_blank" : undefined}
          rel={href ? "noopener noreferrer" : undefined}
          className={styles.radarFotoLink}
          tabIndex={-1}
          aria-hidden="true"
        >
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={srcFoto}
            alt=""
            className={styles.radarFoto}
            loading="lazy"
            decoding="async"
            onError={() => setFotoFalhou(true)}
          />
        </a>
      )}
      <div className={styles.radarCorpo}>
        <div className={styles.radarItemTopo}>
          <div className={styles.radarSelos}>
            <span className={styles.radarPortal}>{item.portalRotulo}</span>
            {item.diretoProprietario && <span className={styles.radarSeloProp}>Direto c/ proprietário</span>}
            {item.enderecoCompleto && <span className={styles.radarSeloEnd}>Endereço completo</span>}
            {!item.visto && <span className={styles.radarSeloNovo}>Novo</span>}
          </div>
          {item.preco != null && (
            <strong className={styles.radarPreco}>
              R$ {Math.round(item.preco).toLocaleString("pt-BR")}
            </strong>
          )}
        </div>
        <strong className={styles.radarTitulo}>{item.endereco || item.titulo}</strong>
        {item.endereco && item.titulo && item.titulo !== item.endereco && (
          <small className={styles.radarSub}>{item.titulo}</small>
        )}
        {detalhes && <small className={styles.radarSub}>{detalhes}</small>}
        <div className={styles.radarAcoes}>
          {href && (
            <a
              href={href}
              target="_blank"
              rel="noopener noreferrer"
              className={styles.radarLinkPrimario}
            >
              Abrir anúncio ↗
            </a>
          )}
          <button
            type="button"
            className={styles.radarBtnSecundario}
            onClick={levarParaPipeline}
          >
            + Levar pro Pipeline
          </button>
          <button
            type="button"
            className={styles.radarBtnSecundario}
            onClick={copiarAbordagem}
          >
            {abordagemCopiada ? "Abordagem copiada ✓" : "Copiar abordagem"}
          </button>
          <button
            type="button"
            className={styles.radarBtnSecundario}
            onClick={() => router.push(`/avaliacao?radarAnuncio=${encodeURIComponent(item.id)}`)}
          >
            Avaliar
          </button>
        </div>
      </div>
    </div>
  );
}

export default function RespostaEstruturada({ blocos }: { blocos: BlocoAssistente[] }) {
  const router = useRouter();
  const aplicarBusca = usePipelineUi((s) => s.aplicarBusca);
  const abrirDrawer = usePipelineUi((s) => s.abrirDrawer);
  const abrirModal = useUiModal((s) => s.abrirModal);

  function abrirImovel(id: string, codigo: string) {
    aplicarBusca(codigo === "Sem codigo" ? "" : codigo);
    abrirDrawer(id);
    router.push("/pipeline");
  }

  return blocosComItens(blocos).map((bloco, indice) => (
    <section className={styles.bloco} key={`${bloco.tipo}-${indice}`}>
      <strong>{bloco.titulo}</strong>
      {bloco.tipo === "analise_aprofundada" && <RelatorioAnaliseAprofundadaView relatorio={bloco.relatorio} />}
      {bloco.tipo === "avaliacao_rapida" && <CardAvaliacaoRapidaAssistente itens={bloco.itens} avaliacao={bloco.avaliacao} />}
      {bloco.tipo === "anuncios_radar" && bloco.itens.map((item) => <CardAnuncioRadarAssistente key={item.id} item={item} />)}
      {bloco.tipo === "metricas" && <div className={styles.metricas}>{bloco.itens.map((item) => <div key={item.rotulo}><span>{item.rotulo}</span><b>{item.valor}</b></div>)}</div>}
      {bloco.tipo === "imoveis" && bloco.itens.map((item) => <button className={styles.item} type="button" key={item.id} onClick={() => abrirImovel(item.id, item.codigo)}><span><b>{item.codigo}</b> · {item.status}</span><small>{item.endereco}{item.bairro ? ` · ${item.bairro}` : ""}{item.marcoEm ? ` · ${item.marco} em ${item.marcoEm}` : ""}{item.diasSemMovimento != null ? ` · ${item.diasSemMovimento} dias` : ""}</small></button>)}
      {bloco.tipo === "agenda" && bloco.itens.map((item) => <button className={styles.item} type="button" key={item.id} onClick={() => { router.push("/agenda"); abrirModal("agenda", item.id); }}><span><b>{item.titulo}</b>{item.concluido ? " · concluido" : ""}</span><small>{item.data}{item.hora ? ` às ${item.hora}` : ""} · {item.tipo}</small>{item.automacao && <small>{item.automacao}</small>}</button>)}
      {bloco.tipo === "mensagens_agendadas" && bloco.itens.map((item) => <div className={styles.item} key={item.id}><span><b>{item.nomeProprietario}</b> · {item.situacao || item.status}</span><small>{item.dataEnvio}</small>{item.explicacao && <small>{item.explicacao}</small>}{item.resumoMensagem && <small>{item.resumoMensagem}</small>}</div>)}
      {bloco.tipo === "conversas_respondidas" && bloco.itens.map((item) => <div className={styles.item} key={item.imovelId}><span><b>{item.proprietario}</b> · {item.codigo}</span><small>{item.aguardandoCorretor ? "Aguardando sua resposta" : "Conversa em andamento"}{item.naoLidas ? ` · ${item.naoLidas} não lida${item.naoLidas === 1 ? "" : "s"}` : ""}</small><small>“{item.ultimaResposta}”</small>{!item.rascunhoDisponivel && <small>O conteúdo recebido precisa ser consultado manualmente.</small>}</div>)}
      {bloco.tipo === "historico" && bloco.itens.map((item, i) => <div className={styles.historico} key={`${item.data}-${i}`}><small>{item.data} · {item.tipo}</small><span>{item.texto}</span></div>)}
    </section>
  ));
}
