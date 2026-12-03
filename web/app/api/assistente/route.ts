import { after, NextResponse } from "next/server";
import { randomUUID } from "node:crypto";
import { clienteDoChamador, podeUsarIa, tokenDaRequisicao } from "@/lib/servidor/iaAcesso";
import { normalizarPedidoAssistente, responderComAssistente } from "@/lib/servidor/assistente/orquestrador";
import {
  cancelarAcaoAssistente,
  confirmarAcaoAssistente,
  prepararAgendamentoVisita,
} from "@/lib/servidor/assistente/acoes";
import { acaoPendenteMaisRecente, classificarDecisaoTextual, textoResultadoConfirmacao } from "@/lib/assistente/confirmacao";
import { respostaSobreCapacidades } from "@/lib/assistente/capacidades";
import { metadadosExecucaoIa } from "@/lib/ia/observabilidade";
import { registrarEvento } from "@/lib/servidor/registro";
import { admin, ambiente } from "@/app/api/google/_comum";
import { espelharCompromisso, removerEventosGoogleDeImoveisEncerrados } from "@/app/api/google/_espelho";
import type { AcaoAssistente, MensagemAssistente, RespostaAssistente } from "@/lib/assistente/tipos";
import { chamadaOpenAIRealAutorizada } from "@/lib/servidor/openai-real";
import {
  ErroAnaliseAprofundada,
  executarAnaliseAprofundada,
  normalizarPedidoAnaliseAprofundada,
} from "@/lib/servidor/assistente/analiseAprofundada";

export const runtime = "nodejs";

function falha(erro: string, status: number, codigo: string) {
  return NextResponse.json<RespostaAssistente>({ ok: false, erro, codigo }, { status });
}

/** O que vai para o log quando o Assistente falha (IA-M1c-D2). O catch
    recebe falhas do provedor, das ferramentas, do Supabase e da própria
    aplicação, então nenhum contexto de `sanitizarErroExterno` serve (cada
    um fixa o provedor). Nada do erro é lido: nem mensagem, nem stack, nem
    corpo, nem cabeçalhos. Quem diz que foi o provedor é o evento
    `ia-chamada-falhou`. */
function falhaParaLog(operacao: "assistente-chat" | "analise-aprofundada") {
  return { operacao, codigo: "falha_ia" };
}

function respostaAcao(texto: string, acao: AcaoAssistente) {
  const mensagem: MensagemAssistente = {
    id: randomUUID(),
    papel: "assistente",
    texto,
    acao,
  };
  return NextResponse.json<RespostaAssistente>({ ok: true, mensagem, modelo: "operacao-tipificada" });
}

function respostaOperacional(texto: string, modelo = "operacao-tipificada") {
  const mensagem: MensagemAssistente = { id: randomUUID(), papel: "assistente", texto };
  return NextResponse.json<RespostaAssistente>({ ok: true, mensagem, modelo });
}

