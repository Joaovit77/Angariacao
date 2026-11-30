/* ================================================================
   WEBHOOK DE WHATSAPP — partes puras

   A rota `api/whatsapp/webhook` recebe o evento da Evolution e precisa
   decidir três coisas: isto interessa? de qual imóvel é? o que muda?
   As três decisões moram aqui, sem rede e sem banco, para serem
   testáveis — a rota fica só com o efeito.

   Mesmo papel de `calculo/whatsapp.ts` no envio: o vocabulário comum
   entre cliente e servidor mora no núcleo puro.

   O DESENHO É GOVERNADO POR UM FATO: o número é o da imobiliária. Por
   ele passa conversa com proprietário, mas também com colega, cliente,
   entregador e grupo. O evento não diz quem é quem — quem diz é a
   carteira do corretor. Por isso `interpretarEvento` é deliberadamente
   avarento: devolve `null` para tudo que não é uma mensagem de um número
   individual. A direção separa entrada de saída, e o casamento com o imóvel
   (feito pela rota, no banco) descarta o resto. Mensagem de colega não é
   processada, não é gravada e não é registrada em log.
   ================================================================ */
import { DIAS_COBRANCA_RESULTADO } from "./abordagens";
import { imovelAlugadoPorOutraImobiliaria } from "./ia";
import { historicoComStatus, motivoPerdaPelaFase } from "./motor";
import {
  PREFIXO_TEXTO_RESPOSTA,
  SUFIXO_ID_ENCERRAMENTO,
  ehTipoDeReacaoWhatsapp,
  idNotaDaMensagem,
} from "./notas";
import { podeRetirarDaCarteira, rotuloMotivoRetirada } from "./retiradaCarteira";
import {
  MOTIVO_PERDA_IMOVEL_INDISPONIVEL,
  MOTIVO_PERDA_LOCADO_FORA,
  type MotivoRetirada,
} from "../constantes";
import { addDaysISO, daysBetween } from "../datas";
import type { Imovel, NotaImovel, StatusHistoryEntry, Tentativa } from "../tipos";

/* ----------------------------------------------------------------
   TELEFONE EM FORMA CANÔNICA

   ATENÇÃO — ESTA FUNÇÃO É GÊMEA DA `telefone_canonico()` DO BANCO
   (ver supabase-schema.sql). O banco calcula a coluna
   `proprietario_telefone_canonico` com aquela; a rota normaliza o jid
   que chegou com esta, e compara as duas. Se divergirem, o casamento
   falha em silêncio — nenhum erro, nenhum log, só respostas que nunca
   encontram o imóvel. Os testes cobrem a mesma tabela de casos que foi
   rodada no Postgres justamente para prender as duas juntas.

   A regra é o nono dígito: o WhatsApp guarda muitos celulares
   brasileiros SEM ele (em Londrina, 5543998024316 e 554398024316 são a
   MESMA conta). A forma canônica é DDD + assinante sem o 9.
   ---------------------------------------------------------------- */

/** DDD + assinante, sem DDI e sem o nono dígito. `null` quando não é um
    telefone brasileiro plausível — inclusive o estrangeiro que ganhou um
    "55" na frente. `null` nunca casa com nada, que é o certo: melhor não
    achar do que achar o imóvel errado. */
export function telefoneCanonico(telefone: string | null | undefined): string | null {
  const digitos = String(telefone || "")
    .replace(/\D/g, "")
    .replace(/^0+/, "");

  // DDI 55 na frente (12 ou 13 dígitos): fora.
  const nacional =
    (digitos.length === 12 || digitos.length === 13) && digitos.startsWith("55")
      ? digitos.slice(2)
      : digitos;

  // 11 = DDD + celular com o nono; tira o 9 para bater com a forma de 10.
  if (nacional.length === 11 && nacional[2] === "9") return nacional.slice(0, 2) + nacional.slice(3);
  if (nacional.length === 10) return nacional;
  return null;
}

/* ----------------------------------------------------------------
   LEITURA DO EVENTO
   ---------------------------------------------------------------- */

