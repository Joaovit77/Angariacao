"use client";

/* ================================================================
   VIEW: PIPELINE (Lista / Kanban)
   Port de viewPipelineEnhanced() + renderListaEnhanced() +
   renderKanbanEnhanced() + renderKanbanCard() + renderPipelineDrawer()
   (app.js, seção 5B).

   O debounce da busca do app antigo não foi portado — ele existia só
   para o input não ser recriado a cada tecla pela montagem de HTML por
   string; com input controlado do React o foco nunca se perde.
   ================================================================ */
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { flushSync } from "react-dom";
import Link from "next/link";
import { useSessao } from "@/components/SessaoProvider";
import BotaoAbordagemAnuncio from "./BotaoAbordagemAnuncio";
import { resultadosPendentes, seloTentativas } from "@/lib/calculo/abordagens";
import { urlInvestigadorDoImovel } from "@/lib/calculo/contextoInvestigador";
import { outrosImoveisDoProprietario } from "@/lib/calculo/contextoProprietario";
import { selecionarFollowUp, selecionarVerificacaoDisponibilidade } from "@/lib/calculo/followup";
import { MENSAGEM_FINALIDADE_VENDA_LOCACAO, podeParticiparFluxoLocacao } from "@/lib/calculo/finalidadeOperacional";
import { deslocarStatusKanban, moverStatusKanban, ordenarStatusKanban, type OrdemKanban } from "@/lib/calculo/kanban";
import {
  FILTRO_FINALIDADE_NAO_INFORMADA,
  filtrarImoveis,
  identificacaoExibidaNoPipeline,
  ordenarPipelineLista,
  paginarLista,
  pipelineColDistinct,
  pipelineUniqueCanonical,
  pipelineUniqueSorted,
  temTelefone,
  type PipelineCol,
  type PipelineIdentificacao,
  type PipelineViewMode,
} from "@/lib/calculo/filtros";
import { daysInCurrentStatus, diasSemMovimento, isPausado, isStale } from "@/lib/calculo/motor";
import { resumoRetirada } from "@/lib/calculo/retiradaCarteira";
import { leadsElegiveisParaArquivamento, podeArquivarLead, resumoArquivamento } from "@/lib/calculo/arquivamentoCarteira";
import { MODELOS_WHATSAPP, modeloPadraoWhatsapp } from "@/lib/calculo/whatsapp";
import { FINALIDADES_IMOVEL, ROTULO_FINALIDADE_IMOVEL, ROTULO_FINALIDADE_IMOVEL_DESCONHECIDA, STATUS_ALL, STATUS_COLORS, STATUS_COM_ANUNCIO, TIPOS_IMOVEL } from "@/lib/constantes";
import { todayISO } from "@/lib/datas";
import { fmtDate } from "@/lib/formatadores";
import { aplicarMudancaDeStatus, excluirImovel, reativarLeadsArquivadosEmLote, salvarImovel } from "@/lib/mutacoes";
import { useAppStore } from "@/lib/store";
import { useRegistrarSuperficieBloqueante } from "@/lib/superficiesBloqueantes";
import type { Imovel } from "@/lib/tipos";
import { toast } from "@/lib/toast";
import { useUiModal } from "@/lib/uiModal";
import { usePipelineUi } from "@/lib/uiPipeline";
import ColunaFiltro from "./ColunaFiltro";
import { linhasValoresDrawer, ValoresImovelCompacto } from "./ValoresImovelPipeline";

/** Diz, de relance, se dá para falar com o proprietário deste imóvel.
    Sem número não há WhatsApp, follow-up nem lote de disponibilidade — o
    imóvel ocupa linha e não pode ser tocado —, e até aqui isso só se
    descobria abrindo o cadastro. O título leva o número quando existe,
    para conferir sem abrir nada. */
function SeloTelefone({ imovel }: { imovel: Imovel }) {
  const tem = temTelefone(imovel);
  return (
    <span
      className={`selo-telefone ${tem ? "tem" : "nao-tem"}`}
      title={tem ? `Telefone cadastrado: ${imovel.proprietarioTelefone}` : "Sem telefone do proprietário"}
    >
      {tem ? "✆ cadastrado" : "sem número"}
    </span>
  );
}

/** Abre o compositor de WhatsApp do imóvel já no modelo pedido. É o
    ModalWhatsapp quem envia — direto pela Evolution, com o wa.me como
    saída — e quem trata o imóvel sem telefone (só copiar). */
function abrirWhatsapp(imovel: Imovel, modeloId: string): void {
  useUiModal.getState().abrirModal("whatsapp", imovel.id, modeloId);
}

/** Ação rápida "Retomar Contato": só para imóveis parados na etapa inicial. */
function precisaRetomarContato(i: Imovel): boolean {
  return i.status === "Novo contato" && isStale(i);
}

function rotuloModelo(id: string): string {
  return MODELOS_WHATSAPP.find((m) => m.id === id)?.rotulo || id;
}

interface PreferenciaKanban {
  modo: OrdemKanban;
  ordem: string[];
}

function lerPreferenciaKanban(userId?: string): PreferenciaKanban {
  const padrao: PreferenciaKanban = { modo: "funil", ordem: [...STATUS_ALL] };
  if (!userId || typeof window === "undefined") return padrao;
  try {
    const salva = JSON.parse(localStorage.getItem(`kanban-order:${userId}`) || "null") as
      | Partial<PreferenciaKanban>
      | null;
    const modo = salva?.modo;
    return {
      modo: modo === "funil" || modo === "mais-usados" || modo === "personalizada" ? modo : "funil",
      ordem: Array.isArray(salva?.ordem) ? salva.ordem : [...STATUS_ALL],
    };
  } catch {
    return padrao;
  }
}

