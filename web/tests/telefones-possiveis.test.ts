import { readFileSync } from "node:fs";
import { PGlite } from "@electric-sql/pglite";
import { describe, expect, it } from "vitest";

import { conversasDosImoveis } from "@/lib/calculo/conversas";
import { filtrarProprietarios, listarProprietarios } from "@/lib/calculo/proprietarios";
import {
  adicionarTelefonesPossiveis,
  alterarStatusTelefonePossivel,
  encontrarPossivelNumeroAtivo,
  extrairTelefonesDeTexto,
  ordenarTelefonesPossiveis,
  promoverTelefoneParaPrincipal,
  removerTelefonePossivel,
} from "@/lib/calculo/telefonesPossiveis";
import { fromDbImovel, toDbImovel, type DbImovelRow } from "@/lib/persistencia/mapeadores";
import type { Imovel } from "@/lib/tipos";

function ler(relativo: string): string {
  return readFileSync(new URL(relativo, import.meta.url), "utf8").replace(/\r\n/g, "\n");
}

function imovelBase(parcial: Partial<Imovel> & { id: string }): Imovel {
  return {
    endereco: "Rua Teste, 100",
    status: "Novo contato",
    ...parcial,
  };
}

describe("calculo/telefonesPossiveis", () => {
  it("extrai e adiciona vários telefones colados sem duplicar nem repetir o Principal", () => {
    expect(
      extrairTelefonesDeTexto("(43) 99802-4316, 43 99111-2222\n+55 43 9802-4316; 123"),
    ).toEqual(["(43) 99802-4316", "43 99111-2222"]);

    let seq = 0;
    const res = adicionarTelefonesPossiveis(
      [],
      "(43) 99802-4316",
      "43 99802-4316, (43) 99111-2222\n(43) 99222-3333",
      { rotulo: "Copel", data: "2026-11-28", gerarId: () => `id-${++seq}` },
    );

    expect(res.erro).toBeNull();
    expect(res.ignoradosDuplicados).toBe(1);
    expect(res.adicionados).toHaveLength(2);
    expect(res.lista.map((t) => ({ tel: t.telefone, status: t.status, rotulo: t.rotulo }))).toEqual([
      { tel: "(43) 99111-2222", status: "a-testar", rotulo: "Copel" },
      { tel: "(43) 99222-3333", status: "a-testar", rotulo: "Copel" },
    ]);
  });

  it("promove possível número para Principal preservando o número anterior na lista", () => {
    let seq = 0;
    const inicial = adicionarTelefonesPossiveis(
      [],
      "(43) 99802-4316",
      "(43) 99111-2222, (43) 99222-3333",
      { rotulo: "Pesquisa", data: "2026-11-28", gerarId: () => `id-${++seq}` },
    ).lista;

    const promovido = promoverTelefoneParaPrincipal(
      "(43) 99802-4316",
      inicial,
      { id: "id-1" },
      { statusAnterior: "errado", rotuloAnterior: "Anterior", data: "2026-11-28", gerarId: () => `id-${++seq}` },
    );

    expect(promovido).not.toBeNull();
    expect(promovido!.novoPrincipal).toBe("(43) 99111-2222");
    expect(promovido!.anteriorPreservado?.telefone).toBe("(43) 99802-4316");
    expect(promovido!.anteriorPreservado?.status).toBe("errado");
    expect(promovido!.novaLista.map((i) => ({ tel: i.telefone, status: i.status }))).toEqual([
      { tel: "(43) 99802-4316", status: "errado" },
      { tel: "(43) 99222-3333", status: "a-testar" },
    ]);
  });

  it("altera status, ordena confirmados -> a-testar -> errados e ignora errados no casamento ativo", () => {
    let seq = 0;
    let lista = adicionarTelefonesPossiveis(
      [],
      "(43) 99000-0000",
      "(43) 99111-1111, (43) 99222-2222, (43) 99333-3333",
      { data: "2026-11-28", gerarId: () => `id-${++seq}` },
    ).lista;

    lista = alterarStatusTelefonePossivel(lista, "id-1", "errado", "2026-11-28");
    lista = alterarStatusTelefonePossivel(lista, "id-3", "confirmado", "2026-11-28");

    expect(ordenarTelefonesPossiveis(lista).map((i) => i.id)).toEqual(["id-3", "id-2", "id-1"]);
    expect(encontrarPossivelNumeroAtivo({ telefonesPossiveis: lista }, "4391111111")).toBeNull();
    expect(encontrarPossivelNumeroAtivo({ telefonesPossiveis: lista }, "4392222222")?.id).toBe("id-2");
    expect(removerTelefonePossivel(lista, "id-2")).toHaveLength(2);
  });

  it("mapeadores preservam compatibilidade sem a coluna e fazem round-trip quando presente", () => {
    const legadoSemColuna = imovelBase({
      id: "im-legado",
      proprietarioTelefone: "(43) 99802-4316",
    });
    const dbSem = toDbImovel(legadoSemColuna, "u1") as Record<string, unknown>;
    expect(Object.hasOwn(dbSem, "telefones_possiveis")).toBe(false);

    const comPossiveis = imovelBase({
      id: "im-novo",
      proprietarioTelefone: "(43) 99802-4316",
      telefonesPossiveis: [
        {
          id: "t1",
          telefone: "(43) 99111-2222",
          status: "a-testar",
          rotulo: "Copel",
          criadoEm: "2026-11-28",
        },
      ],
    });
    const dbCom = toDbImovel(comPossiveis, "u1");
    expect(dbCom.telefones_possiveis).toHaveLength(1);
    expect(dbCom.telefones_possiveis?.[0].telefoneCanonico).toBe("4391112222");

    const deVolta = fromDbImovel(dbCom as unknown as DbImovelRow);
    expect(deVolta.telefonesPossiveis).toHaveLength(1);
    expect(deVolta.telefonesPossiveis?.[0].telefone).toBe("(43) 99111-2222");
  });

  it("conversas e /proprietarios reconhecem resposta por possível número e busca por possível número", () => {
    const imovel = imovelBase({
      id: "im-1",
      codigo: "LD-700",
      proprietarioNome: "Marcos Lima",
      proprietarioTelefone: "(43) 99000-1111",
      telefonesPossiveis: [
        {
          id: "tp-1",
          telefone: "(43) 99777-8888",
          telefoneCanonico: "4397778888",
          status: "a-testar",
          rotulo: "Copel",
          criadoEm: "2026-11-28",
        },
      ],
      notas: [
        {
          id: "wa:m1",
          texto: "WhatsApp recebido: Oi, sou eu mesmo",
          data: "2026-11-28T10:00",
          direcao: "recebida",
          origemTelefone: {
            tipo: "possivel",
            telefoneCanonico: "4397778888",
            telefoneExibicao: "(43) 99777-8888",
          },
        },
      ],
    });

    const [conversaAntes] = conversasDosImoveis([imovel], "2026-11-28");
    expect(conversaAntes.respostaPorPossivelNumero).toEqual({
      telefoneCanonico: "4397778888",
      telefoneExibicao: "(43) 99777-8888",
      mensagemId: "wa:m1",
    });

    // Após promover para Principal, o banner de possível número some sozinho
    const [conversaDepois] = conversasDosImoveis(
      [{ ...imovel, proprietarioTelefone: "(43) 99777-8888" }],
      "2026-11-28",
    );
    expect(conversaDepois.respostaPorPossivelNumero).toBeNull();

    // Na ficha de proprietários, buscar pelo possível número encontra o proprietário
    const fichas = listarProprietarios([imovel], [], "2026-11-28");
    expect(fichas[0].telefonesPossiveis).toHaveLength(1);
    expect(filtrarProprietarios(fichas, "997778888", "todos")).toHaveLength(1);
  });
});

