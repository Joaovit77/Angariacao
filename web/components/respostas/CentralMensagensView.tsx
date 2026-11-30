"use client";

import { useCallback, useDeferredValue, useEffect, useMemo, useRef, useState } from "react";
import { rotuloUsuario, useSessao } from "@/components/SessaoProvider";
import Icone from "@/components/Icone";
import EnsinarIa from "@/components/ia/EnsinarIa";
import FeedbackSugestaoIa from "@/components/ia/FeedbackSugestaoIa";
import {
  contagensConversas,
  conversasDosImoveis,
  filtrarConversas,
  valorMonetarioContexto,
  type ConversaImovel,
  type FiltroPrincipalConversas,
  type FiltrosConversas,
  type MensagemConversa,
} from "@/lib/calculo/conversas";
import { mapaOutrosImoveisPorId } from "@/lib/calculo/contextoProprietario";
import { conversaSelecionadaEstavel } from "@/lib/calculo/estabilidadeMensagens";
import { resumoRetirada } from "@/lib/calculo/retiradaCarteira";
import {
  ordenarTelefonesPossiveis,
  ROTULO_STATUS_TELEFONE_POSSIVEL,
} from "@/lib/calculo/telefonesPossiveis";
import { aplicarModeloUsuario, linkWhatsapp, mensagemFalhaEnvio } from "@/lib/calculo/whatsapp";
import { todayISO } from "@/lib/datas";
import { deveOferecerEnsinoAposFeedback } from "@/lib/ensinarIaAcoes";
import { enviarWhatsapp } from "@/lib/envioWhatsapp";
import { registrarFeedbackSugestaoIa } from "@/lib/feedbackSugestaoIa";
import { fmtDate } from "@/lib/formatadores";
import { rascunharResposta } from "@/lib/ia";
import {
  feedbackDoEnvio,
  type PedidoFeedbackSugestaoIa,
  type ReferenciaSugestaoIa,
} from "@/lib/ia/feedback";
import { imoveisComAgendamentoAtivo } from "@/lib/mensagensAgendadas";
import { marcarRespostasLidas, promoverTelefonePossivelImovel, recarregarEstado } from "@/lib/mutacoes";
import { useAppStore } from "@/lib/store";
import { toast } from "@/lib/toast";
import { useMensagensAgendadas } from "@/lib/useMensagensAgendadas";
import { useUiModal } from "@/lib/uiModal";
import type { AgendaItem, Imovel } from "@/lib/tipos";

const FILTROS_INICIAIS: FiltrosConversas = {
  principal: "todas",
  naoLidas: false,
  agendadas: false,
};

const ROTULOS_PRINCIPAIS: Array<{
  id: FiltroPrincipalConversas;
  texto: string;
  contagem: "todas" | "emAndamento" | "naoRespondidas";
}> = [
  { id: "todas", texto: "Todas", contagem: "todas" },
  { id: "em-andamento", texto: "Em andamento", contagem: "emAndamento" },
  { id: "nao-respondidas", texto: "Não respondidas", contagem: "naoRespondidas" },
];

function nomeConversa(imovel: Imovel): string {
  return imovel.proprietarioNome?.trim() || "Proprietário não informado";
}

function iniciais(nome: string): string {
  const partes = nome.trim().split(/\s+/).filter(Boolean);
  return ((partes[0]?.[0] || "?") + (partes.length > 1 ? partes.at(-1)?.[0] || "" : "")).toUpperCase();
}

function codigoImovel(imovel: Imovel): string {
  return imovel.codigo || imovel.referenciaCrm || "Sem código";
}

function horaMensagem(data: string): string {
  const hora = data.match(/T(\d{2}:\d{2})/)?.[1];
  return hora || "";
}

function rotuloDataLista(data: string): string {
  const dia = data.slice(0, 10);
  if (dia === todayISO()) return horaMensagem(data);
  return fmtDate(dia);
}

function rotuloDia(dia: string): string {
  return dia === todayISO() ? "Hoje" : fmtDate(dia);
}

interface TipoConteudo {
  recebido: string;
  enviado: string;
}

const TIPOS_CONTEUDO: Array<[string, TipoConteudo]> = [
  ["audio", { recebido: "Áudio recebido", enviado: "Áudio enviado" }],
  ["image", { recebido: "Imagem recebida", enviado: "Imagem enviada" }],
  ["video", { recebido: "Vídeo recebido", enviado: "Vídeo enviado" }],
  ["document", { recebido: "Documento recebido", enviado: "Documento enviado" }],
  ["sticker", { recebido: "Figurinha recebida", enviado: "Figurinha enviada" }],
  ["location", { recebido: "Localização recebida", enviado: "Localização enviada" }],
  ["contact", { recebido: "Contato recebido", enviado: "Contato enviado" }],
];

function descricaoConteudo(mensagem: MensagemConversa): string | null {
  const identificacao = `${mensagem.tipo} ${mensagem.texto}`.toLocaleLowerCase("pt-BR");
  const encontrado = TIPOS_CONTEUDO.find(([chave]) => identificacao.includes(chave));
  if (!encontrado) return null;
  return mensagem.direcao === "enviada" ? encontrado[1].enviado : encontrado[1].recebido;
}

function conteudoIndisponivel(mensagem: MensagemConversa): boolean {
  return mensagem.soMidia || !mensagem.texto.trim();
}

function previaMensagem(mensagem: MensagemConversa): string {
  const prefixo = mensagem.direcao === "enviada" ? "Você: " : "";
  if (conteudoIndisponivel(mensagem)) {
    return prefixo + (descricaoConteudo(mensagem) || "Conteúdo não disponível");
  }
  return prefixo + mensagem.texto;
}

function estadoConversa(conversa: ConversaImovel): string {
  if (conversa.naoLidas > 0) return "Nova mensagem";
  if (conversa.emAndamento) return "Em andamento";
  if (conversa.naoRespondida) return "Aguardando retorno";
  return "Negociação encerrada";
}

