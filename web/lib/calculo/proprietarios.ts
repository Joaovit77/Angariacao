/* ================================================================
   FICHA DE PROPRIETÁRIOS (visão derivada em memória, sem migração)

   Agrupa os imóveis da carteira por pessoa usando ESTRITAMENTE o
   telefone canônico (`telefoneCanonico`), nunca por nome — preservando
   o invariante de identidade de `PROJECT.md` ("pessoa ≠ telefone ≠ imóvel").

   Imóveis sem telefone plausível permanecem isolados (1 registro por
   imóvel) e nunca são mesclados entre si. Nenhum dado ausente (data ou
   aluguel) é inventado.
   ================================================================ */
import { STATUS_TERMINAL_NEGATIVE } from "../constantes";
import type { AgendaItem, Imovel, TelefonePossivelImovel } from "../tipos";
import { mensagensDaConversa } from "./conversas";
import { semAcento } from "./filtros";
import { ultimoMovimentoISO } from "./motor";
import { ordenarTelefonesPossiveis } from "./telefonesPossiveis";
import { telefoneCanonico } from "./webhookWhatsapp";

const TERMINAIS_NEGATIVOS: readonly string[] = STATUS_TERMINAL_NEGATIVE;
const comparadorNatural = new Intl.Collator("pt-BR", { numeric: true, sensitivity: "base" });

export type FiltroProprietarios =
  | "todos"
  | "multiproprietarios"
  | "com-ativos"
  | "locados"
  | "com-retirados"
  | "nomes-divergentes"
  | "sem-telefone";

export type OrdenacaoProprietarios = "mais-imoveis" | "ativos" | "recente" | "nome";

export interface CompromissoProprietario {
  item: AgendaItem;
  imovel: Imovel;
  atrasado: boolean;
}

export interface TelefonePossivelProprietario {
  item: TelefonePossivelImovel;
  imovel: Imovel;
}

export interface ImovelDoProprietario {
  imovel: Imovel;
  categoria: "ativo" | "locado" | "retirado" | "encerrado";
  temConversa: boolean;
  ultimaMensagemEm: string | null;
}

export interface FichaProprietario {
  /** `tel:<canonico>` ou `imovel:<id>` quando não há telefone plausível. */
  chave: string;
  temTelefoneValido: boolean;
  telefoneCanonico: string | null;
  telefoneExibicao: string | null;
  /** Nome principal para exibição (ou rótulo neutro quando ausente). */
  nomePrincipal: string;
  semNome: boolean;
  /** Nomes distintos gravados nos imóveis do mesmo telefone canônico. */
  nomesDistintos: string[];
  /** Verdadeiro quando o mesmo telefone aparece com 2+ nomes distintos. */
  temNomeDivergente: boolean;
  imoveis: ImovelDoProprietario[];
  totalImoveis: number;
  ativos: number;
  locados: number;
  retirados: number;
  encerrados: number;
  multiproprietario: boolean;
  /** Soma de aluguel dos imóveis com valor informado (> 0); null quando nenhum tem valor. */
  valorAluguelTotal: number | null;
  /** Soma de aluguel apenas dos imóveis ativos com valor informado (> 0); null quando nenhum tem valor. */
  valorAluguelAtivos: number | null;
  /** Data ISO YYYY-MM-DD do movimento mais recente entre todos os imóveis do proprietário. */
  ultimoContato: string | null;
  /** Imóvel com conversa WhatsApp mais recente (para atalho direto para /respostas?imovel=...). */
  imovelConversaId: string | null;
  ultimaMensagemEm: string | null;
  /** Compromissos abertos (`!done`) ligados a qualquer imóvel deste proprietário. */
  compromissosAbertos: CompromissoProprietario[];
  /** Possíveis números cadastrados nos imóveis deste proprietário. */
  telefonesPossiveis: TelefonePossivelProprietario[];
}

export interface ResumoProprietarios {
  totalProprietarios: number;
  multiproprietarios: number;
  imoveisDeMultiproprietarios: number;
  comAtivos: number;
  nomesDivergentes: number;
  semTelefone: number;
}