function CartaoKanban({
  i,
  color,
  aoAbrir,
  arrastando,
  movendo,
  aoIniciarArrasto,
  aoTerminarArrasto,
  identificacao,
}: {
  i: Imovel;
  color: string;
  aoAbrir: (id: string) => void;
  arrastando: boolean;
  movendo: boolean;
  aoIniciarArrasto: (id: string) => void;
  aoTerminarArrasto: () => void;
  identificacao: PipelineIdentificacao;
}) {
  const stale = isStale(i);
  const paused = isPausado(i);
  // Dois números para duas perguntas: sem o selo, o badge diz há quanto tempo
  // o imóvel está NESTA ETAPA; com o selo, tem que dizer o que o selo mediu —
  // tempo sem movimento nenhum. Ver `diasSemMovimento` no motor.
  const dias = stale ? diasSemMovimento(i) : daysInCurrentStatus(i);
  const selo = seloTentativas(i);

  let metaBadge: React.ReactNode = null;
  if (paused) {
    metaBadge = (
      <span className="kanban-card-days kanban-card-paused">⏸ até {fmtDate(i.pausadoAte)}</span>
    );
  } else if (dias != null) {
    metaBadge = (
      <span className={`kanban-card-days ${stale ? "kanban-card-stale" : ""}`}>
        {stale ? `⚠ ${dias}d parado` : `${dias}d`}
      </span>
    );
  }

  const motivo =
    i.status === "Perdido" || i.status === "Cancelado"
      ? i.motivoPerda
        ? i.motivoPerda === "Outro"
          ? i.motivoPerdaOutro || "Outro motivo"
          : i.motivoPerda
        : null
      : null;

  return (
    <div
      className={`kanban-card${arrastando ? " arrastando" : ""}${movendo ? " movendo" : ""}`}
      style={{ "--col-color": color } as React.CSSProperties}
      onClick={() => aoAbrir(i.id)}
      draggable={!movendo}
      aria-busy={movendo}
      title={movendo ? "Salvando novo status…" : "Arraste para mudar o status ou clique para abrir"}
      onDragStart={(e) => {
        e.dataTransfer.effectAllowed = "move";
        e.dataTransfer.setData("text/plain", i.id);
        aoIniciarArrasto(i.id);
      }}
      onDragEnd={aoTerminarArrasto}
    >
      <div className="kanban-card-code">
        {identificacaoExibidaNoPipeline(i, identificacao) || "s/ identificação"}
        {i.preCadastro && <span className="pre-cadastro-flag">pré-cadastro</span>}
        <SeloTelefone imovel={i} />
      </div>
      <div className="kanban-card-addr">
        {i.endereco}
        {i.bairro ? `, ${i.bairro}` : ""}
      </div>
      <div className="kanban-card-meta">
        <span className="kanban-card-rent" data-valores-imovel>
          <ValoresImovelCompacto imovel={i} />
        </span>
        {/* Quantas vezes já falamos com ele. Só a partir da 2ª — é aí que o
            selo contradiz a coluna ("Novo contato" com 3 mensagens enviadas) e
            deixa de ser ruído. Ver `seloTentativas`. */}
        {selo && (
          <span className="kanban-card-days kanban-card-tentativas" title="Mensagens já enviadas a este proprietário">
            {selo}
          </span>
        )}
        {metaBadge}
      </div>
      {i.imobiliariaConcorrente && (
        <div className="kanban-card-concorrente">🏢 {i.imobiliariaConcorrente}</div>
      )}
      {motivo && <div className="kanban-card-motivo">{motivo}</div>}
      {precisaRetomarContato(i) && (
        <button
          type="button"
          className="btn btn-sm kanban-retomar"
          title="Abrir WhatsApp com a mensagem de retomada de contato"
          onClick={(e) => {
            e.stopPropagation();
            abrirWhatsapp(i, "retomada-contato");
          }}
        >
          ↺ Retomar contato
        </button>
      )}
    </div>
  );
}