/** O que sobra de um evento depois de descartar o que não interessa. */
export interface MensagemWhatsappWebhook {
  /** Nome da instância na Evolution — é o que diz de QUAL corretor é a
      conversa (ver a tabela `whatsapp_instancias`). */
  instancia: string;
  /** id da mensagem no WhatsApp. A Evolution reentrega evento, então é
      por ele que a rota evita processar duas vezes. */
  mensagemId: string;
  /** Telefone de quem falou, já em forma canônica (bate com a coluna). */
  telefone: string;
  /** Texto da mensagem. Pode ser "" — foto sem legenda, áudio, figurinha:
      chegou resposta, mas não há o que ler. */
  texto: string;
  /** messageType cru da Evolution, para o log e para decisões futuras. */
  tipo: string;
  /** `fromMe` é a confirmação mais forte de que a fala saiu pelo número
      conectado, inclusive quando foi enviada fora do painel. */
  direcao: "recebida" | "enviada";
}

/** Nome antigo preservado para fixtures/chamadores que só constroem entradas;
    antes da captura de saídas não existia campo de direção. */
export interface MensagemRecebida extends Omit<MensagemWhatsappWebhook, "direcao"> {
  direcao?: "recebida" | "enviada";
}

function texto(v: unknown): string {
  return typeof v === "string" ? v : "";
}

function objeto(v: unknown): Record<string, unknown> {
  return v && typeof v === "object" ? (v as Record<string, unknown>) : {};
}

/** O texto da mensagem, qualquer que seja o formato.

    Não é só `conversation`: mensagem com link, resposta a outra mensagem e
    texto longo chegam como `extendedTextMessage`, e foto/vídeo trazem o
    texto na legenda. Ler só `conversation` faria a metade das respostas
    reais parecer vazia. */
export function textoDaMensagem(message: unknown): string {
  const m = objeto(message);
  const direto = texto(m.conversation);
  if (direto) return direto;
  const estendida = texto(objeto(m.extendedTextMessage).text);
  if (estendida) return estendida;
  const legendaImagem = texto(objeto(m.imageMessage).caption);
  if (legendaImagem) return legendaImagem;
  const legendaVideo = texto(objeto(m.videoMessage).caption);
  if (legendaVideo) return legendaVideo;
  return "";
}

/** A reação altera uma mensagem existente e não deve virar uma nova bolha ou
    resposta pendente. O payload também é conferido porque algumas versões da
    Evolution não preenchem `messageType`. */
export function ehMensagemDeReacaoWhatsapp(tipo: string | null | undefined, message: unknown): boolean {
  if (ehTipoDeReacaoWhatsapp(tipo)) return true;
  return Object.prototype.hasOwnProperty.call(objeto(message), "reactionMessage");
}

/** O número de quem está do outro lado da conversa.

    Duas armadilhas do WhatsApp novo:

    - **LID.** Com `addressingMode: "lid"` o `remoteJid` pode vir como um
      identificador interno (`...@lid`) em vez do telefone, e aí o
      casamento falharia sem erro nenhum. O payload traz `remoteJidAlt`
      com o número; preferimos o que for telefone de verdade.
    - **Grupo e status.** `@g.us` é grupo e `status@broadcast` é o "status"
      do WhatsApp. Nenhum dos dois é conversa com proprietário, e o
      remetente de um grupo nem seria o dono do jid. Ficam de fora. */
function telefoneDaConversa(chave: Record<string, unknown>): string | null {
  const candidatos = [texto(chave.remoteJid), texto(chave.remoteJidAlt)];
  for (const jid of candidatos) {
    if (!jid || jid.includes("@g.us") || jid.startsWith("status@")) continue;
    const canonico = telefoneCanonico(jid.split("@")[0]);
    if (canonico) return canonico;
  }
  return null;
}

/** Extrai o que interessa do evento, ou `null` quando não interessa.

    Devolve `null` — sem log, sem processamento — para:
    - evento que não é `messages.upsert`;
    - grupo e status;
    - qualquer coisa sem instância, sem id ou sem telefone utilizável. */
export function interpretarEvento(corpo: unknown): MensagemWhatsappWebhook | null {
  const raiz = objeto(corpo);
  if (texto(raiz.event).toLowerCase() !== "messages.upsert") return null;

  const instancia = texto(raiz.instance).trim();
  if (!instancia) return null;

  const dados = objeto(raiz.data);
  const chave = objeto(dados.key);
  const mensagemId = texto(chave.id).trim();
  if (!mensagemId) return null;

  const telefone = telefoneDaConversa(chave);
  if (!telefone) return null;

  const tipo = texto(dados.messageType) || "desconhecido";
  if (ehMensagemDeReacaoWhatsapp(tipo, dados.message)) return null;

  return {
    instancia,
    mensagemId,
    telefone,
    texto: textoDaMensagem(dados.message),
    tipo,
    direcao: chave.fromMe === true ? "enviada" : "recebida",
  };
}