export interface ContagensFiltroProprietarios {
  todos: number;
  multiproprietarios: number;
  comAtivos: number;
  locados: number;
  comRetirados: number;
  nomesDivergentes: number;
  semTelefone: number;
}

function categoriaDoImovel(imovel: Imovel): ImovelDoProprietario["categoria"] {
  if (imovel.retirado === true) return "retirado";
  if (imovel.status === "Locado") return "locado";
  if (TERMINAIS_NEGATIVOS.includes(imovel.status)) return "encerrado";
  return "ativo";
}

function prioridadeCategoria(categoria: ImovelDoProprietario["categoria"]): number {
  switch (categoria) {
    case "ativo": return 0;
    case "locado": return 1;
    case "retirado": return 2;
    case "encerrado": return 3;
  }
}

function chaveNormalizadaNome(nome: string): string {
  return semAcento(nome).replace(/\s+/g, " ").trim();
}

function escolherNomePrincipal(imoveis: readonly Imovel[]): {
  nomePrincipal: string;
  semNome: boolean;
  nomesDistintos: string[];
  temNomeDivergente: boolean;
} {
  const porChave = new Map<string, { exemplo: string; contagem: number }>();

  for (const imovel of imoveis) {
    const bruto = (imovel.proprietarioNome || "").trim().replace(/\s+/g, " ");
    if (!bruto) continue;
    const chave = chaveNormalizadaNome(bruto);
    if (!chave) continue;
    const atual = porChave.get(chave);
    if (atual) {
      atual.contagem += 1;
      // Prefere a grafia mais rica (ex.: com acentuação ou maiúsculas corretas)
      if (bruto.length > atual.exemplo.length) atual.exemplo = bruto;
    } else {
      porChave.set(chave, { exemplo: bruto, contagem: 1 });
    }
  }

  if (porChave.size === 0) {
    return {
      nomePrincipal: "Sem nome cadastrado",
      semNome: true,
      nomesDistintos: [],
      temNomeDivergente: false,
    };
  }

  const ordenados = [...porChave.values()].sort((a, b) => {
    if (b.contagem !== a.contagem) return b.contagem - a.contagem;
    if (b.exemplo.length !== a.exemplo.length) return b.exemplo.length - a.exemplo.length;
    return comparadorNatural.compare(a.exemplo, b.exemplo);
  });

  return {
    nomePrincipal: ordenados[0].exemplo,
    semNome: false,
    nomesDistintos: ordenados.map((item) => item.exemplo),
    temNomeDivergente: ordenados.length > 1,
  };
}

function escolherTelefoneExibicao(imoveis: readonly Imovel[]): string | null {
  let candidato: string | null = null;
  for (const imovel of imoveis) {
    const tel = (imovel.proprietarioTelefone || "").trim();
    if (!tel) continue;
    // Prefere telefone já formatado com máscara quando existir
    if (!candidato || (/[()\-\s]/.test(tel) && !/[()\-\s]/.test(candidato))) {
      candidato = tel;
    }
  }
  return candidato;
}

function soDigitos(texto: string | null | undefined): string {
  return (texto || "").replace(/\D/g, "");
}

function textoBuscaDaFicha(ficha: FichaProprietario): { texto: string; digitos: string } {
  const partes: string[] = [
    ficha.nomePrincipal,
    ...ficha.nomesDistintos,
    ficha.telefoneExibicao || "",
    ficha.telefoneCanonico || "",
  ];
  const digitosPartes: string[] = [
    ficha.telefoneExibicao || "",
    ficha.telefoneCanonico || "",
  ];
  for (const { imovel } of ficha.imoveis) {
    if (imovel.codigo) partes.push(imovel.codigo);
    if (imovel.referenciaCrm) partes.push(imovel.referenciaCrm);
    if (imovel.endereco) partes.push(imovel.endereco);
    if (imovel.bairro) partes.push(imovel.bairro);
    if (imovel.edificio) partes.push(imovel.edificio);
    if (imovel.unidade) partes.push(imovel.unidade);
    if (imovel.cidade) partes.push(imovel.cidade);
    if (imovel.proprietarioTelefone) partes.push(imovel.proprietarioTelefone);
    for (const possivel of imovel.telefonesPossiveis || []) {
      partes.push(possivel.telefone);
      if (possivel.rotulo) partes.push(possivel.rotulo);
      digitosPartes.push(possivel.telefone, possivel.telefoneCanonico || "");
    }
  }
  return {
    texto: semAcento(partes.join(" ")),
    digitos: soDigitos(digitosPartes.join(" ")),
  };
}

