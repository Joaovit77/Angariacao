/* ================================================================
   POSSÍVEIS NÚMEROS NA PROSPECÇÃO (imoveis.telefones_possiveis)

   Durante a prospecção, é comum levantar 2 a 4 telefones possíveis
   para um mesmo imóvel antes de confirmar qual pertence de fato ao
   proprietário. Este módulo gerencia a lista de forma pura e
   determinística:

   - aceita colar vários números de uma vez (vírgula, ponto e vírgula
     ou quebra de linha);
   - evita duplicatas pelo telefone canônico (inclusive contra o
     telefone principal atual);
   - ao promover um possível número para Principal, preserva o número
     anterior na lista (como "a-testar" ou "errado"), nunca apagando
     o histórico do que já foi tentado;
   - distingue claramente números ativos ("a-testar" / "confirmado")
     de descartados ("errado"): números marcados como "errado" ficam
     registrados para o corretor não tentar de novo e NUNCA casam
     no webhook.
   ================================================================ */
import type { Imovel, StatusTelefonePossivel, TelefonePossivelImovel } from "../tipos";
import { telefoneCanonico } from "./webhookWhatsapp";

export const STATUS_TELEFONE_POSSIVEL: readonly StatusTelefonePossivel[] = [
  "a-testar",
  "confirmado",
  "errado",
] as const;

export const ROTULO_STATUS_TELEFONE_POSSIVEL: Record<StatusTelefonePossivel, string> = {
  "a-testar": "A testar",
  confirmado: "Confirmado",
  errado: "Errado / sem WhatsApp",
};

export function ehStatusTelefonePossivel(valor: unknown): valor is StatusTelefonePossivel {
  return valor === "a-testar" || valor === "confirmado" || valor === "errado";
}

function chaveComparacaoTelefone(telefone: string): string {
  const canonico = telefoneCanonico(telefone);
  if (canonico) return `c:${canonico}`;
  const digitos = telefone.replace(/\D/g, "");
  if (digitos) return `d:${digitos}`;
  return `t:${telefone.trim().toLowerCase()}`;
}

/** Limpa e normaliza um item vindo do banco ou do formulário; devolve null se inválido. */
export function normalizarItemTelefonePossivel(
  bruto: unknown,
  fallbackId?: string,
  fallbackData?: string,
): TelefonePossivelImovel | null {
  if (!bruto || typeof bruto !== "object") return null;
  const reg = bruto as Record<string, unknown>;
  const telefone = typeof reg.telefone === "string" ? reg.telefone.trim().slice(0, 40) : "";
  if (!telefone) return null;
  const id = typeof reg.id === "string" && reg.id.trim() ? reg.id.trim() : (fallbackId || "");
  if (!id) return null;
  const status: StatusTelefonePossivel = ehStatusTelefonePossivel(reg.status) ? reg.status : "a-testar";
  const rotulo = typeof reg.rotulo === "string" && reg.rotulo.trim() ? reg.rotulo.trim().slice(0, 40) : null;
  const observacao =
    typeof reg.observacao === "string" && reg.observacao.trim() ? reg.observacao.trim().slice(0, 200) : null;
  const criadoEm =
    typeof reg.criadoEm === "string" && reg.criadoEm.trim()
      ? reg.criadoEm.trim()
      : (fallbackData || "");
  const atualizadoEm =
    typeof reg.atualizadoEm === "string" && reg.atualizadoEm.trim() ? reg.atualizadoEm.trim() : null;

  return {
    id,
    telefone,
    telefoneCanonico: telefoneCanonico(telefone),
    status,
    rotulo,
    observacao,
    criadoEm,
    ...(atualizadoEm ? { atualizadoEm } : {}),
  };
}

/**
 * Deduplica e higieniza uma lista de possíveis números. Quando `principalAtual`
 * é informado, remove da lista qualquer entrada que já seja o próprio número
 * principal (evitando duplicação visual e ambiguidade).
 */
