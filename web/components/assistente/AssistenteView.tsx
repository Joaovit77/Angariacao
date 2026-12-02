"use client";

import { useAppStore } from "@/lib/store";
import { useAssistenteFlutuanteAtivo } from "@/lib/assistente/preferenciaFlutuante";
import ConversaAssistente from "./ConversaAssistente";
import AcoesRapidasAssistente from "./AcoesRapidasAssistente";
import { useEstadoAssistente } from "./AssistenteProvider";
import styles from "./Assistente.module.css";

export default function AssistenteView() {
  const permitido = useAppStore((estado) => estado.iaDisponivel);
  const [flutuanteAtivo, definirFlutuanteAtivo] = useAssistenteFlutuanteAtivo();
  const { limparConversa } = useEstadoAssistente();

  return (
    <>
      <div className="page-head">
        <div>
          <p className="page-sub">Consulte sua operação e execute ações com controles claros</p>
        </div>
        {permitido && (
          <button type="button" className="btn btn-ghost btn-sm" onClick={limparConversa}>
            Limpar conversa
          </button>
        )}
      </div>

      {!permitido ? (
        <section className={styles.indisponivel} role="status">
          <strong>Assistente indisponível</strong>
          <p>Esta conta não tem permissão para usar os recursos de IA.</p>
        </section>
      ) : (
        <>
          <div className={styles.paginaLayout}>
            <section className={styles.paginaPainel} aria-label="Conversa com o Assistente">
              <header className={styles.paginaCabecalho}>
                <span className={styles.paginaMarca} aria-hidden="true">
                  <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
                    <path d="M12 3l1.9 5.8L20 11l-6.1 2.2L12 19l-1.9-5.8L4 11l6.1-2.2L12 3z" />
                  </svg>
                </span>
                <span className={styles.paginaCabecalhoTexto}>
                  <strong>Assistente Angario</strong>
                  <small>Consultas da carteira, avaliações rápidas e ações controladas</small>
                </span>
                <span className={styles.statusOnline}>
                  <span className={styles.statusPonto} aria-hidden="true" />
                  Ativo
                </span>
              </header>
              <ConversaAssistente ocultarAtalhosChat />
            </section>

            <div className={styles.paginaLateral}>
              <AcoesRapidasAssistente modo="lateral" />
              <aside className={styles.comoFunciona} aria-labelledby="como-funciona-assistente">
                <h2 id="como-funciona-assistente">Como funciona</h2>
                <ol>
                  <li><span>1</span><p><strong>A IA entende o pedido</strong><small>Você fala em linguagem natural ou usa o menu.</small></p></li>
                  <li><span>2</span><p><strong>Monta a ação com segurança</strong><small>O backend valida e congela os dados.</small></p></li>
                  <li><span>3</span><p><strong>Aplica o controle da ação</strong><small>O manual mostra o que é direto, confirmado ou automático.</small></p></li>
                </ol>
              </aside>
              <aside className={styles.preferencia} aria-labelledby="assistente-flutuante-titulo">
                <span className={styles.preferenciaRotulo}>Preferência da interface</span>
                <h2 id="assistente-flutuante-titulo">Assistente flutuante</h2>
                <p>
                  Escolha se o atalho móvel deve aparecer nas outras telas do painel.
                  Esta opção não desativa o Assistente nem os demais recursos de IA.
                </p>
                <div className={styles.preferenciaOpcoes} role="group" aria-label="Exibição do Assistente flutuante">
                  <button
                    type="button"
                    className={flutuanteAtivo ? styles.preferenciaAtiva : undefined}
                    aria-pressed={flutuanteAtivo}
                    onClick={() => definirFlutuanteAtivo(true)}
                  >
                    Ativado
                  </button>
                  <button
                    type="button"
                    className={!flutuanteAtivo ? styles.preferenciaAtiva : undefined}
                    aria-pressed={!flutuanteAtivo}
                    onClick={() => definirFlutuanteAtivo(false)}
                  >
                    Desativado
                  </button>
                </div>
                <small>A escolha fica salva neste navegador.</small>
              </aside>
            </div>
          </div>
        </>
      )}
    </>
  );
}