export function ordenarProprietarios(
  lista: readonly FichaProprietario[],
  ordenacao: OrdenacaoProprietarios = "mais-imoveis",
): FichaProprietario[] {
  return [...lista].sort((a, b) => {
    if (ordenacao === "nome") {
      if (a.semNome !== b.semNome) return a.semNome ? 1 : -1;
      const nome = comparadorNatural.compare(a.nomePrincipal, b.nomePrincipal);
      if (nome !== 0) return nome;
      return b.totalImoveis - a.totalImoveis;
    }
    if (ordenacao === "recente") {
      const data = (b.ultimoContato || "").localeCompare(a.ultimoContato || "");
      if (data !== 0) return data;
      if (b.ativos !== a.ativos) return b.ativos - a.ativos;
      return b.totalImoveis - a.totalImoveis;
    }
    if (ordenacao === "ativos") {
      if (b.ativos !== a.ativos) return b.ativos - a.ativos;
      if (b.totalImoveis !== a.totalImoveis) return b.totalImoveis - a.totalImoveis;
      const data = (b.ultimoContato || "").localeCompare(a.ultimoContato || "");
      if (data !== 0) return data;
      return comparadorNatural.compare(a.nomePrincipal, b.nomePrincipal);
    }
    // Padrão ("mais-imoveis"): destaca multiproprietários, depois ativos e atividade recente
    if (b.totalImoveis !== a.totalImoveis) return b.totalImoveis - a.totalImoveis;
    if (b.ativos !== a.ativos) return b.ativos - a.ativos;
    if (a.temTelefoneValido !== b.temTelefoneValido) return a.temTelefoneValido ? -1 : 1;
    const data = (b.ultimoContato || "").localeCompare(a.ultimoContato || "");
    if (data !== 0) return data;
    if (a.semNome !== b.semNome) return a.semNome ? 1 : -1;
    return comparadorNatural.compare(a.nomePrincipal, b.nomePrincipal);
  });
}

/**
 * Monta a lista de fichas de proprietários a partir da carteira e da agenda.
 * Agrupa exclusivamente por telefone canônico; imóveis sem telefone válido
 * nunca são agrupados entre si.
 */
