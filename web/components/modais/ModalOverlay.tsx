"use client";

/* ================================================================
   OVERLAY DE MODAL
   Port de openModal()/closeModal() e do handler global de Escape
   (app.js, 6B): Esc fecha o modal e também o drawer do Pipeline.
   Clicar no fundo NÃO fecha — só o X ou o Esc — para não perder o
   preenchimento por um clique fora (ex.: ao copiar algo do modal).
   ================================================================ */
import { useEffect } from "react";
import { usePipelineUi } from "@/lib/uiPipeline";
import { useUiModal } from "@/lib/uiModal";
import { useRegistrarSuperficieBloqueante } from "@/lib/superficiesBloqueantes";
import ModalAbordagens from "./ModalAbordagens";
import ModalAgenda from "./ModalAgenda";
import ModalAvistamento from "./ModalAvistamento";
import ModalConexaoWhatsapp from "./ModalConexaoWhatsapp";
import ModalImportar from "./ModalImportar";
import ModalConfirmarDisponibilidade from "./ModalConfirmarDisponibilidade";
import ModalDesdobrar from "./ModalDesdobrar";
import ModalGerarAnuncio from "./ModalGerarAnuncio";
import ModalFollowUpLote from "./ModalFollowUpLote";
import ModalImovel from "./ModalImovel";
import ModalMeta from "./ModalMeta";
import ModalNotas from "./ModalNotas";
import ModalPreCadastro from "./ModalPreCadastro";
import ModalResultadosPendentes from "./ModalResultadosPendentes";
import ModalSolicitacaoAngariacao from "./ModalSolicitacaoAngariacao";
import ModalTentativas from "./ModalTentativas";
import ModalVerificacao from "./ModalVerificacao";
import ModalWhatsapp from "./ModalWhatsapp";
import ModalMensagemAgendada from "./ModalMensagemAgendada";
import ModalMensagemDisponibilidadeLote from "./ModalMensagemDisponibilidadeLote";
import ModalLocacaoLote from "./ModalLocacaoLote";
import ModalRecebimentoRepassesLote from "./ModalRecebimentoRepassesLote";
import ModalRetirada from "./ModalRetirada";
import ModalArquivarLeads from "./ModalArquivarLeads";

export default function ModalOverlay() {
  const { modal, fecharModal } = useUiModal();
  useRegistrarSuperficieBloqueante(modal !== null);
  const drawerImovelId = usePipelineUi((s) => s.drawerImovelId);
  const fecharDrawer = usePipelineUi((s) => s.fecharDrawer);

  useEffect(() => {
    const aoTeclar = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      fecharModal();
      if (drawerImovelId) fecharDrawer();
    };
    document.addEventListener("keydown", aoTeclar);
    return () => document.removeEventListener("keydown", aoTeclar);
  }, [fecharModal, drawerImovelId, fecharDrawer]);

  return (
    <div className={`modal-overlay${modal ? " open" : ""}`} id="modal-overlay">
      <div className="modal" id="modal-box">
        {modal?.tipo === "imovel" && (
          <ModalImovel key={modal.id ?? "novo"} id={modal.id} promocao={modal.promocaoDoGarimpo} />
        )}
        {modal?.tipo === "preCadastro" && <ModalPreCadastro inicial={modal.preCadastroInicial} />}
        {modal?.tipo === "meta" && <ModalMeta />}
        {modal?.tipo === "agenda" && (
          <ModalAgenda id={modal.id} imovelIdRelacionado={modal.imovelIdRelacionado} />
        )}
        {modal?.tipo === "avistamento" && (
          <ModalAvistamento imovelIdentificadoId={modal.id} />
        )}
        {modal?.tipo === "verificacao" && modal.id && <ModalVerificacao id={modal.id} />}
        {modal?.tipo === "conexaoWhatsapp" && <ModalConexaoWhatsapp />}
        {modal?.tipo === "importar" && <ModalImportar />}
        {modal?.tipo === "whatsapp" && modal.id && (
          <ModalWhatsapp
            imovelId={modal.id}
            modeloInicial={modal.modeloWhatsapp}
            textoInicial={modal.textoWhatsapp}
            abordagemInicial={modal.abordagemWhatsapp}
            protocolosUsados={modal.protocolosWhatsapp}
            sugestao={modal.sugestaoWhatsapp}
            marcarRespostasLidasAposEnvio={modal.marcarRespostasLidasAposEnvio}
          />
        )}
        {modal?.tipo === "notas" && modal.id && <ModalNotas imovelId={modal.id} />}
        {modal?.tipo === "tentativas" && modal.id && <ModalTentativas imovelId={modal.id} />}
        {modal?.tipo === "abordagens" && <ModalAbordagens />}
        {modal?.tipo === "followUpLote" && <ModalFollowUpLote />}
        {modal?.tipo === "confirmarDisponibilidade" && <ModalConfirmarDisponibilidade />}
        {modal?.tipo === "resultadosPendentes" && <ModalResultadosPendentes />}
        {modal?.tipo === "desdobrar" && modal.id && <ModalDesdobrar imovelId={modal.id} />}
        {modal?.tipo === "locarEmLote" && modal.ids && <ModalLocacaoLote imovelIds={modal.ids} />}
        {modal?.tipo === "receberRepassesEmLote" && modal.ids && (
          <ModalRecebimentoRepassesLote repasseIds={modal.ids} />
        )}
        {modal?.tipo === "solicitacaoAngariacao" && modal.id && (
          <ModalSolicitacaoAngariacao imovelId={modal.id} />
        )}
        {modal?.tipo === "gerarAnuncio" && modal.id && <ModalGerarAnuncio imovelId={modal.id} />}
        {modal?.tipo === "mensagemAgendada" && (
          <ModalMensagemAgendada
            key={modal.id || modal.retomadaImovelId || "nova"}
            retomadaImovelId={modal.retomadaImovelId}
            id={modal.id}
            imovelIdRelacionado={modal.imovelIdRelacionado}
            agendaIdRelacionado={modal.agendaIdMensagemAgendada}
            tipoInicial={modal.agendaIdMensagemAgendada ? "verificacao-disponibilidade" : "livre"}
            dataInicial={modal.dataMensagemAgendada}
            mensagemInicial={modal.textoMensagemAgendada}
          />
        )}
        {modal?.tipo === "mensagemDisponibilidadeLote" && <ModalMensagemDisponibilidadeLote />}
        {modal?.tipo === "retiradaCarteira" && modal.id && modal.modoRetirada && (
          <ModalRetirada imovelId={modal.id} modo={modal.modoRetirada} />
        )}
        {modal?.tipo === "arquivarLeads" && <ModalArquivarLeads imovelIds={modal.ids} />}
      </div>
    </div>
  );
}
