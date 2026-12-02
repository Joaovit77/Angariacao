/* ================================================================
   RADAR DE IMÓVEIS ENCALHADOS + ARGUMENTO DE AJUSTE DE PREÇO

   Núcleo puro compartilhado entre o Assistente e a tela de Insights.
   Reutiliza exclusivamente o motor oficial `avaliarImovel` e
   `compararPretensao` — nunca inventa preço quando a amostra é
   insuficiente.
   ================================================================ */
import { daysBetween, todayISO } from "../datas";
import { dataPublicadoEfetiva } from "./motor";
import {
  avaliarImovel,
  compararPretensao,
  entradaDeImovel,
  internalComparablesProvider,
  type ComparavelAvaliacao,
  type EntradaAvaliacao,
  type NivelConfiancaAvaliacao,
  type ResultadoAvaliacao,
} from "./avaliacao";
import { normalizarUf, ufValida } from "./geografia";
import type { Imovel } from "../tipos";

export type SituacaoPrecoEncalhado =
  | "acima_mercado"
  | "alinhado"
  | "abaixo_mercado"
  | "sem_referencia";

export interface ItemImovelEncalhado {
  imovelId: string;
  codigo: string;
  endereco: string;
  bairro: string;
  proprietario: string;
  diasPublicado: number;
  publicadoEm: string;
  valorAtual: number | null;
  valorRecomendado: number | null;
  valorMinimo: number | null;
  valorMaximo: number | null;
  nivelConfianca: NivelConfiancaAvaliacao | null;
  scoreConfianca: number | null;
  comparaveisUsados: number;
  situacaoAvaliacao: ResultadoAvaliacao["situacao"] | "sem_dados_minimos";
  situacaoPreco: SituacaoPrecoEncalhado;
  percentualDesvio: number | null;
  motivoSemReferencia: string | null;
  mensagemAjuste: string | null;
}

export interface ResumoImoveisEncalhados {
  diasMinimos: number;
  totalPublicadosAtivos: number;
  totalEncalhados: number;
  totalAcimaMercado: number;
  totalAlinhados: number;
  totalSemReferencia: number;
  itens: ItemImovelEncalhado[];
}

export interface ParametrosMensagemAjuste {
  nomeProprietario?: string | null;
  codigoImovel?: string | null;
  bairro?: string | null;
  tipo?: string | null;
  diasPublicado?: number | null;
  valorAtual: number | null;
  valorMinimo: number | null;
  valorRecomendado: number | null;
  valorMaximo: number | null;
  comparaveisUsados: number;
  direcao?: "acima" | "abaixo" | "alinhada" | null;
  percentual?: number | null;
}

function fmtReais(valor: number): string {
  return `R$ ${Math.round(valor).toLocaleString("pt-BR")}`;
}

function primeiroNome(nome: string | null | undefined): string {
  const limpo = (nome || "").trim();
  if (!limpo) return "";
  return limpo.split(/\s+/)[0] || "";
}

/**
 * Monta um rascunho determinístico e educado de WhatsApp para apresentar a
 * avaliação de mercado ao proprietário, usando somente números reais do motor.
 * Retorna `null` se não houver valor recomendado calculado.
 */