function Kanban({
  imoveis,
  aoAbrir,
  identificacao,
}: {
  imoveis: Imovel[];
  aoAbrir: (id: string) => void;
  identificacao: PipelineIdentificacao;
}) {
  const { usuario } = useSessao();
  const kanbanRef = useRef<HTMLDivElement>(null);
  const [arrastandoId, setArrastandoId] = useState<string | null>(null);
  const [statusAlvo, setStatusAlvo] = useState<string | null>(null);
  const [movendoId, setMovendoId] = useState<string | null>(null);
  const [preferencia, setPreferencia] = useState<PreferenciaKanban>({ modo: "funil", ordem: [...STATUS_ALL] });
  const [preferenciaCarregada, setPreferenciaCarregada] = useState(false);
  const [colunaArrastando, setColunaArrastando] = useState<string | null>(null);
  const chavePreferencia = usuario ? `kanban-order:${usuario.id}` : null;
  const { modo: modoOrdem, ordem: ordemPersonalizada } = preferencia;

  useEffect(() => {
    if (!usuario) return;
    // Depois da hidratação: localStorage não existe no servidor. O callback
    // também evita render em cascata dentro do próprio efeito.
    const timer = window.setTimeout(() => {
      setPreferencia(lerPreferenciaKanban(usuario.id));
      setPreferenciaCarregada(true);
    }, 0);
    return () => window.clearTimeout(timer);
  }, [usuario]);

  useEffect(() => {
    if (!chavePreferencia || !preferenciaCarregada) return;
    localStorage.setItem(chavePreferencia, JSON.stringify(preferencia));
  }, [chavePreferencia, preferencia, preferenciaCarregada]);

  useLayoutEffect(() => {
    if (!preferenciaCarregada || !kanbanRef.current) return;
    // A ordem salva entra logo depois da montagem. Sem reposicionar aqui, o
    // navegador preserva a âncora horizontal e o Kanban abre no meio das colunas.
    kanbanRef.current.scrollLeft = 0;
  }, [preferenciaCarregada]);

  const statusOrdenados = ordenarStatusKanban(STATUS_ALL, imoveis, modoOrdem, ordemPersonalizada);

  function deslocarColuna(status: string, direcao: -1 | 1) {
    setPreferencia((atual) => ({
      ...atual,
      ordem: deslocarStatusKanban(
        ordenarStatusKanban(STATUS_ALL, imoveis, "personalizada", atual.ordem),
        status,
        direcao,
      ),
    }));
  }

  async function moverParaStatus(imovelId: string, novoStatus: string) {
    const imovel = imoveis.find((item) => item.id === imovelId);
    setArrastandoId(null);
    setStatusAlvo(null);
    if (!imovel || !usuario || imovel.status === novoStatus || movendoId) return;
    if (novoStatus === "Locado") {
      // O banco recusa a venda na prévia; aqui o arrasto nem abre o fluxo.
      if (!podeParticiparFluxoLocacao(imovel.finalidade)) {
        toast(MENSAGEM_FINALIDADE_VENDA_LOCACAO, "error");
        return;
      }
      useUiModal.getState().abrirLocacaoEmLote([imovelId]);
      return;
    }

    const atualizado: Imovel = {
      ...imovel,
      status: novoStatus,
      statusHistory: [...(imovel.statusHistory || [])],
    };
    aplicarMudancaDeStatus(atualizado, novoStatus, imovel.status, usuario.id);

    setMovendoId(imovelId);
    try {
      await salvarImovel(atualizado, usuario.id, false);
    } finally {
      setMovendoId(null);
    }
  }

  return (
    <div className="kanban-wrap">
      <div className="kanban-guide">
        <label className="kanban-order-control">
          <span>Ordenar colunas</span>
          <select
            value={modoOrdem}
            onChange={(e) => setPreferencia((atual) => ({ ...atual, modo: e.target.value as OrdemKanban }))}
          >
            <option value="funil">Ordem do funil</option>
            <option value="mais-usados">Mais usados primeiro</option>
            <option value="personalizada">Personalizada</option>
          </select>
        </label>
        <span className="kanban-guide-dica">
          <span className="kanban-guide-grip"><i></i><i></i><i></i><i></i><i></i><i></i></span>
          {modoOrdem === "personalizada" ? "Arraste o cabeçalho para reorganizar" : "Arraste um card para atualizar a etapa"}
        </span>
      </div>
      <div className="kanban" ref={kanbanRef}>
        {statusOrdenados.map((status) => {
        const items = imoveis
          .filter((i) => i.status === status)
          .sort((a, b) => (b.dataAngariacao || "").localeCompare(a.dataAngariacao || ""));
        const color = STATUS_COLORS[status] || "#3a4150";
          return (
            <div
            className={`kanban-col${statusAlvo === status && arrastandoId ? " destino-arrasto" : ""}${colunaArrastando === status ? " coluna-arrastando" : ""}`}
            key={status}
            style={{ "--col-color": color } as React.CSSProperties}
            onDragOver={(e) => {
              if (colunaArrastando && modoOrdem === "personalizada") {
                e.preventDefault();
                e.dataTransfer.dropEffect = "move";
                return;
              }
              if (!arrastandoId || movendoId) return;
              e.preventDefault();
              e.dataTransfer.dropEffect = "move";
              if (statusAlvo !== status) setStatusAlvo(status);
            }}
            onDragLeave={(e) => {
              if (!e.currentTarget.contains(e.relatedTarget as Node)) setStatusAlvo(null);
            }}
            onDrop={(e) => {
              e.preventDefault();
              if (colunaArrastando && modoOrdem === "personalizada") {
                setPreferencia((atual) => ({
                  ...atual,
                  ordem: moverStatusKanban(
                    ordenarStatusKanban(STATUS_ALL, imoveis, "personalizada", atual.ordem),
                    colunaArrastando,
                    status,
                  ),
                }));
                setColunaArrastando(null);
                return;
              }
              const imovelId = arrastandoId || e.dataTransfer.getData("text/plain");
              if (imovelId) void moverParaStatus(imovelId, status);
            }}
          >
            <div
              className={`kanban-col-head${modoOrdem === "personalizada" ? " reordenavel" : ""}`}
              style={{ "--col-bg": `${color}12` } as React.CSSProperties}
              draggable={modoOrdem === "personalizada"}
              title={modoOrdem === "personalizada" ? "Arraste para mudar a posição desta coluna" : undefined}
              onDragStart={(e) => {
                if (modoOrdem !== "personalizada") return;
                e.stopPropagation();
                e.dataTransfer.effectAllowed = "move";
                e.dataTransfer.setData("application/x-kanban-column", status);
                setColunaArrastando(status);
              }}
              onDragEnd={() => setColunaArrastando(null)}
            >
              <span className="badge" data-status={status}>
                <span className="dot"></span>
                {status}
              </span>
              <span className="kanban-col-actions">
                {modoOrdem === "personalizada" && (
                  <span className="kanban-col-move">
                    <button
                      type="button"
                      aria-label={`Mover ${status} para a esquerda`}
                      title="Mover coluna para a esquerda"
                      disabled={statusOrdenados[0] === status}
                      onClick={(e) => { e.stopPropagation(); deslocarColuna(status, -1); }}
                      onDragStart={(e) => e.preventDefault()}
                    >‹</button>
                    <button
                      type="button"
                      aria-label={`Mover ${status} para a direita`}
                      title="Mover coluna para a direita"
                      disabled={statusOrdenados.at(-1) === status}
                      onClick={(e) => { e.stopPropagation(); deslocarColuna(status, 1); }}
                      onDragStart={(e) => e.preventDefault()}
                    >›</button>
                  </span>
                )}
                <span className="kanban-col-count">{items.length}</span>
              </span>
            </div>
            <div className="kanban-col-body">
              {items.length === 0 ? (
                <div className="kanban-empty">Nenhum imóvel</div>
              ) : (
                items.map((i) => (
                  <CartaoKanban
                    key={i.id}
                    i={i}
                    color={color}
                    aoAbrir={aoAbrir}
                    arrastando={arrastandoId === i.id}
                    movendo={movendoId === i.id}
                    aoIniciarArrasto={setArrastandoId}
                    aoTerminarArrasto={() => {
                      setArrastandoId(null);
                      setStatusAlvo(null);
                    }}
                    identificacao={identificacao}
                  />
                ))
              )}
            </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}

// Cabeçalho da identificação clicável: ordena crescente → decrescente → sem ordenação.
function HeaderIdentificacao({ identificacao }: { identificacao: PipelineIdentificacao }) {
  const { colSort, setColSort, limparColSort } = usePipelineUi();
  const ativo = colSort.key === identificacao;
  const seta = ativo ? (colSort.dir === "desc" ? " ▾" : " ▴") : "";
  function alternar() {
    if (!ativo) setColSort(identificacao, "asc");
    else if (colSort.dir === "asc") setColSort(identificacao, "desc");
    else limparColSort();
  }
  const rotulo = identificacao === "referenciaCrm" ? "Referência CRM" : "Código";
  return (
    <th
      onClick={alternar}
      title={`Ordenar por ${rotulo.toLowerCase()}`}
      style={{ cursor: "pointer", userSelect: "none" }}
    >
      {rotulo}{seta}
    </th>
  );
}

const PIPELINE_LISTA_POR_PAGINA = 50;

function Lista({
  imoveis,
  todos,
  selecionados,
  permitirSelecao,
  assinaturaFiltros,
  aoAlternar,
  aoAlternarTodos,
}: {
  imoveis: Imovel[];
  todos: Imovel[];
  selecionados: Set<string>;
  permitirSelecao: boolean;
  assinaturaFiltros: string;
  aoAlternar: (id: string) => void;
  aoAlternarTodos: (ids: string[], marcar: boolean) => void;
}) {
  const { drawerImovelId, abrirDrawer, identificacao } = usePipelineUi();
  const [paginacao, setPaginacao] = useState({ assinatura: assinaturaFiltros, pagina: 1 });

  if (imoveis.length === 0) {
    return (
      <div className="empty-state card">
        <h3>Nenhum imóvel encontrado</h3>
        <p>Ajuste os filtros ou cadastre uma nova angariação.</p>
      </div>
    );
  }

  const paginaSolicitada = paginacao.assinatura === assinaturaFiltros ? paginacao.pagina : 1;
  const paginaLista = paginarLista(imoveis, paginaSolicitada, PIPELINE_LISTA_POR_PAGINA);
  const visiveis = paginaLista.itens;
  const distintos = (col: PipelineCol) => pipelineColDistinct(todos, col);
  const todosMarcados = visiveis.length > 0 && visiveis.every((imovel) => selecionados.has(imovel.id));
  const irParaPagina = (proxima: number) => {
    setPaginacao({ assinatura: assinaturaFiltros, pagina: proxima });
  };

  return (
    <div className="card pipeline-list-card">
      <div className="table-scroll">
        <table>
          <thead>
            <tr>
              <th className="pipeline-selecao-col">
                {permitirSelecao && <input
                  type="checkbox"
                  aria-label="Selecionar todos os imóveis desta página"
                  checked={todosMarcados}
                  onChange={(evento) => aoAlternarTodos(visiveis.map((imovel) => imovel.id), evento.target.checked)}
                />}
              </th>
              <HeaderIdentificacao identificacao={identificacao} />
              <th>Endereço</th>
              <ColunaFiltro col="unidade" distintos={distintos("unidade")} />
              <ColunaFiltro col="bloco" distintos={distintos("bloco")} />
              <ColunaFiltro col="bairro" distintos={distintos("bairro")} />
              <ColunaFiltro col="tipo" distintos={distintos("tipo")} />
              <ColunaFiltro col="origem" distintos={distintos("origem")} />
              <ColunaFiltro col="telefone" distintos={distintos("telefone")} />
              <th className="col-finalidade">Finalidade</th>
              {/* "Valor" e não "Aluguel": num imóvel de venda a célula mostra a
                  venda. A classe fica `col-aluguel` porque é ela que o CSS alinha. */}
              <th className="col-aluguel">Valor</th>
              <ColunaFiltro col="status" distintos={distintos("status")} />
              <th>Cadastro</th>
              <ColunaFiltro col="captador" distintos={distintos("captador")} />
              <th></th>
            </tr>
          </thead>
          <tbody>
            {visiveis.map((i) => (
            <tr
              key={i.id}
              className={`pipeline-list-row ${drawerImovelId === i.id ? "selected" : ""}`}
              onClick={() => abrirDrawer(i.id)}
            >
              <td className="pipeline-selecao-col">
                {permitirSelecao && <input
                  type="checkbox"
                  aria-label={`Selecionar ${i.codigo || i.endereco}`}
                  checked={selecionados.has(i.id)}
                  onClick={(evento) => evento.stopPropagation()}
                  onChange={() => aoAlternar(i.id)}
                />}
              </td>
              <td className="cell-strong">
                {identificacaoExibidaNoPipeline(i, identificacao) || "-"}
                {i.preCadastro && <span className="pre-cadastro-flag">pré-cadastro</span>}
              </td>
              <td>
                {i.endereco || "-"}
                <span className="pipeline-finalidade-mobile">
                  {(i.finalidade && ROTULO_FINALIDADE_IMOVEL[i.finalidade]) || ROTULO_FINALIDADE_IMOVEL_DESCONHECIDA}
                </span>
              </td>
              <td className="cell-unidade">{i.unidade || "-"}</td>
              <td className="cell-unidade">{i.bloco || "-"}</td>
              <td className="cell-dim">{i.bairro || "-"}</td>
              <td className="cell-dim">{i.tipo || "-"}</td>
              <td className="cell-dim">{i.origemImovel || "-"}</td>
              <td className="cell-telefone">
                <SeloTelefone imovel={i} />
              </td>
              <td className="col-finalidade">
                {(i.finalidade && ROTULO_FINALIDADE_IMOVEL[i.finalidade]) || ROTULO_FINALIDADE_IMOVEL_DESCONHECIDA}
              </td>
              <td className="col-aluguel" data-valores-imovel>
                <ValoresImovelCompacto imovel={i} contexto="lista" />
              </td>
              <td>
                <span className="badge" data-status={i.status}>
                  <span className="dot"></span>
                  {i.status || "-"}
                </span>{" "}
                {isStale(i) && <span className="stale-flag">parado</span>}
                {/* Ao lado do status, e não em coluna própria: é exatamente
                    aqui que a contradição aparece — "Novo contato" com a 3ª
                    mensagem enviada. Ver `seloTentativas`. */}
                {seloTentativas(i) && <span className="tentativas-flag">{seloTentativas(i)}</span>}
              </td>
              <td className="cell-dim">{fmtDate(i.dataAngariacao)}</td>
              <td className="cell-dim">{i.responsavel || "-"}</td>
              <td>
                <div className="row-actions">
                  {precisaRetomarContato(i) && (
                    <button
                      type="button"
                      className="icon-btn retomar"
                      title="Retomar contato: abrir WhatsApp com a mensagem de retomada"
                      onClick={(e) => {
                        e.stopPropagation();
                        abrirWhatsapp(i, "retomada-contato");
                      }}
                    >
                      ↺
                    </button>
                  )}
                  {/* O modelo acompanha a etapa do imóvel no funil — mesma regra
                      do drawer (modeloPadraoWhatsapp). */}
                  <button
                    type="button"
                    className="icon-btn whatsapp"
                    title={`WhatsApp: ${rotuloModelo(modeloPadraoWhatsapp(i.status))}`}
                    onClick={(e) => {
                      e.stopPropagation();
                      abrirWhatsapp(i, modeloPadraoWhatsapp(i.status));
                    }}
                  >
                    💬
                  </button>
                  <button
                    type="button"
                    className="icon-btn btn-danger"
                    title="Excluir"
                    onClick={(e) => {
                      e.stopPropagation();
                      excluirImovel(i.id);
                    }}
                  >
                    ×
                  </button>
                </div>
              </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {paginaLista.totalPaginas > 1 && (
        <div className="pipeline-paginacao" role="navigation" aria-label="Paginação da lista de imóveis">
          <span>
            Mostrando {paginaLista.inicio}–{paginaLista.fim} de {paginaLista.total} imóveis
          </span>
          <div className="pipeline-paginacao-controles">
            <button
              type="button"
              className="btn btn-sm"
              disabled={paginaLista.paginaAtual <= 1}
              onClick={() => irParaPagina(paginaLista.paginaAtual - 1)}
            >
              Anterior
            </button>
            <span className="pipeline-paginacao-pagina">
              Página {paginaLista.paginaAtual} de {paginaLista.totalPaginas}
            </span>
            <button
              type="button"
              className="btn btn-sm"
              disabled={paginaLista.paginaAtual >= paginaLista.totalPaginas}
              onClick={() => irParaPagina(paginaLista.paginaAtual + 1)}
            >
              Próxima
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

function InfoDrawer({ label, value }: { label: string; value: string }) {
  return (
    <div className="drawer-info-item">
      <span>{label}</span>
      <strong>{value}</strong>
    </div>
  );
}

function Drawer({ imovel }: { imovel: Imovel }) {
  useRegistrarSuperficieBloqueante(true);
  const abrirDrawer = usePipelineUi((s) => s.abrirDrawer);
  const fecharDrawer = usePipelineUi((s) => s.fecharDrawer);
  const identificacao = usePipelineUi((s) => s.identificacao);
  const abrirModal = useUiModal((s) => s.abrirModal);
  const imoveis = useAppStore((s) => s.imoveis);
  const outrosDoProprietario = useMemo(
    () => outrosImoveisDoProprietario(imovel, imoveis),
    [imovel, imoveis],
  );
  const enderecoCompleto = [imovel.endereco, imovel.bairro, imovel.cidade].filter(Boolean).join(", ");
  const totalNotas = (imovel.notas || []).length;
  const totalTentativas = (imovel.tentativas || []).length;

  return (
    <>
      <div className="pipeline-drawer-backdrop" onClick={fecharDrawer}></div>
      <aside className="pipeline-drawer" aria-label="Detalhes do imovel">
        <div className="pipeline-drawer-head">
          <div>
            <div className="pipeline-drawer-kicker">Imóvel selecionado</div>
            <h2>{identificacaoExibidaNoPipeline(imovel, identificacao) || "Sem identificação"}</h2>
          </div>
          <button type="button" className="icon-btn" onClick={fecharDrawer} title="Fechar painel">
            ×
          </button>
        </div>
        <div className="pipeline-drawer-body">
          <div className="drawer-status-line">
            <span className="badge" data-status={imovel.status}>
              <span className="dot"></span>
              {imovel.status || "-"}
            </span>
            {isStale(imovel) && <span className="stale-flag">parado</span>}
          </div>
          <div className="drawer-info-grid">
            <InfoDrawer label="Codigo" value={imovel.codigo || "-"} />
            <InfoDrawer label="Referência CRM" value={imovel.referenciaCrm || "-"} />
            <InfoDrawer label="Proprietario" value={imovel.proprietarioNome || "-"} />
            <InfoDrawer label="Telefones" value={imovel.proprietarioTelefone || "-"} />
            <InfoDrawer label="Endereco completo" value={enderecoCompleto || "-"} />
            <InfoDrawer label="Bairro" value={imovel.bairro || "-"} />
            <InfoDrawer label="Cidade" value={imovel.cidade || "-"} />
            <InfoDrawer
              label="Unidade"
              value={[imovel.unidade && `ap ${imovel.unidade}`, imovel.bloco && `bloco ${imovel.bloco}`]
                .filter(Boolean)
                .join(" · ") || "-"}
            />
            <InfoDrawer label="Edifício" value={imovel.edificio || "-"} />
            <InfoDrawer label="Tipo" value={imovel.tipo || "-"} />
            {linhasValoresDrawer(imovel).map((linha) => (
              <InfoDrawer key={linha.label} label={linha.label} value={linha.value} />
            ))}
            <InfoDrawer label="Status" value={imovel.status || "-"} />
            <InfoDrawer label="Data de cadastro" value={fmtDate(imovel.dataAngariacao)} />
            {/* Só para retirado: quando e por que saiu (C2). O que não se sabe
                aparece como "não informado", nunca inventado. */}
            {imovel.retirado === true && <InfoDrawer label="Retirada" value={resumoRetirada(imovel)} />}
            {imovel.arquivado === true && <InfoDrawer label="Arquivamento" value={resumoArquivamento(imovel)} />}
          </div>
          {outrosDoProprietario.length > 0 && (
            <div className="drawer-section" aria-label="Outros imóveis deste proprietário">
              <div className="drawer-section-title">
                Outros imóveis deste proprietário ({outrosDoProprietario.length})
              </div>
              <div className="proprietario-outros-lista">
                {outrosDoProprietario.map((outro) => {
                  const rotulo = identificacaoExibidaNoPipeline(outro, identificacao) || outro.codigo || "Sem código";
                  const local = [outro.endereco, outro.bairro].filter(Boolean).join(" · ") || "Sem endereço";
                  return (
                    <button
                      key={outro.id}
                      type="button"
                      className="proprietario-outro-item"
                      onClick={() => abrirDrawer(outro.id)}
                    >
                      <span className="proprietario-outro-topo">
                        <strong>{rotulo}</strong>
                        <span className={`proprietario-outro-status${outro.retirado ? " retirado" : ""}`}>
                          {outro.retirado ? "Retirado" : outro.status || "-"}
                        </span>
                      </span>
                      <span className="proprietario-outro-endereco">{local}</span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}
          <div className="drawer-section">
            <div className="drawer-section-title">Pesquisa na web</div>
            <div className="drawer-notas-resumo">
              <span className="drawer-notes">
                Leve os dados conhecidos para uma busca revisável de possíveis correspondências.
              </span>
              <Link className="btn btn-sm" href={urlInvestigadorDoImovel(imovel.id)}>
                Investigar na web
              </Link>
            </div>
          </div>
          <div className="drawer-section">
            <div className="drawer-section-title">Observacoes</div>
            <div className="drawer-notes">{imovel.observacoes || "Sem observacoes cadastradas."}</div>
          </div>
          <div className="drawer-section">
            <div className="drawer-section-title">Histórico de interações</div>
            <div className="drawer-notas-resumo">
              <span className="drawer-notes">
                {totalNotas === 0
                  ? "Nenhuma nota registrada ainda."
                  : `${totalNotas} nota(s) registrada(s).`}
              </span>
              {/* O modal abre por cima do drawer (z-index maior); Esc fecha os dois,
                  comportamento pré-existente do ModalOverlay. */}
              <button type="button" className="btn btn-sm" onClick={() => abrirModal("notas", imovel.id)}>
                Ver / adicionar notas
              </button>
            </div>
          </div>
          <div className="drawer-section">
            <div className="drawer-section-title">Tentativas de abordagem</div>
            <div className="drawer-notas-resumo">
              <span className="drawer-notes">
                {totalTentativas === 0
                  ? "Nenhuma tentativa registrada ainda."
                  : `${totalTentativas} tentativa(s) registrada(s).`}
              </span>
              <button type="button" className="btn btn-sm" onClick={() => abrirModal("tentativas", imovel.id)}>
                Registrar / ver tentativas
              </button>
            </div>
          </div>
          {/* Só em "Locado": a solicitação cobra a comissão de um contrato
              assinado, e oferecê-la antes convidaria a pedir pagamento de uma
              locação que ainda não existe. */}
          {imovel.status === "Locado" && (
            <div className="drawer-section">
              <div className="drawer-section-title">Comissão da angariação</div>
              <div className="drawer-notas-resumo">
                <span className="drawer-notes">
                  Documento de cobrança para o financeiro da imobiliária.
                </span>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => abrirModal("solicitacaoAngariacao", imovel.id)}
                >
                  Gerar solicitação
                </button>
              </div>
            </div>
          )}
          {/* O inverso do bloco abaixo: aqui o imóvel AINDA NÃO é nosso, e o
              texto vai para o WhatsApp do proprietário. Fora "Perdido" e
              "Cancelado", que são saídas deliberadas — ele disse não, e
              reabordar por anúncio seria insistência. "Sem resposta" fica,
              porque silêncio não é recusa (mesma regra do follow-up em lote).
              Sem o anúncio retido não há o que analisar, e a mensagem sairia
              genérica — que é o que os roteiros dele já fazem. */}
          {!!(imovel.textoAnuncio || "").trim() &&
            !(STATUS_COM_ANUNCIO as readonly string[]).includes(imovel.status) &&
            imovel.status !== "Locado" &&
            imovel.status !== "Perdido" &&
            imovel.status !== "Cancelado" && <BotaoAbordagemAnuncio imovel={imovel} />}
          {/* Só depois de captado: escrever o anúncio de um imóvel que ainda
              não é nosso é trabalhar de graça para a concorrência. E o gatilho
              é STATUS_COM_ANUNCIO, não "Publicado" — este corretor não marca
              aquela etapa, e um botão preso a ela nunca apareceria. */}
          {(STATUS_COM_ANUNCIO as readonly string[]).includes(imovel.status) && (
            <div className="drawer-section">
              <div className="drawer-section-title">Anúncio do imóvel</div>
              <div className="drawer-notas-resumo">
                <span className="drawer-notes">
                  Título e descrição para colar na ficha do Sistema Principal.
                </span>
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => abrirModal("gerarAnuncio", imovel.id)}
                >
                  Gerar texto
                </button>
              </div>
            </div>
          )}
          {/* A seção "Fotos" do app antigo lia imovel.fotos, campo que nenhum
              mapeador produz — sempre mostrava "Sem fotos cadastradas.". Removida
              na pós-migração (achado A2) por ser bloco morto. */}
          {/* O compositor era embutido aqui (DrawerWhatsapp), duplicando o
              ModalWhatsapp e preso ao wa.me. Abrir o modal dá ao Pipeline o
              envio direto pela Evolution sem manter dois compositores. */}
          <div className="drawer-section">
            <div className="drawer-section-title">Mensagem de WhatsApp</div>
            <div className="drawer-notas-resumo">
              <span className="drawer-notes">
                Modelo sugerido para esta etapa: {rotuloModelo(modeloPadraoWhatsapp(imovel.status))}.
              </span>
              <button
                type="button"
                className="btn btn-sm"
                onClick={() => abrirModal("whatsapp", imovel.id, modeloPadraoWhatsapp(imovel.status))}
              >
                Escrever mensagem
              </button>
            </div>
          </div>
        </div>
        <div className="pipeline-drawer-foot">
          <button type="button" className="btn btn-ghost" onClick={fecharDrawer}>
            Fechar painel
          </button>
          {imovel.arquivado === true && (
            <button
              type="button"
              className="btn btn-ghost"
              onClick={async () => {
                const r = await reativarLeadsArquivadosEmLote([imovel.id]);
                if (r.ok) fecharDrawer();
              }}
            >
              Reativar
            </button>
          )}
          <button
            type="button"
            className="btn btn-ghost btn-danger"
            onClick={async () => {
              const ok = await excluirImovel(imovel.id);
              if (ok) fecharDrawer();
            }}
          >
            Excluir
          </button>
          <button type="button" className="btn btn-primary" onClick={() => abrirModal("imovel", imovel.id)}>
            Editar
          </button>
        </div>
      </aside>
    </>
  );
}

export default function PipelineView() {
  const imoveis = useAppStore((s) => s.imoveis);
  const abordagens = useAppStore((s) => s.abordagens);
  const abrirModal = useUiModal((s) => s.abrirModal);
  const abrirLocacaoEmLote = useUiModal((s) => s.abrirLocacaoEmLote);
  const abrirArquivarLeads = useUiModal((s) => s.abrirArquivarLeads);
  const [selecionados, setSelecionados] = useState<Set<string>>(() => new Set());
  const {
    filters,
    identificacao,
    viewMode,
    colFilters,
    colSort,
    openCol,
    drawerImovelId,
    setFiltro,
    setIdentificacao,
    setViewMode,
    fecharColMenu,
  } = usePipelineUi();

  // Um único listener de documento fecha o dropdown de coluna aberto ao clicar
  // fora ou apertar Esc (equivale ao afterRenderPipeline() do app antigo; o
  // cleanup do efeito faz o papel do removeEventListener no renderCurrentView).
  useEffect(() => {
    if (!openCol) return;
    const aoClicar = (e: MouseEvent) => {
      const alvo = e.target as HTMLElement;
      if (!alvo.closest(".col-menu") && !alvo.closest(".col-funnel-btn")) fecharColMenu();
    };
    const aoTeclar = (e: KeyboardEvent) => {
      if (e.key === "Escape") fecharColMenu();
    };
    document.addEventListener("click", aoClicar);
    document.addEventListener("keydown", aoTeclar);
    return () => {
      document.removeEventListener("click", aoClicar);
      document.removeEventListener("keydown", aoTeclar);
    };
  }, [openCol, fecharColMenu]);

  useEffect(() => {
    const limparSelecao = () => setSelecionados(new Set());
    window.addEventListener("repasses:atualizados", limparSelecao);
    window.addEventListener("imoveis:arquivados", limparSelecao);
    return () => {
      window.removeEventListener("repasses:atualizados", limparSelecao);
      window.removeEventListener("imoveis:arquivados", limparSelecao);
    };
  }, []);

  // A seleção com algum imóvel de venda não abre o fluxo: o lote é
  // tudo-ou-nada no banco, que o recusaria inteiro na prévia.
  function marcarSelecionadosComoLocados() {
    const deVenda = imoveis.filter((i) => selecionados.has(i.id) && !podeParticiparFluxoLocacao(i.finalidade));
    if (deVenda.length > 0) {
      toast(
        deVenda.length === 1
          ? `${MENSAGEM_FINALIDADE_VENDA_LOCACAO} Desmarque ${deVenda[0].codigo || deVenda[0].endereco} para continuar.`
          : `${deVenda.length} imóveis selecionados têm finalidade Venda e não podem ser marcados como locados. Desmarque-os para continuar.`,
        "error",
      );
      return;
    }
    abrirLocacaoEmLote([...selecionados]);
  }

  const bairros = pipelineUniqueCanonical(imoveis.map((i) => i.bairro));
  const cidades = pipelineUniqueCanonical(imoveis.map((i) => i.cidade));
  const responsaveis = pipelineUniqueSorted(imoveis.map((i) => i.responsavel));
  const filtrados = filtrarImoveis(imoveis, filters, viewMode, colFilters);
  const assinaturaFiltros = JSON.stringify([viewMode, filters, colFilters, colSort]);
  const totalRetirados = useMemo(() => imoveis.filter((i) => i.retirado).length, [imoveis]);
  const totalArquivados = useMemo(() => imoveis.filter((i) => i.arquivado).length, [imoveis]);
  const elegiveisArquivamento = useMemo(() => leadsElegiveisParaArquivamento(imoveis), [imoveis]);
  // Quantos proprietários sem retorno estão prontos para uma cutucada. O botão
  // só aparece quando há alguém — com a fila vazia ele seria só ruído.
  const prontosFollowUp = useMemo(
    () => selecionarFollowUp(imoveis, todayISO()).elegiveis.length,
    [imoveis],
  );
  // Imóveis angariados/publicados há tempo, prontos para confirmar se ainda
  // estão disponíveis. Mesmo critério do botão acima: só aparece com fila.
  const prontosDisponibilidade = useMemo(
    () => selecionarVerificacaoDisponibilidade(imoveis, todayISO()).elegiveis.length,
    [imoveis],
  );
  // Conversas cujo desfecho o sistema chutou no envio e ainda não foi
  // confirmado. Sem esta cobrança, a taxa de resposta de todo roteiro
  // tenderia a zero e o ranking viraria ruído.
  const aguardandoResultado = useMemo(
    () => resultadosPendentes(imoveis, abordagens, todayISO()).length,
    [imoveis, abordagens],
  );
  const drawerImovel =
    viewMode !== "kanban" && drawerImovelId ? imoveis.find((i) => i.id === drawerImovelId) : null;

  function trocarVisualizacao(novoModo: PipelineViewMode) {
    if (novoModo === viewMode) return;
    setSelecionados(new Set());
    const doc = document as Document & {
      startViewTransition?: (atualizar: () => void) => { finished: Promise<void> };
    };
    if (!doc.startViewTransition || window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      setViewMode(novoModo);
      return;
    }
    doc.startViewTransition(() => {
      flushSync(() => setViewMode(novoModo));
    });
  }

  function alternarSelecionado(id: string) {
    setSelecionados((atuais) => {
      const proximos = new Set(atuais);
      if (proximos.has(id)) proximos.delete(id); else proximos.add(id);
      return proximos;
    });
  }

  function alternarTodos(ids: string[], marcar: boolean) {
    setSelecionados((atuais) => {
      const proximos = new Set(atuais);
      ids.forEach((id) => { if (marcar) proximos.add(id); else proximos.delete(id); });
      return proximos;
    });
  }

  return (
    <>
      <div className="page-head">
        <div>
          <p className="page-sub">
            {imoveis.length - totalRetirados - totalArquivados} imóveis na carteira (todos os status)
            {totalRetirados > 0 && ` · ${totalRetirados} retirados`}
            {totalArquivados > 0 && ` · ${totalArquivados} arquivados`}
          </p>
        </div>
        <div className="page-actions">
          {aguardandoResultado > 0 && (
            <button
              type="button"
              className="btn btn-nudge"
              title="Confirmar como terminaram as conversas que você já enviou"
              onClick={() => abrirModal("resultadosPendentes")}
            >
              ❓ Confirmar resultado ({aguardandoResultado})
            </button>
          )}
          {prontosFollowUp > 0 && (
            <button
              type="button"
              className="btn"
              title="Enviar um follow-up para os proprietários que não responderam"
              onClick={() => abrirModal("followUpLote")}
            >
              📣 Follow-up ({prontosFollowUp})
            </button>
          )}
          {prontosDisponibilidade > 0 && (
            <button
              type="button"
              className="btn"
              title="Confirmar com os proprietários se os imóveis anunciados há tempo ainda estão disponíveis"
              onClick={() => abrirModal("confirmarDisponibilidade")}
            >
              🏠 Confirmar disponibilidade ({prontosDisponibilidade})
            </button>
          )}
          {elegiveisArquivamento.length > 0 && (
            <button
              type="button"
              className="btn"
              title="Arquivar leads que nunca foram angariados, sem apagar do banco"
              onClick={() => abrirArquivarLeads()}
            >
              📦 Arquivar leads ({elegiveisArquivamento.length})
            </button>
          )}
          <button type="button" className="btn" onClick={() => abrirModal("preCadastro")}>
            ⚡ Pré-cadastro rápido
          </button>
          <button type="button" className="btn btn-primary" onClick={() => abrirModal("imovel")}>
            + Nova angariação
          </button>
        </div>
      </div>

      <div className="pipeline-toolbar pipeline-toolbar-enhanced">
        <div className={`pipeline-filterbar ${viewMode !== "kanban" ? "lista" : ""}`}>
          <select
            className="filter-select"
            aria-label="Identificação dos imóveis"
            title="Escolher a identificação exibida nos cards e na Lista"
            value={identificacao}
            onChange={(e) => setIdentificacao(e.target.value as PipelineIdentificacao)}
          >
            <option value="codigo">Código do sistema</option>
            <option value="referenciaCrm">Referência do CRM</option>
          </select>
          <input
            type="text"
            className="search-input pipeline-search"
            placeholder="Buscar por código, referência CRM, proprietário, endereço, bairro, cidade, telefone ou tipo..."
            value={filters.search}
            onChange={(e) => setFiltro("search", e.target.value)}
          />
          {viewMode === "kanban" && (
            <>
              <select
                className="filter-select"
                value={filters.tipo}
                onChange={(e) => setFiltro("tipo", e.target.value)}
              >
                <option value="">Todos os tipos</option>
                {TIPOS_IMOVEL.map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
              <input
                type="search"
                className="filter-select"
                list="pipeline-bairros-list"
                placeholder="Filtrar bairro..."
                aria-label="Filtrar por bairro"
                value={filters.bairro}
                onChange={(e) => setFiltro("bairro", e.target.value)}
              />
              <datalist id="pipeline-bairros-list">
                {bairros.map((b) => (
                  <option key={b} value={b} />
                ))}
              </datalist>
              <select
                className="filter-select"
                value={filters.status}
                onChange={(e) => setFiltro("status", e.target.value)}
              >
                <option value="">Todos os status</option>
                {STATUS_ALL.map((s) => (
                  <option key={s} value={s}>
                    {s}
                  </option>
                ))}
              </select>
              <select
                className="filter-select"
                value={filters.responsavel}
                onChange={(e) => setFiltro("responsavel", e.target.value)}
              >
                <option value="">Todos os captadores</option>
                {responsaveis.map((r) => (
                  <option key={r} value={r}>
                    {r}
                  </option>
                ))}
              </select>
            </>
          )}
          <label className="pipeline-finalidade-filter">
            <span>Finalidade</span>
            <select
              className="filter-select pipeline-finalidade-select"
              aria-label="Finalidade"
              value={filters.finalidade}
              onChange={(e) => setFiltro("finalidade", e.target.value)}
            >
              <option value="">Todas</option>
              {FINALIDADES_IMOVEL.map((finalidade) => (
                <option key={finalidade} value={finalidade}>{ROTULO_FINALIDADE_IMOVEL[finalidade]}</option>
              ))}
              <option value={FILTRO_FINALIDADE_NAO_INFORMADA}>{ROTULO_FINALIDADE_IMOVEL_DESCONHECIDA}</option>
            </select>
          </label>
          <select
            className="filter-select"
            value={filters.cidade}
            onChange={(e) => setFiltro("cidade", e.target.value)}
          >
            <option value="">Todas as cidades</option>
            {cidades.map((c) => (
              <option key={c} value={c}>
                {c}
              </option>
            ))}
          </select>
        </div>
        <div className="pipeline-toolbar-side">
          {viewMode === "lista" && selecionados.size > 0 && (
            <div className="pipeline-acoes-massa">
              <span>{selecionados.size} selecionado(s)</span>
              <button type="button" className="btn btn-primary btn-sm" onClick={marcarSelecionadosComoLocados}>
                Marcar como locado
              </button>
              {imoveis.some((i) => selecionados.has(i.id) && podeArquivarLead(i)) && (
                <button
                  type="button"
                  className="btn btn-sm"
                  onClick={() => abrirArquivarLeads([...selecionados])}
                >
                  Arquivar
                </button>
              )}
              <button type="button" className="btn btn-ghost btn-sm" onClick={() => setSelecionados(new Set())}>Limpar</button>
            </div>
          )}
          {viewMode === "arquivados" && selecionados.size > 0 && (
            <div className="pipeline-acoes-massa">
              <span>{selecionados.size} selecionado(s)</span>
              <button
                type="button"
                className="btn btn-primary btn-sm"
                onClick={async () => {
                  const r = await reativarLeadsArquivadosEmLote([...selecionados]);
                  if (r.ok) setSelecionados(new Set());
                }}
              >
                Reativar selecionados
              </button>
              <button type="button" className="btn btn-ghost btn-sm" onClick={() => setSelecionados(new Set())}>Limpar</button>
            </div>
          )}
          <span className="pipeline-result-count" id="pipeline-result-count">
            {filtrados.length} de {viewMode === "retirados" ? totalRetirados : viewMode === "arquivados" ? totalArquivados : imoveis.length - totalRetirados - totalArquivados}
          </span>
          <div className="view-toggle">
            <button
              type="button"
              className={viewMode === "lista" ? "active" : ""}
              onClick={() => trocarVisualizacao("lista")}
            >
              Lista
            </button>
            <button
              type="button"
              className={viewMode === "kanban" ? "active" : ""}
              onClick={() => trocarVisualizacao("kanban")}
            >
              Kanban
            </button>
            {/* Só aparece quando existe algum retirado: numa carteira que
                nunca teve, o botão seria uma aba permanentemente vazia. */}
            {totalRetirados > 0 && (
              <button
                type="button"
                className={viewMode === "retirados" ? "active" : ""}
                onClick={() => trocarVisualizacao("retirados")}
                title="Imóveis que o proprietário retirou da carteira"
              >
                Retirados <span className="view-toggle-contador">{totalRetirados}</span>
              </button>
            )}
            {totalArquivados > 0 && (
              <button
                type="button"
                className={viewMode === "arquivados" ? "active" : ""}
                onClick={() => trocarVisualizacao("arquivados")}
                title="Leads não angariados arquivados (sem exclusão do banco)"
              >
                Arquivados <span className="view-toggle-contador">{totalArquivados}</span>
              </button>
            )}
          </div>
        </div>
      </div>

      <div id="pipeline-results">
        <div
          key={viewMode}
          className={`pipeline-view-transition pipeline-view-${viewMode}`}
        >
          {viewMode === "kanban" ? (
            <Kanban
              imoveis={filtrados}
              aoAbrir={(id) => abrirModal("imovel", id)}
              identificacao={identificacao}
            />
          ) : (
            <Lista
              imoveis={ordenarPipelineLista(filtrados, colSort)}
              todos={imoveis}
              selecionados={selecionados}
              permitirSelecao={viewMode === "lista" || viewMode === "arquivados"}
              assinaturaFiltros={assinaturaFiltros}
              aoAlternar={alternarSelecionado}
              aoAlternarTodos={alternarTodos}
            />
          )}
        </div>
      </div>
      {drawerImovel && <Drawer imovel={drawerImovel} />}
    </>
  );
}