function registrarAcao(
  userId: string,
  evento: string,
  acao: AcaoAssistente,
  resultado: "sugerido" | "respondido" | "bloqueado" | "erro",
  motivo: string,
) {
  const ehLoteImoveis =
    acao.tipo === "alterar_status_sem_resposta_em_lote"
    || acao.tipo === "arquivar_leads_em_lote"
    || acao.tipo === "reativar_leads_em_lote";
  const idsImoveis = ehLoteImoveis
    ? acao.entidade.imoveis.map((imovel) => imovel.id)
    : [acao.entidade.imovelId];
  const agendaId = ehLoteImoveis
    || acao.tipo === "registrar_tentativa"
    || acao.tipo === "retirar_imovel_da_carteira"
    || acao.tipo === "registrar_nota_imovel"
    || acao.tipo === "atualizar_valor_aluguel"
    ? null
    : acao.resultado?.agendaId;
  registrarEvento({
    userId,
    categoria: "ia",
    nivel: resultado === "erro" ? "erro" : "info",
    evento,
    detalhe: JSON.stringify(metadadosExecucaoIa({
      operacao: acao.tipo,
      entidadesUtilizadas: [acao.id, ...idsImoveis, agendaId],
      fontesDeDados: [
        "assistente_acoes",
        ...(acao.tipo === "alterar_status_sem_resposta_em_lote"
          ? ["imoveis", "status_history"]
          : acao.tipo === "arquivar_leads_em_lote" || acao.tipo === "reativar_leads_em_lote" || acao.tipo === "retirar_imovel_da_carteira"
            ? ["imoveis"]
            : acao.tipo === "registrar_tentativa" ? ["imoveis", "tentativas"] : ["agenda"]),
        ...(!ehLoteImoveis && acao.entidade.imovelId ? ["imoveis"] : []),
      ],
      validacoesAplicadas: [
        "usuario-autenticado",
        "permissao-ia",
        "acao-user-scoped",
        "sessao-da-conversa",
        "payload-congelado",
        ...(ehLoteImoveis ? ["elegibilidade-revalidada-na-confirmacao"] : []),
        ...(acao.tipo === "registrar_tentativa" || acao.tipo === "retirar_imovel_da_carteira" ? ["imovel-revalidado-na-confirmacao"] : []),
        ...(acao.nivelAutonomia === "low" ? ["politica-baixo-risco"] : []),
      ],
      resultado,
      motivo,
    })),
  });
}

function espelharCompromissoDepois(userId: string, agendaId: string): void {
  const env = ambiente();
  if (!env) return;
  after(async () => {
    const resultado = await espelharCompromisso(env, admin(env), userId, agendaId);
    if (!resultado.ok && resultado.falha !== "sem-conexao-google" && resultado.falha !== "nao-configurado") {
      console.warn("Assistente: não foi possível espelhar o compromisso no Google Agenda —", resultado.falha);
    }
  });
}

function removerEventosEncerradosDepois(userId: string, imovelIds: readonly string[]): void {
  const env = ambiente();
  if (!env || imovelIds.length === 0) return;
  after(async () => {
    await removerEventosGoogleDeImoveisEncerrados(env, admin(env), userId, imovelIds);
  });
}