/* ----------------------------------------------------------------
   O QUE MUDA NO IMÓVEL
   ---------------------------------------------------------------- */

/* --- A nota da resposta ---------------------------------------------------
   A resposta vira uma NOTA no histórico do imóvel, ao lado das que o corretor
   escreve à mão. É o que faz o CRM deixar de ser cego: abrindo o imóvel, ele
   lê o que o proprietário disse sem sair para o WhatsApp.

   O id da nota é `wa:<id da mensagem>` — e isso não é enfeite, é o mecanismo
   de IDEMPOTÊNCIA. A Evolution reentrega evento (por retentativa, ou quando o
   endpoint demora a responder), e sem isso a mesma resposta viraria duas,
   três notas. Derivando o id da mensagem, a segunda entrega tenta gravar uma
   nota com id que já existe e é recusada pelo banco — sem tabela nova, sem
   estado extra, com a garantia visível no próprio dado. */

/** Prefixo do id da nota criada pelo webhook. Também serve para distinguir,
    na tela, o que veio automático do que o corretor escreveu. */
/* A convenção de id — `PREFIXO_ID_NOTA`, `idNotaDaMensagem`,
   `ehNotaDeResposta` — mudou para `calculo/notas.ts`. Não foi arrumação: o
   motor precisa dela (resposta do proprietário é movimento, e `isStale` conta
   movimento), e este módulo já importa `historicoComStatus` do motor. */

/** Rótulo do que chegou quando não há texto para mostrar. Áudio e foto são
    respostas de verdade — registrar "(vazio)" faria o corretor achar que o
    sistema falhou, quando na verdade o proprietário mandou um áudio. */
const SEM_TEXTO: Record<string, string> = {
  audioMessage: "áudio",
  imageMessage: "imagem",
  videoMessage: "vídeo",
  documentMessage: "documento",
  stickerMessage: "figurinha",
  locationMessage: "localização",
  contactMessage: "contato",
};

/** Teto do texto guardado na nota. Uma mensagem encaminhada pode ter milhares
    de caracteres e viraria uma parede no histórico do imóvel; a conversa
    inteira continua no WhatsApp, que é o lugar dela. */
export const MAX_TEXTO_NOTA = 1000;

/** A nota a gravar no imóvel. `agora` entra por parâmetro (e não de `new Date`)
    para a função ser pura e testável — é a mesma disciplina do resto do núcleo. */
export function notaDaResposta(mensagem: MensagemRecebida, agora: string): NotaImovel {
  const texto = mensagem.texto.trim();
  const corpo = texto
    ? texto.length > MAX_TEXTO_NOTA
      ? `${texto.slice(0, MAX_TEXTO_NOTA)}…`
      : texto
    : `[${SEM_TEXTO[mensagem.tipo] || "mensagem sem texto"}]`;
  return {
    id: idNotaDaMensagem(mensagem.mensagemId),
    texto: `${PREFIXO_TEXTO_RESPOSTA}${corpo}`,
    data: agora,
    direcao: "recebida",
    autor: "proprietario",
    tipo: mensagem.tipo,
    origem: "webhook-evolution",
  };
}

/**
 * Nota que explica o encerramento automático.
 *
 * Nota SEPARADA da resposta, por dois motivos. Primeiro, são dois fatos
 * diferentes: o que o proprietário disse e o que o sistema fez por causa
 * disso. Segundo, e decisivo: a nota da resposta é o que garante a
 * idempotência, e ela é gravada ANTES de a IA ser chamada — se o aviso
 * tivesse de caber nela, cada reentrega da Evolution custaria uma chamada de
 * IA para só depois descobrir que era duplicata.
 *
 * O id derivado do mesmo mensagemId a mantém idempotente igual à primeira.
 *
 * Ela existe porque, sem nada na tela, o status mudaria sozinho e a única
 * explicação estaria no log do servidor — que o corretor não lê. Ele veria um
 * imóvel fora da carteira sem saber por quê, e desconfiaria do sistema todo.
 */