function mensagemEstadoVazio(busca: string, filtros: FiltrosConversas): {
  titulo: string;
  descricao: string;
} {
  if (busca.trim()) {
    return { titulo: "Nenhuma conversa encontrada.", descricao: "Revise o termo buscado ou os filtros ativos." };
  }
  if (filtros.agendadas) {
    return { titulo: "Nenhuma conversa com mensagem agendada.", descricao: "Os agendamentos continuam disponíveis na gestão completa." };
  }
  if (filtros.naoLidas) {
    return { titulo: "Nenhuma mensagem não lida.", descricao: "As mensagens novas aparecerão aqui automaticamente." };
  }
  if (filtros.principal === "em-andamento") {
    return { titulo: "Nenhuma conversa em andamento.", descricao: "Uma resposta válida do contato fará a conversa aparecer aqui." };
  }
  if (filtros.principal === "nao-respondidas") {
    return { titulo: "Todas as conversas receberam retorno.", descricao: "Só aparecem aqui contatos ativos sem nenhuma resposta recebida." };
  }
  return { titulo: "Nenhuma conversa disponível.", descricao: "As conversas aparecem quando há histórico confirmado de WhatsApp." };
}

function ListaConversas({
  conversas,
  outrosPorImovel,
  selecionadaId,
  busca,
  filtros,
  contagens,
  atualizando,
  carregandoFiltro,
  erro,
  aoBuscar,
  aoFiltrarPrincipal,
  aoAlternarNaoLidas,
  aoAlternarAgendadas,
  aoSelecionar,
  aoAtualizar,
  aoAbrirAgendadas,
}: {
  conversas: ConversaImovel[];
  outrosPorImovel: ReadonlyMap<string, Imovel[]>;
  selecionadaId: string | null;
  busca: string;
  filtros: FiltrosConversas;
  contagens: ReturnType<typeof contagensConversas>;
  atualizando: boolean;
  carregandoFiltro: boolean;
  erro: string;
  aoBuscar: (valor: string) => void;
  aoFiltrarPrincipal: (filtro: FiltroPrincipalConversas) => void;
  aoAlternarNaoLidas: () => void;
  aoAlternarAgendadas: () => void;
  aoSelecionar: (id: string) => void;
  aoAtualizar: () => void;
  aoAbrirAgendadas: () => void;
}) {
  const vazio = mensagemEstadoVazio(busca, filtros);
  return (
    <aside className="mensagens-lista" aria-label="Conversas de mensagens">
      <div className="mensagens-lista-head">
        <div className="mensagens-titulo-linha">
          <div>
            <span className="mensagens-kicker">Conversas</span>
            <strong className="mensagens-lista-total">{conversas.length} exibidas</strong>
          </div>
          <button
            type="button"
            className="mensagens-icon-btn"
            onClick={aoAtualizar}
            disabled={atualizando}
            title="Atualizar conversas"
            aria-label="Atualizar conversas"
          >
            <span className={atualizando ? "mensagens-girando" : ""}>
              <Icone nome="atualizar" tamanho={19} />
            </span>
          </button>
        </div>

        <label className="mensagens-busca">
          <Icone nome="buscar" tamanho={17} />
          <input
            value={busca}
            onChange={(evento) => aoBuscar(evento.target.value)}
            placeholder="Buscar conversas"
            aria-label="Buscar conversas"
          />
        </label>

        <div className="mensagens-filtros principais" aria-label="Filtros principais de conversa">
          {ROTULOS_PRINCIPAIS.map((filtro) => (
            <button
              type="button"
              key={filtro.id}
              className={filtros.principal === filtro.id ? "active" : ""}
              onClick={() => aoFiltrarPrincipal(filtro.id)}
            >
              <span>{filtro.texto}</span>
              <b>{contagens[filtro.contagem]}</b>
            </button>
          ))}
        </div>

        <div className="mensagens-filtros secundarios" aria-label="Filtros rápidos de conversa">
          <button
            type="button"
            className={filtros.naoLidas ? "active" : ""}
            aria-pressed={filtros.naoLidas}
            onClick={aoAlternarNaoLidas}
          >
            <span>Não lidas</span><b>{contagens.naoLidas}</b>
          </button>
          <button
            type="button"
            className={filtros.agendadas ? "active" : ""}
            aria-pressed={filtros.agendadas}
            onClick={aoAlternarAgendadas}
          >
            <span>Agendadas</span><b>{contagens.agendadas}</b>
          </button>
          <button
            type="button"
            className="mensagens-gerenciar"
            onClick={aoAbrirAgendadas}
            title="Abrir agendamentos e programar uma mensagem"
          >
            Agendar
          </button>
        </div>

        {erro ? (
          <div className="mensagens-erro" role="alert">
            <span>{erro}</span>
            <button type="button" onClick={aoAtualizar}>Tentar novamente</button>
          </div>
        ) : null}
      </div>

      <div className="mensagens-lista-scroll">
        {carregandoFiltro ? (
          <div className="mensagens-lista-carregando" role="status">Carregando agendamentos…</div>
        ) : conversas.length === 0 ? (
          <div className="mensagens-vazio compacto">
            <strong>{vazio.titulo}</strong>
            <p>{vazio.descricao}</p>
          </div>
        ) : (
          conversas.map((conversa) => {
            const { imovel } = conversa;
            const selecionada = selecionadaId === imovel.id;
            const outros = outrosPorImovel.get(imovel.id) || [];
            return (
              <button
                type="button"
                className={`mensagens-item${selecionada ? " active" : ""}`}
                key={imovel.id}
                onClick={() => aoSelecionar(imovel.id)}
                aria-current={selecionada ? "true" : undefined}
              >
                <span className="mensagens-avatar">{iniciais(nomeConversa(imovel))}</span>
                <span className="mensagens-item-corpo">
                  <span className="mensagens-item-topo">
                    <strong>{nomeConversa(imovel)}</strong>
                    <time>{rotuloDataLista(conversa.ultima.data)}</time>
                  </span>
                  <span className="mensagens-previa">{previaMensagem(conversa.ultima)}</span>
                  <span className="mensagens-item-meta">
                    <span>{codigoImovel(imovel)}</span>
                    {outros.length > 0 ? (
                      <span
                        className="mensagens-multi-imoveis"
                        title={`Este proprietário tem mais ${outros.length} ${outros.length === 1 ? "imóvel" : "imóveis"}: ${outros.map((item) => codigoImovel(item)).join(", ")}`}
                      >
                        +{outros.length} {outros.length === 1 ? "imóvel" : "imóveis"}
                      </span>
                    ) : null}
                    {conversa.pendenciaAtribuicao ? (
                      <span
                        className="mensagens-pendencia-tag"
                        title="Última mensagem chegou em empate entre vários imóveis — ações automáticas foram seguradas"
                      >
                        Confirmar imóvel
                      </span>
                    ) : null}
                    {imovel.bairro || imovel.edificio ? <><i>·</i><span>{imovel.bairro || imovel.edificio}</span></> : null}
                    {imovel.responsavel ? <><i>·</i><span>{imovel.responsavel}</span></> : null}
                  </span>
                </span>
                {conversa.naoLidas > 0 ? (
                  <span className="mensagens-nao-lidas" aria-label={`${conversa.naoLidas} mensagens não lidas`}>
                    {conversa.naoLidas}
                  </span>
                ) : null}
              </button>
            );
          })
        )}
      </div>
    </aside>
  );
}

