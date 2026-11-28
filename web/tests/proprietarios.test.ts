import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  contagensFiltroProprietarios,
  filtrarProprietarios,
  iniciaisProprietario,
  listarProprietarios,
  resumoProprietarios,
} from "@/lib/calculo/proprietarios";
import type { AgendaItem, Imovel } from "@/lib/tipos";

function imovelBase(parcial: Partial<Imovel> & { id: string }): Imovel {
  return {
    endereco: "Rua Exemplo, 100",
    status: "Novo contato",
    ...parcial,
  };
}

function agendaBase(parcial: Partial<AgendaItem> & { id: string }): AgendaItem {
  return {
    title: "Retornar proprietário",
    type: "Follow-up",
    date: "2026-11-30",
    done: false,
    isVerificacaoDisponibilidade: false,
    ...parcial,
  };
}

describe("calculo/proprietarios", () => {
  it("agrupa exclusivamente por telefone canônico (DDI, máscara e 9º dígito) e nunca por nome", () => {
    const imoveis: Imovel[] = [
      imovelBase({
        id: "im-1",
        codigo: "LD-200",
        proprietarioNome: "José",
        proprietarioTelefone: "(43) 99802-4316",
        status: "Publicado",
        valorAluguel: 2200,
        dataAngariacao: "2026-08-01",
      }),
      imovelBase({
        id: "im-2",
        codigo: "LD-201",
        proprietarioNome: "José Silva",
        proprietarioTelefone: "+55 43 9802-4316",
        status: "Locado",
        valorAluguel: 1800,
        dataAngariacao: "2026-09-01",
      }),
      imovelBase({
        id: "im-3",
        codigo: "LD-202",
        proprietarioNome: "José Silva",
        proprietarioTelefone: "43998024316",
        status: "Publicado",
        retirado: true,
        retiradoEm: "2026-10-15",
        retiradoMotivo: "locado-proprietario",
        valorAluguel: 2500,
        dataAngariacao: "2026-07-01",
      }),
      // Mesmo nome, telefone diferente: DEVE ficar separado
      imovelBase({
        id: "im-4",
        codigo: "LD-300",
        proprietarioNome: "José Silva",
        proprietarioTelefone: "(43) 99111-2222",
        status: "Angariado",
        valorAluguel: 3000,
      }),
      // Dois imóveis sem telefone com o mesmo nome: NUNCA se agrupam
      imovelBase({
        id: "im-5",
        codigo: "LD-301",
        proprietarioNome: "Maria Souza",
        proprietarioTelefone: "",
        status: "Novo contato",
      }),
      imovelBase({
        id: "im-6",
        codigo: "LD-302",
        proprietarioNome: "Maria Souza",
        proprietarioTelefone: "123",
        status: "Novo contato",
      }),
    ];

    const fichas = listarProprietarios(imoveis, [], "2026-11-28");
    expect(fichas).toHaveLength(4);

    // Multiproprietário aparece primeiro na ordenação padrão ("mais-imoveis")
    const multi = fichas[0];
    expect(multi.multiproprietario).toBe(true);
    expect(multi.totalImoveis).toBe(3);
    expect(multi.ativos).toBe(1);
    expect(multi.locados).toBe(1);
    expect(multi.retirados).toBe(1);
    expect(multi.encerrados).toBe(0);
    expect(multi.nomePrincipal).toBe("José Silva");
    expect(multi.nomesDistintos).toEqual(["José Silva", "José"]);
    expect(multi.temNomeDivergente).toBe(true);
    expect(multi.telefoneExibicao).toBe("(43) 99802-4316");
    expect(multi.valorAluguelAtivos).toBe(2200);
    expect(multi.valorAluguelTotal).toBe(6500);

    // Ordenação interna dos imóveis: ativos -> locados -> retirados
    expect(multi.imoveis.map((i) => i.imovel.codigo)).toEqual(["LD-200", "LD-201", "LD-202"]);

    // Os sem telefone permanecem isolados e marcados corretamente
    const semTel = fichas.filter((f) => !f.temTelefoneValido);
    expect(semTel).toHaveLength(2);
    expect(semTel.every((f) => f.totalImoveis === 1 && !f.multiproprietario)).toBe(true);
  });

  it("não acusa nome divergente quando difere apenas em caixa, acento ou espaços extras", () => {
    const imoveis: Imovel[] = [
      imovelBase({
        id: "a1",
        proprietarioNome: "Maria Clara",
        proprietarioTelefone: "43999990000",
      }),
      imovelBase({
        id: "a2",
        proprietarioNome: "  maria   clara ",
        proprietarioTelefone: "(43) 99999-0000",
      }),
      imovelBase({
        id: "a3",
        proprietarioNome: "María Clara",
        proprietarioTelefone: "+55 43 99999-0000",
      }),
    ];

    const [ficha] = listarProprietarios(imoveis, [], "2026-11-28");
    expect(ficha.totalImoveis).toBe(3);
    expect(ficha.temNomeDivergente).toBe(false);
    expect(ficha.nomesDistintos).toHaveLength(1);
  });

  it("não inventa valor de aluguel (retorna null quando ausente ou zero) e ordena categorias corretamente", () => {
    const imoveis: Imovel[] = [
      imovelBase({ id: "e1", codigo: "LD-10", status: "Perdido", proprietarioTelefone: "43998887766", valorAluguel: 0 }),
      imovelBase({ id: "r1", codigo: "LD-11", status: "Publicado", retirado: true, proprietarioTelefone: "43998887766", valorAluguel: null }),
      imovelBase({ id: "l1", codigo: "LD-12", status: "Locado", proprietarioTelefone: "43998887766" }),
      imovelBase({ id: "a1", codigo: "LD-13", status: "Em negociação", proprietarioTelefone: "43998887766" }),
    ];

    const [ficha] = listarProprietarios(imoveis, [], "2026-11-28");
    expect(ficha.valorAluguelTotal).toBeNull();
    expect(ficha.valorAluguelAtivos).toBeNull();
    expect(ficha.imoveis.map((i) => i.categoria)).toEqual(["ativo", "locado", "retirado", "encerrado"]);
    expect(ficha.imoveis.map((i) => i.imovel.codigo)).toEqual(["LD-13", "LD-12", "LD-11", "LD-10"]);
  });

  it("agrega último movimento, conversa WhatsApp mais recente e compromissos abertos de todos os imóveis", () => {
    const imoveis: Imovel[] = [
      imovelBase({
        id: "p1",
        codigo: "LD-401",
        proprietarioNome: "Carlos Pereira",
        proprietarioTelefone: "(43) 99777-1111",
        dataAngariacao: "2026-10-01",
        notas: [
          {
            id: "wa:m1",
            texto: "WhatsApp recebido: Olá",
            data: "2026-11-20T10:00",
            direcao: "recebida",
          },
        ],
      }),
      imovelBase({
        id: "p2",
        codigo: "LD-402",
        proprietarioNome: "Carlos Pereira",
        proprietarioTelefone: "(43) 99777-1111",
        dataAngariacao: "2026-11-05",
        notas: [
          {
            id: "wa:m2",
            texto: "WhatsApp recebido: Podemos falar amanhã",
            data: "2026-11-27T15:30",
            direcao: "recebida",
          },
        ],
      }),
    ];

    const agenda: AgendaItem[] = [
      agendaBase({ id: "ag-done", imovelId: "p1", date: "2026-11-29", done: true, title: "Concluído" }),
      agendaBase({ id: "ag-late", imovelId: "p2", date: "2026-11-25", hora: "14:00", title: "Atrasado" }),
      agendaBase({ id: "ag-next", imovelId: "p1", date: "2026-12-01", hora: "09:30", title: "Próximo" }),
      agendaBase({ id: "ag-other", imovelId: "outro-imovel", date: "2026-11-29", title: "Outro" }),
    ];

    const [ficha] = listarProprietarios(imoveis, agenda, "2026-11-28");
    expect(ficha.ultimoContato).toBe("2026-11-27");
    expect(ficha.imovelConversaId).toBe("p2");
    expect(ficha.imoveis.every((i) => i.temConversa)).toBe(true);
    expect(ficha.compromissosAbertos.map((c) => ({ id: c.item.id, atrasado: c.atrasado }))).toEqual([
      { id: "ag-late", atrasado: true },
      { id: "ag-next", atrasado: false },
    ]);
  });

  it("filtra e busca sem acento (por nome, telefone, código, endereço e bairro) com contagens consistentes", () => {
    const imoveis: Imovel[] = [
      imovelBase({
        id: "b1",
        codigo: "LD-501",
        endereco: "Rua São José, 50",
        bairro: "Gleba Palhano",
        proprietarioNome: "João Pedro",
        proprietarioTelefone: "(43) 99123-4567",
        status: "Publicado",
      }),
      imovelBase({
        id: "b2",
        codigo: "LD-502",
        endereco: "Av. Higienópolis, 900",
        bairro: "Centro",
        proprietarioNome: "João",
        proprietarioTelefone: "(43) 99123-4567",
        status: "Locado",
      }),
      imovelBase({
        id: "b3",
        codigo: "LD-503",
        endereco: "Rua Paranaguá, 12",
        bairro: "Centro",
        proprietarioNome: "Ana Beatriz",
        proprietarioTelefone: "(43) 99555-8888",
        status: "Publicado",
        retirado: true,
      }),
      imovelBase({
        id: "b4",
        codigo: "LD-504",
        endereco: "Rua Goiás, 80",
        bairro: "Centro",
        proprietarioNome: "Sem Telefone",
        proprietarioTelefone: "",
        status: "Novo contato",
      }),
    ];

    const fichas = listarProprietarios(imoveis, [], "2026-11-28");
    const resumo = resumoProprietarios(fichas);
    expect(resumo).toEqual({
      totalProprietarios: 3,
      multiproprietarios: 1,
      imoveisDeMultiproprietarios: 2,
      comAtivos: 2,
      nomesDivergentes: 1,
      semTelefone: 1,
    });

    const contagens = contagensFiltroProprietarios(fichas, "");
    expect(contagens).toEqual({
      todos: 3,
      multiproprietarios: 1,
      comAtivos: 2,
      locados: 1,
      comRetirados: 1,
      nomesDivergentes: 1,
      semTelefone: 1,
    });

    // Busca sem acento pelo nome
    expect(filtrarProprietarios(fichas, "joao", "todos")).toHaveLength(1);
    // Busca por endereço sem acento
    expect(filtrarProprietarios(fichas, "sao jose", "todos")).toHaveLength(1);
    // Busca por código de um dos imóveis não deve casar telefone alheio contendo os mesmos dígitos ("502")
    const comTelefone502 = [
      ...imoveis,
      imovelBase({
        id: "b5",
        codigo: "LD-999",
        proprietarioNome: "Outro Dono",
        proprietarioTelefone: "(43) 99502-0000",
        status: "Novo contato",
      }),
    ];
    const fichasCom502 = listarProprietarios(comTelefone502, [], "2026-11-28");
    const buscaCodigo = filtrarProprietarios(fichasCom502, "LD-502", "todos");
    expect(buscaCodigo).toHaveLength(1);
    expect(buscaCodigo[0].nomePrincipal).toBe("João Pedro");
    // Busca por dígitos do telefone sem máscara continua funcionando
    expect(filtrarProprietarios(fichas, "995558888", "todos")[0].nomePrincipal).toBe("Ana Beatriz");
    // Filtros específicos
    expect(filtrarProprietarios(fichas, "", "multiproprietarios")).toHaveLength(1);
    expect(filtrarProprietarios(fichas, "", "nomes-divergentes")).toHaveLength(1);
    expect(filtrarProprietarios(fichas, "", "com-retirados")).toHaveLength(1);
    expect(filtrarProprietarios(fichas, "", "locados")).toHaveLength(1);
    expect(filtrarProprietarios(fichas, "", "sem-telefone")).toHaveLength(1);

    // Ordenação por nome
    const porNome = filtrarProprietarios(fichas, "", "todos", "nome");
    expect(porNome.map((f) => f.nomePrincipal)).toEqual(["Ana Beatriz", "João Pedro", "Sem Telefone"]);
  });

  it("gera iniciais limpas para avatar", () => {
    expect(iniciaisProprietario("José Silva", false)).toBe("JS");
    expect(iniciaisProprietario("Maria", false)).toBe("MA");
    expect(iniciaisProprietario("Sem nome cadastrado", true)).toBe("?");
  });
});

describe("rota e navegação /proprietarios", () => {
  it("expõe a entrada Proprietários na barra lateral, topbar, contexto do assistente e página", () => {
    const barra = readFileSync(resolve("components/painel/BarraLateral.tsx"), "utf8");
    const topbar = readFileSync(resolve("components/painel/Topbar.tsx"), "utf8");
    const contexto = readFileSync(resolve("lib/assistente/contexto.ts"), "utf8");
    const pagina = readFileSync(resolve("app/(painel)/proprietarios/page.tsx"), "utf8");

    expect(barra).toContain('rota: "/proprietarios"');
    expect(barra).toContain('texto: "Proprietários"');
    expect(topbar).toContain('"/proprietarios": "Proprietários"');
    expect(contexto).toContain('"/proprietarios": "Proprietarios"');
    expect(pagina).toContain("ProprietariosView");
  });
});