export function normalizarTelefonesPossiveis(
  lista: readonly unknown[] | null | undefined,
  principalAtual?: string | null,
): TelefonePossivelImovel[] {
  if (!Array.isArray(lista) || lista.length === 0) return [];
  const chavePrincipal = principalAtual?.trim() ? chaveComparacaoTelefone(principalAtual) : null;
  const vistos = new Set<string>();
  const saida: TelefonePossivelImovel[] = [];

  for (let i = 0; i < lista.length; i += 1) {
    const item = normalizarItemTelefonePossivel(lista[i], `tel-${i + 1}`);
    if (!item) continue;
    const chave = chaveComparacaoTelefone(item.telefone);
    if (chavePrincipal && chave === chavePrincipal) continue;
    if (vistos.has(chave)) continue;
    vistos.add(chave);
    saida.push(item);
  }

  return saida;
}

/**
 * Extrai um ou vários números de um texto colado pelo corretor (ex.:
 * "43 99999-1111, 43 98888-2222" ou um por linha ou separados por "/" / ";").
 */
export function extrairTelefonesDeTexto(texto: string): string[] {
  const bruto = (texto || "").trim();
  if (!bruto) return [];
  const partes = bruto
    .split(/[\n,;/|]+/)
    .map((p) => p.trim())
    .filter((p) => p.replace(/\D/g, "").length >= 8);
  const vistos = new Set<string>();
  const resultado: string[] = [];
  for (const parte of partes) {
    const limpo = parte.slice(0, 40);
    const chave = chaveComparacaoTelefone(limpo);
    if (vistos.has(chave)) continue;
    vistos.add(chave);
    resultado.push(limpo);
  }
  return resultado;
}

export interface ResultadoAdicaoTelefones {
  lista: TelefonePossivelImovel[];
  adicionados: TelefonePossivelImovel[];
  ignoradosDuplicados: number;
  erro: string | null;
}

/**
 * Adiciona 1 ou vários telefones possíveis (suporta colar lista) sem duplicar
 * nem repetir o telefone principal atual.
 */
export function adicionarTelefonesPossiveis(
  listaAtual: readonly TelefonePossivelImovel[] | null | undefined,
  principalAtual: string | null | undefined,
  textoEntrada: string,
  opcoes: {
    rotulo?: string | null;
    status?: StatusTelefonePossivel;
    data: string;
    gerarId: () => string;
  },
): ResultadoAdicaoTelefones {
  const base = normalizarTelefonesPossiveis(listaAtual, principalAtual);
  const candidatos = extrairTelefonesDeTexto(textoEntrada);
  if (candidatos.length === 0) {
    return {
      lista: base,
      adicionados: [],
      ignoradosDuplicados: 0,
      erro: "Informe um número de telefone válido (mínimo 8 dígitos).",
    };
  }

  const chavePrincipal = principalAtual?.trim() ? chaveComparacaoTelefone(principalAtual) : null;
  const existentes = new Set(base.map((item) => chaveComparacaoTelefone(item.telefone)));
  const status: StatusTelefonePossivel = opcoes.status ?? "a-testar";
  const rotulo = opcoes.rotulo?.trim() ? opcoes.rotulo.trim().slice(0, 40) : null;

  const adicionados: TelefonePossivelImovel[] = [];
  let ignoradosDuplicados = 0;

  for (const tel of candidatos) {
    const chave = chaveComparacaoTelefone(tel);
    if ((chavePrincipal && chave === chavePrincipal) || existentes.has(chave)) {
      ignoradosDuplicados += 1;
      continue;
    }
    existentes.add(chave);
    adicionados.push({
      id: opcoes.gerarId(),
      telefone: tel,
      telefoneCanonico: telefoneCanonico(tel),
      status,
      rotulo,
      observacao: null,
      criadoEm: opcoes.data,
      atualizadoEm: opcoes.data,
    });
  }

  if (adicionados.length === 0) {
    return {
      lista: base,
      adicionados: [],
      ignoradosDuplicados,
      erro: "Este número já está cadastrado neste imóvel (como principal ou possível).",
    };
  }

  return {
    lista: [...base, ...adicionados],
    adicionados,
    ignoradosDuplicados,
    erro: null,
  };
}

/**
 * Promove um telefone da lista (ou um telefone recebido pelo webhook) para
 * `proprietarioTelefone`, preservando o telefone principal anterior na lista de
 * possíveis números com o status informado ("a-testar" ou "errado").
 */
