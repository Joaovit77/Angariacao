/* ================================================================
   API: RECEBIMENTO DE WHATSAPP (Evolution -> nós)

   A TERCEIRA rota de servidor do projeto, e a única que inverte o
   sentido: as outras duas o app chama; esta a Evolution chama quando
   uma mensagem CHEGA no nosso número.

   Ela existe para fechar o buraco que o `aguardandoResultado` tapa
   na marra: hoje o app envia e fica cego, então o desfecho da conversa
   depende de alguém lembrar de anotar. Recebendo o evento, "o
   proprietário respondeu" vira fato observado.

   O QUE ELA ESCREVE, em ordem, e cada coisa com sua própria trava:
   a NOTA da resposta (sempre, e é ela que dá a idempotência), a
   SUGESTÃO na tentativa pendente (quando existe uma), o ENCERRAMENTO
   automático (só com recusa explícita e motivo de lista fechada) e o
   COMPROMISSO na agenda (só com data válida no futuro). As decisões
   são puras e testadas em lib/calculo/webhookWhatsapp.ts; aqui fica
   só o efeito.

   As três últimas são INDEPENDENTES entre si — nenhuma é pré-condição
   da outra. Ver o bloco no passo 5 sobre por que não há `return` ali:
   já houve, e ele derrubava o encerramento e a agenda por um motivo
   que não era deles.

   O FILTRO É O CORAÇÃO DESTA ROTA. O número é o da imobiliária: por
   ele passa proprietário, mas também colega, cliente e grupo. O evento
   não diz quem é quem — quem diz é a carteira do corretor. Por isso a
   sequência é sempre a mesma, e cada etapa só existe para descartar:

     segredo -> é mensagem recebida? -> de qual corretor (instância)?
     -> esse telefone é de algum imóvel DELE? -> só então interessa.

   Mensagem que não passa por tudo isso não é processada, não é
   gravada e não vira log com conteúdo.

   TRÊS diferenças que fazem desta rota um caso à parte:

   1. **Ela não tem sessão de usuário.** Quem chama é a Evolution, não
      o corretor logado. O modelo do projeto inteiro é "o RLS escopa
      pelo token de quem chamou" — aqui não existe token. Por isso a
      autenticação é um segredo nosso (EVOLUTION_WEBHOOK_SECRET) e por
      isso ela usa a ÚNICA service role key do repositório.

   2. **A service role ignora a RLS.** É o que permite ler a carteira
      do corretor sem ele estar logado — e é o que torna esta rota o
      lugar mais perigoso do projeto. A regra que a segura: o user_id
      NUNCA vem de fora. Ele é descoberto a partir do nome da instância
      na tabela `whatsapp_instancias`, e toda consulta seguinte é
      filtrada por ele.

   3. **O segredo protege o sentido contrário do usual.** Quem hospeda
      a Evolution já enxerga as conversas — o segredo não esconde nada
      dele. O que ele impede é qualquer um na internet POSTAR aqui e
      forjar "o proprietário respondeu", envenenando o ranking de
      abordagens. Por isso é um segredo próprio, e não o
      EVOLUTION_TOKEN reaproveitado.

   O segredo chega por header (`x-webhook-secret`) OU como último
   segmento da URL — daí o catch-all opcional no nome da pasta. São
   duas formas porque nem toda versão da Evolution deixa configurar
   header no webhook, e descobrir isso custa uma ida e volta com quem
   administra o servidor:

     https://angariacao.vercel.app/api/whatsapp/webhook            (header)
     https://angariacao.vercel.app/api/whatsapp/webhook/<segredo>  (path)
   ================================================================ */
import { createHash, timingSafeEqual } from "node:crypto";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import {
  compromissoDaResposta,
  compromissoDePrazoExplicito,
  encerramentoPorResposta,
  fecharTentativaPendente,
  horaParaAtualizarCompromisso,
  interpretarEvento,
  notaDaResposta,
  notaDoEncerramento,
  sugerirNaTentativaPendente,
} from "@/lib/calculo/webhookWhatsapp";
import { after } from "next/server";
import { espelharCompromisso, removerEventosGoogleDeImoveisEncerrados } from "../../../google/_espelho";
import { ambiente as ambienteGoogle } from "../../../google/_comum";
import { transcreverAudio } from "../../_transcricao";
import { ehAudio } from "@/lib/calculo/transcricao";
import {
  corpoDaMensagemEnviada,
  corpoDaResposta,
  ehNotaDeMensagemEnviada,
  ehNotaDeResposta,
  ehSoMidia,
} from "@/lib/calculo/notas";
import { compromissoDaConfirmacaoDeVisita } from "@/lib/calculo/confirmacaoVisita";
import { MAX_MENSAGENS_CONTEXTO } from "@/lib/calculo/ia";
import { classificarResposta } from "@/lib/servidor/ia";
import { registrarEvento } from "@/lib/servidor/registro";
import {
  detalheDoEvento,
  eventoDaObservacao,
  observacaoDeFalhaInesperada,
  observarAtribuicao,
  resolucaoDaObservacao,
  type ObservacaoShadow,
} from "@/lib/servidor/contatos";
import {
  decidirImovelOperacional,
  metadadoDaAtribuicao,
  rebaixarParaLegado,
  type AtribuicaoNota,
} from "@/lib/calculo/autoridadeAtribuicao";
import {
  registrarMensagemEnviadaDoWebhook,
  persistenciaContaValida,
  type PersistenciaConta,
} from "@/lib/servidor/historicoWhatsapp";
import { ehImovelTerminalParaAtribuicao } from "@/lib/calculo/atribuicaoMensagem";
import { encontrarPossivelNumeroAtivo } from "@/lib/calculo/telefonesPossiveis";
import {
  avaliarPortaoEfeitos,
  EFEITOS_PORTAO,
  type EfeitoPortao,
  type EntradaPortaoEfeitos,
  type VereditoEfeito,
} from "@/lib/calculo/portaoEfeitos";
import { agoraISOComHora, agoraISOComSegundos, agoraTimestamp, dataOperacionalDeTimestamp, todayISO } from "@/lib/datas";
import type { NotaImovel, StatusHistoryEntry, TelefonePossivelImovel, Tentativa } from "@/lib/tipos";

/* --- Log sem conteúdo -------------------------------------------------------
   A primeira versão desta rota registrava o payload inteiro, para descobrirmos
   o formato real da Evolution. Serviu: o formato está conhecido e documentado
   no parser. Agora ele SAI, por dois motivos que só apareceram quando o webhook
   pegou tráfego de verdade:

   - este número é o da imobiliária. Passa por ele conversa com proprietário,
     mas também com colega, cliente e todo mundo mais. Guardar o texto de tudo
     isso no log da Vercel é acumular conversa alheia sem necessidade nenhuma.
   - a Evolution manda o TOKEN DA INSTÂNCIA dentro do corpo (campo `apikey`) a
     cada requisição. Logar o payload cru gravava o segredo junto, a cada
     mensagem.

   O que fica é a forma do evento — o suficiente para saber que chegou, de qual
   instância e de que tipo, sem guardar o que foi dito. O filtro de verdade
   (descartar quem não é proprietário) exige o casamento com o banco e vem com
   o parser; este log já não atrapalha enquanto isso. */