export function notaDoEncerramento(
  mensagemId: string,
  encerrou: EncerramentoAutomatico | { acao?: "encerrar"; status: string; motivoPerda: string },
  agora: string,
): NotaImovel {
  if ("acao" in encerrou && encerrou.acao === "retirar") {
    const rotulo = rotuloMotivoRetirada(encerrou.retiradoMotivo);
    const detalhe = encerrou.retiradoObservacao ? `${rotulo} — ${encerrou.retiradoObservacao}` : rotulo;
    return {
      id: `${idNotaDaMensagem(mensagemId)}${SUFIXO_ID_ENCERRAMENTO}`,
      texto:
        `Imóvel retirado da carteira automaticamente a partir da resposta acima ` +
        `(motivo: ${detalhe}). Se não foi isso, reative o imóvel no cadastro.`,
      data: agora,
    };
  }
  return {
    id: `${idNotaDaMensagem(mensagemId)}${SUFIXO_ID_ENCERRAMENTO}`,
    texto:
      `Imóvel marcado como ${encerrou.status} automaticamente a partir da resposta acima ` +
      `(motivo: ${encerrou.motivoPerda}). Se não foi isso, altere o status no cadastro.`,
    data: agora,
  };
}

/** A tentativa que a resposta fecha, e como fica o histórico depois.
    `null` quando não há nada a fechar — o que é comum e não é erro: o
    proprietário pode responder dias depois, ou sem nunca ter havido
    tentativa registrada. */
export interface FechamentoTentativa {
  /** O histórico inteiro, já com a tentativa atualizada. A gravação é
      update parcial da coluna `tentativas` (ver mutacoes.ts). */
  tentativas: Tentativa[];
  /** A tentativa fechada, para o log e para o resumo. */
  fechada: Tentativa;
}

/**
 * Fecha a tentativa que estava esperando desfecho.
 *
 * A regra central: **a resposta só confirma o que o sistema chutou**. Ao
 * enviar, a tentativa nasce `"sem-resposta"` marcada com
 * `aguardandoResultado` porque naquele instante ninguém sabia o desfecho.
 * Chegou resposta, o palpite virou fato: vira `"respondeu"` e perde a marca,
 * que é exatamente o que o nudge cobraria do corretor à mão.
 *
 * Três delimitações:
 *
 * - **Só tentativa marcada.** A anotada à mão é afirmação do corretor, não
 *   chute do sistema — sobrescrevê-la seria o app dizendo que ele se enganou.
 * - **A mais recente.** Uma resposta responde à última mensagem, não à de
 *   três meses atrás.
 * - **Dentro de `DIAS_COBRANCA_RESULTADO`.** É a mesma janela do nudge:
 *   passado o prazo, aquela tentativa já foi dada por não respondida, e uma
 *   conversa nova não deve ressuscitá-la.
 *
 * `respondeu` é o teto do que dá para afirmar aqui. Distinguir "agendou" de
 * "recusou" exige ler o texto, e isso é a fase 2 (IA) — com confirmação do
 * corretor, nunca gravado direto.
 */
function alvoPendente(tentativas: Tentativa[], hoje: string): Tentativa | null {
  let alvo: Tentativa | null = null;
  for (const t of tentativas) {
    if (!t.aguardandoResultado) continue;
    const dias = daysBetween(t.data.slice(0, 10), hoje);
    if (dias === null || dias > DIAS_COBRANCA_RESULTADO) continue;
    // A mais recente entre as elegíveis.
    if (!alvo || t.data.localeCompare(alvo.data) > 0) alvo = t;
  }
  return alvo;
}

function trocar(tentativas: Tentativa[], nova: Tentativa): FechamentoTentativa {
  return { tentativas: tentativas.map((t) => (t.id === nova.id ? nova : t)), fechada: nova };
}

export function fecharTentativaPendente(
  historico: Tentativa[] | null | undefined,
  hoje: string,
): FechamentoTentativa | null {
  const tentativas = historico || [];
  const alvo = alvoPendente(tentativas, hoje);
  if (!alvo) return null;
  return trocar(tentativas, { ...alvo, resultado: "respondeu", aguardandoResultado: undefined });
}