export function montarMensagemAjustePreco(params: ParametrosMensagemAjuste): string | null {
  if (!(params.valorRecomendado && params.valorRecomendado > 0)) return null;
  const nome = primeiroNome(params.nomeProprietario);
  const saudacao = nome ? `Olá, ${nome}! Tudo bem?` : "Olá! Tudo bem?";
  const refImovel = [
    params.tipo ? params.tipo.toLowerCase() : "imóvel",
    params.bairro ? `no ${params.bairro}` : "",
    params.codigoImovel ? `(${params.codigoImovel})` : "",
  ].filter(Boolean).join(" ");

  const faixa = params.valorMinimo && params.valorMaximo
    ? `${fmtReais(params.valorMinimo)} a ${fmtReais(params.valorMaximo)}`
    : fmtReais(params.valorRecomendado);
  const qtdRef = params.comparaveisUsados > 0
    ? `com base em ${params.comparaveisUsados} ${params.comparaveisUsados === 1 ? "imóvel semelhante" : "imóveis semelhantes"} da região`
    : "com base nas referências da região";

  if (params.direcao === "acima" && params.valorAtual && params.valorAtual > 0) {
    const tempo = params.diasPublicado && params.diasPublicado >= 15
      ? `Como o ${refImovel} já está anunciado há ${params.diasPublicado} dias sem fechar locação, fiz`
      : `Fiz`;
    const desvio = params.percentual && params.percentual > 0
      ? ` (hoje o valor de ${fmtReais(params.valorAtual)} está cerca de ${params.percentual}% acima da referência)`
      : "";
    return [
      saudacao,
      `${tempo} uma atualização de mercado ${qtdRef}.`,
      `A faixa mais competitiva no momento ficou entre ${faixa}, com valor recomendado em torno de ${fmtReais(params.valorRecomendado)}/mês${desvio}.`,
      `Se ajustarmos para próximo de ${fmtReais(params.valorRecomendado)}, a tendência é aumentar bem a procura e acelerar a locação. Podemos alinhar esse ajuste?`,
    ].join(" ");
  }

  if (params.direcao === "abaixo" && params.valorAtual && params.valorAtual > 0) {
    return [
      saudacao,
      `Fiz um levantamento atualizado do seu ${refImovel} ${qtdRef}.`,
      `A faixa de mercado ficou entre ${faixa}, com referência em ${fmtReais(params.valorRecomendado)}/mês — seu valor atual de ${fmtReais(params.valorAtual)} está bastante competitivo para atrair interessados rápido.`,
      `Seguimos divulgando ativamente e qualquer novidade te aviso por aqui.`,
    ].join(" ");
  }

  return [
    saudacao,
    `Fiz uma avaliação atualizada do seu ${refImovel} ${qtdRef}.`,
    `A faixa sugerida de locação ficou entre ${faixa}, com valor de equilíbrio em ${fmtReais(params.valorRecomendado)}/mês.`,
    `Me diga o que acha dessa referência para alinharmos os próximos passos!`,
  ].join(" ");
}

function prioridadeSituacao(s: SituacaoPrecoEncalhado): number {
  if (s === "acima_mercado") return 0;
  if (s === "alinhado") return 1;
  if (s === "abaixo_mercado") return 2;
  return 3;
}

export interface OpcoesAnaliseEncalhados {
  diasMinimos?: number;
  hoje?: string;
  cidadePadrao?: string | null;
  ufPadrao?: string | null;
}

/**
 * Identifica imóveis ativos com status "Publicado" há pelo menos `diasMinimos`
 * dias e cruza o valor anunciado com o motor oficial `avaliarImovel`.
 */