function Timeline({
  conversa,
  bannerPendencia,
  aoAbrirWhatsapp,
}: {
  conversa: ConversaImovel;
  bannerPendencia?: React.ReactNode;
  aoAbrirWhatsapp: () => void;
}) {
  const fimRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    fimRef.current?.scrollIntoView({ block: "end" });
  }, [conversa.imovel.id, conversa.mensagens.length]);

  return (
    <div className="mensagens-timeline" aria-label="Histórico da conversa">
      {bannerPendencia}
      {conversa.mensagens.map((mensagem, indice) => {
        const novoDia = indice === 0 || conversa.mensagens[indice - 1].dia !== mensagem.dia;
        const descricao = descricaoConteudo(mensagem);
        const indisponivel = conteudoIndisponivel(mensagem);
        return (
          <div key={mensagem.id} className="mensagens-timeline-grupo">
            {novoDia ? <div className="mensagens-separador"><span>{rotuloDia(mensagem.dia)}</span></div> : null}
            <div className={`mensagens-balao ${mensagem.direcao}${indisponivel ? " somente-midia" : ""}`}>
              {descricao && !indisponivel ? (
                <div className="mensagens-midia-tipo">
                  <Icone nome="anexo" tamanho={15} />
                  <span>{descricao} · texto disponível</span>
                </div>
              ) : null}
              {indisponivel ? (
                <div className="mensagens-conteudo-indisponivel">
                  <span className="mensagens-midia-tipo">
                    <Icone nome="anexo" tamanho={15} />
                    <strong>{descricao || "Conteúdo não disponível nesta visualização"}</strong>
                  </span>
                  <button type="button" className="mensagens-ver-whatsapp" onClick={aoAbrirWhatsapp}>
                    Abrir no WhatsApp
                  </button>
                </div>
              ) : (
                <div className="mensagens-balao-texto">{mensagem.texto}</div>
              )}
              <div className="mensagens-balao-meta">
                {mensagem.importada ? <span>Histórico importado</span> : null}
                <time>{horaMensagem(mensagem.data)}</time>
              </div>
              {mensagem.atribuicaoPendente ? (
                <span className="mensagens-balao-pendencia">
                  Mensagem ambígua entre {mensagem.atribuicaoPendente.candidatos.length} imóveis — ações automáticas seguradas
                </span>
              ) : null}
            </div>
          </div>
        );
      })}
      <div ref={fimRef} />
    </div>
  );
}