export function promoverTelefoneParaPrincipal(
  principalAtual: string | null | undefined,
  listaAtual: readonly TelefonePossivelImovel[] | null | undefined,
  alvo: { id?: string; telefone?: string },
  opcoes: {
    statusAnterior?: StatusTelefonePossivel;
    rotuloAnterior?: string;
    data: string;
    gerarId: () => string;
  },
): {
  novoPrincipal: string;
  novaLista: TelefonePossivelImovel[];
  anteriorPreservado: TelefonePossivelImovel | null;
} | null {
  const base = normalizarTelefonesPossiveis(listaAtual, principalAtual);
  let escolhido: TelefonePossivelImovel | undefined;

  if (alvo.id) {
    escolhido = base.find((item) => item.id === alvo.id);
  }
  if (!escolhido && alvo.telefone) {
    const chaveAlvo = chaveComparacaoTelefone(alvo.telefone);
    escolhido = base.find((item) => chaveComparacaoTelefone(item.telefone) === chaveAlvo);
  }

  const novoPrincipal = (escolhido?.telefone || alvo.telefone || "").trim();
  if (!novoPrincipal) return null;

  const chaveNovo = chaveComparacaoTelefone(novoPrincipal);
  const restante = base.filter(
    (item) => item.id !== escolhido?.id && chaveComparacaoTelefone(item.telefone) !== chaveNovo,
  );

  let anteriorPreservado: TelefonePossivelImovel | null = null;
  const anteriorLimpo = (principalAtual || "").trim();
  if (anteriorLimpo && chaveComparacaoTelefone(anteriorLimpo) !== chaveNovo) {
    anteriorPreservado = {
      id: opcoes.gerarId(),
      telefone: anteriorLimpo,
      telefoneCanonico: telefoneCanonico(anteriorLimpo),
      status: opcoes.statusAnterior ?? "a-testar",
      rotulo: opcoes.rotuloAnterior ?? "Anterior",
      observacao: null,
      criadoEm: opcoes.data,
      atualizadoEm: opcoes.data,
    };
  }

  const novaLista = normalizarTelefonesPossiveis(
    anteriorPreservado ? [anteriorPreservado, ...restante] : restante,
    novoPrincipal,
  );

  return {
    novoPrincipal,
    novaLista,
    anteriorPreservado,
  };
}

export function alterarStatusTelefonePossivel(
  listaAtual: readonly TelefonePossivelImovel[] | null | undefined,
  telefoneId: string,
  novoStatus: StatusTelefonePossivel,
  data: string,
): TelefonePossivelImovel[] {
  return (listaAtual || []).map((item) =>
    item.id === telefoneId
      ? { ...item, status: novoStatus, atualizadoEm: data }
      : item,
  );
}

export function removerTelefonePossivel(
  listaAtual: readonly TelefonePossivelImovel[] | null | undefined,
  telefoneId: string,
): TelefonePossivelImovel[] {
  return (listaAtual || []).filter((item) => item.id !== telefoneId);
}

/** Telefones possíveis ainda válidos para contato/casamento (exclui "errado"). */
export function telefonesPossiveisAtivos(
  imovel: Pick<Imovel, "telefonesPossiveis">,
): TelefonePossivelImovel[] {
  return (imovel.telefonesPossiveis || []).filter((item) => item.status !== "errado");
}

/** Devolve o item correspondente se `canonico` estiver nos possíveis números ativos do imóvel. */
export function encontrarPossivelNumeroAtivo(
  imovel: Pick<Imovel, "telefonesPossiveis">,
  canonico: string | null | undefined,
): TelefonePossivelImovel | null {
  if (!canonico) return null;
  for (const item of imovel.telefonesPossiveis || []) {
    if (item.status === "errado") continue;
    const itemCanonico = item.telefoneCanonico || telefoneCanonico(item.telefone);
    if (itemCanonico === canonico) return item;
  }
  return null;
}

/** Ordena possíveis números para exibição: confirmados -> a-testar -> errados. */
export function ordenarTelefonesPossiveis(
  lista: readonly TelefonePossivelImovel[] | null | undefined,
): TelefonePossivelImovel[] {
  const peso = (status: StatusTelefonePossivel): number => {
    if (status === "confirmado") return 0;
    if (status === "a-testar") return 1;
    return 2;
  };
  return [...(lista || [])].sort((a, b) => peso(a.status) - peso(b.status));
}
