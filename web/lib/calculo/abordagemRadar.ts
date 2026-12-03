/* ================================================================
   ABORDAGEM INICIAL PARA OPORTUNIDADES DO RADAR

   Núcleo puro: monta uma mensagem de primeiro contato natural e
   objetiva para o proprietário a partir dos dados reais do anúncio
   salvo no Radar, sem custo extra de IA e sem inventar atributos.
   ================================================================ */
import type { ItemAnuncioRadarAssistente } from "../assistente/tipos";

function rotuloImovel(item: Pick<ItemAnuncioRadarAssistente, "tipo" | "quartos" | "titulo">): string {
  const tipo = (item.tipo || "").trim();
  const base = tipo ? tipo.toLowerCase() : "imóvel";
  const quartos = item.quartos && item.quartos > 0
    ? ` de ${item.quartos} ${item.quartos === 1 ? "quarto" : "quartos"}`
    : "";
  return `${base}${quartos}`;
}

export function montarAbordagemAnuncioRadar(
  item: Pick<ItemAnuncioRadarAssistente, "tipo" | "quartos" | "titulo" | "endereco" | "bairro" | "preco" | "portalRotulo">,
  empresa?: string | null,
): string {
  const local = item.endereco?.trim()
    ? `na ${item.endereco.trim()}`
    : item.bairro?.trim()
      ? `no bairro ${item.bairro.trim()}`
      : "";
  const imovel = [rotuloImovel(item), local].filter(Boolean).join(" ");
  const origem = item.portalRotulo ? `na ${item.portalRotulo}` : "no anúncio";
  const assinatura = empresa?.trim() ? ` Trabalho com locação pela ${empresa.trim()}.` : " Trabalho com locação de imóveis na região.";

  return [
    "Olá! Tudo bem?",
    `Vi seu anúncio ${origem} do ${imovel} e achei o perfil bem interessante.${assinatura}`,
    "Você ainda está com ele disponível e teria interesse em divulgar conosco também, sem exclusividade e sem custo de anúncio? Posso te explicar rapidinho como funciona!",
  ].join(" ");
}
