"use client";

import Link from "next/link";
import { useEffect, useMemo, useRef, useState } from "react";
import Icone from "@/components/Icone";
import {
  contagensFiltroProprietarios,
  filtrarProprietarios,
  iniciaisProprietario,
  listarProprietarios,
  resumoProprietarios,
  type FichaProprietario,
  type FiltroProprietarios,
  type OrdenacaoProprietarios,
} from "@/lib/calculo/proprietarios";
import { resumoRetirada } from "@/lib/calculo/retiradaCarteira";
import {
  adicionarTelefonesPossiveis,
  removerTelefonePossivel,
  ROTULO_STATUS_TELEFONE_POSSIVEL,
} from "@/lib/calculo/telefonesPossiveis";
import { todayISO } from "@/lib/datas";
import { fmtDate, fmtMoney } from "@/lib/formatadores";
import {
  alterarStatusTelefonePossivelImovel,
  promoverTelefonePossivelImovel,
  salvarTelefonesPossiveisImovel,
  uid,
} from "@/lib/mutacoes";
import { useAppStore } from "@/lib/store";
import { useRegistrarSuperficieBloqueante } from "@/lib/superficiesBloqueantes";
import { toast } from "@/lib/toast";
import type { Imovel, StatusTelefonePossivel } from "@/lib/tipos";
import { useUiModal } from "@/lib/uiModal";

function identificadorImovel(imovel: Imovel): string {
  const cod = (imovel.codigo || "").trim();
  const ref = (imovel.referenciaCrm || "").trim();
  if (cod && ref && cod !== ref) return `${cod} · CRM ${ref}`;
  return cod || ref || "Sem código";
}

function detalheLocalizacao(imovel: Imovel): string {
  const partes: string[] = [];
  if (imovel.unidade) partes.push(`Ap. ${imovel.unidade}`);
  if (imovel.bloco) partes.push(`Bl. ${imovel.bloco}`);
  if (imovel.edificio) partes.push(imovel.edificio);
  if (imovel.bairro) partes.push(imovel.bairro);
  if (imovel.tipo) partes.push(imovel.tipo);
  return partes.join(" · ");
}

function resumoStatusFicha(ficha: FichaProprietario): string {
  const partes: string[] = [];
  if (ficha.ativos > 0) partes.push(`${ficha.ativos} ${ficha.ativos === 1 ? "ativo" : "ativos"}`);
  if (ficha.locados > 0) partes.push(`${ficha.locados} ${ficha.locados === 1 ? "locado" : "locados"}`);
  if (ficha.retirados > 0) partes.push(`${ficha.retirados} ${ficha.retirados === 1 ? "retirado" : "retirados"}`);
  if (ficha.encerrados > 0) partes.push(`${ficha.encerrados} ${ficha.encerrados === 1 ? "encerrado" : "encerrados"}`);
  return partes.join(" · ") || "Sem imóveis";
}

function telefoneParaHref(telefone: string | null): string | null {
  if (!telefone) return null;
  const limpo = telefone.replace(/[^\d+]/g, "");
  return limpo ? `tel:${limpo}` : null;
}

