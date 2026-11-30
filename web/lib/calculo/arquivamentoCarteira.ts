/* ================================================================
   ARQUIVAMENTO DE LEADS NÃO ANGARIADOS (`Imovel.arquivado`)

   `arquivado` não é status: é a marca de um lead que nunca chegou à
   captação ganha (ex.: pausa na prospecção) e foi tirado da fila ativa
   sem excluir o registro do banco e sem contaminar "Perdido" ou
   "Retirados". Status e statusHistory permanecem intactos.

   A régua aqui espelha `private.imovel_elegivel_arquivamento` no banco:
   - não pode já estar arquivado nem retirado;
   - nunca pode ter chegado a Angariado, Autorização assinada,
     Publicado ou Locado (nem no status atual nem no statusHistory).
   ================================================================ */
import { STATUS_AUTORIZACAO_ASSINADA } from "../constantes";
import { fmtDate } from "../formatadores";
import type { Imovel } from "../tipos";

export const STATUS_PROTEGIDOS_ARQUIVAMENTO: readonly string[] = [
  "Angariado",
  STATUS_AUTORIZACAO_ASSINADA,
  "Publicado",
  "Locado",
];

/** O imóvel já atingiu alguma etapa de captação ganha / carteira? */
export function ehImovelAngariadoOuCarteira(
  imovel: Pick<Imovel, "status" | "statusHistory">,
): boolean {
  if (STATUS_PROTEGIDOS_ARQUIVAMENTO.includes(imovel.status)) return true;
  return (imovel.statusHistory || []).some((h) => STATUS_PROTEGIDOS_ARQUIVAMENTO.includes(h.status));
}

/** O lead pode ser arquivado? Nunca inclui angariados, publicados, locados nem retirados. */
export function podeArquivarLead(
  imovel: Pick<Imovel, "status" | "statusHistory" | "retirado" | "arquivado">,
): boolean {
  if (imovel.arquivado === true) return false;
  if (imovel.retirado === true) return false;
  return !ehImovelAngariadoOuCarteira(imovel);
}

/** O lead pode ser reativado a partir de Arquivados? */
export function podeReativarLeadArquivado(imovel: Pick<Imovel, "arquivado">): boolean {
  return imovel.arquivado === true;
}

/** Todos os leads elegíveis para arquivamento em uma lista de imóveis. */
export function leadsElegiveisParaArquivamento(imoveis: readonly Imovel[]): Imovel[] {
  return imoveis.filter(podeArquivarLead);
}

/** Resumo curto para Drawer / Modal / Central de Mensagens. */
export function resumoArquivamento(imovel: Pick<Imovel, "arquivadoEm">): string {
  const data = imovel.arquivadoEm ? fmtDate(imovel.arquivadoEm) : "";
  return data && data !== "-" ? `Arquivado em ${data}` : "Lead arquivado";
}