export function Compositor({ conversa }: { conversa: ConversaImovel }) {
  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const [texto, setTexto] = useState("");
  const [enviando, setEnviando] = useState(false);
  const [rascunhando, setRascunhando] = useState(false);
  const [falha, setFalha] = useState("");
  const [protocolos, setProtocolos] = useState<string[]>([]);
  const [sugestao, setSugestao] = useState<ReferenciaSugestaoIa | null>(null);
  const [feedbackPendenteAposEnvio, setFeedbackPendenteAposEnvio] =
    useState<PedidoFeedbackSugestaoIa | null>(null);
  const [ensinoPendente, setEnsinoPendente] = useState(false);
  const config = useAppStore((estado) => estado.config);
  const iaDisponivel = useAppStore((estado) => estado.iaDisponivel);
  const abrirWhatsappRascunho = useUiModal((estado) => estado.abrirWhatsappRascunho);
  const { imovel } = conversa;

  async function enviar() {
    const mensagem = texto.trim();
    if (!mensagem || enviando || feedbackPendenteAposEnvio || ensinoPendente) return;
    setEnviando(true);
    setFalha("");
    const resultado = await enviarWhatsapp(imovel.id, mensagem);
    if (!resultado.ok) {
      const motivo = resultado.mensagem || mensagemFalhaEnvio(resultado.falha || "falha-evolution");
      setFalha(motivo);
      toast(motivo, "error");
      setEnviando(false);
      return;
    }
    await marcarRespostasLidas(imovel.id, true);
    await recarregarEstado();
    if (sugestao) {
      const pedidoFeedback = feedbackDoEnvio(sugestao, mensagem);
      const feedback = await registrarFeedbackSugestaoIa(pedidoFeedback);
      if (!feedback.ok) {
        setFeedbackPendenteAposEnvio(pedidoFeedback);
        setEnviando(false);
        toast("Mensagem enviada, mas o feedback não foi salvo. Tente novamente.", "warning");
        return;
      }
      setEnsinoPendente(
        deveOferecerEnsinoAposFeedback(pedidoFeedback.resultado, true),
      );
    }
    setTexto("");
    setProtocolos([]);
    setSugestao(null);
    setEnviando(false);
    toast(
      resultado.historicoPersistido === false
        ? "Mensagem enviada, mas o histórico ainda não foi confirmado."
        : "Mensagem enviada no WhatsApp.",
      resultado.historicoPersistido === false ? "warning" : "success",
    );
  }

  async function tentarSalvarFeedbackPendente() {
    if (!feedbackPendenteAposEnvio || enviando) return;
    const oferecerEnsino = deveOferecerEnsinoAposFeedback(
      feedbackPendenteAposEnvio.resultado,
      true,
    );
    setEnviando(true);
    const feedback = await registrarFeedbackSugestaoIa(feedbackPendenteAposEnvio);
    setEnviando(false);
    if (!feedback.ok) {
      setFalha(feedback.mensagem);
      return;
    }
    setFeedbackPendenteAposEnvio(null);
    setTexto("");
    setProtocolos([]);
    setSugestao(null);
    setEnsinoPendente(oferecerEnsino);
    setFalha("");
    toast("Feedback salvo. A mensagem já havia sido enviada.");
  }

  async function sugerirComIa() {
    if (rascunhando) return;
    setRascunhando(true);
    setFalha("");
    const resultado = await rascunharResposta(imovel.id, "central-mensagens");
    setRascunhando(false);
    if (!resultado.ok || !resultado.rascunho) {
      setFalha(resultado.mensagem || "A IA não conseguiu sugerir uma resposta agora.");
      return;
    }
    setTexto(resultado.rascunho);
    setProtocolos(resultado.protocolosUsados || []);
    setSugestao(
      resultado.sugestaoId
        ? { id: resultado.sugestaoId, textoSugerido: resultado.rascunho }
        : null,
    );
  }

  function aplicarModelo(id: string) {
    const modelo = config.whatsappModelos.find((item) => item.id === id);
    if (!modelo) return;
    setTexto(aplicarModeloUsuario(modelo.texto, imovel));
    setProtocolos([]);
  }

  return (
    <div className="mensagens-compositor">
      <div className="mensagens-compositor-tabs">
        <span className="active">Responder</span>
        <small>Envio revisado por você</small>
      </div>
      <textarea
        ref={textareaRef}
        value={texto}
        onChange={(evento) => setTexto(evento.target.value)}
        placeholder={imovel.proprietarioTelefone ? "Digite uma mensagem…" : "Cadastre o telefone do proprietário para responder"}
        disabled={!imovel.proprietarioTelefone || enviando || !!feedbackPendenteAposEnvio || ensinoPendente}
        aria-label="Mensagem"
        onKeyDown={(evento) => {
          if (evento.key === "Enter" && (evento.ctrlKey || evento.metaKey)) {
            evento.preventDefault();
            void enviar();
          }
        }}
      />
      {protocolos.length > 0 ? (
        <div className="mensagens-protocolos">
          Sugestão baseada em: <strong>{protocolos.join(" · ")}</strong>. Confira antes de enviar.
        </div>
      ) : null}
      {sugestao ? (
        <FeedbackSugestaoIa
          sugestao={sugestao}
          desabilitado={!!feedbackPendenteAposEnvio}
          aoEditar={() => textareaRef.current?.focus()}
          aoSalvar={(resultado) => setSugestao((atual) => atual ? { ...atual, feedbackResultado: resultado } : atual)}
        />
      ) : null}
      {ensinoPendente ? <EnsinarIa aoConcluir={() => setEnsinoPendente(false)} /> : null}
      {falha ? <div className="mensagens-compositor-erro" role="alert">{falha}</div> : null}
      <div className="mensagens-compositor-acoes">
        <div className="mensagens-compositor-esquerda">
          {config.whatsappModelos.length > 0 ? (
            <label className="mensagens-modelos">
              <span>Resposta salva</span>
              <select defaultValue="" onChange={(evento) => aplicarModelo(evento.target.value)} aria-label="Usar resposta salva">
                <option value="" disabled>Escolher</option>
                {config.whatsappModelos.map((modelo) => <option value={modelo.id} key={modelo.id}>{modelo.nome}</option>)}
              </select>
            </label>
          ) : null}
          {iaDisponivel ? (
            <button type="button" className="mensagens-acao-texto ia" onClick={sugerirComIa} disabled={rascunhando || enviando || !!feedbackPendenteAposEnvio || ensinoPendente}>
              {rascunhando ? "Sugerindo…" : "Sugerir com IA"}
            </button>
          ) : null}
          {feedbackPendenteAposEnvio ? (
            <button type="button" className="mensagens-acao-texto ia" onClick={() => void tentarSalvarFeedbackPendente()} disabled={enviando}>
              {enviando ? "Salvando feedback…" : "Tentar salvar feedback"}
            </button>
          ) : null}
          <button type="button" className="mensagens-acao-texto" onClick={() => abrirWhatsappRascunho(imovel.id, texto, protocolos, sugestao || undefined)} disabled={!!feedbackPendenteAposEnvio || ensinoPendente}>
            Mais opções
          </button>
        </div>
        <button
          type="button"
          className="mensagens-enviar"
          onClick={() => void enviar()}
          disabled={!texto.trim() || enviando || !imovel.proprietarioTelefone || !!feedbackPendenteAposEnvio || ensinoPendente}
          aria-label={enviando ? "Enviando mensagem" : "Enviar mensagem"}
        >
          <span>{feedbackPendenteAposEnvio ? "Enviado" : enviando ? "Enviando…" : "Enviar"}</span>
          <Icone nome="enviar" tamanho={17} />
        </button>
      </div>
    </div>
  );
}