function texto(v: unknown): string {
  return typeof v === "string" ? v : "";
}

function objeto(v: unknown): Record<string, unknown> {
  return v && typeof v === "object" ? (v as Record<string, unknown>) : {};
}

/** Uma linha de log que descreve o evento sem citar conteúdo, telefone nem
    segredo. `caracteres` existe só para distinguir "chegou vazio" de "chegou
    texto" ao depurar — o texto em si não é registrado. */
function resumirEvento(corpo: unknown): string {
  const raiz = objeto(corpo);
  const dados = objeto(raiz.data);
  const chave = objeto(dados.key);
  const conversa = texto(objeto(dados.message).conversation);
  return [
    `evento=${texto(raiz.event) || "?"}`,
    `instancia=${texto(raiz.instance) || "?"}`,
    `fromMe=${typeof chave.fromMe === "boolean" ? String(chave.fromMe) : "?"}`,
    `tipo=${texto(dados.messageType) || "?"}`,
    `caracteres=${conversa.length}`,
  ].join(" ");
}

/** Compara em tempo constante. O sha256 antes do timingSafeEqual não é
    zelo estético: a função exige buffers do MESMO tamanho e joga quando
    diferem — comparar os hashes normaliza o comprimento e, de quebra,
    impede que o tempo de resposta entregue o tamanho do segredo. */
function segredoConfere(recebido: string, esperado: string): boolean {
  if (!recebido || !esperado) return false;
  const a = createHash("sha256").update(recebido).digest();
  const b = createHash("sha256").update(esperado).digest();
  return timingSafeEqual(a, b);
}

/** O segredo apresentado na requisição: header primeiro, senão o último
    segmento do caminho. */
function segredoDaRequisicao(request: Request, segmentos: string[] | undefined): string {
  const header = request.headers.get("x-webhook-secret");
  if (header && header.trim()) return header.trim();
  const ultimo = segmentos && segmentos.length > 0 ? segmentos[segmentos.length - 1] : "";
  return (ultimo || "").trim();
}

/** true quando a requisição está autorizada. `null` quando o ambiente nem
    tem segredo configurado — que é erro nosso, não do chamador. */
function autorizar(request: Request, segmentos: string[] | undefined): boolean | null {
  const esperado = process.env.EVOLUTION_WEBHOOK_SECRET;
  if (!esperado) {
    console.error("Webhook do WhatsApp: EVOLUTION_WEBHOOK_SECRET ausente (ver web/.env.example).");
    return null;
  }
  return segredoConfere(segredoDaRequisicao(request, segmentos), esperado);
}

/** Cliente do Supabase com a SERVICE ROLE — a única do projeto.

    Ela ignora a RLS por completo, e é isso que permite ler a carteira do
    corretor numa requisição que não tem sessão de usuário. O que a torna
    aceitável é o escopo: ela é lida SÓ aqui dentro, nunca exportada de um
    módulo compartilhado (de onde vazaria para outra rota por descuido), e
    toda consulta feita com ela é filtrada por um user_id descoberto a partir
    da instância — nunca por algo que veio na requisição.

    `null` quando não está configurada: sem ela não dá para saber de quem é a
    conversa, e o certo aí é não processar em vez de adivinhar. */
function clienteServico() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const chave = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !chave) {
    console.error("Webhook do WhatsApp: SUPABASE_SERVICE_ROLE_KEY ausente — evento ignorado.");
    return null;
  }
  return createClient(url, chave, { auth: { persistSession: false, autoRefreshToken: false } });
}

/**
 * Leva ao Google Agenda o compromisso que a agenda inteligente acabou de criar.
 *
 * Roda em `after()`, depois da resposta ir embora, pelo mesmo contrato do
 * `registrarEvento`: quem está esperando é a **Evolution**, e ela não pode ficar
 * presa numa conversa nossa com o Google. Espelhar é a última coisa da cadeia e
 * a primeira que se pode perder — a nota, a tentativa e o encerramento já estão
 * gravados quando isto começa.
 *
 * Silenciosa pelo mesmo motivo da gêmea no `mutacoes.ts`: `sem-conexao-google` e
 * ambiente ausente são o caso NORMAL de quem nunca conectou, não erro. O que
 * sobra vai para o log de eventos por dentro do `_espelho` (o refresh recusado
 * é justamente o que quebra em silêncio depois de 7 dias em modo Teste).
 */
function espelharCompromissoDoWebhook(
  supabase: SupabaseClient,
  userId: string,
  agendaId: string,
  rotulo: string,
): void {
  const env = ambienteGoogle();
  if (!env) return;
  after(async () => {
    const r = await espelharCompromisso(env, supabase, userId, agendaId);
    if (r.ok) {
      console.log(`Webhook do WhatsApp: compromisso do imóvel ${rotulo} espelhado no Google Agenda.`);
    } else if (r.falha !== "sem-conexao-google") {
      console.warn(
        `Webhook do WhatsApp: compromisso do imóvel ${rotulo} não foi ao Google Agenda —`,
        r.falha,
      );
    }
  });
}

/** Devolve o que de fato aconteceu, só para o shadow do portão (C3-A2):
    a RPC devolve os ids dos follow-ups que ELA concluiu nesta chamada, e
    uma reentrega (`repetido`) não conclui nada de novo. */
async function concluirFollowUpsQuePerderamSentido(
  supabase: SupabaseClient,
  userId: string,
  imovelId: string,
  eventoId: string,
  rotulo: string,
): Promise<EfeitoReal> {
  const { data, error } = await supabase.rpc("processar_evento_resposta_acompanhamento", {
    p_user_id: userId,
    p_imovel_id: imovelId,
    p_evento_id: eventoId,
  });
  if (error) {
    console.error("Webhook do WhatsApp: falha ao concluir follow-ups automáticos:", error.message);
    registrarEvento({
      userId,
      categoria: "webhook",
      nivel: "erro",
      evento: "followups-por-resposta-falhou",
      detalhe: "evento-idempotente",
    });
    return "falhou";
  }
  const resposta = data && typeof data === "object" ? data as Record<string, unknown> : {};
  const agendaIds = Array.isArray(resposta.agendaIds)
    ? resposta.agendaIds.filter((id): id is string => typeof id === "string")
    : [];
  for (const agendaId of agendaIds) {
    espelharCompromissoDoWebhook(supabase, userId, agendaId, rotulo);
  }
  if (resposta.repetido === true) return "nao-aplicado";
  return agendaIds.length > 0 ? "aplicado-confirmado" : "nao-aplicado";
}