describe("migration SQL 20261128134820_imoveis_telefones_possiveis (PGlite)", () => {
  const MIGRATION = ler("../../supabase/migrations/20261128134820_imoveis_telefones_possiveis.sql");
  const SCHEMA = ler("../../supabase-schema.sql");

  function extrairFuncaoTelefoneCanonico(): string {
    const inicio = SCHEMA.indexOf("create or replace function telefone_canonico(");
    const fim = SCHEMA.indexOf("$$;", inicio);
    expect(inicio).toBeGreaterThan(-1);
    expect(fim).toBeGreaterThan(inicio);
    return SCHEMA.slice(inicio, fim + 3);
  }

  it("cria coluna gerada GIN excluindo errados e sincroniza contatos_telefones respeitando RLS/auth.uid", async () => {
    const db = new PGlite();
    const USER_A = "11111111-1111-4111-8111-111111111111";
    const USER_B = "22222222-2222-4222-8222-222222222222";
    const IMOVEL_1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
    const IMOVEL_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";

    await db.exec(`
      create schema if not exists auth;
      create table auth.users (id uuid primary key);
      insert into auth.users (id) values ('${USER_A}'), ('${USER_B}');

      create table public._sessao_teste (uid uuid);
      insert into public._sessao_teste values ('${USER_A}');
      create or replace function auth.uid() returns uuid language sql stable as $$
        select uid from public._sessao_teste limit 1
      $$;

      ${extrairFuncaoTelefoneCanonico()}

      create table public.imoveis (
        id uuid primary key,
        user_id uuid not null,
        proprietario_nome text,
        proprietario_telefone text,
        proprietario_telefone_canonico text generated always as (public.telefone_canonico(proprietario_telefone)) stored,
        unique (id, user_id)
      );

      create table public.contatos (
        id uuid primary key default gen_random_uuid(),
        user_id uuid not null,
        nome text,
        origem text not null default 'cadastro',
        unique (id, user_id)
      );

      create table public.contatos_telefones (
        id uuid primary key default gen_random_uuid(),
        contato_id uuid not null,
        user_id uuid not null,
        telefone text not null,
        telefone_canonico text generated always as (public.telefone_canonico(telefone)) stored,
        principal boolean not null default true,
        desativado_em timestamptz,
        motivo text,
        created_at timestamptz not null default now()
      );
      create unique index contatos_telefones_ativo_unico_idx
        on public.contatos_telefones (user_id, telefone_canonico) where desativado_em is null;
      create unique index contatos_telefones_principal_unico_idx
        on public.contatos_telefones (contato_id) where principal and desativado_em is null;

      create table public.imoveis_contatos (
        id uuid primary key default gen_random_uuid(),
        imovel_id uuid not null,
        contato_id uuid not null,
        user_id uuid not null,
        papel text not null default 'proprietario',
        principal boolean not null default true,
        origem text not null default 'cadastro',
        vinculado_em timestamptz not null default now(),
        encerrado_em timestamptz,
        encerramento_motivo text
      );

      create table public.contatos_revisoes (
        id uuid primary key default gen_random_uuid(),
        user_id uuid not null,
        tipo text not null,
        contato_id uuid not null,
        imovel_id uuid,
        estado text not null default 'pendente',
        decisao text,
        resolvido_por uuid,
        resolvido_em timestamptz
      );
    `);

    const sqlAdaptada = MIGRATION
      .replace(/revoke all on function [^\n]+;/gi, "")
      .replace(/grant execute on function [^\n]+;/gi, "");

    // Executa 2x para provar idempotência
    await db.exec(sqlAdaptada);
    await db.exec(sqlAdaptada);

    await db.exec(`
      insert into public.imoveis (id, user_id, proprietario_nome, proprietario_telefone, telefones_possiveis)
      values (
        '${IMOVEL_1}',
        '${USER_A}',
        'João Silva',
        '(43) 99802-4316',
        '[
          {"id":"t1","telefone":"(43) 99111-2222","status":"a-testar"},
          {"id":"t2","telefone":"(43) 99333-4444","status":"errado"},
          {"id":"t3","telefone":"+55 43 99555-6666","status":"confirmado"}
        ]'::jsonb
      ),
      (
        '${IMOVEL_B}',
        '${USER_B}',
        'Outro Corretor',
        '(43) 99777-8888',
        '[]'::jsonb
      );
    `);

    // 1. Coluna gerada inclui apenas a-testar e confirmado (exclui errado)
    const gerado = await db.query<{ canonicos: string[] }>(
      `select telefones_possiveis_canonicos as canonicos from public.imoveis where id = '${IMOVEL_1}'`,
    );
    expect([...gerado.rows[0].canonicos].sort()).toEqual(["4391112222", "4395556666"]);

    // Consulta @> casa o ativo e NÃO casa o errado
    const casaAtivo = await db.query<{ id: string }>(
      `select id from public.imoveis where user_id = '${USER_A}' and telefones_possiveis_canonicos @> array['4391112222']`,
    );
    expect(casaAtivo.rows.map((r) => r.id)).toEqual([IMOVEL_1]);

    const casaErrado = await db.query<{ id: string }>(
      `select id from public.imoveis where user_id = '${USER_A}' and telefones_possiveis_canonicos @> array['4393334444']`,
    );
    expect(casaErrado.rows).toHaveLength(0);

    // 2. Cria contato + telefone antigo + revisão pendente e testa sincronização
    const cRes = await db.query<{ id: string }>(
      `insert into public.contatos (user_id, nome) values ('${USER_A}', 'João Silva') returning id`,
    );
    const contatoId = cRes.rows[0].id;
    await db.exec(`
      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values ('${contatoId}', '${USER_A}', '(43) 99802-4316', true, 'cadastro');
      insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal)
      values ('${IMOVEL_1}', '${contatoId}', '${USER_A}', 'proprietario', true);
      insert into public.contatos_revisoes (user_id, tipo, contato_id, imovel_id, estado)
      values ('${USER_A}', 'telefone-alterado-legado', '${contatoId}', '${IMOVEL_1}', 'pendente');
    `);

    // Promove novo número marcando anterior como errado
    const sync1 = await db.query<{ res: { ok: boolean; telefoneCanonico: string } }>(
      `select public.sincronizar_telefone_principal_contato('${IMOVEL_1}', '(43) 99111-2222', true) as res`,
    );
    expect(sync1.rows[0].res.ok).toBe(true);
    expect(sync1.rows[0].res.telefoneCanonico).toBe("4391112222");

    const canais = await db.query<{ telefone_canonico: string; principal: boolean; desativado: boolean; motivo: string }>(
      `select telefone_canonico, principal, (desativado_em is not null) as desativado, motivo
       from public.contatos_telefones where contato_id = '${contatoId}' order by telefone_canonico`,
    );
    expect(canais.rows).toEqual([
      { telefone_canonico: "4391112222", principal: true, desativado: false, motivo: "corrigido" },
      { telefone_canonico: "4398024316", principal: false, desativado: true, motivo: "numero-errado" },
    ]);

    const rev = await db.query<{ estado: string; decisao: string }>(
      `select estado, decisao from public.contatos_revisoes where imovel_id = '${IMOVEL_1}'`,
    );
    expect(rev.rows[0]).toEqual({ estado: "resolvida", decisao: "mesma-pessoa" });

    // 3. Isolamento por auth.uid: não altera imóvel de outra conta
    const syncOutro = await db.query<{ res: { ok: boolean; motivo: string } }>(
      `select public.sincronizar_telefone_principal_contato('${IMOVEL_B}', '(43) 99111-9999', false) as res`,
    );
    expect(syncOutro.rows[0].res).toEqual({ ok: false, motivo: "imovel-nao-encontrado" });

    // 4. Número já ativo em OUTRO contato da mesma conta: reparenta vínculo sem quebrar índice único
    const c2Res = await db.query<{ id: string }>(
      `insert into public.contatos (user_id, nome) values ('${USER_A}', 'Maria Dona Real') returning id`,
    );
    const contato2Id = c2Res.rows[0].id;
    await db.exec(`
      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values ('${contato2Id}', '${USER_A}', '(43) 99666-7777', true, 'cadastro');
    `);

    const syncOutroContato = await db.query<{ res: { ok: boolean; contatoId: string } }>(
      `select public.sincronizar_telefone_principal_contato('${IMOVEL_1}', '(43) 99666-7777', false) as res`,
    );
    expect(syncOutroContato.rows[0].res.ok).toBe(true);
    expect(syncOutroContato.rows[0].res.contatoId).toBe(contato2Id);

    const vinculosAtivos = await db.query<{ contato_id: string; principal: boolean }>(
      `select contato_id, principal from public.imoveis_contatos where imovel_id = '${IMOVEL_1}' and encerrado_em is null`,
    );
    expect(vinculosAtivos.rows).toEqual([{ contato_id: contato2Id, principal: true }]);

    await db.close();
  });
});