function ValorContexto({
  valor,
  rotuloAusente,
  destaque = false,
}: {
  valor: number | null | undefined;
  rotuloAusente?: string;
  destaque?: boolean;
}) {
  const formatado = valorMonetarioContexto(valor, rotuloAusente);
  return (
    <span className={`${destaque ? "mensagens-valor " : ""}${formatado.informado ? "" : "nao-informado"}`}>
      {formatado.texto}
    </span>
  );
}

function Contexto({
  conversa,
  agenda,
  outrosImoveis,
  idsComConversa,
  aoSelecionarConversa,
  aoFechar,
}: {
  conversa: ConversaImovel;
  agenda: AgendaItem[];
  outrosImoveis: Imovel[];
  idsComConversa: ReadonlySet<string>;
  aoSelecionarConversa: (id: string) => void;
  aoFechar: () => void;
}) {
  const abrirModal = useUiModal((estado) => estado.abrirModal);
  const { imovel } = conversa;
  const whatsapp = linkWhatsapp(imovel, "");
  const local = [imovel.bairro, imovel.cidade].filter(Boolean).join(", ");
  const proxima = agenda
    .filter((item) => item.imovelId === imovel.id && !item.done && item.date >= todayISO())
    .sort((a, b) => a.date.localeCompare(b.date) || (a.hora || "").localeCompare(b.hora || ""))[0];

  return (
    <aside className="mensagens-contexto" aria-label="Contexto do imóvel">
      <div className="mensagens-contexto-head">
        <h2>Contexto do imóvel</h2>
        <button type="button" onClick={aoFechar} aria-label="Fechar contexto">×</button>
      </div>
      <div className="mensagens-contexto-scroll">
        <section className="mensagens-contexto-secao">
          <h3>Proprietário</h3>
          <div className="mensagens-proprietario-card">
            <span className="mensagens-avatar grande">{iniciais(nomeConversa(imovel))}</span>
            <div>
              <strong>{nomeConversa(imovel)}</strong>
              <span>{imovel.proprietarioTelefone || "Telefone não informado"}</span>
            </div>
            <div className="mensagens-contato-acoes">
              {imovel.proprietarioTelefone ? (
                <a href={`tel:${imovel.proprietarioTelefone}`} title="Ligar"><Icone nome="telefone" tamanho={17} /></a>
              ) : null}
              {whatsapp ? (
                <a className="mensagens-whatsapp-btn" href={whatsapp} target="_blank" rel="noreferrer" title="Abrir WhatsApp"><Icone nome="whatsapp" tamanho={20} /></a>
              ) : null}
            </div>
          </div>
        </section>

        <section className="mensagens-contexto-secao">
          <h3>Imóvel</h3>
          <div className="mensagens-imovel-card">
            <span className="mensagens-imovel-icone"><Icone nome="imovel" tamanho={22} /></span>
            <div className="mensagens-imovel-dados">
              <div className="mensagens-imovel-titulo">
                <strong>{codigoImovel(imovel)}</strong>
                {imovel.tipo ? <span>{imovel.tipo}</span> : null}
                {imovel.retirado ? <span className="mensagens-tag-retirado">Retirado</span> : null}
                {imovel.arquivado ? <span className="mensagens-tag-retirado">Arquivado</span> : null}
              </div>
              {imovel.edificio ? <p>{imovel.edificio}</p> : null}
              <p>{imovel.endereco || "Endereço não informado"}</p>
              {local ? <p>{local}</p> : null}
              <ValorContexto valor={imovel.valorAluguel} destaque />
              <p className="mensagens-condominio">
                <ValorContexto valor={imovel.valorCondominio} rotuloAusente="Condomínio não informado" />
              </p>
            </div>
          </div>
        </section>

        {outrosImoveis.length > 0 ? (
          <section className="mensagens-contexto-secao" aria-label="Outros imóveis deste proprietário">
            <h3>Outros imóveis deste proprietário ({outrosImoveis.length})</h3>
            <div className="mensagens-outros-lista">
              {outrosImoveis.map((outro) => {
                const temConversa = idsComConversa.has(outro.id);
                const subtitulo = [outro.endereco, outro.bairro].filter(Boolean).join(" · ") || "Endereço não informado";
                return (
                  <button
                    key={outro.id}
                    type="button"
                    className="mensagens-outro-imovel"
                    onClick={() => (temConversa ? aoSelecionarConversa(outro.id) : abrirModal("imovel", outro.id))}
                  >
                    <span className="mensagens-outro-topo">
                      <strong>{codigoImovel(outro)}</strong>
                      <span className={`mensagens-outro-status${outro.retirado ? " retirado" : ""}`}>
                        {outro.retirado ? "Retirado" : outro.status || "-"}
                      </span>
                    </span>
                    <span className="mensagens-outro-endereco">{subtitulo}</span>
                    <span className="mensagens-outro-acao">
                      {temConversa ? "Abrir conversa" : "Abrir cadastro"}
                    </span>
                  </button>
                );
              })}
            </div>
          </section>
        ) : null}

        {(imovel.telefonesPossiveis?.length ?? 0) > 0 ? (
          <section className="mensagens-contexto-secao" aria-label="Possíveis números do imóvel">
            <h3>Possíveis números ({imovel.telefonesPossiveis?.length})</h3>
            <div className="mensagens-possiveis-lista">
              {ordenarTelefonesPossiveis(imovel.telefonesPossiveis).map((item) => (
                <div key={item.id} className={`mensagens-possivel-item status-${item.status}`}>
                  <div className="mensagens-possivel-topo">
                    <strong>{item.telefone}</strong>
                    <span className={`possivel-status-badge status-${item.status}`}>
                      {ROTULO_STATUS_TELEFONE_POSSIVEL[item.status]}
                    </span>
                  </div>
                  {item.rotulo ? <small>{item.rotulo}</small> : null}
                  {item.status !== "errado" ? (
                    <button
                      type="button"
                      className="mensagens-possivel-promover"
                      onClick={() => void promoverTelefonePossivelImovel(imovel.id, { id: item.id })}
                    >
                      Tornar principal
                    </button>
                  ) : null}
                </div>
              ))}
            </div>
          </section>
        ) : null}

        <section className="mensagens-contexto-secao negociacao">
          <h3>Negociação</h3>
          <div className="mensagens-contexto-grade">
            <div className="mensagens-contexto-campo">
              <span>Etapa do funil</span><strong>{imovel.status}</strong>
            </div>
            <div className="mensagens-contexto-campo">
              <span>Responsável</span><strong>{imovel.responsavel || "Não atribuído"}</strong>
            </div>
            {imovel.retirado ? (
              <div className="mensagens-contexto-campo amplo mensagens-contexto-retirada" role="status">
                <span>Situação na carteira</span>
                <strong>Retirado da carteira</strong>
                <small>{resumoRetirada(imovel)}</small>
                {imovel.retiradoObservacao ? <small>{imovel.retiradoObservacao}</small> : null}
              </div>
            ) : null}
            {imovel.arquivado ? (
              <div className="mensagens-contexto-campo amplo mensagens-contexto-retirada" role="status" data-aviso-lead-arquivado>
                <span>Situação na carteira</span>
                <strong>Lead arquivado respondeu</strong>
                <small>A mensagem foi registrada normalmente e o lead continua arquivado até você decidir reativar.</small>
              </div>
            ) : null}
            <div className="mensagens-contexto-campo amplo">
              <span>Próxima ação</span>
              {proxima ? (
                <button type="button" onClick={() => abrirModal("agenda", proxima.id)}>
                  <strong>{proxima.title}</strong>
                  <small>{fmtDate(proxima.date)}{proxima.hora ? ` às ${proxima.hora}` : ""}</small>
                </button>
              ) : <small>Nenhum compromisso futuro</small>}
            </div>
            <div className="mensagens-contexto-campo amplo">
              <span>Último contato</span>
              <strong>{fmtDate(conversa.ultima.dia)}{horaMensagem(conversa.ultima.data) ? ` às ${horaMensagem(conversa.ultima.data)}` : ""}</strong>
            </div>
          </div>
        </section>
      </div>
      <div className="mensagens-contexto-acoes">
        <button type="button" onClick={() => abrirModal("imovel", imovel.id)}>
          <Icone nome="externo" tamanho={17} />Abrir imóvel
        </button>
        <button type="button" onClick={() => abrirModal("agenda", undefined, undefined, imovel.id)}>
          <Icone nome="agenda" tamanho={17} />Agendar follow-up
        </button>
      </div>
    </aside>
  );
}

