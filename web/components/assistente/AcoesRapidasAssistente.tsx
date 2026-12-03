"use client";

import { type FormEvent, useMemo, useState } from "react";
import { addDaysISO, todayISO } from "@/lib/datas";
import { useAppStore } from "@/lib/store";
import { useUiModal } from "@/lib/uiModal";
import { useEstadoAssistente } from "./AssistenteProvider";
import { useContextoAssistenteAtual } from "./useContextoAssistenteAtual";
import styles from "./Assistente.module.css";

export default function AcoesRapidasAssistente({ modo = "atalhos" }: { modo?: "atalhos" | "lateral" }) {
  const imoveis = useAppStore((estado) => estado.imoveis);
  const { contexto } = useContextoAssistenteAtual();
  const { carregando, processandoAcaoId, enviar, prepararVisita } = useEstadoAssistente();
  const abrirModal = useUiModal((estado) => estado.abrirModal);
  const [formularioAberto, setFormularioAberto] = useState(false);
  const [imovelId, setImovelId] = useState("");
  const [data, setData] = useState(() => addDaysISO(todayISO(), 1) || todayISO());
  const [hora, setHora] = useState("15:00");
  const indisponivel = carregando || !!processandoAcaoId;
  const ordenados = useMemo(
    () => imoveis.slice().sort((a, b) => (a.codigo || a.endereco).localeCompare(b.codigo || b.endereco)),
    [imoveis],
  );

  async function preparar(event: FormEvent) {
    event.preventDefault();
    const imovel = ordenados.find((item) => item.id === imovelId);
    if (!imovel || !data || !hora) return;
    await prepararVisita({
      imovelId: imovel.id,
      imovelCodigo: imovel.codigo || "imóvel sem código",
      data,
      hora,
    });
    setFormularioAberto(false);
  }

  return (
    <section className={modo === "lateral" ? styles.acoesLaterais : styles.atalhosChat} aria-label="Ações rápidas do Assistente">
      {modo === "lateral" && (
        <div className={styles.lateralCabecalho}>
          <span className={styles.lateralEyebrow}>Atalhos</span>
          <h2>Ações rápidas</h2>
        </div>
      )}
      <div className={styles.acoesGrade}>
        <button type="button" onClick={() => setFormularioAberto((aberto) => !aberto)} disabled={indisponivel}>
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <rect x="3" y="4" width="18" height="18" rx="2" />
              <path d="M16 2v4M8 2v4M3 10h18" />
            </svg>
          </span>
          <strong>Agendar visita</strong>
          {modo === "lateral" && <small>Prepare um compromisso na agenda</small>}
        </button>
        <button
          type="button"
          onClick={() => abrirModal("followUpLote")}
          disabled={indisponivel}
        >
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M21 11.5a8.38 8.38 0 0 1-.9 3.8 8.5 8.5 0 0 1-7.6 4.7 8.38 8.38 0 0 1-3.8-.9L3 21l1.9-5.7a8.38 8.38 0 0 1-.9-3.8 8.5 8.5 0 0 1 4.7-7.6 8.38 8.38 0 0 1 3.8-.9h.5a8.48 8.48 0 0 1 8 8v.5z" />
            </svg>
          </span>
          <strong>Criar follow-up</strong>
          {modo === "lateral" && <small>Revise o lote antes de enviar</small>}
        </button>
        <button
          type="button"
          onClick={() => void enviar(contexto, "Quais são os compromissos de hoje?")}
          disabled={indisponivel}
        >
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <circle cx="12" cy="12" r="9" />
              <path d="M12 7v5l3 2" />
            </svg>
          </span>
          <strong>Ver agenda de hoje</strong>
          {modo === "lateral" && <small>Consulta direta, sem alteração</small>}
        </button>
        <button
          type="button"
          onClick={() => void enviar(contexto, "Quais proprietários responderam e estão aguardando minha resposta?")}
          disabled={indisponivel}
        >
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M4 4h16c1.1 0 2 .9 2 2v12c0 1.1-.9 2-2 2H4c-1.1 0-2-.9-2-2V6c0-1.1.9-2 2-2z" />
              <path d="M22 6l-10 7L2 6" />
            </svg>
          </span>
          <strong>Ver respostas</strong>
          {modo === "lateral" && <small>Identifique quem aguarda retorno</small>}
        </button>
        <button
          type="button"
          onClick={() => void enviar(contexto, "Olha o radar e me passa oportunidades novas com endereço completo e OLX direto com proprietário")}
          disabled={indisponivel}
        >
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <circle cx="12" cy="12" r="9" />
              <circle cx="12" cy="12" r="4" />
              <path d="M12 12l5-5" />
            </svg>
          </span>
          <strong>Oportunidades do Radar</strong>
          {modo === "lateral" && <small>Anúncios novos fora da carteira</small>}
        </button>
        <button
          type="button"
          onClick={() => void enviar(contexto, "Como estão minhas metas e repasses deste mês?")}
          disabled={indisponivel}
        >
          <span className={styles.acaoIcone} aria-hidden="true">
            <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M3 17l6-6 4 4 7-7" />
              <path d="M14 8h6v6" />
            </svg>
          </span>
          <strong>Metas e repasses</strong>
          {modo === "lateral" && <small>Progresso do mês e comissões</small>}
        </button>
      </div>

      {formularioAberto && (
        <form className={styles.acaoGuiada} onSubmit={preparar}>
          <strong>Agendar visita</strong>
          <label>
            Imóvel
            <select value={imovelId} onChange={(evento) => setImovelId(evento.target.value)} required>
              <option value="">Selecione</option>
              {ordenados.map((imovel) => (
                <option value={imovel.id} key={imovel.id}>{imovel.codigo || imovel.endereco}</option>
              ))}
            </select>
          </label>
          <div>
            <label>
              Data
              <input type="date" min={todayISO()} value={data} onChange={(evento) => setData(evento.target.value)} required />
            </label>
            <label>
              Horário
              <input type="time" value={hora} onChange={(evento) => setHora(evento.target.value)} required />
            </label>
          </div>
          <small>Nada será criado antes de você revisar e confirmar o card.</small>
          <button type="submit" disabled={indisponivel || !imovelId}>Preparar confirmação</button>
        </form>
      )}
    </section>
  );
}