export function listarProprietarios(
  imoveis: readonly Imovel[],
  agenda: readonly AgendaItem[] = [],
  hoje = "",
): FichaProprietario[] {
  const grupos = new Map<string, { canonico: string | null; lista: Imovel[] }>();

  for (const imovel of imoveis) {
    const canonico = telefoneCanonico(imovel.proprietarioTelefone);
    const chave = canonico ? `tel:${canonico}` : `imovel:${imovel.id}`;
    const existente = grupos.get(chave);
    if (existente) {
      existente.lista.push(imovel);
    } else {
      grupos.set(chave, { canonico, lista: [imovel] });
    }
  }

  const agendaAbertaPorImovel = new Map<string, AgendaItem[]>();
  for (const item of agenda) {
    if (item.done || !item.imovelId) continue;
    const arr = agendaAbertaPorImovel.get(item.imovelId);
    if (arr) arr.push(item);
    else agendaAbertaPorImovel.set(item.imovelId, [item]);
  }

  const fichas: FichaProprietario[] = [];

  for (const [chave, { canonico, lista }] of grupos.entries()) {
    const { nomePrincipal, semNome, nomesDistintos, temNomeDivergente } = escolherNomePrincipal(lista);
    const telefoneExibicao = escolherTelefoneExibicao(lista);

    let ativos = 0;
    let locados = 0;
    let retirados = 0;
    let encerrados = 0;
    let somaTotal = 0;
    let temValorTotal = false;
    let somaAtivos = 0;
    let temValorAtivos = false;
    let ultimoContato: string | null = null;
    let imovelConversaId: string | null = null;
    let ultimaMensagemEm: string | null = null;

    const compromissosAbertos: CompromissoProprietario[] = [];
    const telefonesPossiveis: TelefonePossivelProprietario[] = [];

    const itensImoveis: ImovelDoProprietario[] = lista.map((imovel) => {
      const categoria = categoriaDoImovel(imovel);
      if (categoria === "ativo") ativos += 1;
      else if (categoria === "locado") locados += 1;
      else if (categoria === "retirado") retirados += 1;
      else encerrados += 1;

      if (typeof imovel.valorAluguel === "number" && Number.isFinite(imovel.valorAluguel) && imovel.valorAluguel > 0) {
        somaTotal += imovel.valorAluguel;
        temValorTotal = true;
        if (categoria === "ativo") {
          somaAtivos += imovel.valorAluguel;
          temValorAtivos = true;
        }
      }

      const mov = ultimoMovimentoISO(imovel);
      if (mov && (!ultimoContato || mov > ultimoContato)) {
        ultimoContato = mov;
      }

      const mensagens = mensagensDaConversa(imovel);
      const ultimaMsg = mensagens.length > 0 ? mensagens[mensagens.length - 1].data : null;
      if (ultimaMsg && (!ultimaMensagemEm || ultimaMsg > ultimaMensagemEm)) {
        ultimaMensagemEm = ultimaMsg;
        imovelConversaId = imovel.id;
      }

      const daAgenda = agendaAbertaPorImovel.get(imovel.id) || [];
      for (const item of daAgenda) {
        compromissosAbertos.push({
          item,
          imovel,
          atrasado: Boolean(hoje && item.date && item.date < hoje),
        });
      }

      for (const possivel of ordenarTelefonesPossiveis(imovel.telefonesPossiveis)) {
        telefonesPossiveis.push({ item: possivel, imovel });
      }

      return {
        imovel,
        categoria,
        temConversa: mensagens.length > 0,
        ultimaMensagemEm: ultimaMsg,
      };
    });

    itensImoveis.sort((a, b) => {
      const prio = prioridadeCategoria(a.categoria) - prioridadeCategoria(b.categoria);
      if (prio !== 0) return prio;
      const data = (b.imovel.dataAngariacao || "").localeCompare(a.imovel.dataAngariacao || "");
      if (data !== 0) return data;
      const cod = comparadorNatural.compare(
        a.imovel.codigo || a.imovel.referenciaCrm || "",
        b.imovel.codigo || b.imovel.referenciaCrm || "",
      );
      if (cod !== 0) return cod;
      return a.imovel.id.localeCompare(b.imovel.id);
    });

    compromissosAbertos.sort((a, b) => {
      const d = (a.item.date || "").localeCompare(b.item.date || "");
      if (d !== 0) return d;
      const h = (a.item.hora || "99:99").localeCompare(b.item.hora || "99:99");
      if (h !== 0) return h;
      return comparadorNatural.compare(a.item.title || "", b.item.title || "");
    });

    fichas.push({
      chave,
      temTelefoneValido: canonico !== null,
      telefoneCanonico: canonico,
      telefoneExibicao,
      nomePrincipal,
      semNome,
      nomesDistintos,
      temNomeDivergente: canonico !== null && temNomeDivergente,
      imoveis: itensImoveis,
      totalImoveis: itensImoveis.length,
      ativos,
      locados,
      retirados,
      encerrados,
      multiproprietario: canonico !== null && itensImoveis.length >= 2,
      valorAluguelTotal: temValorTotal ? somaTotal : null,
      valorAluguelAtivos: temValorAtivos ? somaAtivos : null,
      ultimoContato,
      imovelConversaId,
      ultimaMensagemEm,
      compromissosAbertos,
      telefonesPossiveis,
    });
  }

  return ordenarProprietarios(fichas, "mais-imoveis");
}