export function analisarImoveisEncalhados(
  imoveis: Imovel[],
  comparaveisExternos: ComparavelAvaliacao[],
  opcoes: OpcoesAnaliseEncalhados = {},
): ResumoImoveisEncalhados {
  const diasMinimos = Math.max(1, Math.round(opcoes.diasMinimos ?? 30));
  const hoje = opcoes.hoje || todayISO();
  const cidadeFallback = (opcoes.cidadePadrao || "").trim() || null;
  const ufFallback = normalizarUf(opcoes.ufPadrao || "");

  const publicadosAtivos = imoveis.filter(
    (item) => item.status === "Publicado" && !item.arquivado && !item.retiradoEm,
  );

  const itens: ItemImovelEncalhado[] = [];

  for (const imovel of publicadosAtivos) {
    const publicadoEm = dataPublicadoEfetiva(imovel);
    if (!publicadoEm) continue;
    const diasPublicado = daysBetween(publicadoEm, hoje);
    if (diasPublicado == null || diasPublicado < diasMinimos) continue;

    const base = entradaDeImovel(imovel, "locacao");
    const cidade = (base.cidade || "").trim() || cidadeFallback;
    const estado = normalizarUf(base.estado || "") || (ufValida(ufFallback) ? ufFallback : "");
    const areaM2 = base.areaM2 && base.areaM2 > 0 ? base.areaM2 : null;
    const valorAtual = imovel.valorAluguel && Number(imovel.valorAluguel) > 0 ? Number(imovel.valorAluguel) : null;

    if (!areaM2 || !cidade || !ufValida(estado)) {
      const faltando = [
        !areaM2 ? "área útil (m²)" : null,
        !cidade ? "cidade" : null,
        !ufValida(estado) ? "UF" : null,
      ].filter(Boolean).join(", ");
      itens.push({
        imovelId: imovel.id,
        codigo: imovel.codigo || "Sem código",
        endereco: imovel.endereco || "",
        bairro: imovel.bairro || "",
        proprietario: imovel.proprietarioNome || "",
        diasPublicado,
        publicadoEm,
        valorAtual,
        valorRecomendado: null,
        valorMinimo: null,
        valorMaximo: null,
        nivelConfianca: null,
        scoreConfianca: null,
        comparaveisUsados: 0,
        situacaoAvaliacao: "sem_dados_minimos",
        situacaoPreco: "sem_referencia",
        percentualDesvio: null,
        motivoSemReferencia: `Falta cadastrar ${faltando} para avaliar.`,
        mensagemAjuste: null,
      });
      continue;
    }

    const entrada: EntradaAvaliacao = {
      imovelId: imovel.id,
      finalidade: "locacao",
      endereco: base.endereco || imovel.bairro || "",
      bairro: base.bairro ?? null,
      cidade,
      estado,
      edificio: base.edificio ?? null,
      tipo: base.tipo || "Apartamento",
      areaM2,
      areaTotalM2: base.areaTotalM2 ?? null,
      quartos: base.quartos ?? 0,
      banheiros: base.banheiros ?? null,
      vagas: base.vagas ?? 0,
      conservacao: "Bom",
      diferenciais: [],
      latitude: base.latitude ?? null,
      longitude: base.longitude ?? null,
    };

    const internos = internalComparablesProvider.buscar(entrada, { imoveis }) as ComparavelAvaliacao[];
    const resultado = avaliarImovel(entrada, [...internos, ...comparaveisExternos], hoje);

    if (resultado.valorRecomendado == null) {
      itens.push({
        imovelId: imovel.id,
        codigo: imovel.codigo || "Sem código",
        endereco: imovel.endereco || "",
        bairro: imovel.bairro || "",
        proprietario: imovel.proprietarioNome || "",
        diasPublicado,
        publicadoEm,
        valorAtual,
        valorRecomendado: null,
        valorMinimo: null,
        valorMaximo: null,
        nivelConfianca: resultado.nivelConfianca,
        scoreConfianca: resultado.scoreConfianca,
        comparaveisUsados: 0,
        situacaoAvaliacao: resultado.situacao,
        situacaoPreco: "sem_referencia",
        percentualDesvio: null,
        motivoSemReferencia: "Sem comparáveis suficientes na base para estimar faixa.",
        mensagemAjuste: null,
      });
      continue;
    }

    const comp = compararPretensao(valorAtual, resultado.valorRecomendado);
    const situacaoPreco: SituacaoPrecoEncalhado = !comp
      ? "sem_referencia"
      : comp.direcao === "acima"
        ? "acima_mercado"
        : comp.direcao === "abaixo"
          ? "abaixo_mercado"
          : "alinhado";

    const mensagemAjuste = montarMensagemAjustePreco({
      nomeProprietario: imovel.proprietarioNome,
      codigoImovel: imovel.codigo,
      bairro: imovel.bairro,
      tipo: imovel.tipo,
      diasPublicado,
      valorAtual,
      valorMinimo: resultado.valorMinimo,
      valorRecomendado: resultado.valorRecomendado,
      valorMaximo: resultado.valorMaximo,
      comparaveisUsados: resultado.comparaveis.length,
      direcao: comp?.direcao ?? null,
      percentual: comp?.percentual ?? null,
    });

    itens.push({
      imovelId: imovel.id,
      codigo: imovel.codigo || "Sem código",
      endereco: imovel.endereco || "",
      bairro: imovel.bairro || "",
      proprietario: imovel.proprietarioNome || "",
      diasPublicado,
      publicadoEm,
      valorAtual,
      valorRecomendado: resultado.valorRecomendado,
      valorMinimo: resultado.valorMinimo,
      valorMaximo: resultado.valorMaximo,
      nivelConfianca: resultado.nivelConfianca,
      scoreConfianca: resultado.scoreConfianca,
      comparaveisUsados: resultado.comparaveis.length,
      situacaoAvaliacao: resultado.situacao,
      situacaoPreco,
      percentualDesvio: comp?.percentual ?? null,
      motivoSemReferencia: valorAtual == null ? "Imóvel publicado sem valor de aluguel informado." : null,
      mensagemAjuste,
    });
  }

  itens.sort((a, b) => {
    const prio = prioridadeSituacao(a.situacaoPreco) - prioridadeSituacao(b.situacaoPreco);
    if (prio !== 0) return prio;
    const desvio = (b.percentualDesvio ?? -1) - (a.percentualDesvio ?? -1);
    if (desvio !== 0) return desvio;
    return b.diasPublicado - a.diasPublicado;
  });

  return {
    diasMinimos,
    totalPublicadosAtivos: publicadosAtivos.length,
    totalEncalhados: itens.length,
    totalAcimaMercado: itens.filter((i) => i.situacaoPreco === "acima_mercado").length,
    totalAlinhados: itens.filter((i) => i.situacaoPreco === "alinhado").length,
    totalSemReferencia: itens.filter((i) => i.situacaoPreco === "sem_referencia").length,
    itens,
  };
}