function ConversaSelecionada({
  conversa,
  imoveis,
  idsComConversa,
  aoSelecionarConversa,
  aoVoltar,
  aoAbrirContexto,
}: {
  conversa: ConversaImovel;
  imoveis: Imovel[];
  idsComConversa: ReadonlySet<string>;
  aoSelecionarConversa: (id: string) => void;
  aoVoltar: () => void;
  aoAbrirContexto: () => void;
}) {
  const abrirModal = useUiModal((estado) => estado.abrirModal);
  const whatsapp = linkWhatsapp(conversa.imovel, "");
  const candidatosPendencia = conversa.pendenciaAtribuicao
    ? conversa.pendenciaAtribuicao.candidatos
        .map((id) => imoveis.find((item) => item.id === id))
        .filter((item): item is Imovel => Boolean(item))
    : [];
  return (
    <section className="mensagens-conversa" aria-label={`Conversa com ${nomeConversa(conversa.imovel)}`}>
      <header className="mensagens-conversa-head">
        <button type="button" className="mensagens-voltar" onClick={aoVoltar} aria-label="Voltar para conversas">
          <Icone nome="voltar" />
        </button>
        <span className="mensagens-avatar">{iniciais(nomeConversa(conversa.imovel))}</span>
        <div className="mensagens-conversa-identidade">
          <strong>{nomeConversa(conversa.imovel)}</strong>
          <span>
            {codigoImovel(conversa.imovel)}
            {conversa.imovel.bairro
              ? ` · ${conversa.imovel.bairro}`
              : conversa.imovel.edificio
                ? ` · ${conversa.imovel.edificio}`
                : ""}
          </span>
        </div>
        <span className={`mensagens-estado${conversa.naoLidas > 0 ? " novo" : ""}`}>{estadoConversa(conversa)}</span>
        <div className="mensagens-responsavel">
          <Icone nome="pessoa" tamanho={16} />
          <span>{conversa.imovel.responsavel || "Não atribuído"}</span>
        </div>
        <button type="button" className="mensagens-contexto-toggle" onClick={aoAbrirContexto} aria-label="Abrir contexto do imóvel">
          <Icone nome="imovel" tamanho={18} /><span>Contexto</span>
        </button>
        <div className="mensagens-head-menu">
          {whatsapp ? (
            <a className="mensagens-whatsapp-btn" href={whatsapp} target="_blank" rel="noreferrer" title="Abrir conversa no WhatsApp">
              <Icone nome="whatsapp" tamanho={20} />
            </a>
          ) : null}
          <button type="button" onClick={() => abrirModal("imovel", conversa.imovel.id)} title="Abrir imóvel">
            <Icone nome="menu" tamanho={19} />
          </button>
        </div>
      </header>
      <Timeline
        conversa={conversa}
        bannerPendencia={
          conversa.pendenciaAtribuicao || conversa.respostaPorPossivelNumero ? (
            <>
              {conversa.respostaPorPossivelNumero ? (
                <div className="mensagens-banner-possivel" role="status">
                  <strong>
                    Resposta recebida por um possível número (
                    {conversa.respostaPorPossivelNumero.telefoneExibicao ||
                      conversa.respostaPorPossivelNumero.telefoneCanonico}
                    )
                  </strong>
                  <p>
                    Este número respondeu no WhatsApp mas ainda não é o telefone principal deste imóvel.
                  </p>
                  <div className="mensagens-banner-candidatos">
                    <button
                      type="button"
                      onClick={() =>
                        void promoverTelefonePossivelImovel(conversa.imovel.id, {
                          telefone:
                            conversa.respostaPorPossivelNumero?.telefoneExibicao ||
                            conversa.respostaPorPossivelNumero?.telefoneCanonico,
                        })
                      }
                    >
                      Promover para Principal
                    </button>
                    <button
                      type="button"
                      onClick={() =>
                        void promoverTelefonePossivelImovel(
                          conversa.imovel.id,
                          {
                            telefone:
                              conversa.respostaPorPossivelNumero?.telefoneExibicao ||
                              conversa.respostaPorPossivelNumero?.telefoneCanonico,
                          },
                          { marcarAnteriorErrado: true },
                        )
                      }
                    >
                      Promover e marcar antigo como errado
                    </button>
                  </div>
                </div>
              ) : null}
              {conversa.pendenciaAtribuicao ? (
                <div className="mensagens-banner-pendencia" role="status">
                  <strong>
                    Mensagem ambígua entre {conversa.pendenciaAtribuicao.candidatos.length} imóveis deste proprietário
                  </strong>
                  <p>
                    Ações automáticas (retirada, encerramento e agenda) foram seguradas para evitar alterar o imóvel
                    errado. Confira de qual imóvel se trata:
                  </p>
                  {candidatosPendencia.length > 0 ? (
                    <div className="mensagens-banner-candidatos">
                      {candidatosPendencia.map((candidato) => {
                        const temConversa = idsComConversa.has(candidato.id);
                        const atual = candidato.id === conversa.imovel.id;
                        return (
                          <button
                            key={candidato.id}
                            type="button"
                            onClick={() =>
                              atual || !temConversa
                                ? abrirModal("imovel", candidato.id)
                                : aoSelecionarConversa(candidato.id)
                            }
                          >
                            {codigoImovel(candidato)} · {candidato.retirado ? "Retirado" : candidato.status}
                            {atual ? " (atual · abrir cadastro)" : temConversa ? " · abrir conversa" : " · abrir cadastro"}
                          </button>
                        );
                      })}
                    </div>
                  ) : null}
                </div>
              ) : null}
            </>
          ) : null
        }
        aoAbrirWhatsapp={() => whatsapp && window.open(whatsapp, "_blank", "noopener")}
      />
      <Compositor key={conversa.imovel.id} conversa={conversa} />
    </section>
  );
}