/* --- Shadow do portão de efeitos (Fase 1a-C3-A2) ----------------------------
   O portão ainda NÃO manda em nada: os efeitos abaixo rodam exatamente como
   antes. Para cada resposta nova que chega aos efeitos, a rota registra o
   que o portão faria (`avaliarPortaoEfeitos`) ao lado do que ela de fato
   fez, num evento sem conteúdo. É a evidência que o C3-B precisa.

   O que conta como "de fato":
   - `nao-elegivel`: não houve gatilho (sem tentativa pendente, sem motivo de
     perda, sem data, ou a etapa nem rodou porque o imóvel foi encerrado);
   - `barrado`: havia gatilho e uma trava que já existe impediu (encerramento
     de imóvel terminal ou retirado);
   - `nao-aplicado`: a escrita rodou e provadamente não mudou nada (nenhum
     follow-up a concluir, compromisso que já existia, retirado no meio do
     caminho);
   - `aplicado-confirmado`: a escrita devolveu a prova do que mudou (ids dos
     follow-ups concluídos, linhas do encerramento);
   - `executado-sem-confirmacao`: a escrita voltou sem erro, mas não devolve
     linha nem contagem (tentativa, insert e hora da agenda). As escritas
     são as de sempre: nenhum `select` foi acrescentado só para provar;
   - `falhou`: a escrita voltou com erro. */
type EfeitoReal =
  | "nao-elegivel"
  | "barrado"
  | "nao-aplicado"
  | "aplicado-confirmado"
  | "executado-sem-confirmacao"
  | "falhou";

/** A leitura semântica de shadow contra realidade. O caso que importa é o
    portão suprimir e a rota ter aplicado, e só com prova ele vira violação
    confirmada; execução sem prova sob supressão pede revisão, sem afirmar
    que aplicou. Suprimir algo que não tinha gatilho, ou liberar algo que
    não tinha, é compatível. */
type ContrasteEfeito =
  | "compativel"
  | "suprimiria-mas-aplicou"
  | "suprimiria-com-execucao-sem-confirmacao"
  | "indefinido"
  | "real-falhou";

const EVENTO_SHADOW_PORTAO = "webhook-portao-efeitos-shadow";

function contrastarEfeito(shadow: VereditoEfeito, real: EfeitoReal): ContrasteEfeito {
  if (shadow === "indefinido") return "indefinido";
  if (real === "falhou") return "real-falhou";
  if (shadow === "suprimiria" && real === "aplicado-confirmado") return "suprimiria-mas-aplicou";
  if (shadow === "suprimiria" && real === "executado-sem-confirmacao") return "suprimiria-com-execucao-sem-confirmacao";
  return "compativel";
}

/** Registra o shadow. Nunca lança e nunca muda a resposta: a observação não
    pode custar um efeito nem uma reentrega. Só vocabulário fechado e o id
    técnico do imóvel, como o evento da atribuição; nada de telefone, nome,
    endereço, texto, transcrição ou saída da IA. */
function registrarShadowPortao(
  userId: string,
  imovelId: string,
  entrada: EntradaPortaoEfeitos,
  real: Record<EfeitoPortao, EfeitoReal>,
): void {
  try {
    const veredito = avaliarPortaoEfeitos(entrada);
    const efeitos = {} as Record<EfeitoPortao, { shadow: VereditoEfeito; motivo: string; real: EfeitoReal; contraste: ContrasteEfeito }>;
    for (const efeito of EFEITOS_PORTAO) {
      const { decisao, motivo } = veredito.efeitos[efeito];
      efeitos[efeito] = { shadow: decisao, motivo, real: real[efeito], contraste: contrastarEfeito(decisao, real[efeito]) };
    }
    registrarEvento({
      userId,
      categoria: "webhook",
      nivel: "info",
      evento: EVENTO_SHADOW_PORTAO,
      detalhe: JSON.stringify({
        versao: veredito.versao,
        categoria: entrada.categoria,
        autoridade: entrada.autoridade,
        nivel: entrada.nivel,
        imovel_terminal: entrada.imovelTerminal,
        casamentos_legados: veredito.casamentosLegados,
        pendencia: veredito.pendencia,
        requer_resolucao: veredito.requerResolucao,
        operacional_imovel_id: imovelId,
        efeitos,
        // Só aplicação confirmada; a execução sem prova vai para a lista de
        // revisão, que não afirma que o efeito aconteceu.
        suprimiria_mas_aplicou: EFEITOS_PORTAO.filter((e) => efeitos[e].contraste === "suprimiria-mas-aplicou"),
        suprimiria_com_execucao_sem_confirmacao: EFEITOS_PORTAO.filter(
          (e) => efeitos[e].contraste === "suprimiria-com-execucao-sem-confirmacao",
        ),
      }),
    });
  } catch {
    console.error("Webhook do WhatsApp: falha ao registrar o shadow do portão de efeitos (ignorada).");
  }
}

/** O imóvel como o resto da rota o lê: nota, tentativa, encerramento e
    agenda consomem exatamente estas colunas, e nada além. */
type ImovelOperacional = {
  id: string;
  endereco: string | null;
  codigo: string | null;
  tentativas: Tentativa[] | null;
  status: string;
  status_history: StatusHistoryEntry[] | null;
  notas: NotaImovel[] | null;
  /** Só o encerramento automático lê: imóvel retirado nunca é encerrado
      pela resposta (ver `encerramentoPorResposta`). */
  retirado: boolean | null;
  arquivado?: boolean | null;
  /** Presente apenas quando o casamento ocorreu via `telefones_possiveis_canonicos`. */
  telefones_possiveis?: TelefonePossivelImovel[] | null;
};

const COLUNAS_IMOVEL_OPERACIONAL = "id, codigo, endereco, tentativas, status, status_history, notas, retirado, arquivado";

/** Carrega o imóvel que o motor escolheu. Se ele já veio no casamento
    legado (que também filtrou `user_id`), reaproveita a linha; senão busca
    por `id` E `user_id` — nunca só por id, porque a service role ignora a
    RLS. `null` em qualquer falha: quem chama devolve a autoridade ao
    legado em vez de parar a rota. */
async function carregarImovelOperacional(
  supabase: SupabaseClient,
  userId: string,
  imovelId: string,
  jaCarregados: readonly ImovelOperacional[],
): Promise<ImovelOperacional | null> {
  const pronto = jaCarregados.find((i) => i.id === imovelId);
  if (pronto) return pronto;
  try {
    const { data, error } = await supabase
      .from("imoveis")
      .select(COLUNAS_IMOVEL_OPERACIONAL)
      .eq("id", imovelId)
      .eq("user_id", userId)
      .maybeSingle();
    if (error || !data) return null;
    return data as unknown as ImovelOperacional;
  } catch {
    return null;
  }
}