export default function ProprietariosView() {
  const imoveis = useAppStore((s) => s.imoveis);
  const agenda = useAppStore((s) => s.agenda);
  const abrirModal = useUiModal((s) => s.abrirModal);

  const [busca, setBusca] = useState("");
  const [filtro, setFiltro] = useState<FiltroProprietarios>("todos");
  const [ordenacao, setOrdenacao] = useState<OrdenacaoProprietarios>("mais-imoveis");
  const [chaveSelecionada, setChaveSelecionada] = useState<string | null>(null);
  const [fichaMobileAberta, setFichaMobileAberta] = useState(false);
  const [formPossivelAberto, setFormPossivelAberto] = useState(false);
  const [novoPossivelTexto, setNovoPossivelTexto] = useState("");
  const [novoPossivelRotulo, setNovoPossivelRotulo] = useState("");
  const [novoPossivelImovelId, setNovoPossivelImovelId] = useState<string>("");
  const [erroNovoPossivel, setErroNovoPossivel] = useState<string | null>(null);
  const [salvandoPossivel, setSalvandoPossivel] = useState(false);
  const fichaRef = useRef<HTMLElement | null>(null);

  const hoje = todayISO();

  const todasFichas = useMemo(
    () => listarProprietarios(imoveis, agenda, hoje),
    [imoveis, agenda, hoje],
  );

  const resumo = useMemo(() => resumoProprietarios(todasFichas), [todasFichas]);

  const contagens = useMemo(
    () => contagensFiltroProprietarios(todasFichas, busca),
    [todasFichas, busca],
  );

  const filtradas = useMemo(
    () => filtrarProprietarios(todasFichas, busca, filtro, ordenacao),
    [todasFichas, busca, filtro, ordenacao],
  );

  const fichaAtiva = useMemo(() => {
    if (filtradas.length === 0) return null;
    if (chaveSelecionada) {
      const encontrada = filtradas.find((f) => f.chave === chaveSelecionada);
      if (encontrada) return encontrada;
    }
    return filtradas[0];
  }, [filtradas, chaveSelecionada]);

  // Ao trocar de proprietário, volta a ficha para o topo para não cortar o cabeçalho
  useEffect(() => {
    fichaRef.current?.scrollTo({ top: 0 });
  }, [fichaAtiva?.chave]);

  // Evita que o botão flutuante do Assistente sobreponha a gaveta no mobile
  useRegistrarSuperficieBloqueante(fichaMobileAberta);

  useEffect(() => {
    if (!fichaMobileAberta) return;
    function aoTeclar(e: KeyboardEvent) {
      if (e.key === "Escape") setFichaMobileAberta(false);
    }
    function aoRedimensionar() {
      if (typeof window !== "undefined" && window.innerWidth > 960) {
        setFichaMobileAberta(false);
      }
    }
    window.addEventListener("keydown", aoTeclar);
    window.addEventListener("resize", aoRedimensionar);
    return () => {
      window.removeEventListener("keydown", aoTeclar);
      window.removeEventListener("resize", aoRedimensionar);
    };
  }, [fichaMobileAberta]);

  function selecionarFicha(chave: string) {
    setChaveSelecionada(chave);
    setFormPossivelAberto(false);
    setErroNovoPossivel(null);
    if (typeof window !== "undefined" && window.innerWidth <= 960) {
      setFichaMobileAberta(true);
    }
  }

  function alternarFiltroKpi(alvo: FiltroProprietarios) {
    setFiltro((atual) => (atual === alvo ? "todos" : alvo));
  }

  function copiarTelefone(telefone: string) {
    if (typeof navigator === "undefined" || !navigator.clipboard) return;
    void navigator.clipboard.writeText(telefone).then(() => {
      toast("Telefone copiado.");
    });
  }

  const filtrosDisponiveis: Array<{
    id: FiltroProprietarios;
    rotulo: string;
    contagem: number;
    ocultarSeZero?: boolean;
  }> = [
    { id: "todos", rotulo: "Todos", contagem: contagens.todos },
    { id: "multiproprietarios", rotulo: "Multiproprietários", contagem: contagens.multiproprietarios },
    { id: "com-ativos", rotulo: "Com ativos", contagem: contagens.comAtivos },
    { id: "locados", rotulo: "Já locaram", contagem: contagens.locados },
    { id: "com-retirados", rotulo: "Com retirados", contagem: contagens.comRetirados },
    { id: "nomes-divergentes", rotulo: "Nomes divergentes", contagem: contagens.nomesDivergentes, ocultarSeZero: true },
    { id: "sem-telefone", rotulo: "Sem telefone", contagem: contagens.semTelefone, ocultarSeZero: true },
  ];

  const imovelPrincipalContato = fichaAtiva?.imoveis[0]?.imovel ?? null;
  const hrefTelefone = telefoneParaHref(fichaAtiva?.telefoneExibicao ?? null);

  async function adicionarPossivelNaFicha() {
    if (!fichaAtiva || salvandoPossivel) return;
    const alvoImovel =
      fichaAtiva.imoveis.find((i) => i.imovel.id === novoPossivelImovelId)?.imovel ??
      fichaAtiva.imoveis[0]?.imovel;
    if (!alvoImovel) return;

    const res = adicionarTelefonesPossiveis(
      alvoImovel.telefonesPossiveis,
      alvoImovel.proprietarioTelefone,
      novoPossivelTexto,
      {
        rotulo: novoPossivelRotulo,
        data: hoje,
        gerarId: uid,
      },
    );
    if (res.erro) {
      setErroNovoPossivel(res.erro);
      return;
    }

    setSalvandoPossivel(true);
    const ok = await salvarTelefonesPossiveisImovel(alvoImovel.id, res.lista);
    setSalvandoPossivel(false);
    if (ok) {
      setNovoPossivelTexto("");
      setNovoPossivelRotulo("");
      setErroNovoPossivel(null);
      setFormPossivelAberto(false);
      toast(
        res.adicionados.length > 1
          ? `${res.adicionados.length} possíveis números adicionados.`
          : "Possível número adicionado.",
      );
    }
  }

  return (
    <section className="proprietarios-view">
      {/* Painel panorâmico editorial (substitui 4 caixas genéricas soltas) */}
      <div className="prop-header-shell">
        <div className="prop-strip" role="region" aria-label="Resumo da base de proprietários">
          <button
            type="button"
            className={`prop-strip-cell${filtro === "todos" ? " ativo" : ""}`}
            onClick={() => setFiltro("todos")}
          >
            <span className="prop-strip-rotulo">Proprietários</span>
            <div className="prop-strip-num-row">
              <strong className="prop-strip-valor">{resumo.totalProprietarios}</strong>
              <small className="prop-strip-detalhe">
                {imoveis.length} {imoveis.length === 1 ? "imóvel" : "imóveis"}
              </small>
            </div>
          </button>

          <button
            type="button"
            className={`prop-strip-cell destaque${filtro === "multiproprietarios" ? " ativo" : ""}`}
            onClick={() => alternarFiltroKpi("multiproprietarios")}
          >
            <span className="prop-strip-rotulo">Multiproprietários (2+)</span>
            <div className="prop-strip-num-row">
              <strong className="prop-strip-valor">{resumo.multiproprietarios}</strong>
              <small className="prop-strip-detalhe">
                {resumo.imoveisDeMultiproprietarios}{" "}
                {resumo.imoveisDeMultiproprietarios === 1 ? "imóvel concentrado" : "imóveis concentrados"}
              </small>
            </div>
          </button>

          <button
            type="button"
            className={`prop-strip-cell${filtro === "com-ativos" ? " ativo" : ""}`}
            onClick={() => alternarFiltroKpi("com-ativos")}
          >
            <span className="prop-strip-rotulo">Com ativos no funil</span>
            <div className="prop-strip-num-row">
              <strong className="prop-strip-valor">{resumo.comAtivos}</strong>
              <small className="prop-strip-detalhe">Em trabalho</small>
            </div>
          </button>

          <button
            type="button"
            className={`prop-strip-cell${resumo.nomesDivergentes > 0 ? " alerta" : ""}${filtro === "nomes-divergentes" ? " ativo" : ""}`}
            onClick={() => alternarFiltroKpi("nomes-divergentes")}
          >
            <span className="prop-strip-rotulo">Nomes divergentes</span>
            <div className="prop-strip-num-row">
              <strong className="prop-strip-valor">{resumo.nomesDivergentes}</strong>
              <small className="prop-strip-detalhe">Mesmo telefone</small>
            </div>
          </button>
        </div>

        {/* Barra de comando integrada */}
        <div className="prop-command-bar">
          <div className="prop-toolbar-linha">
            <div className="prop-busca-wrap">
              <span className="prop-busca-icone" aria-hidden="true">
                <Icone nome="buscar" tamanho={15} />
              </span>
              <input
                type="search"
                className="prop-busca-input"
                placeholder="Buscar por nome, telefone, possível número, código, endereço ou bairro..."
                value={busca}
                onChange={(e) => setBusca(e.target.value)}
                aria-label="Buscar proprietários"
              />
              {busca && (
                <button
                  type="button"
                  className="prop-busca-limpar"
                  onClick={() => setBusca("")}
                  aria-label="Limpar busca"
                >
                  ×
                </button>
              )}
            </div>

            <label className="prop-ordenacao">
              <span>Ordenar</span>
              <select
                className="filter-select"
                value={ordenacao}
                onChange={(e) => setOrdenacao(e.target.value as OrdenacaoProprietarios)}
                aria-label="Ordenar proprietários"
              >
                <option value="mais-imoveis">Mais imóveis</option>
                <option value="ativos">Mais ativos</option>
                <option value="recente">Movimento recente</option>
                <option value="nome">Nome (A–Z)</option>
              </select>
            </label>
          </div>

          <div className="prop-filtros" role="tablist" aria-label="Filtros de proprietários">
            {filtrosDisponiveis
              .filter((item) => !item.ocultarSeZero || item.contagem > 0 || filtro === item.id)
              .map((item) => (
                <button
                  key={item.id}
                  type="button"
                  role="tab"
                  aria-selected={filtro === item.id}
                  className={`prop-filtro-pill${filtro === item.id ? " ativo" : ""}`}
                  onClick={() => setFiltro(item.id)}
                >
                  <span>{item.rotulo}</span>
                  <b>{item.contagem}</b>
                </button>
              ))}
          </div>
        </div>
      </div>

      {/* Corpo principal: diretório à esquerda + dossiê do proprietário à direita */}
      {filtradas.length === 0 ? (
        <div className="card prop-vazio">
          <strong>Nenhum proprietário encontrado neste recorte.</strong>
          <p>
            {busca || filtro !== "todos"
              ? "Ajuste a busca ou limpe o filtro ativo para ver toda a base."
              : "Cadastre imóveis com telefone para o sistema agrupar automaticamente a carteira por proprietário."}
          </p>
          {(busca || filtro !== "todos") && (
            <button
              type="button"
              className="btn btn-secondary"
              onClick={() => {
                setBusca("");
                setFiltro("todos");
              }}
            >
              Limpar filtros
            </button>
          )}
        </div>
      ) : (
        <div className="prop-layout">
          <div className="prop-lista" role="listbox" aria-label="Lista de proprietários">
            <div className="prop-lista-topo">
              <span>
                <strong>{filtradas.length}</strong>{" "}
                {filtradas.length === 1 ? "proprietário" : "proprietários"}
                {filtradas.length !== todasFichas.length ? ` de ${todasFichas.length}` : ""}
              </span>
              <span className="prop-lista-regra">Identidade por telefone</span>
            </div>

            <div className="prop-lista-itens">
              {filtradas.map((ficha) => {
                const selecionada = fichaAtiva?.chave === ficha.chave;
                const valorExibido = ficha.valorAluguelAtivos ?? ficha.valorAluguelTotal;
                return (
                  <button
                    key={ficha.chave}
                    type="button"
                    role="option"
                    aria-selected={selecionada}
                    className={`prop-item${selecionada ? " selecionado" : ""}${ficha.multiproprietario ? " multi" : ""}`}
                    onClick={() => selecionarFicha(ficha.chave)}
                  >
                    <span className={`prop-avatar${ficha.multiproprietario ? " multi" : ""}`} aria-hidden="true">
                      {iniciaisProprietario(ficha.nomePrincipal, ficha.semNome)}
                    </span>

                    <span className="prop-item-corpo">
                      <span className="prop-item-topo">
                        <strong className={`prop-item-nome${ficha.semNome ? " ausente" : ""}`}>
                          {ficha.nomePrincipal}
                        </strong>
                        <span className={`prop-count-badge${ficha.multiproprietario ? " multi" : ""}`}>
                          {ficha.totalImoveis} {ficha.totalImoveis === 1 ? "imóvel" : "imóveis"}
                        </span>
                      </span>

                      <span className="prop-item-sub">
                        <span className="prop-item-tel">
                          {ficha.telefoneExibicao || "Sem telefone cadastrado"}
                        </span>
                        {ficha.temNomeDivergente && (
                          <span className="prop-tag-alerta">Nome divergente</span>
                        )}
                      </span>

                      <span className="prop-item-rodape">
                        <span className="prop-dots-resumo">
                          {ficha.ativos > 0 && (
                            <span className="prop-dot-chip bom">
                              <i aria-hidden="true" />
                              {ficha.ativos} {ficha.ativos === 1 ? "ativo" : "ativos"}
                            </span>
                          )}
                          {ficha.locados > 0 && (
                            <span className="prop-dot-chip locado">
                              <i aria-hidden="true" />
                              {ficha.locados} {ficha.locados === 1 ? "locado" : "locados"}
                            </span>
                          )}
                          {ficha.retirados > 0 && (
                            <span className="prop-dot-chip alerta">
                              <i aria-hidden="true" />
                              {ficha.retirados} {ficha.retirados === 1 ? "retirado" : "retirados"}
                            </span>
                          )}
                          {ficha.encerrados > 0 && (
                            <span className="prop-dot-chip neutro">
                              <i aria-hidden="true" />
                              {ficha.encerrados} {ficha.encerrados === 1 ? "encerrado" : "encerrados"}
                            </span>
                          )}
                        </span>
                        {valorExibido !== null && (
                          <span className="prop-item-valor">{fmtMoney(valorExibido)}</span>
                        )}
                      </span>
                    </span>
                  </button>
                );
              })}
            </div>
          </div>

          {fichaMobileAberta && (
            <div
              className="prop-ficha-backdrop"
              onClick={() => setFichaMobileAberta(false)}
              aria-hidden="true"
            />
          )}

          {fichaAtiva && (
            <aside
              ref={fichaRef}
              className={`prop-ficha${fichaMobileAberta ? " aberta-mobile" : ""}`}
              aria-label={`Ficha de ${fichaAtiva.nomePrincipal}`}
            >
              {/* Cabeçalho editorial do Dossiê */}
              <div className={`prop-ficha-hero${fichaAtiva.multiproprietario ? " multi" : ""}`}>
                <div className="prop-ficha-topo">
                  <div className="prop-ficha-identidade">
                    <span
                      className={`prop-avatar grande${fichaAtiva.multiproprietario ? " multi" : ""}`}
                      aria-hidden="true"
                    >
                      {iniciaisProprietario(fichaAtiva.nomePrincipal, fichaAtiva.semNome)}
                    </span>
                    <div className="prop-ficha-titulos">
                      <span className="prop-ficha-eyebrow">
                        {fichaAtiva.multiproprietario
                          ? `Multiproprietário · ${fichaAtiva.totalImoveis} imóveis`
                          : `Proprietário · ${fichaAtiva.totalImoveis} ${fichaAtiva.totalImoveis === 1 ? "imóvel" : "imóveis"}`}
                      </span>
                      <div className="prop-ficha-nome-linha">
                        <h2 className={fichaAtiva.semNome ? "ausente" : undefined}>
                          {fichaAtiva.nomePrincipal}
                        </h2>
                      </div>
                      <div className="prop-ficha-telefone-linha">
                        <span className="prop-ficha-telefone">
                          {fichaAtiva.telefoneExibicao || "Sem telefone cadastrado"}
                        </span>
                        {fichaAtiva.telefoneExibicao && (
                          <button
                            type="button"
                            className="prop-copiar-tel"
                            onClick={() => copiarTelefone(fichaAtiva.telefoneExibicao!)}
                            title="Copiar telefone"
                          >
                            Copiar
                          </button>
                        )}
                      </div>
                    </div>
                  </div>

                  <button
                    type="button"
                    className="prop-ficha-fechar"
                    onClick={() => setFichaMobileAberta(false)}
                    aria-label="Fechar ficha"
                  >
                    ×
                  </button>
                </div>

                {/* Ações rápidas da pessoa */}
                <div className="prop-ficha-acoes">
                  {fichaAtiva.temTelefoneValido && imovelPrincipalContato && (
                    <button
                      type="button"
                      className="btn btn-primary prop-btn-acao"
                      onClick={() => abrirModal("whatsapp", imovelPrincipalContato.id)}
                    >
                      <Icone nome="whatsapp" tamanho={16} />
                      <span>WhatsApp</span>
                    </button>
                  )}

                  {fichaAtiva.imovelConversaId && (
                    <Link
                      href={`/respostas?imovel=${fichaAtiva.imovelConversaId}`}
                      className="btn btn-secondary prop-btn-acao"
                    >
                      <span>Abrir conversa</span>
                    </Link>
                  )}

                  {hrefTelefone && (
                    <a href={hrefTelefone} className="btn btn-secondary prop-btn-acao">
                      <Icone nome="telefone" tamanho={15} />
                      <span>Ligar</span>
                    </a>
                  )}

                  {imovelPrincipalContato && (
                    <button
                      type="button"
                      className="btn btn-secondary prop-btn-acao"
                      onClick={() => abrirModal("agenda", undefined, undefined, imovelPrincipalContato.id)}
                    >
                      <Icone nome="agenda" tamanho={15} />
                      <span>Agendar</span>
                    </button>
                  )}
                </div>

                {/* Faixa de indicadores integrada (sem 4 caixinhas cinzas) */}
                <div className="prop-metricas-strip">
                  <div className="prop-metrica-col">
                    <span>Carteira</span>
                    <strong>{fichaAtiva.totalImoveis}</strong>
                    <small>{resumoStatusFicha(fichaAtiva)}</small>
                  </div>

                  <div className="prop-metrica-col">
                    <span>{fichaAtiva.valorAluguelAtivos !== null ? "Aluguel ativo" : "Aluguel total"}</span>
                    <strong className="destaque">
                      {(fichaAtiva.valorAluguelAtivos ?? fichaAtiva.valorAluguelTotal) !== null
                        ? fmtMoney(fichaAtiva.valorAluguelAtivos ?? fichaAtiva.valorAluguelTotal)
                        : "Não informado"}
                    </strong>
                    <small>
                      {fichaAtiva.valorAluguelAtivos !== null &&
                      fichaAtiva.valorAluguelTotal !== null &&
                      fichaAtiva.valorAluguelTotal !== fichaAtiva.valorAluguelAtivos
                        ? `Total c/ histórico: ${fmtMoney(fichaAtiva.valorAluguelTotal)}`
                        : "Valores cadastrados"}
                    </small>
                  </div>

                  <div className="prop-metrica-col">
                    <span>Último movimento</span>
                    <strong>{fichaAtiva.ultimoContato ? fmtDate(fichaAtiva.ultimoContato) : "Sem registro"}</strong>
                    <small>Todos os imóveis</small>
                  </div>

                  <div className="prop-metrica-col">
                    <span>Agenda aberta</span>
                    <strong>{fichaAtiva.compromissosAbertos.length}</strong>
                    <small>
                      {fichaAtiva.compromissosAbertos.some((c) => c.atrasado)
                        ? `${fichaAtiva.compromissosAbertos.filter((c) => c.atrasado).length} em atraso`
                        : "Pendentes"}
                    </small>
                  </div>
                </div>
              </div>

              <div className="prop-ficha-corpo">
                {/* Alertas contextuais */}
                {fichaAtiva.temNomeDivergente && (
                  <div className="prop-banner alerta" role="status">
                    <strong>Nomes diferentes no mesmo telefone</strong>
                    <p>
                      Este número aparece cadastrado como{" "}
                      {fichaAtiva.nomesDistintos.map((nome, idx) => (
                        <span key={nome}>
                          {idx > 0 && (idx === fichaAtiva.nomesDistintos.length - 1 ? " e " : ", ")}
                          <b>{nome}</b>
                        </span>
                      ))}
                      . Os imóveis foram agrupados pelo telefone; abra o cadastro abaixo se quiser padronizar o nome.
                    </p>
                  </div>
                )}

                {!fichaAtiva.temTelefoneValido && (
                  <div className="prop-banner neutro" role="status">
                    <strong>Imóvel sem telefone válido</strong>
                    <p>
                      O sistema nunca agrupa proprietários apenas pelo nome. Preencha o telefone no cadastro para unir automaticamente outros imóveis da mesma pessoa.
                    </p>
                  </div>
                )}

                {/* Carteira de imóveis da pessoa */}
                <div className="prop-secao primeira">
                  <div className="prop-secao-topo">
                    <h3>Imóveis na carteira</h3>
                    <span className="prop-secao-count">{fichaAtiva.totalImoveis}</span>
                  </div>

                  <div className="prop-imoveis">
                    {fichaAtiva.imoveis.map(({ imovel, categoria, temConversa }) => {
                      const local = detalheLocalizacao(imovel);
                      const nomeNoCadastro = (imovel.proprietarioNome || "").trim();
                      const temAluguel = typeof imovel.valorAluguel === "number" && imovel.valorAluguel > 0;
                      const qtdPossiveis = (imovel.telefonesPossiveis || []).filter((t) => t.status !== "errado").length;
                      return (
                        <div key={imovel.id} className={`prop-imovel-card cat-${categoria}`}>
                          <div className="prop-imovel-linha-topo">
                            <div className="prop-imovel-id-wrap">
                              <span className="prop-imovel-codigo">{identificadorImovel(imovel)}</span>
                              {imovel.retirado === true ? (
                                <span className="prop-tag-retirado">Retirado</span>
                              ) : (
                                <span className="badge" data-status={imovel.status}>
                                  {imovel.status || "Sem status"}
                                </span>
                              )}
                              {qtdPossiveis > 0 && (
                                <span className="prop-imovel-possiveis-tag">
                                  +{qtdPossiveis} {qtdPossiveis === 1 ? "possível" : "possíveis"}
                                </span>
                              )}
                            </div>

                            <span className={`prop-imovel-valor${temAluguel ? "" : " ausente"}`}>
                              {temAluguel ? fmtMoney(imovel.valorAluguel) : "Sem valor"}
                            </span>
                          </div>

                          <div className="prop-imovel-endereco">
                            {imovel.endereco || "Endereço não informado"}
                          </div>

                          {local && <div className="prop-imovel-detalhe">{local}</div>}

                          {imovel.retirado === true && (
                            <div className="prop-imovel-retirada">{resumoRetirada(imovel)}</div>
                          )}

                          {fichaAtiva.temNomeDivergente && nomeNoCadastro && (
                            <div className="prop-imovel-nome-divergente">
                              Cadastrado como: <b>{nomeNoCadastro}</b>
                            </div>
                          )}

                          <div className="prop-imovel-acoes">
                            <button
                              type="button"
                              className="prop-link-acao"
                              onClick={() => abrirModal("imovel", imovel.id)}
                            >
                              Abrir cadastro
                            </button>
                            {temConversa && (
                              <Link
                                href={`/respostas?imovel=${imovel.id}`}
                                className="prop-link-acao"
                              >
                                Ver conversa
                              </Link>
                            )}
                            {fichaAtiva.temTelefoneValido && (
                              <button
                                type="button"
                                className="prop-link-acao destaque"
                                onClick={() => abrirModal("whatsapp", imovel.id)}
                              >
                                WhatsApp
                              </button>
                            )}
                          </div>
                        </div>
                      );
                    })}
                  </div>
                </div>

                {/* Possíveis números (compacto quando vazio, expansível em 1 clique) */}
                <div className="prop-secao">
                  <div className="prop-secao-topo">
                    <div className="prop-secao-titulo-grupo">
                      <h3>Possíveis números</h3>
                      <span className="prop-secao-count">{fichaAtiva.telefonesPossiveis.length}</span>
                    </div>
                    <button
                      type="button"
                      className="prop-secao-acao"
                      onClick={() => {
                        setFormPossivelAberto((v) => !v);
                        setErroNovoPossivel(null);
                      }}
                    >
                      {formPossivelAberto ? "Fechar" : "+ Adicionar número"}
                    </button>
                  </div>

                  {formPossivelAberto && (
                    <div className="prop-possiveis-form">
                      <div className="possiveis-add-row prop-possiveis-add">
                        <input
                          type="text"
                          value={novoPossivelTexto}
                          onChange={(e) => {
                            setNovoPossivelTexto(e.target.value);
                            if (erroNovoPossivel) setErroNovoPossivel(null);
                          }}
                          onKeyDown={(e) => {
                            if (e.key === "Enter") {
                              e.preventDefault();
                              void adicionarPossivelNaFicha();
                            }
                          }}
                          placeholder="Cole 1 ou vários números (ex.: 43 99999-0000, 43 98888-1111)"
                          aria-label="Adicionar possível número na ficha"
                          autoFocus
                        />
                        <input
                          type="text"
                          className="possiveis-rotulo-input"
                          value={novoPossivelRotulo}
                          onChange={(e) => setNovoPossivelRotulo(e.target.value)}
                          placeholder="Rótulo (Copel, esposa...)"
                          aria-label="Rótulo opcional"
                        />
                        {fichaAtiva.imoveis.length > 1 && (
                          <select
                            className="filter-select prop-possiveis-imovel-select"
                            value={novoPossivelImovelId || fichaAtiva.imoveis[0]?.imovel.id || ""}
                            onChange={(e) => setNovoPossivelImovelId(e.target.value)}
                            aria-label="Imóvel do possível número"
                          >
                            {fichaAtiva.imoveis.map(({ imovel: im }) => (
                              <option key={im.id} value={im.id}>
                                {identificadorImovel(im)}
                              </option>
                            ))}
                          </select>
                        )}
                        <button
                          type="button"
                          className="btn btn-primary btn-sm"
                          disabled={salvandoPossivel}
                          onClick={() => void adicionarPossivelNaFicha()}
                        >
                          {salvandoPossivel ? "Salvando..." : "Salvar"}
                        </button>
                      </div>
                      {erroNovoPossivel && <p className="possiveis-erro">{erroNovoPossivel}</p>}
                    </div>
                  )}

                  {fichaAtiva.telefonesPossiveis.length === 0 ? (
                    !formPossivelAberto && (
                      <p className="prop-secao-vazio">
                        Nenhum número alternativo salvo. Clique em <b>+ Adicionar número</b> para guardar outros telefones encontrados na prospecção sem sobrescrever o principal.
                      </p>
                    )
                  ) : (
                    <div className="possiveis-lista">
                      {fichaAtiva.telefonesPossiveis.map(({ item, imovel: im }) => {
                        const hrefPossivel = telefoneParaHref(item.telefone);
                        return (
                          <div key={`${im.id}-${item.id}`} className={`possivel-item status-${item.status}`}>
                            <div className="possivel-item-info">
                              <span className="possivel-numero">{item.telefone}</span>
                              {item.rotulo && <span className="possivel-rotulo">{item.rotulo}</span>}
                              {fichaAtiva.totalImoveis > 1 && (
                                <span className="possivel-imovel-tag">{identificadorImovel(im)}</span>
                              )}
                              <span className={`possivel-status-badge status-${item.status}`}>
                                {ROTULO_STATUS_TELEFONE_POSSIVEL[item.status]}
                              </span>
                            </div>
                            <div className="possivel-item-acoes">
                              <button
                                type="button"
                                className="btn btn-sm btn-secondary"
                                onClick={() => void promoverTelefonePossivelImovel(im.id, { id: item.id })}
                              >
                                Tornar principal
                              </button>
                              <select
                                className="possivel-status-select"
                                value={item.status}
                                aria-label={`Status de ${item.telefone}`}
                                onChange={(e) =>
                                  void alterarStatusTelefonePossivelImovel(
                                    im.id,
                                    item.id,
                                    e.target.value as StatusTelefonePossivel,
                                  )
                                }
                              >
                                <option value="a-testar">A testar</option>
                                <option value="confirmado">Confirmado</option>
                                <option value="errado">Errado / sem WhatsApp</option>
                              </select>
                              {hrefPossivel && (
                                <a href={hrefPossivel} className="btn btn-sm btn-secondary">
                                  Ligar
                                </a>
                              )}
                              <button
                                type="button"
                                className="possivel-remover"
                                title="Remover possível número"
                                aria-label={`Remover ${item.telefone}`}
                                onClick={() =>
                                  void salvarTelefonesPossiveisImovel(
                                    im.id,
                                    removerTelefonePossivel(im.telefonesPossiveis, item.id),
                                  )
                                }
                              >
                                ×
                              </button>
                            </div>
                          </div>
                        );
                      })}
                    </div>
                  )}
                </div>

                {/* Compromissos em aberto na agenda */}
                <div className="prop-secao">
                  <div className="prop-secao-topo">
                    <div className="prop-secao-titulo-grupo">
                      <h3>Compromissos na agenda</h3>
                      <span className="prop-secao-count">{fichaAtiva.compromissosAbertos.length}</span>
                    </div>
                    {imovelPrincipalContato && (
                      <button
                        type="button"
                        className="prop-secao-acao"
                        onClick={() => abrirModal("agenda", undefined, undefined, imovelPrincipalContato.id)}
                      >
                        + Agendar
                      </button>
                    )}
                  </div>

                  {fichaAtiva.compromissosAbertos.length === 0 ? (
                    <p className="prop-secao-vazio">
                      Nenhum compromisso pendente vinculado aos imóveis deste proprietário.
                    </p>
                  ) : (
                    <div className="prop-agenda-lista">
                      {fichaAtiva.compromissosAbertos.map(({ item, imovel, atrasado }) => (
                        <button
                          key={item.id}
                          type="button"
                          className={`prop-agenda-item${atrasado ? " atrasado" : ""}`}
                          onClick={() => abrirModal("agenda", item.id)}
                        >
                          <span className="prop-agenda-data">
                            <strong>{fmtDate(item.date)}</strong>
                            {item.hora ? <small>{item.hora}</small> : <small>Dia todo</small>}
                          </span>
                          <span className="prop-agenda-corpo">
                            <strong>{item.title}</strong>
                            <small>
                              {item.type} · {identificadorImovel(imovel)} · {imovel.endereco || "Sem endereço"}
                            </small>
                          </span>
                          {atrasado && <span className="prop-agenda-tag">Atrasado</span>}
                        </button>
                      ))}
                    </div>
                  )}
                </div>
              </div>
            </aside>
          )}
        </div>
      )}
    </section>
  );
}
