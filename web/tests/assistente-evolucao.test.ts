import { describe, expect, it, vi } from "vitest";
import type { SupabaseClient } from "@supabase/supabase-js";
import { POLITICAS_ACOES_ASSISTENTE } from "@/lib/assistente/politicas";
import { CATALOGO_CAPACIDADES_ASSISTENTE } from "@/lib/assistente/capacidades";
import { textoResultadoConfirmacao } from "@/lib/assistente/confirmacao";
import {
  normalizarAcao,
  prepararReativacaoLeads,
  prepararRetiradaImovel,
  prepararNotaImovel,
  prepararAtualizacaoAluguel,
} from "@/lib/servidor/assistente/acoes";
import { executarFerramenta } from "@/lib/servidor/assistente/ferramentas";
import {
  analisarImoveisEncalhados,
  montarMensagemAjustePreco,
} from "@/lib/calculo/imoveisEncalhados";
import { montarAbordagemAnuncioRadar } from "@/lib/calculo/abordagemRadar";
import type { Imovel } from "@/lib/tipos";

describe("Evolução do Assistente: reativar arquivados, retirar imóvel e comparáveis de mercado", () => {
  it("define política de alto risco com confirmação obrigatória para reativação e retirada", () => {
    expect(POLITICAS_ACOES_ASSISTENTE.reativar_leads_em_lote).toEqual({
      nivel: "high",
      modo: "confirmacao",
      reversivel: true,
    });
    expect(POLITICAS_ACOES_ASSISTENTE.retirar_imovel_da_carteira).toEqual({
      nivel: "high",
      modo: "confirmacao",
      reversivel: true,
    });
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "reativar_leads_em_lote")).toBe(true);
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "retirar_imovel_da_carteira")).toBe(true);
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "consultar_comparaveis_mercado")).toBe(true);
  });

  it("normaliza e prepara reativar_leads_em_lote via RPC fechada", async () => {
    const sessaoId = "33333333-3333-4333-8333-333333333333";
    const acaoBruta = {
      id: "44444444-4444-4444-8444-444444444444",
      tipo: "reativar_leads_em_lote",
      estado: "ready_for_confirmation",
      expiraEm: "2026-12-01T20:00:00Z",
      entidade: {
        imoveis: [
          {
            id: "11111111-1111-4111-8111-111111111111",
            codigo: "LD-10",
            endereco: "Rua A, 10",
            statusPreparado: "Novo contato",
          },
        ],
      },
      dados: { quantidade: 1 },
    };
    const norm = normalizarAcao(acaoBruta);
    expect(norm?.tipo).toBe("reativar_leads_em_lote");
    expect(norm?.requerConfirmacao).toBe(true);

    const concluida = normalizarAcao({
      ...acaoBruta,
      estado: "succeeded",
      resultado: {
        reativados: [{ id: "11111111-1111-4111-8111-111111111111", codigo: "LD-10" }],
        ignorados: [],
        totalReativados: 1,
        totalIgnorados: 0,
      },
    });
    expect(concluida && textoResultadoConfirmacao(concluida)).toContain("1 lead foi reativado");

    const rpc = vi.fn().mockResolvedValue({ data: { ok: true, acao: acaoBruta }, error: null });
    const resp = await prepararReativacaoLeads({ rpc } as unknown as SupabaseClient, { sessaoId, imovelIds: null });
    expect(resp.ok).toBe(true);
    expect(rpc).toHaveBeenCalledWith("preparar_acao_assistente_reativar_leads", {
      p_sessao_id: sessaoId,
      p_imovel_ids: null,
    });
  });

  it("normaliza e prepara retirar_imovel_da_carteira via RPC fechada", async () => {
    const sessaoId = "33333333-3333-4333-8333-333333333333";
    const imovelId = "11111111-1111-4111-8111-111111111111";
    const acaoBruta = {
      id: "55555555-5555-4555-8555-555555555555",
      tipo: "retirar_imovel_da_carteira",
      estado: "ready_for_confirmation",
      expiraEm: "2026-12-01T20:00:00Z",
      entidade: {
        imovelId,
        codigo: "LD-152",
        endereco: "Av. Higienópolis, 500",
        responsavel: "João",
      },
      dados: { motivo: "locado-outra-imobiliaria", observacao: null },
    };
    const norm = normalizarAcao(acaoBruta);
    expect(norm?.tipo).toBe("retirar_imovel_da_carteira");
    expect(norm?.requerConfirmacao).toBe(true);

    const concluida = normalizarAcao({
      ...acaoBruta,
      estado: "succeeded",
      resultado: { imovelId, retiradoEm: "2026-12-01", motivo: "locado-outra-imobiliaria" },
    });
    expect(concluida && textoResultadoConfirmacao(concluida)).toContain("Imóvel retirado da carteira");

    const rpc = vi.fn().mockResolvedValue({ data: { ok: true, acao: acaoBruta }, error: null });
    const resp = await prepararRetiradaImovel({ rpc } as unknown as SupabaseClient, {
      sessaoId,
      imovelId,
      motivo: "locado-outra-imobiliaria",
      observacao: null,
    });
    expect(resp.ok).toBe(true);
    expect(rpc).toHaveBeenCalledWith("preparar_acao_assistente_retirar_imovel", {
      p_sessao_id: sessaoId,
      p_imovel_id: imovelId,
      p_motivo: "locado-outra-imobiliaria",
      p_observacao: null,
    });
  });

  it("consultar_mercado_comparaveis calcula mediana, mínimo e máximo sob user_id", async () => {
    const linhas = [
      { titulo: "Ap 1", tipo: "Apartamento", bairro: "Centro", cidade: "Londrina", quartos: 2, area_m2: 65, valor_anunciado: 1800, valor_condominio: 350, portal: "olx", ultimo_visto_em: "2026-12-01T10:00:00Z" },
      { titulo: "Ap 2", tipo: "Apartamento", bairro: "Centro", cidade: "Londrina", quartos: 2, area_m2: 70, valor_anunciado: 2200, valor_condominio: 400, portal: "olx", ultimo_visto_em: "2026-12-01T09:00:00Z" },
      { titulo: "Ap 3", tipo: "Apartamento", bairro: "Centro", cidade: "Londrina", quartos: 2, area_m2: 75, valor_anunciado: 2600, valor_condominio: 450, portal: "olx", ultimo_visto_em: "2026-12-01T08:00:00Z" },
    ];
    const eq = vi.fn();
    const ilike = vi.fn();
    const chain = {
      select: vi.fn().mockReturnThis(),
      eq: (...args: unknown[]) => { eq(...args); return chain; },
      ilike: (...args: unknown[]) => { ilike(...args); return chain; },
      order: vi.fn().mockReturnThis(),
      limit: vi.fn().mockReturnThis(),
      then: (resolve: (v: { data: typeof linhas; error: null }) => void) => resolve({ data: linhas, error: null }),
    };
    const supabase = { from: vi.fn().mockReturnValue(chain) } as unknown as SupabaseClient;

    const res = await executarFerramenta(
      "consultar_mercado_comparaveis",
      { bairro: "Centro", cidade: "Londrina", tipo: "Apartamento", quartos: 2, limite: 5 },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Qual a mediana de aluguel no Centro?",
      [],
    );

    expect(eq).toHaveBeenCalledWith("user_id", "user-1");
    expect(eq).toHaveBeenCalledWith("quartos", 2);
    expect(res.dados).toMatchObject({
      totalEncontrado: 3,
      medianaValorAnunciado: 2200,
      minimoValorAnunciado: 1800,
      maximoValorAnunciado: 2600,
    });
    expect(res.bloco?.tipo).toBe("metricas");
  });

  it("fazer_avaliacao_rapida roda o motor oficial com comparáveis internos e externos e compara pretensão", async () => {
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "fazer_avaliacao_rapida")).toBe(true);

    const imoveisDb = [
      {
        id: "imv-1",
        codigo: "LD-101",
        endereco: "Rua Paranaguá, 100",
        bairro: "Centro",
        cidade: "Londrina",
        estado: "PR",
        tipo: "Apartamento",
        area_util_m2: 68,
        quartos: 2,
        banheiros: 1,
        vagas: 1,
        valor_aluguel: 2200,
        status: "Locado",
        locado_em: "2026-11-15",
      },
      {
        id: "imv-2",
        codigo: "LD-102",
        endereco: "Rua Paranaguá, 220",
        bairro: "Centro",
        cidade: "Londrina",
        estado: "PR",
        tipo: "Apartamento",
        area_util_m2: 72,
        quartos: 2,
        banheiros: 2,
        vagas: 1,
        valor_aluguel: 2400,
        status: "Publicado",
        data_angariacao: "2026-11-20",
      },
    ];
    const comparaveisDb = [
      {
        id: "cmp-1",
        portal: "olx",
        id_externo: "ext-1",
        url: "https://olx.com.br/1",
        titulo: "Apto Centro 70m2",
        tipo: "Apartamento",
        endereco: "Rua Sergipe, 300",
        bairro: "Centro",
        cidade: "Londrina",
        estado: "PR",
        area_m2: 70,
        area_privativa_m2: 70,
        area_total_m2: null,
        quartos: 2,
        banheiros: 1,
        vagas: 1,
        valor_anunciado: 2300,
        publicado_em: "2026-11-25T10:00:00Z",
        ultimo_visto_em: "2026-11-30T10:00:00Z",
        status_anuncio: "ativo",
      },
    ];

    const criarChain = (rows: unknown) => {
      const chain = {
        select: vi.fn().mockReturnThis(),
        eq: vi.fn().mockReturnThis(),
        in: vi.fn().mockReturnThis(),
        or: vi.fn().mockReturnThis(),
        gte: vi.fn().mockReturnThis(),
        lte: vi.fn().mockReturnThis(),
        order: vi.fn().mockReturnThis(),
        limit: vi.fn().mockReturnThis(),
        maybeSingle: vi.fn().mockResolvedValue({ data: rows, error: null }),
        then: (resolve: (v: { data: unknown; error: null }) => void) => resolve({ data: rows, error: null }),
      };
      return chain;
    };

    const supabase = {
      from: vi.fn((tabela: string) => {
        if (tabela === "imoveis") return criarChain(imoveisDb);
        if (tabela === "comparaveis_mercado") return criarChain(comparaveisDb);
        if (tabela === "user_config") return criarChain({ cidade_padrao: "Londrina", uf_padrao: "PR" });
        return criarChain([]);
      }),
    } as unknown as SupabaseClient;

    const res = await executarFerramenta(
      "fazer_avaliacao_rapida",
      {
        codigo_imovel: null,
        finalidade: "locacao",
        tipo: "Apartamento",
        endereco: "Rua Paranaguá, 150",
        bairro: "Centro",
        cidade: null,
        estado: null,
        area_m2: 70,
        area_total_m2: null,
        quartos: 2,
        banheiros: 1,
        vagas: 1,
        conservacao: "Bom",
        diferenciais: null,
        valor_proprietario: 2800,
      },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Avalia um apartamento de 70m2 no Centro",
      [],
    );

    const dados = res.dados as Record<string, unknown>;
    expect(dados.situacao).toBe("calculada");
    expect(typeof dados.valorRecomendado).toBe("number");
    expect(Number(dados.valorRecomendado)).toBeGreaterThanOrEqual(2000);
    expect(Number(dados.valorRecomendado)).toBeLessThanOrEqual(2600);
    expect(dados.comparacaoPretensao).toMatchObject({ direcao: "acima" });
    expect(typeof dados.mensagemProprietario).toBe("string");
    expect(String(dados.mensagemProprietario)).toContain("acima da referência");
    expect(res.bloco?.tipo).toBe("avaliacao_rapida");
  });

  it("fazer_avaliacao_rapida não inventa preço quando faltam dados ou comparáveis", async () => {
    const criarChain = (rows: unknown) => ({
      select: vi.fn().mockReturnThis(),
      eq: vi.fn().mockReturnThis(),
      in: vi.fn().mockReturnThis(),
      gte: vi.fn().mockReturnThis(),
      lte: vi.fn().mockReturnThis(),
      order: vi.fn().mockReturnThis(),
      limit: vi.fn().mockReturnThis(),
      maybeSingle: vi.fn().mockResolvedValue({ data: rows, error: null }),
      then: (resolve: (v: { data: unknown; error: null }) => void) => resolve({ data: rows, error: null }),
    });
    const supabase = {
      from: vi.fn((tabela: string) => (tabela === "user_config" ? criarChain(null) : criarChain([]))),
    } as unknown as SupabaseClient;

    const resSemDados = await executarFerramenta(
      "fazer_avaliacao_rapida",
      {
        codigo_imovel: null,
        finalidade: "locacao",
        tipo: "Apartamento",
        endereco: null,
        bairro: "Centro",
        cidade: "Londrina",
        estado: "PR",
        area_m2: null,
        area_total_m2: null,
        quartos: 2,
        banheiros: null,
        vagas: 1,
        conservacao: "Bom",
        diferenciais: null,
        valor_proprietario: null,
      },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Avalia um apto no Centro",
      [],
    );
    expect(resSemDados.dados).toMatchObject({
      dadosInsuficientes: true,
      camposFaltando: ["área útil em m²"],
    });

    const resSemComparaveis = await executarFerramenta(
      "fazer_avaliacao_rapida",
      {
        codigo_imovel: null,
        finalidade: "locacao",
        tipo: "Apartamento",
        endereco: "Rua X, 10",
        bairro: "Centro",
        cidade: "Londrina",
        estado: "PR",
        area_m2: 70,
        area_total_m2: null,
        quartos: 2,
        banheiros: 1,
        vagas: 1,
        conservacao: "Bom",
        diferenciais: null,
        valor_proprietario: null,
      },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Avalia um apto de 70m2 no Centro",
      [],
    );
    expect(resSemComparaveis.dados).toMatchObject({
      situacao: "insuficiente",
      valorRecomendado: null,
    });
  });

  it("analisarImoveisEncalhados prioriza imóveis publicados há 30+ dias acima do mercado e gera argumento", () => {
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "consultar_imoveis_encalhados")).toBe(true);

    const baseImovel = (parcial: Partial<Imovel>): Imovel => ({
      id: "id",
      codigo: "LD-000",
      endereco: "Rua Paranaguá, 100",
      bairro: "Centro",
      cidade: "Londrina",
      estado: "PR",
      tipo: "Apartamento",
      areaUtilM2: 70,
      quartos: 2,
      banheiros: 1,
      vagas: 1,
      valorAluguel: 2200,
      status: "Publicado",
      proprietarioNome: "Carlos Silva",
      statusHistory: [],
      ...parcial,
    } as Imovel);

    const imoveis: Imovel[] = [
      // Encalhado acima do mercado (publicado há 45 dias, pedindo R$ 3.100 vs ~R$ 2.300)
      baseImovel({
        id: "enc-caro",
        codigo: "LD-301",
        endereco: "Rua Paranaguá, 150",
        valorAluguel: 3100,
        status: "Publicado",
        statusHistory: [{ status: "Publicado", date: "2026-10-15" }],
      }),
      // Encalhado alinhado (publicado há 40 dias, pedindo R$ 2.300)
      baseImovel({
        id: "enc-alinhado",
        codigo: "LD-302",
        endereco: "Rua Paranaguá, 180",
        valorAluguel: 2300,
        status: "Publicado",
        statusHistory: [{ status: "Publicado", date: "2026-10-20" }],
      }),
      // Publicado recente (10 dias) -> não entra
      baseImovel({
        id: "recente",
        codigo: "LD-303",
        valorAluguel: 3500,
        status: "Publicado",
        statusHistory: [{ status: "Publicado", date: "2026-11-22" }],
      }),
      // Arquivado -> não entra
      baseImovel({
        id: "arquivado",
        codigo: "LD-304",
        arquivado: true,
        status: "Publicado",
        statusHistory: [{ status: "Publicado", date: "2026-09-01" }],
      }),
      // Referências internas locadas
      baseImovel({
        id: "ref-1",
        codigo: "LD-101",
        endereco: "Rua Paranaguá, 110",
        valorAluguel: 2200,
        status: "Locado",
        locadoEm: "2026-11-10",
      }),
      baseImovel({
        id: "ref-2",
        codigo: "LD-102",
        endereco: "Rua Paranaguá, 210",
        valorAluguel: 2350,
        status: "Locado",
        locadoEm: "2026-11-18",
      }),
      baseImovel({
        id: "ref-3",
        codigo: "LD-103",
        endereco: "Rua Paranaguá, 250",
        valorAluguel: 2300,
        status: "Locado",
        locadoEm: "2026-11-25",
      }),
    ];

    const resumo = analisarImoveisEncalhados(imoveis, [], {
      diasMinimos: 30,
      hoje: "2026-12-02",
    });

    expect(resumo.totalEncalhados).toBe(2);
    expect(resumo.totalAcimaMercado).toBe(1);
    expect(resumo.itens[0].codigo).toBe("LD-301");
    expect(resumo.itens[0].situacaoPreco).toBe("acima_mercado");
    expect(resumo.itens[0].mensagemAjuste).toContain("Olá, Carlos!");
    expect(resumo.itens[0].mensagemAjuste).toContain("LD-301");
    expect(resumo.itens[1].codigo).toBe("LD-302");
    expect(resumo.itens[1].situacaoPreco).toBe("alinhado");

    expect(montarMensagemAjustePreco({
      valorAtual: 2500,
      valorMinimo: null,
      valorRecomendado: null,
      valorMaximo: null,
      comparaveisUsados: 0,
    })).toBeNull();
  });

  it("consultar_radar_oportunidades filtra endereço completo e OLX direto com proprietário com link, ignorando Pipeline e quarto", async () => {
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "consultar_radar_oportunidades")).toBe(true);

    const radarRows = [
      {
        id: "rad-1",
        portal: "olx",
        id_externo: "olx-1",
        url: "https://pr.olx.com.br/imovel-1",
        visto: false,
        encontrado_em: "2026-12-02T10:00:00Z",
        dados: {
          titulo: "Apartamento 2 quartos Centro",
          bairro: "Centro",
          cidade: "Londrina",
          preco: 2100,
          quartos: 2,
          areaM2: 68,
          anunciante: "proprietario",
        },
      },
      {
        id: "rad-2",
        portal: "chaves-na-mao",
        id_externo: "cnm-1",
        url: "https://www.chavesnamao.com.br/imovel/2",
        visto: false,
        encontrado_em: "2026-12-02T11:00:00Z",
        dados: {
          titulo: "Casa 3 quartos",
          endereco: "Rua Paranaguá, 450",
          bairro: "Centro",
          cidade: "Londrina",
          preco: 3200,
          quartos: 3,
          areaM2: 120,
          anunciante: "incerto",
        },
      },
      {
        id: "rad-3",
        portal: "olx",
        id_externo: "olx-quarto",
        url: "https://pr.olx.com.br/quarto-1",
        visto: false,
        encontrado_em: "2026-12-02T12:00:00Z",
        dados: {
          titulo: "Quarto individual para estudante",
          bairro: "Centro",
          cidade: "Londrina",
          preco: 700,
          anunciante: "proprietario",
        },
      },
      {
        id: "rad-4",
        portal: "chaves-na-mao",
        id_externo: "cnm-sem-num",
        url: "https://www.chavesnamao.com.br/imovel/4",
        visto: false,
        encontrado_em: "2026-12-02T12:30:00Z",
        dados: {
          titulo: "Apartamento sem numero",
          endereco: "Rua Sergipe, 0",
          bairro: "Centro",
          cidade: "Londrina",
          preco: 1900,
          anunciante: "incerto",
        },
      },
      {
        id: "rad-5",
        portal: "olx",
        id_externo: "olx-ja-no-pipeline",
        url: "https://pr.olx.com.br/ja-captado",
        visto: false,
        encontrado_em: "2026-12-02T12:40:00Z",
        dados: {
          titulo: "Apartamento 2 quartos Gleba",
          bairro: "Gleba Palhano",
          cidade: "Londrina",
          preco: 2500,
          anunciante: "proprietario",
        },
      },
      {
        id: "rad-6",
        portal: "chaves-na-mao",
        id_externo: "cnm-ja-no-pipeline-endereco",
        url: "https://www.chavesnamao.com.br/imovel/cecilia-142",
        visto: false,
        encontrado_em: "2026-12-02T12:45:00Z",
        dados: {
          titulo: "Casa em Londrina",
          endereco: "R Cecilia Cesar, 142",
          bairro: "Centro",
          cidade: "Londrina",
          preco: 2800,
          anunciante: "incerto",
        },
      },
    ];

    const imoveisRows = [
      {
        id: "imv-1",
        codigo: "LD-500",
        endereco: "Rua X",
        status: "Novo contato",
        texto_anuncio: "Anúncio importado: https://pr.olx.com.br/ja-captado",
      },
      {
        id: "imv-2",
        codigo: "LD-501",
        endereco: "Rua Cecília César, 142",
        cidade: "Londrina",
        tipo: "Casa",
        status: "Publicado",
      },
    ];

    const eqCalls: Array<[string, unknown]> = [];
    const criarChain = (rows: unknown) => {
      const chain = {
        select: vi.fn().mockReturnThis(),
        eq: (col: string, val: unknown) => { eqCalls.push([col, val]); return chain; },
        gte: vi.fn().mockReturnThis(),
        order: vi.fn().mockReturnThis(),
        limit: vi.fn().mockReturnThis(),
        then: (resolve: (v: { data: unknown; error: null }) => void) => resolve({ data: rows, error: null }),
      };
      return chain;
    };

    const supabase = {
      from: vi.fn((tabela: string) => (tabela === "radar_anuncios" ? criarChain(radarRows) : criarChain(imoveisRows))),
    } as unknown as SupabaseClient;

    const res = await executarFerramenta(
      "consultar_radar_oportunidades",
      {
        modo: "ambos",
        bairro: null,
        portal: null,
        somente_nao_vistos: null,
        excluir_ja_no_pipeline: true,
        dias_recentes: 14,
        limite: 10,
      },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Olha o radar e me passa imóveis com endereço completo e OLX direto com proprietário",
      [],
    );

    expect(eqCalls).toContainEqual(["user_id", "user-1"]);
    expect(res.dados).toMatchObject({
      totalEncontrado: 2,
      totalOlxProprietario: 1,
      totalEnderecoCompleto: 1,
    });
    expect(res.bloco?.tipo).toBe("anuncios_radar");
    if (res.bloco?.tipo === "anuncios_radar") {
      expect(res.bloco.itens.map((i) => i.id)).toEqual(["rad-1", "rad-2"]);
      expect(res.bloco.itens[0].url).toBe("https://pr.olx.com.br/imovel-1");
      expect(res.bloco.itens[0].diretoProprietario).toBe(true);
      expect(res.bloco.itens[1].enderecoCompleto).toBe(true);
      expect(res.bloco.itens[1].endereco).toBe("Rua Paranaguá, 450");
    }
  });

  it("montarAbordagemAnuncioRadar monta mensagem natural com dados reais do anúncio", () => {
    const msg = montarAbordagemAnuncioRadar(
      {
        tipo: "Casa",
        quartos: 3,
        titulo: "Casa em Londrina",
        endereco: "Rua Alceu Segantin, 694",
        bairro: "Jardim Guararapes",
        preco: 2200,
        portalRotulo: "Chaves na Mão",
      },
      "Imobiliária Atual",
    );
    expect(msg).toContain("Chaves na Mão");
    expect(msg).toContain("casa de 3 quartos");
    expect(msg).toContain("Rua Alceu Segantin, 694");
    expect(msg).toContain("Imobiliária Atual");
  });

  it("consultar_metas_e_repasses consolida metas do mês e repasses pendentes sob user_id", async () => {
    expect(CATALOGO_CAPACIDADES_ASSISTENTE.some((c) => c.id === "consultar_metas_e_repasses")).toBe(true);
    const eqCalls: Array<[string, unknown]> = [];
    const criarChain = (rows: unknown) => {
      const chain = {
        select: vi.fn().mockReturnThis(),
        eq: (col: string, val: unknown) => { eqCalls.push([col, val]); return chain; },
        neq: vi.fn().mockReturnThis(),
        order: vi.fn().mockReturnThis(),
        limit: vi.fn().mockReturnThis(),
        maybeSingle: vi.fn().mockResolvedValue({ data: rows, error: null }),
        then: (resolve: (v: { data: unknown; error: null }) => void) => resolve({ data: rows, error: null }),
      };
      return chain;
    };

    const supabase = {
      from: vi.fn((tabela: string) => {
        if (tabela === "imoveis") {
          return criarChain([
            { id: "imv-1", codigo: "LD-305", bairro: "Igapó", status: "Locado", valor_aluguel: 2500 },
          ]);
        }
        if (tabela === "metas") {
          return criarChain({ month_key: "2026-12", angariacoes: 10, locados: 5, comissao: 12000 });
        }
        if (tabela === "user_config") {
          return criarChain({ comissao_percent: 50 });
        }
        if (tabela === "repasses") {
          return criarChain([
            {
              id: "rep-1",
              imovel_id: "imv-1",
              primeiro_vencimento: "2026-12-10",
              data_prevista: "2026-12-15",
              status: "pendente",
              valor_previsto: null,
              data_recebimento: null,
              valor_recebido: null,
            },
          ]);
        }
        return criarChain([]);
      }),
    } as unknown as SupabaseClient;

    const res = await executarFerramenta(
      "consultar_metas_e_repasses",
      { mes: "2026-12", status_repasse: "pendente" },
      supabase,
      "user-1",
      { rota: "/assistente", pagina: "Assistente" },
      "Como estou na meta e nos repasses de dezembro?",
      [],
    );

    expect(eqCalls).toContainEqual(["user_id", "user-1"]);
    expect(res.dados).toMatchObject({
      mes: "2026-12",
      meta: { definida: true, angariacoesAlvo: 10, locadosAlvo: 5, comissaoAlvo: 12000 },
      repasses: { totalPendentes: 1, totalPendentesNoMes: 1, valorPendenteEstimado: 1250 },
    });
    expect(res.bloco?.tipo).toBe("metricas");
  });

  it("prepara e normaliza registrar_nota_imovel e atualizar_valor_aluguel com confirmação obrigatória", async () => {
    expect(POLITICAS_ACOES_ASSISTENTE.registrar_nota_imovel).toMatchObject({ modo: "confirmacao" });
    expect(POLITICAS_ACOES_ASSISTENTE.atualizar_valor_aluguel).toMatchObject({ modo: "confirmacao" });

    const sessaoId = "33333333-3333-4333-8333-333333333333";
    const imovelId = "11111111-1111-4111-8111-111111111111";

    const notaBruta = {
      id: "66666666-6666-4666-8666-666666666666",
      tipo: "registrar_nota_imovel",
      estado: "ready_for_confirmation",
      expiraEm: "2026-12-03T12:00:00Z",
      entidade: { imovelId, codigo: "LD-211", endereco: "Rua A, 10", responsavel: "João" },
      dados: { notaId: "assistente:1", texto: "Proprietário só atende após 17h" },
    };
    const notaNorm = normalizarAcao(notaBruta);
    expect(notaNorm?.tipo).toBe("registrar_nota_imovel");
    expect(notaNorm?.requerConfirmacao).toBe(true);
    const notaConcluida = normalizarAcao({ ...notaBruta, estado: "succeeded", resultado: { imovelId, notaId: "assistente:1" } });
    expect(notaConcluida && textoResultadoConfirmacao(notaConcluida)).toContain("Nota registrada no histórico");

    const aluguelBruto = {
      id: "77777777-7777-4777-8777-777777777777",
      tipo: "atualizar_valor_aluguel",
      estado: "ready_for_confirmation",
      expiraEm: "2026-12-03T12:00:00Z",
      entidade: { imovelId, codigo: "LD-361", endereco: "Rua B, 20", responsavel: "João" },
      dados: { valorAnterior: 3850, valorNovo: 2900, motivo: "Ajuste ao mercado" },
    };
    const aluguelNorm = normalizarAcao(aluguelBruto);
    expect(aluguelNorm?.tipo).toBe("atualizar_valor_aluguel");
    expect(aluguelNorm?.requerConfirmacao).toBe(true);
    const aluguelConcluido = normalizarAcao({
      ...aluguelBruto,
      estado: "succeeded",
      resultado: { imovelId, valorAnterior: 3850, valorNovo: 2900 },
    });
    expect(aluguelConcluido && textoResultadoConfirmacao(aluguelConcluido)).toContain("Valor de aluguel atualizado");

    const rpcNota = vi.fn().mockResolvedValue({ data: { ok: true, acao: notaBruta }, error: null });
    const resNota = await prepararNotaImovel({ rpc: rpcNota } as unknown as SupabaseClient, {
      sessaoId,
      imovelId,
      texto: "Proprietário só atende após 17h",
    });
    expect(resNota.ok).toBe(true);
    expect(rpcNota).toHaveBeenCalledWith("preparar_acao_assistente_registrar_nota", {
      p_sessao_id: sessaoId,
      p_imovel_id: imovelId,
      p_texto: "Proprietário só atende após 17h",
    });

    const rpcAluguel = vi.fn().mockResolvedValue({ data: { ok: true, acao: aluguelBruto }, error: null });
    const resAluguel = await prepararAtualizacaoAluguel({ rpc: rpcAluguel } as unknown as SupabaseClient, {
      sessaoId,
      imovelId,
      valorAluguel: 2900,
      motivo: "Ajuste ao mercado",
    });
    expect(resAluguel.ok).toBe(true);
    expect(rpcAluguel).toHaveBeenCalledWith("preparar_acao_assistente_atualizar_aluguel", {
      p_sessao_id: sessaoId,
      p_imovel_id: imovelId,
      p_valor_aluguel: 2900,
      p_motivo: "Ajuste ao mercado",
    });
  });
});