/**
 * ATRIBUIÇÃO (Fase 1a-C2.1a) — qual imóvel recebe esta mensagem.
 *
 * Roda UMA vez por mensagem, antes da nota, e devolve o imóvel operacional
 * com o metadado que a nota vai guardar. A sequência:
 *
 *   resolução relacional (canal → contato → vínculos → motor da 1a-B)
 *   → decisão de autoridade (função pura)
 *   → carga do imóvel do motor, quando ele vence e não é o do legado
 *
 * O evento de observabilidade NÃO sai daqui: a rota o registra depois de
 * gravar, com o resultado da persistência (`registrarObservacao`), para
 * continuar sendo um evento por entrega (Fase 1a-C2.1b.1).
 *
 * O motor só vence quando resolveu um imóvel não terminal, ou quando
 * resolveu um retirado pelo contexto de retomada (Retirados B3: o B0 já
 * impede encerrá-lo pela resposta). Pendente, sem
 * candidato, terminal, sem contato relacional, falha e estado desconhecido
 * ficam com o legado — com os efeitos de sempre, porque o portão de
 * efeitos é a fatia seguinte (C3). E nada aqui lança: qualquer falha vira
 * fallback legado, nunca 500 e nunca "sem candidato".
 */
async function atribuirImovelOperacional(
  supabase: SupabaseClient,
  userId: string,
  casamentoLegado: readonly ImovelOperacional[],
  entrada: { telefone: string; texto: string; recebidaEm: string; direcao: "recebida" | "enviada" },
): Promise<{
  imovel: ImovelOperacional;
  atribuicao: AtribuicaoNota;
  registrarObservacao: (persistencia: PersistenciaWebhook) => void;
  /** Só para o shadow do portão (C3-A2); não decide nada aqui. */
  entradaPortao: EntradaPortaoEfeitos;
}> {
  const legado = casamentoLegado[0];
  let observacao: ObservacaoShadow;
  try {
    observacao = await observarAtribuicao(supabase, {
      userId,
      telefoneCanonico: entrada.telefone,
      texto: entrada.texto,
      recebidaEm: entrada.recebidaEm,
      legadoImovelId: legado.id,
      direcao: entrada.direcao,
    });
  } catch {
    observacao = observacaoDeFalhaInesperada(legado.id, entrada.direcao);
  }

  const resolucao = resolucaoDaObservacao(observacao);
  let decisao = decidirImovelOperacional(legado.id, resolucao);
  let imovel = legado;
  if (decisao.autoridade === "motor") {
    const escolhido = await carregarImovelOperacional(supabase, userId, decisao.imovelId, casamentoLegado);
    if (escolhido) imovel = escolhido;
    else decisao = rebaixarParaLegado(decisao, legado.id, "carregamento-imovel");
  }

  const { evento, nivel } = eventoDaObservacao(observacao);
  const decisaoFinal = decisao;
  let registrado = false;
  const registrarObservacao = (persistencia: PersistenciaWebhook) => {
    if (registrado) return; // um evento por entrega, mesmo se chamado duas vezes
    registrado = true;
    registrarEvento({
      userId,
      categoria: "webhook",
      // Falha ao gravar é erro (a mensagem não entrou); imóvel sumido é
      // aviso. Fora isso vale a leitura da C2.1a: motor que venceu e não
      // pôde ser carregado é aviso, o resto é o nível da observação.
      nivel:
        persistencia === "falha"
          ? "erro"
          : persistencia === "imovel-inexistente" || decisaoFinal.fallbackMotivo === "carregamento-imovel"
            ? "aviso"
            : nivel,
      evento,
      detalhe: detalheDoEvento(observacao, decisaoFinal, persistencia),
    });
  };

  // O imóvel terminal é o que receberia os efeitos, como foi lido agora,
  // antes de qualquer efeito, pela mesma régua do motor.
  const entradaPortao: EntradaPortaoEfeitos = {
    categoria: observacao.categoria,
    autoridade: decisaoFinal.autoridade,
    nivel: observacao.nivel,
    imovelTerminal: ehImovelTerminalParaAtribuicao({ status: imovel.status, retirado: imovel.retirado }),
    casamentosLegados: casamentoLegado.length,
  };

  return {
    imovel,
    atribuicao: metadadoDaAtribuicao(decisao, resolucao, legado.id),
    registrarObservacao,
    entradaPortao,
  };
}

/** O que aconteceu com a nota desta entrega, para o evento da atribuição. */
type PersistenciaWebhook = PersistenciaConta | "falha";

/** Teste de vida, para quem administra a Evolution conferir a URL antes de
    apontar o webhook — sem isso a primeira validação vira adivinhação. */
export async function GET(
  request: Request,
  context: { params: Promise<{ segredo?: string[] }> },
): Promise<Response> {
  const { segredo } = await context.params;
  const ok = autorizar(request, segredo);
  if (ok === null) return Response.json({ ok: false }, { status: 503 });
  if (!ok) return Response.json({ ok: false }, { status: 401 });
  return Response.json({ ok: true, pronto: true });
}

