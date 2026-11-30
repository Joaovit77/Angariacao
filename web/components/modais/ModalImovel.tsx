"use client";
import { useRetomadaB4 } from "@/lib/retomadaCliente";

/* ================================================================
   MODAL: IMÓVEL (criação / edição)
   Port de openImovelModal() + saveImovel() + buscarCEP() +
   geocodeEndereco() + abrirNoGoogleMaps() (app.js, 6A).

   A mudança de status passa por aplicarMudancaDeStatus(), o único
   ponto que empurra {status, date} no statusHistory — invariante
   §3.1 do MIGRATION_NEXT.md.
   ================================================================ */
import { useEffect, useRef, useState } from "react";
import dynamic from "next/dynamic";
import { useRouter } from "next/navigation";
import { captadorPadrao, useSessao } from "@/components/SessaoProvider";
import { aplicarCidadePadraoInicial, origensDoUsuario } from "@/lib/configuracaoUsuario";
import EnderecoAutocompleteViaCep, {
  type EnderecoViaCepSelecionado,
} from "@/components/formularios/EnderecoAutocompleteViaCep";
import TimelineImovel from "@/components/modais/TimelineImovel";
import {
  FINALIDADES_IMOVEL,
  FORMAS_ABORDAGEM,
  MOTIVOS_PERDA,
  ROTULO_FINALIDADE_IMOVEL,
  STATUS_ALL,
  STATUS_TERMINAL_NEGATIVE,
  TIPOS_IMOVEL,
  type FinalidadeImovel,
} from "@/lib/constantes";
import { sugerirCodigoImovel } from "@/lib/codigoImovel";
import { todayISO } from "@/lib/datas";
import { fmtDate, fmtMoney } from "@/lib/formatadores";
import { buscarCep, geocodeEndereco, maskCEP } from "@/lib/geo";
import { canonizarValor, distintosCanonizados, nomeProprio } from "@/lib/normalizacao";
import { canalObservado } from "@/lib/calculo/abordagens";
import { urlInvestigadorDoImovel } from "@/lib/calculo/contextoInvestigador";
import { nomeSugeridoDoProprietario, outrosImoveisPorTelefone } from "@/lib/calculo/contextoProprietario";
import {
  adicionarTelefonesPossiveis,
  alterarStatusTelefonePossivel,
  normalizarTelefonesPossiveis,
  ordenarTelefonesPossiveis,
  promoverTelefoneParaPrincipal,
  removerTelefonePossivel,
  ROTULO_STATUS_TELEFONE_POSSIVEL,
} from "@/lib/calculo/telefonesPossiveis";
import { telefoneCanonico } from "@/lib/calculo/webhookWhatsapp";
import { podeDesdobrar } from "@/lib/calculo/desdobramento";
import { descreverDuplicados, imoveisDuplicados } from "@/lib/calculo/duplicidade";
import { unidadesDesdobradas } from "@/lib/calculo/motor";
import { podeReativarNaCarteira, podeRetirarDaCarteira, resumoRetirada } from "@/lib/calculo/retiradaCarteira";
import { podeArquivarLead, podeReativarLeadArquivado, resumoArquivamento } from "@/lib/calculo/arquivamentoCarteira";
import {
  aplicarMudancaDeStatus,
  arquivarLeadsEmLote,
  definirRetiradoDaCarteira,
  excluirImovel,
  numOrNull,
  reativarLeadsArquivadosEmLote,
  salvarImovel,
  uid,
} from "@/lib/mutacoes";
import { useAppStore } from "@/lib/store";
import { toast } from "@/lib/toast";
import { useUiModal, type PromocaoDoGarimpo } from "@/lib/uiModal";
import { useCidadePadraoDaConta } from "@/lib/useCidadePadraoDaConta";
import type { StatusTelefonePossivel, TelefonePossivelImovel } from "@/lib/tipos";
import type { Imovel, StatusHistoryEntry } from "@/lib/tipos";

const MiniMapa = dynamic(() => import("./MiniMapa"), { ssr: false });

const TERMINAIS: readonly string[] = STATUS_TERMINAL_NEGATIVE;

/** Um status sem pausa: saídas laterais e Locado não têm follow-up a pausar. */
const semPausa = (status: string) => TERMINAIS.includes(status) || status === "Locado";
/** "Sem resposta" é saída lateral, mas não pede motivo. */
const pedeMotivo = (status: string) => TERMINAIS.includes(status) && status !== "Sem resposta";

interface Status {
  msg: string;
  tone: "" | "ok" | "warn" | "err";
}

/** Ícone do desdobramento: um espaço dividido em unidades. Mesmo padrão de
    linha da sidebar e dos insights (viewBox 24, stroke currentColor), para
    herdar a cor de onde estiver. `verticalAlign` alinha com o texto quando ele
    aparece dentro de um parágrafo; no `.btn`, que é flex, é ignorado. */
function IconeDesdobrar() {
  return (
    <svg
      viewBox="0 0 24 24"
      width={15}
      height={15}
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      style={{ flexShrink: 0, verticalAlign: "-2px" }}
      aria-hidden="true"
    >
      <rect x="3" y="4" width="18" height="16" rx="2" />
      <line x1="12" y1="4" x2="12" y2="20" />
      <line x1="12" y1="12" x2="21" y2="12" />
    </svg>
  );
}

