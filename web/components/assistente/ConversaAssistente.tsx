"use client";

import { type FormEvent, useEffect, useRef, useState } from "react";
import AcaoAssistenteCard from "./AcaoAssistenteCard";
import AcoesRapidasAssistente from "./AcoesRapidasAssistente";
import ManualCapacidadesAssistente from "./ManualCapacidadesAssistente";
import ConfiguracaoAnaliseAprofundada from "./ConfiguracaoAnaliseAprofundada";
import RespostaEstruturada from "./RespostaEstruturada";
import TextoMarkdownSeguro from "./TextoMarkdownSeguro";
import { useEstadoAssistente } from "./AssistenteProvider";
import { useContextoAssistenteAtual } from "./useContextoAssistenteAtual";
import styles from "./Assistente.module.css";

export default function ConversaAssistente({ ocultarAtalhosChat = false }: { ocultarAtalhosChat?: boolean } = {}) {
  const [manualAberto, setManualAberto] = useState(false);
  const [analiseAberta, setAnaliseAberta] = useState(false);
  const {
    mensagens,
    texto,
    carregando,
    processandoAcaoId,
    setTexto,
    enviar,
    confirmarAcao,
    cancelarAcao,
  } = useEstadoAssistente();
  const { contexto } = useContextoAssistenteAtual();
  const fim = useRef<HTMLDivElement>(null);

  useEffect(() => {
    fim.current?.scrollIntoView({ behavior: "smooth" });
  }, [mensagens, carregando]);

  function enviarFormulario(event: FormEvent) {
    event.preventDefault();
    void enviar(contexto);
  }

  return (
    <>
      <div className={styles.ajudaCapacidades}>
        <button
          type="button"
          className={analiseAberta ? styles.ajudaAtiva : undefined}
          onClick={() => { setAnaliseAberta((aberta) => !aberta); setManualAberto(false); }}
          aria-expanded={analiseAberta}
          aria-controls="configuracao-analise-aprofundada"
        >
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
            <circle cx="11" cy="11" r="7" />
            <path d="M21 21l-4.35-4.35" />
          </svg>
          Análise aprofundada
        </button>
        <button
          type="button"
          className={manualAberto ? styles.ajudaAtiva : undefined}
          onClick={() => { setManualAberto((aberto) => !aberto); setAnaliseAberta(false); }}
          aria-expanded={manualAberto}
          aria-controls="manual-capacidades"
        >
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
            <circle cx="12" cy="12" r="9" />
            <path d="M9.5 9.5a2.5 2.5 0 0 1 5 0c0 1.5-2.5 2-2.5 3.5" />
            <path d="M12 17h.01" />
          </svg>
          {manualAberto ? "Voltar à conversa" : "O que posso fazer?"}
        </button>
      </div>
      {manualAberto ? (
        <div className={styles.manualArea} id="manual-capacidades">
          <ManualCapacidadesAssistente aoFechar={() => setManualAberto(false)} />
        </div>
      ) : analiseAberta ? (
        <div className={styles.manualArea} id="configuracao-analise-aprofundada">
          <ConfiguracaoAnaliseAprofundada aoFechar={() => setAnaliseAberta(false)} />
        </div>
      ) : (
        <>
          <div className={styles.mensagens} aria-live="polite">
            {mensagens.map((mensagem) => (
              <article
                className={`${styles.mensagem} ${mensagem.papel === "usuario" ? styles.usuario : styles.assistente}`}
                key={mensagem.id}
              >
                {mensagem.papel === "assistente" && (
                  <span className={styles.mensagemAutor}>Assistente</span>
                )}
                {mensagem.papel === "assistente"
                  ? <TextoMarkdownSeguro texto={mensagem.texto} />
                  : <p>{mensagem.texto}</p>}
                {mensagem.blocos && <RespostaEstruturada blocos={mensagem.blocos} />}
                {mensagem.acao && (
                  <AcaoAssistenteCard
                    acao={mensagem.acao}
                    processando={processandoAcaoId === mensagem.acao.id}
                    aoConfirmar={() => void confirmarAcao(mensagem.id, mensagem.acao!.id)}
                    aoCancelar={() => void cancelarAcao(mensagem.id, mensagem.acao!.id)}
                  />
                )}
              </article>
            ))}
            {carregando && (
              <div className={styles.digitando} role="status">
                <span className={styles.digitandoPontos} aria-hidden="true">
                  <i />
                  <i />
                  <i />
                </span>
                Consultando dados com segurança…
              </div>
            )}
            <div ref={fim} />
          </div>
          {!ocultarAtalhosChat && <AcoesRapidasAssistente />}
          <form className={styles.formulario} onSubmit={enviarFormulario}>
            <div className={styles.composer}>
              <textarea
                value={texto}
                onChange={(evento) => setTexto(evento.target.value)}
                onKeyDown={(evento) => {
                  if (evento.key === "Enter" && !evento.shiftKey) {
                    evento.preventDefault();
                    evento.currentTarget.form?.requestSubmit();
                  }
                }}
                placeholder="Pergunte sobre sua carteira, peça uma avaliação rápida ou uma ação…"
                aria-label="Pergunta ao Assistente"
                rows={2}
                maxLength={4000}
                disabled={carregando}
              />
              <button type="submit" disabled={carregando || !texto.trim()} aria-label="Enviar pergunta">
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                  <path d="M5 12h14" />
                  <path d="M13 5l7 7-7 7" />
                </svg>
              </button>
            </div>
          </form>
          <small className={styles.rodape}>Enter envia · Shift+Enter nova linha · Histórico apenas nesta sessão</small>
        </>
      )}
    </>
  );
}