export async function POST(request: Request) {
  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!supabaseUrl || !anonKey) return falha("Assistente indisponível neste ambiente.", 503, "indisponivel");
  const token = tokenDaRequisicao(request);
  if (!token) return falha("Sessao nao encontrada.", 401, "nao_autenticado");
  const supabase = clienteDoChamador(supabaseUrl, anonKey, token);
  const { data: auth, error: authError } = await supabase.auth.getUser();
  if (authError || !auth.user) return falha("Sessao invalida ou expirada.", 401, "nao_autenticado");
  if (!(await podeUsarIa(supabase, auth.user.id))) return falha("Sua conta nao tem acesso ao assistente.", 403, "sem_permissao");
  let corpo: unknown;
  try { corpo = await request.json(); } catch { return falha("Requisição inválida.", 400, "pedido_invalido"); }
  const bruto = corpo && typeof corpo === "object" ? corpo as Record<string, unknown> : {};

  if (bruto.tipo === "analise_aprofundada") {
    const pedido = normalizarPedidoAnaliseAprofundada(corpo);
    if (!pedido) return falha("Selecione um imóvel válido para analisar.", 400, "pedido_invalido");
    if (!process.env.OPENAI_API_KEY || !chamadaOpenAIRealAutorizada()) {
      return falha("Assistente indisponível neste ambiente.", 503, "indisponivel");
    }
    try {
      const resposta = await executarAnaliseAprofundada(pedido, supabase, auth.user.id, request.signal);
      return NextResponse.json<RespostaAssistente>({ ok: true, ...resposta });
    } catch (error) {
      if (error instanceof ErroAnaliseAprofundada) {
        return falha(error.message, error.status, error.codigo);
      }
      console.error("Assistente: falha na análise aprofundada:", falhaParaLog("analise-aprofundada"));
      return falha("Não foi possível concluir a análise agora.", 502, "falha_ia");
    }
  }

  if (bruto.tipo === "preparar_acao") {
    const parametros = bruto.parametros && typeof bruto.parametros === "object"
      ? bruto.parametros as Record<string, unknown>
      : {};
    if (bruto.acao !== "agendar_visita") return falha("Ação não disponível.", 400, "acao_indisponivel");
    const resultado = await prepararAgendamentoVisita(supabase, {
      imovelId: typeof parametros.imovelId === "string" ? parametros.imovelId : "",
      data: typeof parametros.data === "string" ? parametros.data : "",
      hora: typeof parametros.hora === "string" ? parametros.hora : "",
      sessaoId: typeof bruto.sessaoId === "string" ? bruto.sessaoId : "",
    });
    if (!resultado.ok) return falha(resultado.erro, 400, resultado.codigo);
    registrarAcao(auth.user.id, "ia-assistente-acao-preparada", resultado.acao, "sugerido", "aguardando-confirmacao");
    return respostaAcao("Preparei a visita. Revise os dados abaixo e confirme somente se estiver tudo certo.", resultado.acao);
  }

  if (bruto.tipo === "confirmar_acao") {
    const resultado = await confirmarAcaoAssistente(
      supabase,
      typeof bruto.acaoId === "string" ? bruto.acaoId : "",
      typeof bruto.sessaoId === "string" ? bruto.sessaoId : "",
    );
    if (!resultado.ok) return falha(resultado.erro, 400, resultado.codigo);
    const sucesso = resultado.acao.estado === "succeeded";
    registrarAcao(
      auth.user.id,
      sucesso ? "ia-assistente-acao-executada" : "ia-assistente-acao-bloqueada",
      resultado.acao,
      sucesso ? "respondido" : resultado.acao.estado === "failed" ? "erro" : "bloqueado",
      resultado.repetida ? "execucao-ja-concluida" : resultado.acao.estado,
    );
    if (sucesso && resultado.acao.tipo === "arquivar_leads_em_lote" && resultado.acao.resultado?.arquivados.length && !resultado.repetida) {
      removerEventosEncerradosDepois(auth.user.id, resultado.acao.resultado.arquivados.map((item) => item.id));
    }
    if (sucesso && resultado.acao.tipo === "retirar_imovel_da_carteira" && resultado.acao.resultado?.imovelId && !resultado.repetida) {
      removerEventosEncerradosDepois(auth.user.id, [resultado.acao.resultado.imovelId]);
    }
    if (sucesso && resultado.acao.tipo !== "alterar_status_sem_resposta_em_lote" && resultado.acao.tipo !== "arquivar_leads_em_lote" && resultado.acao.tipo !== "reativar_leads_em_lote" && resultado.acao.tipo !== "retirar_imovel_da_carteira" && resultado.acao.tipo !== "registrar_nota_imovel" && resultado.acao.tipo !== "atualizar_valor_aluguel" && resultado.acao.tipo !== "registrar_tentativa" && resultado.acao.resultado?.agendaId && !resultado.repetida) {
      espelharCompromissoDepois(auth.user.id, resultado.acao.resultado.agendaId);
    }
    return respostaAcao(textoResultadoConfirmacao(resultado.acao), resultado.acao);
  }

  if (bruto.tipo === "cancelar_acao") {
    const resultado = await cancelarAcaoAssistente(
      supabase,
      typeof bruto.acaoId === "string" ? bruto.acaoId : "",
      typeof bruto.sessaoId === "string" ? bruto.sessaoId : "",
    );
    if (!resultado.ok) return falha(resultado.erro, 400, resultado.codigo);
    registrarAcao(auth.user.id, "ia-assistente-acao-cancelada", resultado.acao, "bloqueado", resultado.acao.estado);
    return respostaAcao(textoResultadoConfirmacao(resultado.acao), resultado.acao);
  }

  const pedido = normalizarPedidoAssistente(corpo);
  if (!pedido) return falha("Escreva uma pergunta valida.", 400, "pedido_invalido");
  const decisao = classificarDecisaoTextual(pedido.mensagem);
  if (decisao) {
    const acao = acaoPendenteMaisRecente(pedido.historico);
    if (!acao || !pedido.sessaoId) return respostaOperacional("Não há uma ação aguardando confirmação nesta conversa.");
    const resultado = decisao === "confirmar"
      ? await confirmarAcaoAssistente(supabase, acao.id, pedido.sessaoId)
      : await cancelarAcaoAssistente(supabase, acao.id, pedido.sessaoId);
    if (!resultado.ok) return falha(resultado.erro, 400, resultado.codigo);
    const sucesso = resultado.acao.estado === "succeeded";
    registrarAcao(
      auth.user.id,
      decisao === "cancelar"
        ? "ia-assistente-acao-cancelada"
        : sucesso ? "ia-assistente-acao-executada" : "ia-assistente-acao-bloqueada",
      resultado.acao,
      sucesso ? "respondido" : resultado.acao.estado === "failed" ? "erro" : "bloqueado",
      resultado.repetida ? "execucao-ja-concluida" : resultado.acao.estado,
    );
    if (sucesso && resultado.acao.tipo === "arquivar_leads_em_lote" && resultado.acao.resultado?.arquivados.length && !resultado.repetida) {
      removerEventosEncerradosDepois(auth.user.id, resultado.acao.resultado.arquivados.map((item) => item.id));
    }
    if (sucesso && resultado.acao.tipo === "retirar_imovel_da_carteira" && resultado.acao.resultado?.imovelId && !resultado.repetida) {
      removerEventosEncerradosDepois(auth.user.id, [resultado.acao.resultado.imovelId]);
    }
    if (sucesso && resultado.acao.tipo !== "alterar_status_sem_resposta_em_lote" && resultado.acao.tipo !== "arquivar_leads_em_lote" && resultado.acao.tipo !== "reativar_leads_em_lote" && resultado.acao.tipo !== "retirar_imovel_da_carteira" && resultado.acao.tipo !== "registrar_nota_imovel" && resultado.acao.tipo !== "atualizar_valor_aluguel" && resultado.acao.tipo !== "registrar_tentativa" && resultado.acao.resultado?.agendaId && !resultado.repetida) {
      espelharCompromissoDepois(auth.user.id, resultado.acao.resultado.agendaId);
    }
    return respostaAcao(textoResultadoConfirmacao(resultado.acao), resultado.acao);
  }
  const orientacaoCapacidades = respostaSobreCapacidades(pedido.mensagem, { podeUsarIa: true });
  if (orientacaoCapacidades) return respostaOperacional(orientacaoCapacidades, "catalogo-capacidades");
  if (!process.env.OPENAI_API_KEY || !chamadaOpenAIRealAutorizada()) {
    return falha("Assistente indisponível neste ambiente.", 503, "indisponivel");
  }
  try {
    const resposta = await responderComAssistente(pedido, supabase, auth.user.id);
    const acao = resposta.mensagem.acao;
    if (acao?.estado === "ready_for_confirmation") {
      registrarAcao(auth.user.id, "ia-assistente-acao-preparada", acao, "sugerido", "aguardando-confirmacao");
    } else if (acao?.estado === "succeeded") {
      registrarAcao(auth.user.id, "ia-assistente-acao-executada", acao, "respondido", acao.motivo.codigo);
      if (acao.tipo !== "alterar_status_sem_resposta_em_lote" && acao.tipo !== "arquivar_leads_em_lote" && acao.tipo !== "reativar_leads_em_lote" && acao.tipo !== "retirar_imovel_da_carteira" && acao.tipo !== "registrar_nota_imovel" && acao.tipo !== "atualizar_valor_aluguel" && acao.tipo !== "registrar_tentativa" && acao.resultado?.agendaId) {
        espelharCompromissoDepois(auth.user.id, acao.resultado.agendaId);
      }
    }
    return NextResponse.json<RespostaAssistente>({ ok: true, ...resposta });
  } catch {
    console.error("Assistente: falha ao responder:", falhaParaLog("assistente-chat"));
    return falha("Nao foi possivel consultar o assistente agora.", 502, "falha_ia");
  }
}