export default function ModalImovel({ id, promocao }: { id?: string; promocao?: PromocaoDoGarimpo }) {
  const router = useRouter();
  const fecharModal = useUiModal((s) => s.fecharModal);
  const abrirModal = useUiModal((s) => s.abrirModal);
  const abrirRetirada = useUiModal((s) => s.abrirRetirada);
  const abrirRetomada = useUiModal((s) => s.abrirRetomada);
  const retomadaB4 = useRetomadaB4();
  const { usuario } = useSessao();
  const cidadePadrao = useCidadePadraoDaConta(usuario?.id);
  const imoveis = useAppStore((s) => s.imoveis);
  const comissaoPercent = useAppStore((s) => s.config.comissaoPercent);
  const origensExtras = useAppStore((s) => s.config.origensExtras);

  const imovel = id ? imoveis.find((i) => i.id === id) || null : null;
  const origensDisponiveis = origensDoUsuario(origensExtras, imoveis);
  // Aberto pelo Garimpo em Campo: valores iniciais de um imóvel visto na
  // rua. Só valem na criação — editar um imóvel existente ignora o prefill.
  const inicial = imovel ? null : promocao?.inicial ?? null;

  // Nova angariação já vem com o próximo código sugerido (ex.: LD-0235);
  // na edição, mantém o código do próprio imóvel.
  const [codigo, setCodigo] = useState(() => imovel?.codigo ?? sugerirCodigoImovel(imoveis));
  const [referenciaCrm, setReferenciaCrm] = useState(imovel?.referenciaCrm ?? "");
  // "Apartamento" é o padrão histórico do cadastro comum. Promovido do
  // Garimpo em Campo sem tipo conhecido, o seletor nasce VAZIO: um tipo que
  // ninguém viu na rua não pode entrar no Pipeline por acaso — o humano
  // escolhe antes de salvar (validação em `salvar`).
  const [tipo, setTipo] = useState(imovel?.tipo ?? (inicial ? inicial.tipo ?? "" : "Apartamento"));
  const [cep, setCep] = useState(imovel?.cep ?? "");
  const [endereco, setEndereco] = useState(imovel?.endereco ?? inicial?.endereco ?? "");
  const [bairro, setBairro] = useState(imovel?.bairro ?? inicial?.bairro ?? "");
  const [cidade, setCidade] = useState(imovel?.cidade ?? inicial?.cidade ?? "");
  const [estado, setEstado] = useState(imovel?.estado ?? inicial?.estado ?? "");
  const cidadeEstadoProtegidos = useRef(false);
  const [unidade, setUnidade] = useState(imovel?.unidade ?? inicial?.unidade ?? "");
  const [bloco, setBloco] = useState(imovel?.bloco ?? inicial?.bloco ?? "");
  const [edificio, setEdificio] = useState(imovel?.edificio ?? inicial?.edificio ?? "");
  const [quartos, setQuartos] = useState(imovel?.quartos != null ? String(imovel.quartos) : "");
  const [banheiros, setBanheiros] = useState(imovel?.banheiros != null ? String(imovel.banheiros) : "");
  const [vagas, setVagas] = useState(imovel?.vagas != null ? String(imovel.vagas) : "");
  const [areaUtilM2, setAreaUtilM2] = useState(imovel?.areaUtilM2 != null ? String(imovel.areaUtilM2) : "");
  const [areaTotalM2, setAreaTotalM2] = useState(imovel?.areaTotalM2 != null ? String(imovel.areaTotalM2) : "");
  // Finalidade (IV-2): nasce VAZIA num cadastro novo, sem chutar locação, e
  // o humano escolhe antes de salvar. Num imóvel existente vem a gravada;
  // `null` (todo imóvel anterior à coluna) aparece como "Não informado" e
  // pode ser classificado, mas um imóvel já classificado não volta a ele.
  const finalidadeGravada = imovel?.finalidade ?? null;
  const [finalidade, setFinalidade] = useState<FinalidadeImovel | "">(finalidadeGravada ?? "");
  const [valorAluguel, setValorAluguel] = useState(imovel?.valorAluguel != null ? String(imovel.valorAluguel) : "");
  // Sem `|| 0`: em branco é "não informado", diferente de R$ 0,00.
  const [valorVenda, setValorVenda] = useState(imovel?.valorVenda != null ? String(imovel.valorVenda) : "");
  const [valorCondominio, setValorCondominio] = useState(
    imovel?.valorCondominio != null ? String(imovel.valorCondominio) : "",
  );
  const [valorAluguelAtraso, setValorAluguelAtraso] = useState(
    imovel?.valorAluguelAtraso != null ? String(imovel.valorAluguelAtraso) : "",
  );
  // Sem padrão: um imóvel novo nasce SEM origem, e não "Placa no imóvel" só por
  // ser o primeiro item da lista. O ranking de canais lê este campo — chutar a
  // origem enche a leitura de imóveis que ninguém disse de onde vieram, e o
  // corretor descobre isso tarde, quando o "melhor canal" já é o padrão do
  // seletor. O cálculo já sabe lidar com o vazio ("Não informado").
  const [origemImovel, setOrigemImovel] = useState(imovel?.origemImovel ?? inicial?.origemImovel ?? "");
  const [imobiliariaConcorrente, setImobiliariaConcorrente] = useState(imovel?.imobiliariaConcorrente ?? "");
  const [concorrentesAberto, setConcorrentesAberto] = useState(false);
  const [concorrenteTermo, setConcorrenteTermo] = useState("");
  const [proprietarioNome, setProprietarioNome] = useState(imovel?.proprietarioNome ?? "");
  const [proprietarioTelefone, setProprietarioTelefone] = useState(imovel?.proprietarioTelefone ?? "");
  const [telefonesPossiveis, setTelefonesPossiveis] = useState<TelefonePossivelImovel[]>(
    () => normalizarTelefonesPossiveis(imovel?.telefonesPossiveis, imovel?.proprietarioTelefone),
  );
  const [novoTelefonePossivel, setNovoTelefonePossivel] = useState("");
  const [novoRotuloPossivel, setNovoRotuloPossivel] = useState("");
  const [erroTelefonePossivel, setErroTelefonePossivel] = useState<string | null>(null);
  const [guardarAnteriorAoTrocar, setGuardarAnteriorAoTrocar] = useState(true);
  const [marcarAnteriorComoErrado, setMarcarAnteriorComoErrado] = useState(false);
  // A forma de abordagem não é chute: quando o imóvel já tem tentativa
  // registrada (um WhatsApp enviado pelo painel, por exemplo), o canal dela é o
  // que de fato aconteceu. O valor gravado manda; o histórico entra só quando o
  // campo está vazio; e não havendo nem um nem outro, fica "Não informado" em
  // vez do primeiro item da lista.
  const canalDoHistorico = imovel ? canalObservado(imovel) : null;
  const [formaAbordagem, setFormaAbordagem] = useState(
    () => imovel?.formaAbordagem || canalDoHistorico || "",
  );
  const [dataAngariacao, setDataAngariacao] = useState(imovel?.dataAngariacao ?? todayISO());
  // Angariação nova já vem com o próprio usuário como captador (o caso comum:
  // quem cadastra é quem captou). Continua editável, e na edição o valor
  // gravado manda — trocar o captador de um imóvel já existente não pode
  // acontecer só por abrir o modal.
  const [responsavel, setResponsavel] = useState(
    () => imovel?.responsavel ?? captadorPadrao(usuario, imoveis),
  );
  const [status, setStatus] = useState(imovel?.status ?? "Novo contato");
  const [observacoes, setObservacoes] = useState(imovel?.observacoes ?? inicial?.observacoes ?? "");
  const [pausadoAte, setPausadoAte] = useState(imovel?.pausadoAte ?? "");
  const [criarLembretePausa, setCriarLembretePausa] = useState(true);
  const [motivoPerda, setMotivoPerda] = useState(imovel?.motivoPerda ?? "");
  const [motivoPerdaOutro, setMotivoPerdaOutro] = useState(imovel?.motivoPerdaOutro ?? "");
  const [comissaoRecebida, setComissaoRecebida] = useState(!!imovel?.comissaoRecebida);
  const [comissaoRecebidaValor, setComissaoRecebidaValor] = useState(
    imovel?.comissaoRecebidaValor != null ? String(imovel.comissaoRecebidaValor) : "",
  );
  const [comissaoRecebidaData, setComissaoRecebidaData] = useState(imovel?.comissaoRecebidaData || todayISO());

  const [latitude, setLatitude] = useState<number | null>(imovel?.latitude ?? null);
  const [longitude, setLongitude] = useState<number | null>(imovel?.longitude ?? null);
  const [mapaVisivel, setMapaVisivel] = useState(imovel?.latitude != null);
  const [zoomMapa, setZoomMapa] = useState(16);

  const [cepStatus, setCepStatus] = useState<Status>({ msg: "", tone: "" });
  const [geocodeStatus, setGeocodeStatus] = useState<Status>({
    msg: imovel?.latitude ? "Localização definida" : "Ainda não localizado",
    tone: "",
  });
  const [salvando, setSalvando] = useState(false);

  useEffect(() => {
    const preenchido = aplicarCidadePadraoInicial(
      { cidade, estado },
      cidadePadrao,
      cidadeEstadoProtegidos.current,
    );
    if (preenchido.cidade === cidade && preenchido.estado === estado) return;
    setCidade(preenchido.cidade);
    setEstado(preenchido.estado);
  }, [cidade, cidadePadrao, estado]);

  // Sugestões sem duplicata por acento/caixa/espaço: uma grafia por
  // imobiliária/captador já usado (ver lib/normalizacao.ts).
  const concorrentes = distintosCanonizados(imoveis.map((i) => i.imobiliariaConcorrente));
  const concorrentesSugeridos = concorrentes.filter(
    (nome) => !concorrenteTermo.trim() || nome.toLocaleLowerCase("pt-BR").includes(concorrenteTermo.trim().toLocaleLowerCase("pt-BR")),
  );
  const responsaveis = distintosCanonizados([...imoveis.map((i) => i.responsavel), responsavel]);
  const edificios = distintosCanonizados([...imoveis.map((i) => i.edificio), edificio]);

  // Valor derivado a cada render (nada de setState em efeito — regra do
  // React Compiler no CLAUDE.md): o aviso aparece assim que o endereço
  // digitado bate com um imóvel já cadastrado.
  const duplicados = imoveisDuplicados(
    { endereco, cidade, unidade, bloco },
    imoveis,
    imovel ? imovel.id : null,
  );

  // Valores por finalidade, derivados a cada render. Um imóvel existente ainda
  // sem finalidade mostra o aluguel como sempre mostrou (compatibilidade com a
  // carteira inteira, que é null), sem que isso o classifique como locação. Um
  // cadastro novo sem escolha não mostra nenhum dos dois. Esconder um campo
  // não muda o estado: o valor continua guardado e volta a ser salvo.
  const mostraAluguel =
    finalidade === "locacao" || finalidade === "locacao_venda" || (!!imovel && finalidade === "");
  const mostraVenda = finalidade === "venda" || finalidade === "locacao_venda";
  const aluguelGuardado = !mostraAluguel && (numOrNull(valorAluguel) || 0) > 0;
  const atrasoGuardado = !mostraAluguel && numOrNull(valorAluguelAtraso) != null;
  const vendaGuardada = !mostraVenda && numOrNull(valorVenda) != null;

  // Desdobramento: este imóvel é uma unidade de outro, ou tem unidades próprias?
  const principalDeste = imovel?.imovelPrincipalId
    ? imoveis.find((i) => i.id === imovel.imovelPrincipalId) || null
    : null;
  const unidades = imovel ? unidadesDesdobradas(imoveis, imovel.id) : [];

  /** Troca este modal pelo de desdobramento. Pergunta antes porque só existe
      UM modal por vez: abrir o outro desmonta este e leva junto o que estiver
      digitado e ainda não salvo. */
  function irParaDesdobrar() {
    if (!imovel) return;
    if (!confirm("Alterações não salvas neste formulário serão perdidas. Continuar?")) return;
    abrirModal("desdobrar", imovel.id);
  }

  /** Mesma troca de modal do desdobramento, e a mesma pergunta: o gerador lê o
      imóvel do STORE, então o que estiver digitado aqui e não salvo não entra
      no documento — e um valor de aluguel novo é exatamente o que muda a
      comissão pedida. */
  function irParaSolicitacao() {
    if (!imovel) return;
    if (!confirm("Alterações não salvas neste formulário serão perdidas. Continuar?")) return;
    abrirModal("solicitacaoAngariacao", imovel.id);
  }

  /** A avaliação lê o imóvel já salvo no store. Por isso a troca de tela
      avisa sobre alterações ainda não gravadas, como os outros atalhos que
      deixam este modal. */
  function irParaAvaliacao() {
    if (!imovel) return;
    if (!confirm("Alterações não salvas neste formulário serão perdidas. Continuar?")) return;
    fecharModal();
    router.push(`/avaliacao?imovel=${encodeURIComponent(imovel.id)}`);
  }

  /** Mesmo handoff seguro do drawer: a URL leva apenas o UUID e o
      Investigador resolve os dados novamente antes de preencher a consulta. */
  function irParaInvestigador() {
    if (!imovel) return;
    if (!confirm("Alterações não salvas neste formulário serão perdidas. Continuar?")) return;
    fecharModal();
    router.push(urlInvestigadorDoImovel(imovel.id));
  }

  async function aoBuscarCep() {
    const raw = cep.replace(/\D/g, "");
    if (raw.length !== 8) {
      setCepStatus({ msg: "CEP inválido — precisa ter 8 dígitos.", tone: "err" });
      return;
    }
    setCepStatus({ msg: "Buscando...", tone: "" });
    let dadosEndereco: { logradouro?: string; bairro?: string; localidade?: string; uf?: string };
    try {
      const data = await buscarCep(raw);
      if (data.erro) {
        setCepStatus({ msg: "CEP não encontrado.", tone: "err" });
        return;
      }
      dadosEndereco = data;
    } catch {
      setCepStatus({ msg: "Não foi possível buscar o CEP agora. Verifique sua conexão.", tone: "err" });
      return;
    }

    // Mantém eventual número já digitado, só troca o nome da rua
    let novoEndereco = endereco;
    if (dadosEndereco.logradouro) {
      const numeroDigitado = (endereco.match(/,\s*(.+)$/) || [])[1];
      novoEndereco = numeroDigitado ? `${dadosEndereco.logradouro}, ${numeroDigitado}` : dadosEndereco.logradouro;
      setEndereco(novoEndereco);
    }
    const novoBairro = dadosEndereco.bairro || bairro;
    const novaCidade = dadosEndereco.localidade || cidade;
    if (dadosEndereco.bairro) setBairro(dadosEndereco.bairro);
    if (dadosEndereco.localidade || dadosEndereco.uf) cidadeEstadoProtegidos.current = true;
    if (dadosEndereco.localidade) setCidade(dadosEndereco.localidade);
    if (dadosEndereco.uf) setEstado(dadosEndereco.uf.toUpperCase());

    setCepStatus({ msg: "Endereço preenchido a partir do CEP.", tone: "ok" });
    toast("Endereço preenchido pelo CEP.");

    // Já aproveita para localizar no mapa automaticamente
    await localizarNoMapa(novoEndereco, novoBairro, novaCidade);
  }

  /** Complementa o formulário somente com componentes que o ViaCEP devolveu.
      A ausência de CEP/bairro/etc. nunca apaga o que já estava digitado. */
  function aplicarEnderecoViaCep(selecionado: EnderecoViaCepSelecionado) {
    if (selecionado.cidade || selecionado.estado) cidadeEstadoProtegidos.current = true;
    if (selecionado.endereco) setEndereco(selecionado.endereco);
    if (selecionado.bairro) setBairro(selecionado.bairro);
    if (selecionado.cidade) setCidade(selecionado.cidade);
    if (selecionado.estado) setEstado(selecionado.estado);
    if (selecionado.cep) setCep(maskCEP(selecionado.cep));
    setCepStatus({ msg: "CEP preenchido a partir do endereço.", tone: "ok" });
    void localizarNoMapa(
      selecionado.endereco || endereco,
      selecionado.bairro || bairro,
      selecionado.cidade || cidade,
    );
  }

  async function localizarNoMapa(end = endereco, bai = bairro, cid = cidade) {
    const enderecoCompleto = end.trim();
    if (!enderecoCompleto) {
      toast("Preencha o endereço antes de localizar no mapa.", "error");
      return;
    }
    setGeocodeStatus({ msg: "Buscando...", tone: "" });
    let found;
    try {
      found = await geocodeEndereco(enderecoCompleto, bai.trim(), cid.trim());
    } catch {
      setGeocodeStatus({ msg: "Não foi possível buscar agora. Verifique sua conexão.", tone: "err" });
      return;
    }

    if (!found) {
      setGeocodeStatus({ msg: "Endereço não encontrado. Você pode arrastar o pino manualmente.", tone: "err" });
      setMapaVisivel(true);
      return;
    }

    setLatitude(found.lat);
    setLongitude(found.lon);
    setZoomMapa(found.usedFallback ? 15 : 16);
    setMapaVisivel(true);
    setGeocodeStatus({
      msg: found.usedFallback
        ? "Número exato não encontrado — pino aproximado pela rua/bairro. Arraste para ajustar."
        : "Localização encontrada — arraste o pino se precisar ajustar.",
      tone: found.usedFallback ? "warn" : "ok",
    });
  }

  function abrirNoGoogleMaps() {
    if (!endereco.trim()) {
      toast("Preencha o endereço antes de conferir no Google Maps.", "error");
      return;
    }
    const query = [endereco.trim(), bairro.trim(), cidade.trim(), "Brasil"].filter(Boolean).join(", ");
    window.open(`https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(query)}`, "_blank");
    // garante que o mini-mapa já esteja visível para facilitar clicar no ponto
    // certo assim que a pessoa voltar da aba do Google Maps
    setMapaVisivel(true);
  }

  async function salvar() {
    if (!usuario) return;
    const enderecoLimpo = endereco.trim();
    if (!enderecoLimpo) {
      toast("Informe o endereço do imóvel.", "error");
      return;
    }
    if (!dataAngariacao) {
      toast("Informe a data do primeiro contato.", "error");
      return;
    }
    // Só o caminho da promoção pode chegar aqui sem tipo (ver o estado inicial).
    if (promocao && !tipo) {
      toast("Informe o tipo do imóvel.", "error");
      return;
    }
    // Obrigatória só ao criar (cadastro manual e promoção do Garimpo). Editar,
    // inclusive confirmar um pré-cadastro, aceita o imóvel ainda sem finalidade.
    if (!imovel && !finalidade) {
      toast("Informe a finalidade do imóvel.", "error");
      return;
    }

    // Impede código de imóvel repetido (comparação sem diferenciar
    // maiúsculas/minúsculas). Código é opcional: em branco não bloqueia.
    const codigoLimpo = codigo.trim();
    if (codigoLimpo) {
      const idAtual = imovel ? imovel.id : null;
      const jaExiste = imoveis.some(
        (i) => i.id !== idAtual && (i.codigo || "").trim().toLowerCase() === codigoLimpo.toLowerCase(),
      );
      if (jaExiste) {
        toast(`Já existe um imóvel com o código "${codigoLimpo}".`, "error");
        return;
      }
    }

    // Endereço repetido AVISA, não bloqueia: às vezes o cadastro duplicado é
    // proposital (o proprietário voltou a atender depois de um "Perdido").
    // Quem decide é o corretor — mas não sem ver que já existe.
    if (duplicados.length) {
      const seguir = confirm(
        `${descreverDuplicados(duplicados)}\n\nDeseja cadastrar assim mesmo?`,
      );
      if (!seguir) return;
    }

    // Snap para a grafia já usada da mesma imobiliária/captador (ignorando
    // acento/caixa/espaço), evitando duplicar o dado. Compara com os OUTROS
    // imóveis para que uma correção de grafia deste registro não seja desfeita.
    const outros = imoveis.filter((i) => i.id !== (imovel ? imovel.id : null));
    const imobiliariaCanon = canonizarValor(imobiliariaConcorrente, outros.map((i) => i.imobiliariaConcorrente));
    const responsavelCanon = canonizarValor(responsavel, outros.map((i) => i.responsavel));

    // Promovido do Garimpo em Campo: o histórico nasce VAZIO, como na
    // importação — promover não é transição, e o motor já cai em
    // `dataAngariacao` quando o histórico está vazio. "Novo contato" é o
    // estado implícito de partida; só uma mudança real entra na trilha.
    const historico: StatusHistoryEntry[] = imovel
      ? [...(imovel.statusHistory || [])]
      : promocao
        ? []
        : [{ status: "Novo contato", date: dataAngariacao, userId: usuario.id, source: "usuario" }];

    const telefoneOriginal = (imovel?.proprietarioTelefone || "").trim();
    const telefoneNovo = proprietarioTelefone.trim();
    const telMudouNaEdicao =
      Boolean(imovel && telefoneOriginal) &&
      telefoneCanonico(telefoneOriginal) !== telefoneCanonico(telefoneNovo) &&
      telefoneOriginal !== telefoneNovo;

    let listaPossiveisFinal = telefonesPossiveis;
    if (telMudouNaEdicao && guardarAnteriorAoTrocar) {
      const adicionado = adicionarTelefonesPossiveis(
        listaPossiveisFinal,
        telefoneNovo,
        telefoneOriginal,
        {
          rotulo: "Anterior",
          status: marcarAnteriorComoErrado ? "errado" : "a-testar",
          data: todayISO(),
          gerarId: uid,
        },
      );
      listaPossiveisFinal = adicionado.lista;
    } else {
      listaPossiveisFinal = normalizarTelefonesPossiveis(listaPossiveisFinal, telefoneNovo);
    }

    const data: Imovel = {
      id: imovel ? imovel.id : uid(),
      codigo: codigo.trim(),
      referenciaCrm: referenciaCrm.trim(),
      cep: cep.trim(),
      endereco: enderecoLimpo,
      bairro: bairro.trim(),
      cidade: cidade.trim(),
      estado: estado.trim().toUpperCase(),
      unidade: unidade.trim(),
      bloco: bloco.trim(),
      edificio: edificio.trim(),
      tipo,
      quartos: numOrNull(quartos),
      banheiros: numOrNull(banheiros),
      vagas: numOrNull(vagas),
      areaUtilM2: (() => {
        const valor = numOrNull(areaUtilM2.replace(",", "."));
        return valor != null && valor > 0 ? valor : null;
      })(),
      areaTotalM2: (() => {
        const valor = numOrNull(areaTotalM2.replace(",", "."));
        return valor != null && valor > 0 ? valor : null;
      })(),
      // Este formulário edita a finalidade e o valor de venda, então manda os
      // dois sempre (o `toDbImovel` grava o campo presente). "Não informado"
      // é null; o valor escondido pela finalidade vai como está, nunca apagado.
      finalidade: finalidade || null,
      valorAluguel: numOrNull(valorAluguel) || 0,
      // Sem `|| 0`: em branco é null, e 0 digitado é 0.
      valorVenda: numOrNull(valorVenda),
      valorCondominio: numOrNull(valorCondominio) || 0,
      // Sem `|| 0`: campo em branco é "não informado", e a solicitação de
      // angariação precisa distinguir isso de "cobra zero no atraso".
      valorAluguelAtraso: numOrNull(valorAluguelAtraso),
      // Rede: o blur cobre o caminho normal, mas salvar sem tirar o foco do
      // campo (Enter) o pularia. Idempotente, então não desfaz correção manual.
      proprietarioNome: nomeProprio(proprietarioNome),
      proprietarioTelefone: proprietarioTelefone.trim(),
      telefonesPossiveis: listaPossiveisFinal,
      formaAbordagem,
      origemImovel,
      imobiliariaConcorrente: imobiliariaCanon,
      latitude,
      longitude,
      dataAngariacao,
      responsavel: responsavelCanon,
      status,
      observacoes: observacoes.trim(),
      statusHistory: historico,
      // Preserva os históricos que este formulário não edita: o upsert grava a
      // linha inteira, então omitir qualquer um deles aqui o apagaria no banco.
      // As TENTATIVAS entram na mesma regra e por um motivo mais caro que as
      // notas: elas são a fonte do ranking de abordagens e do corte do
      // follow-up em lote, e some sem erro nenhum — o imóvel salva "com
      // sucesso" e o histórico simplesmente deixa de existir.
      notas: imovel ? imovel.notas || [] : [],
      tentativas: imovel ? imovel.tentativas || [] : [],
      pausadoAte: semPausa(status) ? null : pausadoAte || null,
      motivoPerda: pedeMotivo(status) ? motivoPerda : "",
      motivoPerdaOutro: pedeMotivo(status) && motivoPerda === "Outro" ? motivoPerdaOutro.trim() : "",
      comissaoRecebida: status === "Locado" ? comissaoRecebida : false,
      comissaoRecebidaValor: status === "Locado" ? numOrNull(comissaoRecebidaValor) : null,
      comissaoRecebidaData: status === "Locado" ? comissaoRecebidaData || null : null,
      // Salvar pelo modal completo confirma os dados: sai de pré-cadastro.
      preCadastro: false,
      // O formulário não edita a marca de retirado, mas o upsert grava a linha
      // inteira: sem carregá-la, editar um telefone devolveria à carteira ativa
      // um imóvel que saiu dela. Quem muda a marca é "Retirar da carteira".
      retirado: imovel ? imovel.retirado === true : false,
    };

    aplicarMudancaDeStatus(
      data,
      status,
      imovel ? imovel.status : promocao ? "Novo contato" : null,
      usuario.id,
    );

    setSalvando(true);
    const { ok } = await salvarImovel(data, usuario.id, !!data.pausadoAte && criarLembretePausa);
    setSalvando(false);
    if (!ok) return;
    // O Garimpo grava o vínculo com o id recém-criado, num passo próprio.
    // Só depois da gravação confirmada: um id de imóvel que não existe
    // seria um vínculo para o nada.
    if (promocao && !imovel) promocao.aoSalvar(data.id);
    fecharModal();
  }

  async function excluir() {
    if (!imovel) return;
    const ok = await excluirImovel(imovel.id);
    if (ok) fecharModal();
  }

  /** Retirar e reativar não passam pelo `salvar`: mexem na marca de retirado
      (e nos dados da retirada), sem status novo nem entrada no histórico de
      status. Como os atalhos que deixam este modal, o que foi digitado e não
      salvo não vai junto.

      Retirar abre a janela própria (Retirados C2), que pede motivo, data e
      observação e faz a gravação; o mesmo para corrigir uma retirada. */
  function retirarDaCarteira() {
    if (!imovel || !usuario || !podeRetirarDaCarteira(imovel)) return;
    abrirRetirada(imovel.id, "criar");
  }

  function editarRetirada() {
    if (!imovel || !usuario || imovel.retirado !== true) return;
    abrirRetirada(imovel.id, "editar");
  }

  async function reativarNaCarteira() {
    if (!imovel || !usuario || !podeReativarNaCarteira(imovel)) return;
    const seguir = confirm(
      "Reativar este imóvel?\n\n" +
        `Ele volta ao Pipeline no status que já tem (${imovel.status}). Nenhum status novo é ` +
        "escolhido e o histórico não muda.\n\n" +
        "A data e o motivo da retirada serão apagados. Eles ficam registrados no histórico de interações.\n\n" +
        "Alterações não salvas neste formulário serão descartadas.",
    );
    if (!seguir) return;
    setSalvando(true);
    const ok = await definirRetiradoDaCarteira(imovel.id, false, usuario.id);
    setSalvando(false);
    if (ok) fecharModal();
  }

  return (
    <>
      <div className="modal-head">
        <div className="modal-title">{imovel ? "Editar imóvel" : "Nova angariação"}</div>
        <button type="button" className="icon-btn" onClick={fecharModal}>
          ✕
        </button>
      </div>
      <div className="modal-body">
        {imovel?.preCadastro && (
          <p className="section-note" style={{ marginBottom: "14px" }}>
            📋 Este imóvel é um <strong>pré-cadastro</strong>. Confira os dados com o que o
            proprietário respondeu e clique em <strong>Salvar alterações</strong> para confirmar.
          </p>
        )}
        {imovel?.retirado && (
          <p className="section-note" style={{ marginBottom: "14px" }} data-imovel-retirado>
            Este imóvel está em <strong>Retirados</strong>: saiu da carteira depois de captado. Ele
            não aparece no Pipeline ativo, e a captação continua registrada no histórico. Para
            trazê-lo de volta no status atual, use <strong>Reativar imóvel</strong>.
            <br />
            <span data-retirada-resumo>{resumoRetirada(imovel)}</span>
            {imovel.retiradoObservacao ? (
              <>
                <br />
                <span data-retirada-observacao>Observação: {imovel.retiradoObservacao}</span>
              </>
            ) : null}
          </p>
        )}
        {imovel?.arquivado && (
          <p className="section-note" style={{ marginBottom: "14px" }} data-imovel-arquivado>
            Este lead está em <strong>Arquivados</strong> ({resumoArquivamento(imovel)}). Ele não
            aparece no Pipeline ativo, no follow-up nem no Foco do dia, mas status e histórico
            continuam salvos no banco. Para trazê-lo de volta, use <strong>Reativar lead</strong>.
          </p>
        )}
        {inicial && (
          <p className="section-note" style={{ marginBottom: "14px" }} data-origem-garimpo>
            Endereço e tipo vieram do <strong>Garimpo em Campo</strong>. Confira, informe o
            proprietário e o telefone quando souber, e salve para criar a oportunidade no
            Pipeline. As passagens e fotos continuam no Garimpo, ligadas a esta oportunidade.
          </p>
        )}
        {principalDeste && (
          <p className="section-note" style={{ marginBottom: "14px" }}>
            <IconeDesdobrar /> Esta é uma <strong>unidade</strong> de{" "}
            {principalDeste.codigo || principalDeste.endereco}. Ela conta na carteira, na locação e
            na comissão, mas <strong>não</strong> como uma angariação nova — a captação foi uma só e
            está registrada no imóvel principal, junto com as tentativas e as notas.
          </p>
        )}
        {unidades.length > 0 && (
          <p className="section-note" style={{ marginBottom: "14px" }}>
            <IconeDesdobrar /> Este imóvel foi desdobrado em{" "}
            <strong>
              {unidades.length === 1 ? "1 unidade" : `${unidades.length} unidades`}
            </strong>{" "}
            ({unidades.map((u) => u.unidade || u.codigo || u.tipo).join(", ")}). A captação continua
            contando uma vez, aqui.
          </p>
        )}
        <fieldset>
          <legend>Dados do imóvel</legend>
          <div className="field-row-3">
            <div className="field-group">
              <label>Código do imóvel</label>
              <input type="text" value={codigo ?? ""} onChange={(e) => setCodigo(e.target.value)} placeholder="Ex: LD-01" />
              {!imovel && <div className="field-hint">Sugerido automaticamente — pode editar ou apagar.</div>}
            </div>
            <div className="field-group">
              <label>Referência CRM</label>
              <input type="text" value={referenciaCrm ?? ""} onChange={(e) => setReferenciaCrm(e.target.value)} placeholder="Ex: 45231" />
            </div>
            <div className="field-group">
              <label>Tipo do imóvel</label>
              <select value={tipo ?? ""} onChange={(e) => setTipo(e.target.value)}>
                {promocao && !tipo && <option value="" disabled>Selecione o tipo</option>}
                {TIPOS_IMOVEL.map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
            </div>
          </div>
          <div className="field-hint" style={{ marginTop: "-6px" }}>
            A <strong>Referência CRM</strong> é o código que o sistema da imobiliária gera para o
            imóvel angariado — aparece nos relatórios.
          </div>
          <div className="field-group">
            <label>CEP</label>
            <div className="geocode-box">
              <input
                type="text"
                value={cep ?? ""}
                placeholder="00000-000"
                maxLength={9}
                style={{ maxWidth: "160px" }}
                onChange={(e) => setCep(maskCEP(e.target.value))}
                onBlur={() => {
                  if (cep.replace(/\D/g, "").length === 8) aoBuscarCep();
                }}
              />
              <button type="button" className="btn btn-sm" onClick={aoBuscarCep}>
                🔍 Buscar CEP
              </button>
              <span className={`geocode-status ${cepStatus.tone}`}>{cepStatus.msg}</span>
            </div>
            <div className="field-hint">Preenche endereço, bairro e cidade automaticamente e já localiza no mapa.</div>
          </div>
          <div className="field-group">
            <label>Endereço</label>
            <EnderecoAutocompleteViaCep
              value={endereco}
              cidade={cidade}
              estado={estado}
              onChange={setEndereco}
              onSelecionar={aplicarEnderecoViaCep}
            />
            {duplicados.length > 0 && (
              <div className="field-hint" style={{ color: "var(--danger, #d64545)", fontWeight: 600 }}>
                ⚠️ {descreverDuplicados(duplicados)} Confira antes de cadastrar de novo.
              </div>
            )}
          </div>
          <div className="field-row-3">
            <div className="field-group">
              <label>Bairro</label>
              <input type="text" value={bairro ?? ""} onChange={(e) => setBairro(e.target.value)} />
            </div>
            <div className="field-group">
              <label>Cidade</label>
              <input
                type="text"
                value={cidade ?? ""}
                onChange={(e) => {
                  cidadeEstadoProtegidos.current = true;
                  setCidade(e.target.value);
                }}
              />
            </div>
            <div className="field-group">
              <label>Estado / UF</label>
              <input
                type="text"
                value={estado}
                maxLength={2}
                onChange={(e) => {
                  cidadeEstadoProtegidos.current = true;
                  setEstado(e.target.value.toUpperCase());
                }}
                placeholder="UF"
              />
            </div>
          </div>
          <div className="field-row-3">
            <div className="field-group">
              <label>Nº do apartamento / unidade</label>
              <input type="text" value={unidade ?? ""} onChange={(e) => setUnidade(e.target.value)} placeholder="Ex: 101" />
            </div>
            <div className="field-group">
              <label>Bloco / torre</label>
              <input type="text" value={bloco ?? ""} onChange={(e) => setBloco(e.target.value)} placeholder="Ex: B" />
            </div>
            <div className="field-group">
              <label>Edifício / condomínio</label>
              <input
                type="text"
                list="edificios-list"
                value={edificio ?? ""}
                onChange={(e) => setEdificio(e.target.value)}
                placeholder="Ex: Ed. Solar das Palmeiras"
              />
              <datalist id="edificios-list">
                {edificios.map((nome) => (
                  <option key={nome} value={nome}></option>
                ))}
              </datalist>
            </div>
          </div>
          <div className="field-hint" style={{ marginTop: "-6px" }}>
            Preencha quando for apartamento, kitnet ou imóvel em condomínio. O
            <strong> nº da unidade</strong> e o <strong>bloco</strong> são o que diferenciam dois
            imóveis no mesmo endereço — sem eles, o ap 101 e o ap 202 pareceriam cadastro repetido.
          </div>
          <div className="field-row-3">
            <div className="field-group">
              <label>Quartos</label>
              <input type="number" min="0" value={quartos} onChange={(e) => setQuartos(e.target.value)} />
            </div>
            <div className="field-group">
              <label>Banheiros</label>
              <input type="number" min="0" value={banheiros} onChange={(e) => setBanheiros(e.target.value)} />
            </div>
            <div className="field-group">
              <label>Vagas de garagem</label>
              <input type="number" min="0" value={vagas} onChange={(e) => setVagas(e.target.value)} />
            </div>
          </div>
          <div className="field-row">
            <div className="field-group">
              <label>Área útil (m²)</label>
              <input
                type="number"
                min="1"
                max="100000"
                step="0.1"
                inputMode="decimal"
                value={areaUtilM2}
                onChange={(e) => setAreaUtilM2(e.target.value)}
                placeholder="Ex.: 72"
                data-campo="area-util-m2"
              />
              <div className="field-hint">Área privativa ou construída.</div>
            </div>
            <div className="field-group">
              <label>Área total (m²)</label>
              <input
                type="number"
                min="1"
                max="1000000"
                step="0.1"
                inputMode="decimal"
                value={areaTotalM2}
                onChange={(e) => setAreaTotalM2(e.target.value)}
                placeholder="Ex.: 180"
                data-campo="area-total-m2"
              />
              <div className="field-hint">Inclui terreno ou áreas comuns — usada também na Avaliação.</div>
            </div>
          </div>
          <div className="field-group">
            <label>Finalidade</label>
            <select
              value={finalidade}
              onChange={(e) => setFinalidade(e.target.value as FinalidadeImovel | "")}
              data-campo="finalidade"
            >
              {!imovel && <option value="" disabled>Selecione a finalidade</option>}
              {imovel && !finalidadeGravada && <option value="">Não informado</option>}
              {FINALIDADES_IMOVEL.map((f) => (
                <option key={f} value={f}>
                  {ROTULO_FINALIDADE_IMOVEL[f]}
                </option>
              ))}
            </select>
            {(aluguelGuardado || atrasoGuardado || vendaGuardada) && (
              <div className="field-hint" data-valor-guardado>
                {aluguelGuardado && `O valor do aluguel (${fmtMoney(numOrNull(valorAluguel))}) continua guardado. `}
                {atrasoGuardado && `O valor em caso de atraso (${fmtMoney(numOrNull(valorAluguelAtraso))}) continua guardado. `}
                {vendaGuardada && `O valor de venda (${fmtMoney(numOrNull(valorVenda))}) continua guardado. `}
                Nada é apagado ao trocar a finalidade.
              </div>
            )}
          </div>
          <div className={mostraAluguel && mostraVenda ? "field-row-3" : "field-row"}>
            {mostraAluguel && (
              <div className="field-group">
                <label>Valor do aluguel (R$)</label>
                <input type="number" min="0" step="0.01" value={valorAluguel} onChange={(e) => setValorAluguel(e.target.value)} data-campo="valor-aluguel" />
                <div className="field-hint">O que o proprietário quer receber — é este que vai ao anúncio.</div>
              </div>
            )}
            {mostraVenda && (
              <div className="field-group">
                <label>Valor de venda (R$)</label>
                <input type="number" min="0" step="0.01" value={valorVenda} onChange={(e) => setValorVenda(e.target.value)} data-campo="valor-venda" />
                <div className="field-hint">O preço pedido na venda. Em branco é não informado.</div>
              </div>
            )}
            <div className="field-group">
              <label>Valor do condomínio (R$)</label>
              <input type="number" min="0" step="0.01" value={valorCondominio} onChange={(e) => setValorCondominio(e.target.value)} data-campo="valor-condominio" />
            </div>
          </div>
          {/* O atraso é do aluguel: aparece junto com ele (inclusive no imóvel
              antigo sem finalidade) e some numa venda pura, sem perder o valor. */}
          {mostraAluguel && (
            <div className="field-group">
              <label>Valor em caso de atraso (R$)</label>
              <input type="number" min="0" step="0.01" value={valorAluguelAtraso} onChange={(e) => setValorAluguelAtraso(e.target.value)} data-campo="valor-atraso" />
              {/* Existe porque é a base da SOLICITAÇÃO de angariação, não do
                  anúncio. Deixar em branco não quebra nada: a solicitação cai
                  no valor do aluguel. */}
              <div className="field-hint">
                Aluguel mais o acréscimo da campanha. É sobre ele que a solicitação de angariação
                calcula a comissão. Em branco, ela usa o valor do aluguel.
              </div>
            </div>
          )}
          <div className="field-group">
            <label>Onde encontrou o imóvel</label>
            <select value={origemImovel ?? ""} onChange={(e) => setOrigemImovel(e.target.value)}>
              <option value="">Não informado</option>
              {/* Padrões + preferências + portais aprendidos da própria carteira.
                  Preserva ainda a origem atual durante a edição. */}
              {[...new Set([...origensDisponiveis, ...(origemImovel ? [origemImovel] : [])])].map((o) => (
                <option key={o} value={o}>
                  {o}
                </option>
              ))}
            </select>
          </div>
          <div
            className="field-group field-autocomplete"
            onBlur={(e) => { if (!e.currentTarget.contains(e.relatedTarget)) setConcorrentesAberto(false); }}
          >
            <label>Garimpado no site de qual imobiliária?</label>
            <input
              type="text"
              value={concorrentesAberto ? concorrenteTermo : imobiliariaConcorrente}
              onChange={(e) => {
                setConcorrenteTermo(e.target.value);
                setImobiliariaConcorrente(e.target.value);
                setConcorrentesAberto(true);
              }}
              onFocus={() => { setConcorrenteTermo(""); setConcorrentesAberto(true); }}
              onKeyDown={(e) => {
                if (e.key === "Escape") setConcorrentesAberto(false);
                if (e.key === "Enter" && concorrentesSugeridos[0]) {
                  e.preventDefault();
                  setImobiliariaConcorrente(concorrentesSugeridos[0]);
                  setConcorrenteTermo(concorrentesSugeridos[0]);
                  setConcorrentesAberto(false);
                }
              }}
              placeholder="Se achou o anúncio no site de outra imobiliária, informe qual"
              role="combobox"
              aria-expanded={concorrentesAberto}
              aria-controls="imobiliarias-concorrentes-sugestoes"
              aria-autocomplete="list"
            />
            {concorrentesAberto && (
              <div id="imobiliarias-concorrentes-sugestoes" className="modal-suggestion-options" role="listbox">
                <button
                  type="button"
                  role="option"
                  aria-selected={!imobiliariaConcorrente}
                  onClick={() => {
                    setImobiliariaConcorrente("");
                    setConcorrenteTermo("");
                    setConcorrentesAberto(false);
                  }}
                >
                  Nenhuma imobiliária
                </button>
                {concorrentesSugeridos.map((nome) => (
                  <button
                    key={nome}
                    type="button"
                    role="option"
                    aria-selected={imobiliariaConcorrente === nome}
                    onClick={() => {
                      setImobiliariaConcorrente(nome);
                      setConcorrenteTermo(nome);
                      setConcorrentesAberto(false);
                    }}
                  >
                    {nome}
                  </button>
                ))}
                {concorrenteTermo.trim() && concorrentesSugeridos.length === 0 && (
                  <div className="modal-suggestion-new">O novo nome será salvo ao confirmar o imóvel.</div>
                )}
              </div>
            )}
            <div className="field-hint">
              Preencha quando você encontrou este imóvel no site/vitrine de outra imobiliária e foi
              atrás de angariar. É a fonte do garimpo — deixe em branco se a oportunidade não veio
              daí. Nomes já usados viram sugestão nos próximos cadastros.
            </div>
          </div>
        </fieldset>

        <fieldset>
          <legend>Localização no mapa</legend>
          <div className="geocode-box">
            <button type="button" className="btn btn-sm" onClick={() => localizarNoMapa()}>
              📍 Buscar aproximado
            </button>
            <button type="button" className="btn btn-sm" onClick={abrirNoGoogleMaps}>
              🔗 Conferir no Google Maps
            </button>
            <span className={`geocode-status ${geocodeStatus.tone}`}>{geocodeStatus.msg}</span>
          </div>
          <MiniMapa
            lat={latitude}
            lng={longitude}
            zoom={zoomMapa}
            visivel={mapaVisivel}
            aoEscolherPonto={(la, ln, origem) => {
              setLatitude(la);
              setLongitude(ln);
              setGeocodeStatus({
                msg: origem === "clique" ? "Localização definida manualmente pelo clique." : "Localização ajustada manualmente.",
                tone: "ok",
              });
            }}
          />
          <div className="map-mini-hint">
            <strong>Para o pino ficar no lugar certo:</strong> clique em &quot;Conferir no Google
            Maps&quot; pra ver a casa exata, depois clique nesse ponto aqui no mapinha abaixo (não
            precisa arrastar — um clique já reposiciona o pino).
          </div>
        </fieldset>

        <fieldset>
          <legend>Proprietário</legend>
          <div className="field-row">
            <div className="field-group">
              <label>Nome do proprietário</label>
              {/* Ajusta a caixa ao sair do campo, e não a cada tecla: durante a
                  digitação o texto está sempre "todo minúsculo" e a correção
                  brigaria com quem digita. No blur o valor já está inteiro. */}
              <input
                type="text"
                value={proprietarioNome ?? ""}
                onChange={(e) => setProprietarioNome(e.target.value)}
                onBlur={(e) => setProprietarioNome(nomeProprio(e.target.value))}
              />
            </div>
            <div className="field-group">
              <label>Telefone principal</label>
              <input
                type="tel"
                value={proprietarioTelefone ?? ""}
                onChange={(e) => setProprietarioTelefone(e.target.value)}
                placeholder="(43) 9...."
              />
            </div>
          </div>
          {(() => {
            const anterior = (imovel?.proprietarioTelefone || "").trim();
            const atual = (proprietarioTelefone || "").trim();
            const mudou =
              Boolean(imovel && anterior) &&
              telefoneCanonico(anterior) !== telefoneCanonico(atual) &&
              anterior !== atual;
            if (!mudou) return null;
            return (
              <div className="possiveis-troca-aviso" role="status">
                <label className="possiveis-check">
                  <input
                    type="checkbox"
                    checked={guardarAnteriorAoTrocar}
                    onChange={(e) => setGuardarAnteriorAoTrocar(e.target.checked)}
                  />
                  <span>
                    Guardar o número anterior (<b>{anterior}</b>) em possíveis números ao salvar
                  </span>
                </label>
                {guardarAnteriorAoTrocar && (
                  <label className="possiveis-check sub">
                    <input
                      type="checkbox"
                      checked={marcarAnteriorComoErrado}
                      onChange={(e) => setMarcarAnteriorComoErrado(e.target.checked)}
                    />
                    <span>Marcar o número anterior como errado / sem WhatsApp</span>
                  </label>
                )}
              </div>
            );
          })()}
          <div className="possiveis-box">
            <div className="possiveis-head">
              <strong>Possíveis números ({telefonesPossiveis.length})</strong>
              <small>Cole um ou vários números separados por vírgula ou quebra de linha</small>
            </div>
            <div className="possiveis-add-row">
              <input
                type="text"
                value={novoTelefonePossivel}
                onChange={(e) => {
                  setNovoTelefonePossivel(e.target.value);
                  if (erroTelefonePossivel) setErroTelefonePossivel(null);
                }}
                onKeyDown={(e) => {
                  if (e.key === "Enter") {
                    e.preventDefault();
                    const res = adicionarTelefonesPossiveis(
                      telefonesPossiveis,
                      proprietarioTelefone,
                      novoTelefonePossivel,
                      { rotulo: novoRotuloPossivel, data: todayISO(), gerarId: uid },
                    );
                    if (res.erro) {
                      setErroTelefonePossivel(res.erro);
                    } else {
                      setTelefonesPossiveis(res.lista);
                      setNovoTelefonePossivel("");
                      setNovoRotuloPossivel("");
                      setErroTelefonePossivel(null);
                    }
                  }
                }}
                placeholder="(43) 99999-0000, (43) 98888-1111..."
                aria-label="Adicionar possível número"
              />
              <input
                type="text"
                className="possiveis-rotulo-input"
                value={novoRotuloPossivel}
                onChange={(e) => setNovoRotuloPossivel(e.target.value)}
                placeholder="Rótulo (ex.: Copel, esposa)"
                aria-label="Rótulo opcional do possível número"
              />
              <button
                type="button"
                className="btn btn-secondary btn-sm"
                onClick={() => {
                  const res = adicionarTelefonesPossiveis(
                    telefonesPossiveis,
                    proprietarioTelefone,
                    novoTelefonePossivel,
                    { rotulo: novoRotuloPossivel, data: todayISO(), gerarId: uid },
                  );
                  if (res.erro) {
                    setErroTelefonePossivel(res.erro);
                  } else {
                    setTelefonesPossiveis(res.lista);
                    setNovoTelefonePossivel("");
                    setNovoRotuloPossivel("");
                    setErroTelefonePossivel(null);
                  }
                }}
              >
                + Adicionar
              </button>
            </div>
            {erroTelefonePossivel && <p className="possiveis-erro">{erroTelefonePossivel}</p>}
            {telefonesPossiveis.length > 0 && (
              <div className="possiveis-lista">
                {ordenarTelefonesPossiveis(telefonesPossiveis).map((item) => (
                  <div key={item.id} className={`possivel-item status-${item.status}`}>
                    <div className="possivel-item-info">
                      <span className="possivel-numero">{item.telefone}</span>
                      {item.rotulo && <span className="possivel-rotulo">{item.rotulo}</span>}
                      <span className={`possivel-status-badge status-${item.status}`}>
                        {ROTULO_STATUS_TELEFONE_POSSIVEL[item.status]}
                      </span>
                    </div>
                    <div className="possivel-item-acoes">
                      <button
                        type="button"
                        className="btn btn-sm btn-secondary"
                        title="Promover este número para Telefone principal (o anterior fica salvo nesta lista)"
                        onClick={() => {
                          const res = promoverTelefoneParaPrincipal(
                            proprietarioTelefone,
                            telefonesPossiveis,
                            { id: item.id },
                            { statusAnterior: "a-testar", rotuloAnterior: "Anterior", data: todayISO(), gerarId: uid },
                          );
                          if (!res) return;
                          setProprietarioTelefone(res.novoPrincipal);
                          setTelefonesPossiveis(res.novaLista);
                          setGuardarAnteriorAoTrocar(false);
                        }}
                      >
                        Tornar principal
                      </button>
                      <select
                        className="possivel-status-select"
                        value={item.status}
                        aria-label={`Status do número ${item.telefone}`}
                        onChange={(e) =>
                          setTelefonesPossiveis(
                            alterarStatusTelefonePossivel(
                              telefonesPossiveis,
                              item.id,
                              e.target.value as StatusTelefonePossivel,
                              todayISO(),
                            ),
                          )
                        }
                      >
                        <option value="a-testar">A testar</option>
                        <option value="confirmado">Confirmado</option>
                        <option value="errado">Errado / sem WhatsApp</option>
                      </select>
                      <button
                        type="button"
                        className="possivel-remover"
                        title="Remover da lista"
                        aria-label={`Remover ${item.telefone}`}
                        onClick={() => setTelefonesPossiveis(removerTelefonePossivel(telefonesPossiveis, item.id))}
                      >
                        ×
                      </button>
                    </div>
                  </div>
                ))}
              </div>
            )}
          </div>
          {(() => {
            const outros = outrosImoveisPorTelefone(proprietarioTelefone, imoveis, imovel?.id ?? null);
            if (outros.length === 0) return null;
            const nomeSugerido = !proprietarioNome.trim() ? nomeSugeridoDoProprietario(outros) : null;
            return (
              <div className="proprietario-vinculados-box" role="status">
                <div className="proprietario-vinculados-head">
                  <strong>
                    {imovel
                      ? `Este proprietário possui ${outros.length} outro${outros.length > 1 ? "s imóveis" : " imóvel"} na carteira`
                      : `Telefone já cadastrado na carteira (${outros.length} ${outros.length > 1 ? "imóveis" : "imóvel"})`}
                  </strong>
                  {nomeSugerido && (
                    <button
                      type="button"
                      className="btn btn-sm btn-ghost"
                      onClick={() => setProprietarioNome(nomeProprio(nomeSugerido))}
                    >
                      Usar nome &ldquo;{nomeSugerido}&rdquo;
                    </button>
                  )}
                </div>
                <div className="proprietario-outros-lista">
                  {outros.map((outro) => {
                    const rotulo = outro.codigo || outro.referenciaCrm || "Sem código";
                    const local = [outro.endereco, outro.bairro].filter(Boolean).join(" · ") || "Sem endereço";
                    return (
                      <button
                        key={outro.id}
                        type="button"
                        className="proprietario-outro-item"
                        onClick={() => abrirModal("imovel", outro.id)}
                      >
                        <span className="proprietario-outro-topo">
                          <strong>{rotulo}</strong>
                          <span className={`proprietario-outro-status${outro.retirado ? " retirado" : ""}`}>
                            {outro.retirado ? "Retirado" : outro.status || "-"}
                          </span>
                        </span>
                        <span className="proprietario-outro-endereco">{local}</span>
                      </button>
                    );
                  })}
                </div>
              </div>
            );
          })()}
          <div className="field-group">
            <label>Forma de abordagem</label>
            <select value={formaAbordagem ?? ""} onChange={(e) => setFormaAbordagem(e.target.value)}>
              <option value="">Não informado</option>
              {FORMAS_ABORDAGEM.map((a) => (
                <option key={a} value={a}>
                  {a}
                </option>
              ))}
            </select>
            {!imovel?.formaAbordagem && canalDoHistorico && (
              <div className="field-hint">
                Preenchido a partir das tentativas registradas: o primeiro contato saiu por{" "}
                <strong>{canalDoHistorico}</strong>. Ajuste se não foi assim.
              </div>
            )}
          </div>
        </fieldset>

        <fieldset>
          <legend>Funil &amp; status</legend>
          <div className="field-row">
            <div className="field-group">
              <label>Data do primeiro contato</label>
              <input type="date" value={dataAngariacao ?? ""} onChange={(e) => setDataAngariacao(e.target.value)} />
            </div>
            <div className="field-group">
              <label>Responsável</label>
              <input
                type="text"
                list="responsaveis-list"
                value={responsavel ?? ""}
                onChange={(e) => setResponsavel(e.target.value)}
              />
              <datalist id="responsaveis-list">
                {responsaveis.map((nome) => (
                  <option key={nome} value={nome}></option>
                ))}
              </datalist>
            </div>
          </div>
          <div className="field-group">
            <label>Status atual</label>
            <select value={status} onChange={(e) => setStatus(e.target.value)}>
              {STATUS_ALL.map((s) => (
                <option key={s} value={s} disabled={s === "Locado" && imovel?.status !== "Locado"}>
                  {s === "Locado" && imovel?.status !== "Locado" ? "Locado — use a ação do Pipeline" : s}
                </option>
              ))}
            </select>
            <div className="field-hint">
              O imóvel só conta como &quot;angariado&quot; nas metas e no dashboard quando o status
              chega em <strong>Angariado</strong> — mudar o status registra a data automaticamente
              para esse e outros cálculos. Para locar, selecione o imóvel no Pipeline e use
              <strong> Marcar como locado</strong>; assim o repasse é validado e criado junto.
            </div>
          </div>
          <div className="field-group">
            <label>Observações</label>
            <textarea
              value={observacoes ?? ""}
              onChange={(e) => setObservacoes(e.target.value)}
              placeholder="Notas gerais, combinados com o proprietário..."
            />
          </div>
        </fieldset>

        <fieldset style={semPausa(status) ? { display: "none" } : undefined}>
          <legend>Pausar follow-up</legend>
          <div className="field-group">
            <label>Retomar contato a partir de</label>
            <input type="date" value={pausadoAte ?? ""} onChange={(e) => setPausadoAte(e.target.value)} />
            <div className="field-hint">
              Use quando o proprietário pedir pra falar depois (viagem, férias, etc). Enquanto a data
              não chegar, o sistema não marca esse imóvel como &quot;parado&quot;.
            </div>
          </div>
          <div className="field-group" style={pausadoAte ? undefined : { display: "none" }}>
            <label style={{ display: "flex", alignItems: "center", gap: "8px", textTransform: "none", fontSize: "13px", cursor: "pointer" }}>
              <input
                type="checkbox"
                style={{ width: "auto" }}
                checked={criarLembretePausa}
                onChange={(e) => setCriarLembretePausa(e.target.checked)}
              />
              Criar lembrete na agenda para essa data
            </label>
          </div>
        </fieldset>

        <fieldset style={pedeMotivo(status) ? undefined : { display: "none" }}>
          <legend>Motivo</legend>
          <div className="field-group">
            {/* "Por que não avançou" deixou de servir quando entrou o motivo de
                perda PÓS-captação: ali o imóvel avançou — foi angariado — e o
                que se perdeu foi a locação. */}
            <label>Por que encerrou</label>
            <select value={motivoPerda ?? ""} onChange={(e) => setMotivoPerda(e.target.value)}>
              <option value="">Não informado</option>
              {MOTIVOS_PERDA.map((m) => (
                <option key={m} value={m}>
                  {m}
                </option>
              ))}
            </select>
          </div>
          <div className="field-group" style={motivoPerda === "Outro" ? undefined : { display: "none" }}>
            <label>Detalhe</label>
            <input
              type="text"
              value={motivoPerdaOutro ?? ""}
              onChange={(e) => setMotivoPerdaOutro(e.target.value)}
              placeholder="Descreva o motivo"
            />
          </div>
        </fieldset>

        {/* A linha do tempo vem do imóvel JÁ SALVO (`imovel`), e não do estado
            do formulário: ela conta o que aconteceu, não o que está sendo
            digitado. Recalculá-la a cada tecla faria a data de um marco mudar
            no meio da edição, antes de qualquer coisa ter sido gravada. */}
        {imovel && <TimelineImovel imovel={imovel} />}

        {/* O que o Sistema Principal informou — só leitura, e é o ponto.
            Estes fatos não se editam aqui porque a fonte oficial deles é o
            outro sistema: um campo editável convidaria o corretor a "corrigir"
            a data da assinatura no painel, e aí os dois sistemas passariam a
            discordar sobre o mesmo contrato — exatamente o que a integração
            existe para acabar. Aparece só quando há algo a mostrar. */}
        {imovel && (imovel.autorizacaoAssinadaEm || imovel.locadoEm || imovel.contratoNumero) && (
          <fieldset>
            <legend>Sistema Principal</legend>
            <div className="field-row">
              {imovel.autorizacaoAssinadaEm && (
                <div className="field-group">
                  <label>Autorização assinada em</label>
                  <div className="field-hint" style={{ fontSize: "13px" }}>
                    {fmtDate(imovel.autorizacaoAssinadaEm)}
                    {imovel.autorizacaoResponsavel ? ` · ${imovel.autorizacaoResponsavel}` : ""}
                  </div>
                </div>
              )}
              {imovel.locadoEm && (
                <div className="field-group">
                  <label>Locado em</label>
                  <div className="field-hint" style={{ fontSize: "13px" }}>{fmtDate(imovel.locadoEm)}</div>
                </div>
              )}
              {imovel.contratoNumero && (
                <div className="field-group">
                  <label>Contrato</label>
                  <div className="field-hint" style={{ fontSize: "13px" }}>{imovel.contratoNumero}</div>
                </div>
              )}
            </div>
          </fieldset>
        )}

        <fieldset style={status === "Locado" ? undefined : { display: "none" }}>
          <legend>Comissão</legend>
          <div className="field-group">
            <label style={{ display: "flex", alignItems: "center", gap: "8px", textTransform: "none", fontSize: "13px", cursor: "pointer" }}>
              <input
                type="checkbox"
                style={{ width: "auto" }}
                checked={comissaoRecebida}
                onChange={(e) => setComissaoRecebida(e.target.checked)}
              />
              Comissão recebida
            </label>
          </div>
          <div className="field-row" style={{ display: comissaoRecebida ? "grid" : "none" }}>
            <div className="field-group">
              <label>Valor recebido (R$)</label>
              <input
                type="number"
                min="0"
                step="0.01"
                value={comissaoRecebidaValor}
                onChange={(e) => setComissaoRecebidaValor(e.target.value)}
                placeholder={`Estimativa: ${fmtMoney((numOrNull(valorAluguel) || 0) * (comissaoPercent / 100))}`}
              />
            </div>
            <div className="field-group">
              <label>Data do recebimento</label>
              <input type="date" value={comissaoRecebidaData ?? ""} onChange={(e) => setComissaoRecebidaData(e.target.value)} />
            </div>
          </div>
          {imovel && (
            <div className="field-group">
              <button type="button" className="btn btn-sm" onClick={irParaSolicitacao}>
                Gerar solicitação de angariação
              </button>
              <div className="field-hint">
                O documento de cobrança da comissão, para o financeiro da imobiliária.
              </div>
            </div>
          )}
        </fieldset>
      </div>
      <div className="modal-foot">
        <div className="modal-foot-secondary">
          {imovel && (
            <button type="button" className="btn btn-ghost" onClick={irParaAvaliacao}>
              Avaliar imóvel
            </button>
          )}
          {imovel && (
            <button type="button" className="btn btn-ghost" onClick={irParaInvestigador}>
              Investigar na web
            </button>
          )}
          {imovel && (
            <button type="button" className="btn btn-ghost" onClick={() => abrirModal("mensagemAgendada", undefined, undefined, imovel.id)}>
              Agendar mensagem
            </button>
          )}
          {imovel && (
            <button type="button" className="btn btn-ghost btn-danger" onClick={excluir}>
              Excluir imóvel
            </button>
          )}
          {imovel && podeDesdobrar(imovel) && (
            <button type="button" className="btn btn-ghost" onClick={irParaDesdobrar}>
              <IconeDesdobrar />
              Desdobrar em unidades
            </button>
          )}
          {imovel && podeRetirarDaCarteira(imovel) && (
            <button type="button" className="btn btn-ghost" onClick={retirarDaCarteira} disabled={salvando}>
              Retirar da carteira
            </button>
          )}
          {imovel && imovel.retirado === true && (
            retomadaB4 && <button type="button" className="btn btn-ghost" onClick={() => abrirRetomada(imovel.id)} disabled={salvando}>
              Programar retomada
            </button>
          )}
          {imovel && imovel.retirado === true && (
            <button type="button" className="btn btn-ghost" onClick={editarRetirada} disabled={salvando}>
              Editar retirada
            </button>
          )}
          {imovel && podeReativarNaCarteira(imovel) && (
            <button type="button" className="btn btn-ghost" onClick={reativarNaCarteira} disabled={salvando}>
              Reativar imóvel
            </button>
          )}
          {imovel && podeArquivarLead(imovel) && (
            <button
              type="button"
              className="btn btn-ghost"
              disabled={salvando}
              onClick={async () => {
                setSalvando(true);
                const r = await arquivarLeadsEmLote([imovel.id]);
                setSalvando(false);
                if (r.ok) fecharModal();
              }}
            >
              Arquivar lead
            </button>
          )}
          {imovel && podeReativarLeadArquivado(imovel) && (
            <button
              type="button"
              className="btn btn-ghost"
              disabled={salvando}
              onClick={async () => {
                setSalvando(true);
                const r = await reativarLeadsArquivadosEmLote([imovel.id]);
                setSalvando(false);
                if (r.ok) fecharModal();
              }}
            >
              Reativar lead
            </button>
          )}
        </div>
        <div className="modal-foot-primary">
          <button type="button" className="btn" onClick={fecharModal}>
            Cancelar
          </button>
          <button type="button" className="btn btn-primary" onClick={salvar} disabled={salvando}>
            {salvando ? "Salvando..." : imovel ? "Salvar alterações" : "Cadastrar imóvel"}
          </button>
        </div>
      </div>
    </>
  );
}