/**
 * Anota na tentativa o que a IA leu da resposta — como SUGESTÃO, não fato.
 *
 * Diferença central para `fecharTentativaPendente`: a marca
 * `aguardandoResultado` **continua lá**. Não é esquecimento: a IA leu uma
 * frase solta, sem o resto da conversa e sem saber o histórico com aquele
 * proprietário, e "vou ver com minha esposa" tanto pode ser interesse quanto
 * recusa educada. Gravar como fato trocaria o palpite do sistema por outro
 * palpite mais bem escrito — e o ranking de abordagens passaria a medir a
 * interpretação da IA em vez do que aconteceu.
 *
 * Mantendo a marca, a conversa continua no nudge, que já é a tela de
 * confirmação — só que agora com a resposta na frente do corretor e o desfecho
 * provável pré-escolhido: vira um clique de confirmar, não uma escolha entre
 * cinco às cegas.
 *
 * Se ninguém confirmar dentro da janela, fica valendo a leitura da IA. Que é
 * pior que a confirmação do corretor, e melhor que o "sem-resposta" de antes:
 * pelo menos nasceu de uma mensagem que existiu.
 */
/* --- Encerramento automático ----------------------------------------------
   A única coisa aqui que a IA muda SEM confirmação do corretor, e a exceção
   existe porque a mensagem já disse tudo: "já aluguei", "já estou com outra
   imobiliária com exclusividade vigente". A simples existência de outra
   imobiliária não encerra o imóvel. Pedir um clique para transcrever o que está escrito é o
   atrito que esta feature toda existe para eliminar.

   O que mantém a exceção segura são três coisas:

   - o motivo vem de uma lista FECHADA e menor que MOTIVOS_PERDA (ver
     MOTIVOS_PERDA_IA), da qual ficaram fora justamente os que exigem
     julgamento;
   - só encerra junto de uma recusa explícita, e o prompt manda devolver null
     em qualquer recusa mole ("por enquanto não", "esse já alugou mas tenho
     outro");
   - o encerramento é AUDITÁVEL: entra no statusHistory como qualquer outra
     transição e a nota diz que foi automático. Reverter é trocar o status.

   E o que ele NUNCA faz: virar "Locado". "Já aluguei por conta própria" é
   perda — o proprietário resolveu sozinho e a imobiliária não ganhou nada.
   Marcar Locado somaria à conversão, ao tempo médio, à comissão e à meta do
   mês um negócio que não existiu, e o corretor passaria a confiar num número
   inflado. O domínio já registra isso como motivo de PERDA. */

/** Status terminal aplicado pelo encerramento automático de leads não captados. */
export const STATUS_ENCERRAMENTO_IA = "Perdido";

export interface EncerramentoPorPerda {
  acao: "encerrar";
  status: string;
  motivoPerda: string;
  statusHistory: StatusHistoryEntry[];
}

export interface EncerramentoPorRetirada {
  acao: "retirar";
  retirado: true;
  retiradoEm: string;
  retiradoMotivo: MotivoRetirada;
  retiradoObservacao: string | null;
}

export type EncerramentoAutomatico = EncerramentoPorPerda | EncerramentoPorRetirada;

/**
 * Traduz o motivo de perda lido pela IA para a lista fechada de motivos de
 * retirada (`MOTIVOS_RETIRADA`) quando o imóvel já foi captado (Retirados,
 * Fase C4). Garante as invariantes do banco: `motivo` sempre da lista fechada
 * e `observacao` obrigatória (<= 1000 chars) sempre que `motivo === "outro"`.
 */
export function motivoRetiradaPorResposta(
  motivoPerda: string,
  textoMensagem?: string | null,
): { motivo: MotivoRetirada; observacao: string | null } {
  const texto = textoMensagem || "";
  switch (motivoPerda) {
    case "Imóvel já alugado por conta própria":
      return { motivo: "locado-proprietario", observacao: null };
    case "Imóvel já vendido":
      return { motivo: "vendido", observacao: null };
    case "Proprietário desistiu de alugar":
      return { motivo: "desistiu", observacao: null };
    case "Não é mais o proprietário":
      return { motivo: "nao-e-mais-proprietario", observacao: null };
    case "Optou por outra imobiliária":
      if (texto && imovelAlugadoPorOutraImobiliaria(texto)) {
        return { motivo: "locado-outra-imobiliaria", observacao: null };
      }
      return { motivo: "outro", observacao: "Exclusividade vigente com outra imobiliária" };
    case MOTIVO_PERDA_IMOVEL_INDISPONIVEL:
      return { motivo: "outro", observacao: "Imóvel não está mais disponível" };
    case MOTIVO_PERDA_LOCADO_FORA:
      if (texto && imovelAlugadoPorOutraImobiliaria(texto)) {
        return { motivo: "locado-outra-imobiliaria", observacao: null };
      }
      return { motivo: "locado-proprietario", observacao: null };
    default: {
      const limpo = motivoPerda.trim();
      const observacao = limpo ? [...limpo].slice(0, 1000).join("") : "Retirado automaticamente via WhatsApp";
      return { motivo: "outro", observacao };
    }
  }
}