export function resumoProprietarios(fichas: readonly FichaProprietario[]): ResumoProprietarios {
  let multiproprietarios = 0;
  let imoveisDeMultiproprietarios = 0;
  let comAtivos = 0;
  let nomesDivergentes = 0;
  let semTelefone = 0;

  for (const ficha of fichas) {
    if (ficha.multiproprietario) {
      multiproprietarios += 1;
      imoveisDeMultiproprietarios += ficha.totalImoveis;
    }
    if (ficha.ativos > 0) comAtivos += 1;
    if (ficha.temNomeDivergente) nomesDivergentes += 1;
    if (!ficha.temTelefoneValido) semTelefone += 1;
  }

  return {
    totalProprietarios: fichas.length,
    multiproprietarios,
    imoveisDeMultiproprietarios,
    comAtivos,
    nomesDivergentes,
    semTelefone,
  };
}

function digitosDeBuscaTelefonica(busca: string): string {
  const limpa = (busca || "").trim();
  if (!limpa || !/^[\d\s()+-]+$/.test(limpa)) return "";
  return soDigitos(limpa);
}

function correspondeBusca(ficha: FichaProprietario, termoTexto: string, termoDigitos: string): boolean {
  if (!termoTexto && !termoDigitos) return true;
  const indice = textoBuscaDaFicha(ficha);
  if (termoTexto && indice.texto.includes(termoTexto)) return true;
  if (termoDigitos.length >= 3 && indice.digitos.includes(termoDigitos)) return true;
  return false;
}

function correspondeFiltro(ficha: FichaProprietario, filtro: FiltroProprietarios): boolean {
  switch (filtro) {
    case "todos": return true;
    case "multiproprietarios": return ficha.multiproprietario;
    case "com-ativos": return ficha.ativos > 0;
    case "locados": return ficha.locados > 0;
    case "com-retirados": return ficha.retirados > 0;
    case "nomes-divergentes": return ficha.temNomeDivergente;
    case "sem-telefone": return !ficha.temTelefoneValido;
  }
}

export function filtrarProprietarios(
  fichas: readonly FichaProprietario[],
  busca: string,
  filtro: FiltroProprietarios,
  ordenacao: OrdenacaoProprietarios = "mais-imoveis",
): FichaProprietario[] {
  const termoTexto = semAcento(busca || "").trim();
  const termoDigitos = digitosDeBuscaTelefonica(busca);
  const filtradas = fichas.filter(
    (ficha) => correspondeBusca(ficha, termoTexto, termoDigitos) && correspondeFiltro(ficha, filtro),
  );
  return ordenarProprietarios(filtradas, ordenacao);
}

export function contagensFiltroProprietarios(
  fichas: readonly FichaProprietario[],
  busca: string,
): ContagensFiltroProprietarios {
  const termoTexto = semAcento(busca || "").trim();
  const termoDigitos = digitosDeBuscaTelefonica(busca);
  const base = fichas.filter((ficha) => correspondeBusca(ficha, termoTexto, termoDigitos));

  const contagens: ContagensFiltroProprietarios = {
    todos: base.length,
    multiproprietarios: 0,
    comAtivos: 0,
    locados: 0,
    comRetirados: 0,
    nomesDivergentes: 0,
    semTelefone: 0,
  };

  for (const ficha of base) {
    if (ficha.multiproprietario) contagens.multiproprietarios += 1;
    if (ficha.ativos > 0) contagens.comAtivos += 1;
    if (ficha.locados > 0) contagens.locados += 1;
    if (ficha.retirados > 0) contagens.comRetirados += 1;
    if (ficha.temNomeDivergente) contagens.nomesDivergentes += 1;
    if (!ficha.temTelefoneValido) contagens.semTelefone += 1;
  }

  return contagens;
}

/** Iniciais curtas (1-2 letras) para o avatar da ficha. */
export function iniciaisProprietario(nome: string, semNome: boolean): string {
  if (semNome) return "?";
  const partes = nome.trim().split(/\s+/).filter(Boolean);
  if (partes.length === 0) return "?";
  if (partes.length === 1) return partes[0].slice(0, 2).toUpperCase();
  return `${partes[0][0]}${partes[partes.length - 1][0]}`.toUpperCase();
}