function CentralMensagensCarregada({
  aoAbrirAgendadas,
  imovelInicial = null,
  imoveis,
  agenda,
}: {
  aoAbrirAgendadas: () => void;
  imovelInicial?: string | null;
  imoveis: Imovel[];
  agenda: AgendaItem[];
}) {
  const { usuario } = useSessao();
  const {
    itens: mensagensAgendadas,
    carregando: carregandoAgendadas,
    erro: erroAgendadas,
    recarregar: recarregarAgendadas,
  } = useMensagensAgendadas();
  const conversas = useMemo(() => conversasDosImoveis(imoveis, todayISO()), [imoveis]);
  const conversaInicial =
    conversas.find((conversa) => conversa.imovel.id === imovelInicial) || conversas[0] || null;
  const [busca, setBusca] = useState("");
  const buscaAdiada = useDeferredValue(busca);
  const [filtros, setFiltros] = useState<FiltrosConversas>(FILTROS_INICIAIS);
  const [selecionadaId, setSelecionadaId] = useState<string | null>(
    conversaInicial?.imovel.id || null,
  );
  const [ultimaSelecionada, setUltimaSelecionada] = useState<ConversaImovel | null>(
    conversaInicial,
  );
  const [atualizando, setAtualizando] = useState(false);
  const [erro, setErro] = useState("");
  const [mobileAberta, setMobileAberta] = useState(Boolean(imovelInicial));
  const [contextoAberto, setContextoAberto] = useState(false);
  const primeiraConversaVisivel = useRef(false);
  const conversaInicialMarcada = useRef(false);
  const marcacoesEmCurso = useRef(new Set<string>());

  const agendadasPorImovel = useMemo(
    () => imoveisComAgendamentoAtivo(mensagensAgendadas),
    [mensagensAgendadas],
  );
  const outrosPorImovel = useMemo(() => mapaOutrosImoveisPorId(imoveis), [imoveis]);
  const idsComConversa = useMemo(() => new Set(conversas.map((item) => item.imovel.id)), [conversas]);
  const visiveis = useMemo(
    () => filtrarConversas(conversas, buscaAdiada, filtros, agendadasPorImovel),
    [conversas, buscaAdiada, filtros, agendadasPorImovel],
  );
  const contagens = useMemo(
    () => contagensConversas(conversas, buscaAdiada, filtros, agendadasPorImovel),
    [conversas, buscaAdiada, filtros, agendadasPorImovel],
  );
  // Depois de marcar uma conversa como lida ela pode sair do filtro
  // "Não lidas". Mantê-la pelo id evita trocar o conteúdo aberto pela próxima
  // conversa antes de o corretor terminar de lê-la.
  const selecionada = conversaSelecionadaEstavel(
    conversas,
    visiveis,
    selecionadaId,
    ultimaSelecionada,
    imoveis,
  );

  const marcarAoVisualizar = useCallback((id: string, naoLidas: number): void => {
    if (naoLidas === 0 || marcacoesEmCurso.current.has(id)) return;
    marcacoesEmCurso.current.add(id);
    void marcarRespostasLidas(id, true).finally(() => marcacoesEmCurso.current.delete(id));
  }, []);

  // A navegação originada por uma notificação é uma abertura explícita da
  // conversa, inclusive no celular. O id vem da URL, mas só é usado depois de
  // encontrar o imóvel no estado já isolado por RLS.
  useEffect(() => {
    if (!imovelInicial || conversaInicialMarcada.current) return;
    const conversa = conversas.find((item) => item.imovel.id === imovelInicial);
    if (!conversa) return;
    conversaInicialMarcada.current = true;
    marcarAoVisualizar(conversa.imovel.id, conversa.naoLidas);
  }, [conversas, imovelInicial, marcarAoVisualizar]);

  // No desktop a primeira conversa já nasce visível no painel central, sem
  // exigir clique. No celular ela continua escondida atrás da lista e só é
  // lida quando `selecionar` realmente abre a conversa.
  useEffect(() => {
    if (primeiraConversaVisivel.current || !selecionada) return;
    if (window.matchMedia("(max-width: 720px)").matches) return;
    primeiraConversaVisivel.current = true;
    marcarAoVisualizar(selecionada.imovel.id, selecionada.naoLidas);
  }, [marcarAoVisualizar, selecionada, selecionadaId]);

  async function atualizar() {
    if (atualizando) return;
    setAtualizando(true);
    setErro("");
    try {
      await Promise.all([recarregarEstado(), recarregarAgendadas(true)]);
    } catch {
      setErro("Não foi possível atualizar as conversas.");
    } finally {
      setAtualizando(false);
    }
  }

  function selecionar(id: string) {
    const conversa = conversas.find((item) => item.imovel.id === id);
    setUltimaSelecionada(conversa || null);
    setSelecionadaId(id);
    setMobileAberta(true);
    setContextoAberto(false);
    if (conversa) marcarAoVisualizar(id, conversa.naoLidas);
  }

  function buscar(valor: string) {
    setBusca(valor);
    setUltimaSelecionada(null);
    setSelecionadaId(null);
  }

  function filtrarPrincipal(principal: FiltroPrincipalConversas) {
    setFiltros((atuais) => ({ ...atuais, principal }));
    setUltimaSelecionada(null);
    setSelecionadaId(null);
  }

  function alternarNaoLidas() {
    setFiltros((atuais) => ({ ...atuais, naoLidas: !atuais.naoLidas }));
    setUltimaSelecionada(null);
    setSelecionadaId(null);
  }

  function alternarAgendadas() {
    setFiltros((atuais) => ({ ...atuais, agendadas: !atuais.agendadas }));
    setUltimaSelecionada(null);
    setSelecionadaId(null);
  }

  const erroLista = filtros.agendadas && erroAgendadas ? erroAgendadas : erro;
  return (
    <div
      className={`mensagens-central${mobileAberta ? " mobile-conversa-aberta" : ""}${contextoAberto ? " contexto-aberto" : ""}`}
      data-pagina="mensagens"
    >
      <ListaConversas
        conversas={visiveis}
        outrosPorImovel={outrosPorImovel}
        selecionadaId={selecionada?.imovel.id || null}
        busca={busca}
        filtros={filtros}
        contagens={contagens}
        atualizando={atualizando}
        carregandoFiltro={filtros.agendadas && carregandoAgendadas}
        erro={erroLista}
        aoBuscar={buscar}
        aoFiltrarPrincipal={filtrarPrincipal}
        aoAlternarNaoLidas={alternarNaoLidas}
        aoAlternarAgendadas={alternarAgendadas}
        aoSelecionar={selecionar}
        aoAtualizar={() => void atualizar()}
        aoAbrirAgendadas={aoAbrirAgendadas}
      />
      {selecionada ? (
        <>
          <ConversaSelecionada
            conversa={selecionada}
            imoveis={imoveis}
            idsComConversa={idsComConversa}
            aoSelecionarConversa={selecionar}
            aoVoltar={() => setMobileAberta(false)}
            aoAbrirContexto={() => setContextoAberto(true)}
          />
          <Contexto
            conversa={selecionada}
            agenda={agenda}
            outrosImoveis={outrosPorImovel.get(selecionada.imovel.id) || []}
            idsComConversa={idsComConversa}
            aoSelecionarConversa={selecionar}
            aoFechar={() => setContextoAberto(false)}
          />
          <button
            type="button"
            className="mensagens-contexto-backdrop"
            onClick={() => setContextoAberto(false)}
            aria-label="Fechar contexto"
          />
        </>
      ) : (
        <div className="mensagens-sem-selecao">
          <span className="mensagens-sem-selecao-icone"><Icone nome="whatsapp" tamanho={28} /></span>
          <strong>Nenhuma conversa disponível</strong>
          <p>Revise os filtros ou aguarde uma nova atividade do WhatsApp.</p>
          <small>Conta: {rotuloUsuario(usuario) || "sessão atual"}</small>
        </div>
      )}
    </div>
  );
}

export default function CentralMensagensView({
  aoAbrirAgendadas,
  imovelInicial = null,
}: {
  aoAbrirAgendadas: () => void;
  imovelInicial?: string | null;
}) {
  const imoveis = useAppStore((estado) => estado.imoveis);
  const agenda = useAppStore((estado) => estado.agenda);
  const carregado = useAppStore((estado) => estado.carregado);

  if (!carregado) {
    return (
      <div className="mensagens-central carregando" aria-busy="true" aria-label="Carregando mensagens">
        <div className="mensagens-skeleton lista" />
        <div className="mensagens-skeleton conversa" />
        <div className="mensagens-skeleton contexto" />
      </div>
    );
  }

  return (
    <CentralMensagensCarregada
      agenda={agenda}
      aoAbrirAgendadas={aoAbrirAgendadas}
      imovelInicial={imovelInicial}
      imoveis={imoveis}
    />
  );
}