export async function POST(
  request: Request,
  context: { params: Promise<{ segredo?: string[] }> },
): Promise<Response> {
  const { segredo } = await context.params;
  const ok = autorizar(request, segredo);
  if (ok === null) return Response.json({ ok: false }, { status: 503 });
  if (!ok) {
    console.error("Webhook do WhatsApp: segredo inválido — requisição descartada.");
    return Response.json({ ok: false }, { status: 401 });
  }

  let corpo: unknown;
  try {
    corpo = await request.json();
  } catch {
    // 200 mesmo assim: ver a nota sobre reentrega no fim do arquivo.
    console.error("Webhook do WhatsApp: corpo não é JSON.");
    return Response.json({ ok: true });
  }

  // A cadeia de descarte. Cada `return` daqui para baixo é uma mensagem que
  // não interessa — e sair cedo é o que garante que conversa de colega não
  // chegue nem perto do banco.

  // 1. É uma mensagem de um número individual? Entradas continuam o fluxo;
  //    saídas `fromMe` são persistidas e encerradas depois do casamento com
  //    o imóvel. Grupo, status e evento de conexão são descartados.
  // `let` por causa do passo 3.5: áudio transcrito substitui o texto vazio.
  let mensagem = interpretarEvento(corpo);
  if (!mensagem) {
    console.log("Webhook do WhatsApp: descartado —", resumirEvento(corpo));
    return Response.json({ ok: true });
  }

  const supabase = clienteServico();
  if (!supabase) return Response.json({ ok: true });

  // 2. De qual corretor é esta instância? É AQUI que nasce o user_id — nunca
  //    de algo que veio na requisição.
  const { data: dono, error: erroDono } = await supabase
    .from("whatsapp_instancias")
    // O `token` entra aqui pela transcrição de áudio (passo 3.5): baixar a
    // mídia é uma chamada à Evolution como qualquer outra, e o token é o da
    // INSTÂNCIA, não uma env var global — mesma regra do envio.
    .select("user_id, token")
    .eq("instancia", mensagem.instancia)
    .maybeSingle();
  if (erroDono) {
    console.error("Webhook do WhatsApp: falha ao resolver a instância:", erroDono.message);
    return Response.json({ ok: true });
  }
  if (!dono) {
    console.log(`Webhook do WhatsApp: instância desconhecida (${mensagem.instancia}) — descartado.`);
    /* Fica sem `user_id` (não há dono a atribuir) — e é justamente por
       isso que precisa existir: uma instância que dispara webhook sem
       estar cadastrada é configuração pela metade, o corretor manda
       mensagem e nenhuma resposta volta para a carteira dele. Não gera
       reclamação, gera silêncio; sem esta linha, ninguém descobre. */
    registrarEvento({
      userId: null,
      categoria: "webhook",
      nivel: "erro",
      evento: "webhook-instancia-desconhecida",
      detalhe: mensagem.instancia,
    });
    return Response.json({ ok: true });
  }
  const userId = dono.user_id as string;

  // 3. Este telefone é de algum imóvel DELE? Primeiro procura pelo telefone
  //    principal (`proprietario_telefone_canonico`). Se não achar, verifica
  //    se o remetente está na lista de "possíveis números" ativos (não
  //    marcados como `errado`) de algum imóvel da conta.
  const { data: imoveisPrincipais, error: erroImovel } = await supabase
    .from("imoveis")
    // `notas` entra pelo contexto bidirecional da classificação (passo 5):
    // esta leitura acontece ANTES de a nota desta mensagem ser gravada, então
    // traz exatamente a conversa que a resposta atual está continuando.
    .select(COLUNAS_IMOVEL_OPERACIONAL)
    .eq("user_id", userId)
    .eq("proprietario_telefone_canonico", mensagem.telefone)
    // Mais de um imóvel do mesmo proprietário é normal (investidor com vários).
    // O mais recentemente mexido é o da conversa em andamento.
    .order("updated_at", { ascending: false })
    .limit(2);
  if (erroImovel) {
    console.error("Webhook do WhatsApp: falha ao buscar o imóvel:", erroImovel.message);
    return Response.json({ ok: true });
  }

  let imoveis = imoveisPrincipais;
  let casouPorPossivelNumero = false;
  if (!imoveis || imoveis.length === 0) {
    // Fallback para possíveis números ativos (status <> 'errado'). Se a coluna
    // ainda não existir no banco (janela antes da migration), ignora sem erro.
    const { data: imoveisPossiveis, error: erroPossiveis } = await supabase
      .from("imoveis")
      .select(`${COLUNAS_IMOVEL_OPERACIONAL}, telefones_possiveis`)
      .eq("user_id", userId)
      .contains("telefones_possiveis_canonicos", [mensagem.telefone])
      .order("updated_at", { ascending: false })
      .limit(2);
    if (erroPossiveis) {
      console.log("Webhook do WhatsApp: busca por possíveis números indisponível:", erroPossiveis.message);
    } else if (imoveisPossiveis && imoveisPossiveis.length > 0) {
      imoveis = imoveisPossiveis;
      casouPorPossivelNumero = true;
    }
  }

  if (!imoveis || imoveis.length === 0) {
    // O caso mais comum de todos: não é proprietário. Nada de telefone no log.
    console.log(`Webhook do WhatsApp: sem imóvel para o remetente — descartado (tipo=${mensagem.tipo}).`);
    return Response.json({ ok: true });
  }

  // O casamento legado continua sendo calculado e continua sendo o
  // fallback de todo caso que o motor não resolve (ver
  // atribuirImovelOperacional). É também a porta: sem imóvel pelo telefone,
  // a mensagem já saiu acima.
  const casamentoLegado = imoveis as unknown as ImovelOperacional[];
  const itemPossivelCasado = casouPorPossivelNumero
    ? encontrarPossivelNumeroAtivo({ telefonesPossiveis: casamentoLegado[0].telefones_possiveis ?? [] }, mensagem.telefone)
    : null;
  const origemTelefoneNota = casouPorPossivelNumero
    ? {
        tipo: "possivel" as const,
        telefoneCanonico: mensagem.telefone,
        telefoneExibicao: itemPossivelCasado?.telefone ?? null,
      }
    : undefined;
  const rotuloLegado = casamentoLegado[0].codigo || casamentoLegado[0].id;
  // O instante de referência das janelas do motor, fixado na chegada.
  const recebidaEm = agoraISOComSegundos();

  // Uma saída `fromMe` é confirmação do integrador, inclusive quando o
  // corretor enviou pelo celular/WhatsApp Web fora do painel. Ela entra no
  // mesmo JSONB e termina aqui: transcrição, classificação, encerramento e
  // agenda são efeitos exclusivos de mensagens recebidas do proprietário.
  //
  // A mesma política de autoridade vale aqui: a saída fica no imóvel que
  // a atribuição escolheu, com o mesmo metadado de uma recebida.
  if (mensagem.direcao === "enviada") {
    const { imovel, atribuicao, registrarObservacao } = await atribuirImovelOperacional(
      supabase,
      userId,
      casamentoLegado,
      { telefone: mensagem.telefone, texto: mensagem.texto, recebidaEm, direcao: "enviada" },
    );
    const rotulo = imovel.codigo || imovel.id;
    // Grava uma vez por CONTA (Fase 1a-C2.1b.1): se a origem (painel/cron)
    // ou uma entrega anterior já gravou esta mensagem em qualquer imóvel,
    // não grava de novo. Quem desfaz um eco mal atribuído é só a origem.
    const historico = await registrarMensagemEnviadaDoWebhook(supabase, {
      imovelId: imovel.id,
      userId,
      mensagemId: mensagem.mensagemId,
      texto: mensagem.texto,
      data: agoraISOComSegundos(),
      origem: "webhook-evolution",
      tipo: mensagem.tipo,
      atribuicao,
    });
    registrarObservacao(historico.persistencia ?? "falha");
    if (historico.erro) {
      console.error("Webhook do WhatsApp: falha ao gravar mensagem enviada:", historico.erro);
      registrarEvento({
        userId,
        categoria: "webhook",
        nivel: "erro",
        evento: "historico-envio-falhou",
        detalhe: "webhook-evolution",
      });
    } else if (historico.persistencia !== "gravada") {
      console.log(`Webhook do WhatsApp: saída já registrada (${historico.persistencia}) — imóvel ${rotulo}, ignorada.`);
    }
    return Response.json({ ok: true });
  }

  /* 3.5. ÁUDIO VIRA TEXTO — e acontece AQUI, antes de tudo o que lê o texto.
     O proprietário responde por áudio o tempo todo: 43 das 149 respostas da
     carteira em 31/07/2026. Até aqui isso virava a nota `[áudio]`, ilegível no
     painel e invisível para a classificação da IA, para o encerramento
     automático e para o compromisso da agenda — os três passos abaixo liam um
     texto vazio.

     Transcrever antes de gravar a nota (e não depois, num `after()`) é o que
     faz o resto da rota enxergar o conteúdo real. O preço é ~1,1 s a mais na
     resposta — medido nos 43 áudios, com 2,7 s no pior caso. É seguro porque a
     demora, no limite, faz a Evolution reentregar o evento, e reentrega já
     esbarra na duplicata de `registrar_nota_whatsapp`. O oposto não é seguro:
     um "já aluguei" gravado em áudio não encerraria o registro.

     Falhar aqui é o comportamento de ANTES, não um erro: a nota sai `[áudio]`
     como sempre saiu. Por isso nada interrompe a rota. */
  if (ehAudio(mensagem.tipo) && !mensagem.texto.trim()) {
    const r = await transcreverAudio({
      serverUrl: process.env.EVOLUTION_SERVER_URL || "",
      instancia: mensagem.instancia,
      token: (dono.token as string) || "",
      mensagemId: mensagem.mensagemId,
      chaveOpenai: process.env.OPENAI_API_KEY || "",
      // Só para o gasto da transcrição ter dono no painel de admin. Sai
      // da instância, como todo o resto desta rota — nunca da requisição.
      userId,
    });
    if (r.ok) {
      mensagem = { ...mensagem, texto: r.texto };
      console.log(`Webhook do WhatsApp: áudio transcrito — imóvel ${rotuloLegado} (${r.texto.length} chars).`);
    } else {
      console.log(`Webhook do WhatsApp: áudio não transcrito (${r.falha}) — imóvel ${rotuloLegado}, segue como [áudio].`);
      // "aviso", não "erro": a nota sai como `[áudio]`, que é exatamente
      // o comportamento de antes desta feature existir. O que interessa
      // no painel é a REPETIÇÃO — uma falha é ruído, vinte são um
      // problema de chave ou de modelo.
      registrarEvento({
        userId,
        categoria: "webhook",
        nivel: "aviso",
        evento: "transcricao-falhou",
        detalhe: r.falha,
      });
    }
  }

  // 3.6. Qual imóvel recebe a resposta. Roda DEPOIS da transcrição de
  //      propósito: a referência explícita (N1) lê o texto, e o texto de um
  //      áudio só existe a partir daqui. Daqui para baixo `imovel` é o
  //      operacional: nota, tentativa, encerramento e agenda vão para ele.
  const { imovel, atribuicao, registrarObservacao, entradaPortao } = await atribuirImovelOperacional(
    supabase,
    userId,
    casamentoLegado,
    { telefone: mensagem.telefone, texto: mensagem.texto, recebidaEm, direcao: "recebida" },
  );
  const rotulo = imovel.codigo || imovel.id;
  const ambiguo =
    atribuicao.autoridade === "legado" && casamentoLegado.length > 1
      ? " (o proprietário tem mais de um imóvel; usando o mais recente)"
      : "";

  // 4. Grava a nota — uma vez por CONTA (Fase 1a-C2.1b.1). A função do
  //    banco pega o lock da mensagem, procura o id em todos os imóveis da
  //    conta e só então grava no imóvel operacional. Qualquer coisa que não
  //    seja `gravada` para aqui: é reentrega (no mesmo imóvel ou num imóvel
  //    que a atribuição de uma entrega anterior escolheu), e os efeitos
  //    abaixo já rodaram na primeira. Falha NÃO cai para a gravação por
  //    linha: isso reabriria a duplicação que esta função fecha.
  // Se casou por possível número em 2+ imóveis diferentes, trata como pendência
  // de atribuição para nunca aplicar efeito automático no imóvel errado.
  const pendenciaPossivelNumero = casouPorPossivelNumero && casamentoLegado.length > 1;
  const atribuicaoNota = pendenciaPossivelNumero
    ? {
        ...atribuicao,
        estado: "pendente" as const,
        candidatos: casamentoLegado.map((c) => c.id),
        nivel: "possivel-numero-empate",
      }
    : atribuicao;

  const { data: persistenciaBruta, error: erroNota } = await supabase.rpc("registrar_nota_whatsapp_conta", {
    p_user_id: userId,
    p_imovel_id: imovel.id,
    p_nota: {
      ...notaDaResposta(mensagem, agoraISOComSegundos()),
      atribuicao: atribuicaoNota,
      ...(origemTelefoneNota ? { origemTelefone: origemTelefoneNota } : {}),
    },
  });
  const persistencia = erroNota ? null : persistenciaContaValida(persistenciaBruta);
  registrarObservacao(persistencia ?? "falha");
  if (!persistencia) {
    console.error(
      "Webhook do WhatsApp: falha ao gravar a nota:",
      erroNota?.message ?? "resposta desconhecida da gravação",
    );
    return Response.json({ ok: true });
  }
  if (persistencia !== "gravada") {
    console.log(`Webhook do WhatsApp: mensagem já registrada (${persistencia}) — imóvel ${rotulo}, ignorada.`);
    return Response.json({ ok: true });
  }

  // Daqui para baixo é a área de efeitos. O portão (Fase 1a-C3-B) agora atua
  // na pendência de atribuição (`novo-pendente`): quando o proprietário tem 2+
  // imóveis plausíveis sem contexto inequívoco, a mensagem já ficou gravada no
  // histórico (com `atribuicao.estado = "pendente"` e os `candidatos`), mas os
  // quatro efeitos automáticos são barrados para nunca retirar, encerrar,
  // alterar tentativa ou agendar no imóvel errado por chute.
  const vereditoPortao = avaliarPortaoEfeitos(entradaPortao);
  const efeitosReais: Record<EfeitoPortao, EfeitoReal> = {
    followup: "nao-elegivel",
    tentativa: "nao-elegivel",
    encerramento: "nao-elegivel",
    agenda: "nao-elegivel",
  };

  if (vereditoPortao.pendencia || pendenciaPossivelNumero) {
    efeitosReais.followup = "barrado";
    efeitosReais.tentativa = "barrado";
    efeitosReais.encerramento = "barrado";
    efeitosReais.agenda = "barrado";
    console.log(
      `Webhook do WhatsApp: atribuição pendente (${atribuicao.candidatos.length} imóveis candidatos) — ` +
        `mensagem gravada em ${rotulo}, efeitos automáticos suprimidos pelo portão (C3-B).`,
    );
    registrarShadowPortao(userId, imovel.id, entradaPortao, efeitosReais);
    return Response.json({ ok: true });
  }

  // Uma resposta invalida somente os follow-ups internos que o próprio
  // Assistente criou para aguardar essa resposta. A RPC é idempotente pelo ID
  // do evento e nunca toca compromissos manuais ou mensagens programadas.
  efeitosReais.followup = await concluirFollowUpsQuePerderamSentido(
    supabase,
    userId,
    imovel.id,
    `${mensagem.instancia}:${mensagem.mensagemId}`,
    rotulo,
  );

  // 5. Interpreta a resposta. A IA lê o texto e sugere o desfecho — mas é
  //    SUGESTÃO: a tentativa continua marcada e o corretor confirma no nudge,
  //    agora com a resposta na frente e o provável já escolhido. Sem chave da
  //    OpenAI (ou em qualquer falha) `sugestao` vem null e o comportamento cai
  //    no anterior: fecha como "respondeu", que é o que dá para afirmar sem ler.
  //
  //    E ela lê a CONVERSA, não a frase. Cada mensagem do WhatsApp é um evento
  //    separado, então uma classificação por evento é uma classificação por
  //    pedaço de recado — no LD-110 (03/08/2026) o proprietário escreveu "Boa
  //    tarde", "Por hora, não tenho interesse" e "Já está em negociação para
  //    venda" em três mensagens, e nenhuma delas, sozinha, encerra o imóvel.
  //    O imóvel ficou em "Novo contato" com a recusa escrita no histórico.
  //    As anteriores saem das notas lidas no passo 3 — antes, portanto, de a
  //    desta mensagem ser gravada — e preservam quem falou. A última saída do
  //    CORRETOR é indispensável quando a resposta aponta para a pergunta ou
  //    para a data que ele acabou de propor. Marcador de mídia não desambigua
  //    nada e a nota de encerramento é fala do sistema.
  const hoje = todayISO();
  const anteriores = (imovel.notas || [])
    .filter((n) => ehNotaDeResposta(n) || ehNotaDeMensagemEnviada(n))
    .sort((a, b) => (a.data || "").localeCompare(b.data || ""))
    .map((n) => {
      const enviada = ehNotaDeMensagemEnviada(n);
      return {
        autor: enviada ? "corretor" as const : "proprietario" as const,
        texto: enviada ? corpoDaMensagemEnviada(n.texto) : corpoDaResposta(n.texto),
      };
    })
    .filter((n) => n.texto && !ehSoMidia(n.texto))
    .slice(-MAX_MENSAGENS_CONTEXTO);
  const sugestao = await classificarResposta(mensagem.texto, hoje, userId, anteriores);
  const fechamento = sugestao
    ? sugerirNaTentativaPendente(imovel.tentativas, sugestao, hoje)
    : fecharTentativaPendente(imovel.tentativas, hoje);

  /* NÃO HÁ RETURN AQUI, e a ausência dele é o conserto de um bug real.
     Antes, "sem tentativa pendente" encerrava a requisição — e levava junto o
     encerramento automático (passo 6) e o compromisso da agenda (passo 7), que
     não dependem de tentativa nenhuma: dependem do que o proprietário
     ESCREVEU. Estavam atrás de uma porta que não era deles.

     Não ter tentativa pendente é comum e não diz nada sobre a conversa:
     - o registro automático de envio nasceu DEPOIS de boa parte dos contatos,
       então imóvel antigo simplesmente não tem tentativa;
     - as tentativas de backfill e as anotadas à mão não levam
       `aguardandoResultado` de propósito (são afirmação, não palpite);
     - e passados DIAS_COBRANCA_RESULTADO dias o palpite deixa de ser cobrado.

     Medido em 28/07/2026: dos 14 imóveis que já haviam respondido, 2 não
     tinham tentativa alguma e somavam 65 das 110 respostas — o LD-156 sozinho
     tinha 64. Todas passaram por aqui e saíram no return, com a chamada da IA
     já paga na linha acima. O caso que abriu a investigação foi o LD-123, em
     que o proprietário marcou hora por escrito e nada foi para a agenda; o
     efeito mais grave, porém, era outro: um "já aluguei" nesses imóveis não
     encerrava o registro. */
  if (fechamento) {
    // Update PARCIAL da coluna: nunca a linha inteira. O upsert do app grava
    // todas as colunas jsonb de uma vez, e usá-lo aqui apagaria uma nota que o
    // corretor tivesse acabado de escrever na tela.
    const { error: erroTentativa } = await supabase
      .from("imoveis")
      .update({ tentativas: fechamento.tentativas })
      .eq("id", imovel.id)
      .eq("user_id", userId);
    efeitosReais.tentativa = erroTentativa ? "falhou" : "executado-sem-confirmacao";
    if (erroTentativa) {
      // A nota já está gravada; perder só o fechamento é degradação aceitável
      // (o nudge volta a cobrar), e não vale desfazer o que deu certo — nem
      // parar aqui, pela mesma razão do bloco acima.
      console.error("Webhook do WhatsApp: nota gravada, mas falhou ao fechar a tentativa:", erroTentativa.message);
    }
  } else {
    console.log(
      `Webhook do WhatsApp: nota gravada — imóvel ${rotulo}, sem tentativa pendente${ambiguo}; ` +
        `segue para encerramento e agenda.`,
    );
  }

  // 6. Encerra (lead) ou retira da carteira (imóvel já captado — Fase C4)
  //    quando a resposta não deixou nada a fazer ("já aluguei", exclusividade
  //    vigente explícita, indisponibilidade terminal). Outra imobiliária sem
  //    exclusividade não dispara. É a ÚNICA coisa aqui que a IA muda sem
  //    confirmação, e o que a segura é o motivo vir de lista fechada — ver
  //    encerramentoPorResposta. Nunca vira "Locado": alugado por conta própria
  //    não é ganho da imobiliária.
  const hojeBrasilia = dataOperacionalDeTimestamp(agoraTimestamp()) || hoje;
  let encerramento = encerramentoPorResposta(
    { status: imovel.status, statusHistory: imovel.status_history, retirado: imovel.retirado, arquivado: imovel.arquivado },
    sugestao?.motivoPerda,
    hoje,
    { textoMensagem: mensagem.texto, hojeBrasilia },
  );
  // Motivo de perda presente e nenhum encerramento: foi a trava do imóvel
  // terminal ou retirado que impediu, não a falta de gatilho.
  if (!encerramento && sugestao?.motivoPerda) efeitosReais.encerramento = "barrado";
  if (encerramento) {
    // A condição "não retirado" vai NA escrita, não só na leitura acima: se
    // o imóvel foi retirado entre as duas, o UPDATE não casa linha nenhuma e
    // nem encerramento nem retirada automática sobrescrevem o dado manual. As
    // linhas devolvidas provam se aplicou. `not is true` é a mesma régua do
    // guard (`retirado === true`): false e um eventual null contam como não
    // retirado.
    const dadosAtualizacao =
      encerramento.acao === "retirar"
        ? {
            retirado: true,
            retirado_em: encerramento.retiradoEm,
            retirado_motivo: encerramento.retiradoMotivo,
            retirado_observacao: encerramento.retiradoObservacao,
          }
        : {
            status: encerramento.status,
            status_history: encerramento.statusHistory,
            motivo_perda: encerramento.motivoPerda,
            motivo_perda_outro: null,
          };
    const { data: encerrados, error: erroStatus } = await supabase
      .from("imoveis")
      .update(dadosAtualizacao)
      .eq("id", imovel.id)
      .eq("user_id", userId)
      .not("retirado", "is", true)
      .select("id");
    if (erroStatus) {
      efeitosReais.encerramento = "falhou";
      console.error(
        encerramento.acao === "retirar"
          ? "Webhook do WhatsApp: falha ao retirar o imóvel da carteira:"
          : "Webhook do WhatsApp: falha ao encerrar o imóvel:",
        erroStatus.message,
      );
    } else if (!Array.isArray(encerrados) || encerrados.length === 0) {
      // Retirado no meio do caminho: nada foi gravado, e a resposta segue
      // como a de um imóvel que não foi encerrado (mesmo caminho do guard).
      efeitosReais.encerramento = "nao-aplicado";
      console.log(`Webhook do WhatsApp: imóvel ${rotulo} não atualizado: retirado durante o processamento.`);
      encerramento = null;
    } else {
      efeitosReais.encerramento = "aplicado-confirmado";
      const envG = ambienteGoogle();
      if (envG) {
        after(async () => {
          await removerEventosGoogleDeImoveisEncerrados(envG, supabase, userId, [imovel.id]);
        });
      }
      // Deixa na tela por que o estado mudou. Sem isto a explicação existiria
      // só no log do servidor, que o corretor não lê.
      await supabase.rpc("registrar_nota_whatsapp", {
        p_imovel_id: imovel.id,
        p_user_id: userId,
        p_nota: notaDoEncerramento(mensagem.mensagemId, encerramento, agoraISOComHora()),
      });
      if (encerramento.acao === "retirar") {
        console.log(
          `Webhook do WhatsApp: imóvel ${rotulo} retirado da carteira automaticamente — ` +
            `${encerramento.retiradoMotivo} (lido da resposta).`,
        );
      } else {
        console.log(
          `Webhook do WhatsApp: imóvel ${rotulo} encerrado como ${encerramento.status} — ` +
            `${encerramento.motivoPerda} (lido da resposta).`,
        );
      }
      // A agenda nem roda quando o imóvel acabou de ser encerrado ou retirado:
      // fica `nao-elegivel`, como era.
      registrarShadowPortao(userId, imovel.id, entradaPortao, efeitosReais);
      return Response.json({ ok: true });
    }
  }

  // 7. Agenda inteligente: "pode ser quinta às 10h" É um compromisso. Só roda
  //    quando o imóvel NÃO foi encerrado — marcar retorno para quem acabou de
  //    dizer que já alugou é cobrar uma conversa que terminou.
  // No título do compromisso o endereço serve melhor que o id: `rotulo` cai
  // no id quando o imóvel não tem código, e "Visita — 3f7a…" não diz nada na
  // lista da agenda.
  const rotuloVisivel = imovel.codigo?.trim() || imovel.endereco?.trim() || rotulo;
  const visitaConfirmada = compromissoDaConfirmacaoDeVisita(
    imovel.notas,
    mensagem.texto,
    rotuloVisivel,
    hoje,
  );
  const compromisso = encerramento
    ? null
    : visitaConfirmada ||
      compromissoDaResposta(sugestao, rotuloVisivel, hoje) ||
      compromissoDePrazoExplicito(
        mensagem.texto,
        anteriores.filter((item) => item.autor === "proprietario").map((item) => item.texto),
        rotuloVisivel,
        hoje,
      );
  if (compromisso) {
    // Trava contra a rajada: no WhatsApp as pessoas mandam três mensagens
    // curtas ("pode quinta", "às 10h", "combinado"), e cada uma passaria por
    // aqui com a mesma data. A reentrega do MESMO evento já parou lá em cima
    // (registrar_nota_whatsapp); esta trava é para eventos diferentes que
    // marcam o mesmo dia — um compromisso pendente por imóvel/dia basta.
    const { data: jaTem, error: erroBusca } = await supabase
      .from("agenda")
      .select("id, hora")
      .eq("user_id", userId)
      .eq("imovel_id", imovel.id)
      .eq("date", compromisso.data)
      .eq("done", false)
      .limit(1);

    if (erroBusca) {
      efeitosReais.agenda = "falhou";
      console.error("Webhook do WhatsApp: falha ao checar a agenda:", erroBusca.message);
    } else if (jaTem && jaTem.length > 0) {
      const existente = jaTem[0] as { id: string; hora: string | null };
      const horaNova = horaParaAtualizarCompromisso(existente.hora, compromisso.hora);
      if (!horaNova) {
        efeitosReais.agenda = "nao-aplicado";
        console.log(`Webhook do WhatsApp: imóvel ${rotulo} já tem compromisso em ${compromisso.data}.`);
      } else {
        // A service role ignora RLS: id, user_id E imóvel ficam presos à linha
        // descoberta dentro desta mesma carteira antes de qualquer atualização.
        const { error: erroHora } = await supabase
          .from("agenda")
          .update({ hora: horaNova })
          .eq("id", existente.id)
          .eq("user_id", userId)
          .eq("imovel_id", imovel.id);
        efeitosReais.agenda = erroHora ? "falhou" : "executado-sem-confirmacao";
        if (erroHora) {
          console.error("Webhook do WhatsApp: falha ao completar o horário da visita:", erroHora.message);
        } else {
          console.log(
            `Webhook do WhatsApp: horário do compromisso atualizado — ${compromisso.data} às ${horaNova} ` +
              `para o imóvel ${rotulo}.`,
          );
          // Se o evento já era de dia inteiro no Google, o mesmo espelho faz
          // PATCH e o transforma em compromisso com hora.
          espelharCompromissoDoWebhook(supabase, userId, existente.id, rotulo);
        }
      }
    } else {
      const agendaId = crypto.randomUUID();
      const { error: erroAgenda } = await supabase.from("agenda").insert({
        id: agendaId,
        user_id: userId,
        title: compromisso.titulo,
        type: compromisso.tipo,
        date: compromisso.data,
        hora: compromisso.hora,
        imovel_id: imovel.id,
        notes: compromisso.notas,
        done: false,
        is_verificacao_disponibilidade: false,
        origin: "evento_whatsapp",
        reason_code: visitaConfirmada
          ? "visita_confirmada_pelo_proprietario"
          : "prazo_combinado_na_resposta",
      });
      efeitosReais.agenda = erroAgenda ? "falhou" : "executado-sem-confirmacao";
      if (erroAgenda) {
        // A nota e a tentativa já estão gravadas; perder só o compromisso é
        // degradação aceitável — a data segue visível na sugestão da IA.
        console.error("Webhook do WhatsApp: falha ao criar o compromisso:", erroAgenda.message);
      } else {
        console.log(
          `Webhook do WhatsApp: compromisso criado — ${compromisso.tipo} em ${compromisso.data}` +
            `${compromisso.hora ? ` às ${compromisso.hora}` : ""} para o imóvel ${rotulo}.`,
        );
        // E leva para o Google Agenda, que é onde o lembrete toca. Este é o
        // compromisso mais valioso que o app cria — hora que o PRÓPRIO
        // proprietário combinou por escrito — e era o único que nunca chegava
        // lá: `espelharNoGoogle` vive em `mutacoes.ts`, que roda no browser, e
        // aqui não há browser nenhum.
        espelharCompromissoDoWebhook(supabase, userId, agendaId, rotulo);
      }
    }
  }

  console.log(
    `Webhook do WhatsApp: resposta registrada — imóvel ${rotulo}, ` +
      (fechamento
        ? `tentativa marcada como "${fechamento.fechada.resultado}"` +
          `${sugestao ? " (sugestão da IA, aguardando confirmação)" : ""}`
        : "sem tentativa a marcar") +
      `${ambiguo}.`,
  );
  registrarShadowPortao(userId, imovel.id, entradaPortao, efeitosReais);
  // Sempre 200 para quem se autenticou. Webhook que responde erro é webhook
  // reentregue em loop — e, em algumas versões da Evolution, desativado depois
  // de tantas falhas.
  return Response.json({ ok: true });
}