/**
 * O imóvel deve ser encerrado ou retirado da carteira por causa desta resposta?
 *
 * `null` quando não — e "não" é o caso normal. Também devolve `null` quando o
 * imóvel JÁ está num status terminal: reencerrar reescreveria o histórico e o
 * motivo de uma perda que já tinha explicação, possivelmente melhor que esta.
 *
 * Devolve `null` para imóvel JÁ RETIRADO, qualquer que seja o status ou a
 * frase: o status, o histórico e os dados da retirada anterior ficam intocados.
 *
 * Para imóvel **já captado** e elegível para retirada (`podeRetirarDaCarteira`:
 * Angariado, Autorização assinada ou Publicado com captação ganha), devolve
 * `acao: "retirar"` (Retirados, Fase C4): marca `retirado = true` com data de
 * Brasília e motivo da lista fechada, preservando `status` e `statusHistory`.
 * Para lead ainda não captado, mantém `acao: "encerrar"` (`status = "Perdido"`).
 */
export function encerramentoPorResposta(
  imovel: { status: string; statusHistory?: StatusHistoryEntry[] | null; retirado?: boolean | null; arquivado?: boolean | null },
  motivoPerda: string | null | undefined,
  hoje: string,
  opcoes?: { textoMensagem?: string | null; hojeBrasilia?: string | null },
): EncerramentoAutomatico | null {
  if (!motivoPerda) return null;
  if (imovel.retirado === true) return null;
  if (imovel.arquivado === true) return null;
  if (imovel.status === "Locado") return null; // já deu certo: não desfazer
  // "Sem resposta" é terminal na lista, mas é justamente o estado de quem
  // acabou de responder — encerrar a partir dele é o caso mais comum. Só
  // "Perdido" e "Cancelado" barram, porque ali já existe um desfecho escrito.
  if (imovel.status === "Perdido" || imovel.status === "Cancelado") return null;

  const elegivelRetirada = podeRetirarDaCarteira({
    status: imovel.status,
    statusHistory: imovel.statusHistory || [],
    retirado: false,
  } as Imovel);
  if (elegivelRetirada) {
    const { motivo, observacao } = motivoRetiradaPorResposta(motivoPerda, opcoes?.textoMensagem);
    return {
      acao: "retirar",
      retirado: true,
      retiradoEm: opcoes?.hojeBrasilia || hoje,
      retiradoMotivo: motivo,
      retiradoObservacao: observacao,
    };
  }

  return {
    acao: "encerrar",
    status: STATUS_ENCERRAMENTO_IA,
    // A IA lê uma frase solta e não sabe onde o imóvel está no funil; o
    // statusHistory sabe. Ver `motivoPerdaPelaFase`, no motor — o relatório
    // aplica a MESMA regra na leitura, para o encerramento feito à mão no
    // cadastro não cair no balde errado.
    motivoPerda: motivoPerdaPelaFase(imovel.statusHistory, motivoPerda),
    statusHistory: historicoComStatus(imovel.statusHistory, STATUS_ENCERRAMENTO_IA, imovel.status, hoje),
  };
}

/* ----------------------------------------------------------------
   AGENDA INTELIGENTE — o compromisso que o proprietário marcou

   Quando ele responde "pode ser quinta às 10h", isso É um compromisso.
   Antes a data ficava só guardada em `sugestaoIa.retomarEm`, exibida
   numa lista de pendências que ninguém abre — o corretor tinha um
   horário marcado pelo próprio proprietário e nada o avisava no dia.

   Criar aqui é uma escrita automática, como o encerramento — mas
   MUITO mais barata de errar: um compromisso errado custa um clique
   para apagar, enquanto um encerramento errado tira um imóvel bom da
   carteira. Por isso as travas são outras, e menores:

   - **Sem data, não cria.** Inventar um dia faria o corretor ligar
     na quarta para quem pediu sexta. Prazo vago que a IA não
     conseguiu converter vira null e o nudge cobra como antes.
   - **Data no passado não cria** — é leitura errada da mensagem
     ("me liga dia 5" quando o dia 5 já passou é o mês que vem, e
     adivinhar qual seria pior que não agendar).
   - **A nota diz de onde veio**, com a frase que o proprietário
     escreveu. Compromisso que aparece sozinho e não se explica é
     compromisso que o corretor apaga por desconfiança.
   ---------------------------------------------------------------- */

/** Tipos usados pelo compromisso automático — ambos de AGENDA_TYPES. */
export const TIPO_AGENDA_VISITA = "Visita";
export const TIPO_AGENDA_RETORNO = "Retorno ao proprietário";

export interface CompromissoAutomatico {
  titulo: string;
  tipo: string;
  data: string;
  hora: string | null;
  notas: string;
}

/**
 * Fallback determinístico para um prazo curto que completa uma conversa
 * fragmentada ("só consigo mostrar depois" / "daqui 10 dias"). Não inventa
 * visita: sem dia e hora combinados, cria um retorno para acertar a visita.
 */
export function compromissoDePrazoExplicito(
  mensagemAtual: string,
  anteriores: readonly string[],
  rotulo: string,
  hoje: string,
): CompromissoAutomatico | null {
  const atual = (mensagemAtual || "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
  const ocorrencias = [...atual.matchAll(/\b(?:daqui(?: a)?|em)\s+(\d{1,3})\s+dias?\b/g)];
  if (ocorrencias.length !== 1) return null;
  const dias = Number(ocorrencias[0][1]);
  if (!Number.isInteger(dias) || dias < 1 || dias > 365) return null;

  const contexto = [...anteriores.slice(-4), mensagemAtual]
    .join(" ")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
  if (!/\b(?:visita|mostrar|presente|retorn|ligar|conversar|reparo|reforma|disponivel)\w*\b/.test(contexto))
    return null;

  const data = addDaysISO(hoje, dias);
  if (!data) return null;
  return {
    titulo: `Retorno — ${rotulo}`,
    tipo: TIPO_AGENDA_RETORNO,
    data,
    hora: null,
    notas: `Criado a partir do prazo explícito do proprietário no WhatsApp: "${mensagemAtual.trim().slice(0, 160)}".`,
  };
}

/**
 * Reconhece quando quem está do outro lado se apresentou como a própria pessoa
 * responsável pelo imóvel. Isso é uma trava determinística para a classificação
 * "outro-contato": pedir o telefone do dono depois de "sou a responsável" é
 * contradizer o que acabou de ser dito.
 *
 * Só as três mensagens mais recentes entram. Uma apresentação antiga não pode
 * vencer para sempre uma mudança posterior de responsável, e rajadas do
 * WhatsApp normalmente dividem a mesma fala em dois ou três eventos.
 */
export function interlocutorSeDeclarouResponsavel(mensagens: string[]): boolean {
  const recentes = mensagens
    .map((mensagem) => (mensagem || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase())
    .filter(Boolean)
    .slice(-3);

  let declaracaoMaisRecente = false;
  for (const mensagem of recentes) {
    const negouSerResponsavel =
      /\bnao\s+(?:sou|cuido|tomo conta)\b/.test(mensagem) ||
      /\b(?:responsavel|proprietari[oa]|don[oa])\s+nao\s+sou\s+eu\b/.test(mensagem);
    const indicouTerceiro =
      /\b(?:meu|minha)\s+\w+(?:\s+\w+){0,2}\s+(?:e|eh)\s+(?:(?:o|a)\s+)?(?:responsavel|proprietari[oa]|don[oa])\b/.test(
        mensagem,
      ) ||
      /\b(?:(?:o|a)\s+)?(?:responsavel|proprietari[oa]|don[oa])\s+(?:e|eh)\s+(?:ele|ela|meu|minha)\b/.test(
        mensagem,
      );
    const declarouAPropriaResponsabilidade =
      /\b(?:eu\s+)?sou\s+(?:(?:a|o)\s+)?(?:responsavel|proprietari[oa]|don[oa])\b/.test(mensagem) ||
      /\b(?:eu\s+)?(?:cuido|tomo conta)\s+(?:do|da|desse|dessa|deste|desta)\s+(?:imovel|casa|apartamento|apto|sobrado)\b/.test(
        mensagem,
      ) ||
      /\bquem\s+(?:cuida|toma conta)\s+(?:sou eu|e eu)\b/.test(mensagem);

    if (negouSerResponsavel || indicouTerceiro) declaracaoMaisRecente = false;
    else if (declarouAPropriaResponsabilidade) declaracaoMaisRecente = true;
  }
  return declaracaoMaisRecente;
}

/**
 * Extrai uma hora explícita e inequívoca da mensagem atual. A IA continua
 * responsável por entender a data e o compromisso; este helper apenas impede
 * que um "às 14h" claro desapareça do campo `horaRetomar`.
 *
 * Com duas horas diferentes, devolve null: "não às 10h, pode às 11h" exige
 * interpretação, e escolher a primeira ou a última por regex seria arriscado.
 */
export function horaExplicitaDaMensagem(texto: string): string | null {
  const normalizado = (texto || "")
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase();
  const encontradas: string[] = [];

  // Minutos escritos depois do "h" podem vir colados ou separados, com ou
  // sem unidade: "10h30", "10h 30m", "10 h 30 min", "10h e 30".
  // Esta forma precisa ser lida ANTES da hora cheia; do contrário "10h 30m"
  // seria aceito parcialmente como 10:00 e os minutos desapareceriam.
  for (const m of normalizado.matchAll(/\b([01]?\d|2[0-3])\s*h\s*(?:e\s*)?([0-5]\d)\s*(?:min(?:uto)?s?|m)?\b/g)) {
    encontradas.push(`${String(Number(m[1])).padStart(2, "0")}:${m[2]}`);
  }
  for (const m of normalizado.matchAll(/\b([01]?\d|2[0-3]):([0-5]\d)\b/g)) {
    encontradas.push(`${String(Number(m[1])).padStart(2, "0")}:${m[2]}`);
  }
  // Hora sem minutos continua válida, mas nunca quando há um número depois
  // do "h": isso impede que "10h 70m" também seja reduzido a 10:00.
  for (const m of normalizado.matchAll(/\b([01]?\d|2[0-3])\s*h\b(?!\s*(?:e\s*)?\d)/g)) {
    encontradas.push(`${String(Number(m[1])).padStart(2, "0")}:00`);
  }
  for (const m of normalizado.matchAll(/\b(?:as|pelas)\s+([01]?\d|2[0-3])\b(?!\s*(?:h|:))/g)) {
    encontradas.push(`${String(Number(m[1])).padStart(2, "0")}:00`);
  }

  const unicas = Array.from(new Set(encontradas));
  return unicas.length === 1 ? unicas[0] : null;
}

/** Hora nova que deve completar/corrigir um compromisso já criado no dia. */
export function horaParaAtualizarCompromisso(
  horaAtual: string | null | undefined,
  horaNova: string | null | undefined,
): string | null {
  const nova = (horaNova || "").trim();
  if (!/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(nova)) return null;
  return (horaAtual || "").trim() === nova ? null : nova;
}

/**
 * O compromisso que esta resposta marca, ou `null` quando ela não marca nada.
 *
 * `rotulo` é o código ou endereço do imóvel, só para o título ser legível na
 * lista sem precisar abrir.
 */
export function compromissoDaResposta(
  sugestao: { resultado?: string; retomarEm?: string | null; horaRetomar?: string | null; resumo?: string } | null | undefined,
  rotulo: string,
  hoje: string,
): CompromissoAutomatico | null {
  const data = (sugestao?.retomarEm || "").slice(0, 10);
  // Sem data não há compromisso; data anterior a hoje é leitura errada.
  if (!data || data < hoje) return null;

  // "agendou" é o desfecho em que ficou marcada visita ou reunião; o resto
  // que traz data é retomada de conversa.
  const tipo = sugestao?.resultado === "agendou" ? TIPO_AGENDA_VISITA : TIPO_AGENDA_RETORNO;
  const hora = (sugestao?.horaRetomar || "").trim() || null;
  const resumo = (sugestao?.resumo || "").trim();

  return {
    titulo: `${tipo === TIPO_AGENDA_VISITA ? "Visita" : "Retorno"} — ${rotulo}`,
    tipo,
    data,
    hora,
    notas: `Criado a partir da resposta do proprietário no WhatsApp.${resumo ? ` ${resumo}` : ""}`,
  };
}

export function sugerirNaTentativaPendente(
  historico: Tentativa[] | null | undefined,
  sugestao: NonNullable<Tentativa["sugestaoIa"]>,
  hoje: string,
): FechamentoTentativa | null {
  const tentativas = historico || [];
  const alvo = alvoPendente(tentativas, hoje);
  if (!alvo) return null;
  return trocar(tentativas, {
    ...alvo,
    resultado: sugestao.resultado,
    aguardandoResultado: true,
    sugestaoIa: sugestao,
  });
}
