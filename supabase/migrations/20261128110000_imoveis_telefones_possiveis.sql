-- ============================================================
-- IMÓVEIS — POSSÍVEIS NÚMEROS NA PROSPECÇÃO
--
-- Migration aditiva e idempotente:
--   1. `public.extrair_telefones_possiveis_ativos(jsonb)` — extrai
--      os telefones canônicos dos possíveis números NÃO marcados
--      como `errado`, usando a mesma `public.telefone_canonico`.
--   2. `public.imoveis.telefones_possiveis` (jsonb array) + coluna
--      gerada `telefones_possiveis_canonicos` (text[]) + índice GIN
--      para que o webhook do WhatsApp reconheça respostas vindas de
--      possíveis números ativos sem varrer a tabela.
--   3. RPC `public.sincronizar_telefone_principal_contato` — mantém
--      `contatos_telefones` e `imoveis_contatos` em sincronia quando
--      o corretor altera ou promove o telefone principal do imóvel,
--      resolvendo revisões pendentes de `telefone-alterado-legado`.
-- ============================================================

create or replace function public.extrair_telefones_possiveis_ativos(p_lista jsonb)
returns text[]
language sql
immutable
set search_path = ''
as $$
  select case
    when p_lista is null or jsonb_typeof(p_lista) <> 'array' then '{}'::text[]
    else coalesce(
      (
        select array_agg(distinct canonico)
        from (
          select public.telefone_canonico(elem->>'telefone') as canonico
          from jsonb_array_elements(p_lista) as elem
          where jsonb_typeof(elem) = 'object'
            and coalesce(elem->>'status', 'a-testar') <> 'errado'
        ) sub
        where canonico is not null
      ),
      '{}'::text[]
    )
  end;
$$;

alter table public.imoveis
  add column if not exists telefones_possiveis jsonb not null default '[]'::jsonb;

alter table public.imoveis
  drop constraint if exists imoveis_telefones_possiveis_array_check;
alter table public.imoveis
  add constraint imoveis_telefones_possiveis_array_check
  check (jsonb_typeof(telefones_possiveis) = 'array');

alter table public.imoveis
  add column if not exists telefones_possiveis_canonicos text[]
  generated always as (public.extrair_telefones_possiveis_ativos(telefones_possiveis)) stored;

create index if not exists imoveis_telefones_possiveis_canonicos_gin_idx
  on public.imoveis using gin (telefones_possiveis_canonicos);

create or replace function public.sincronizar_telefone_principal_contato(
  p_imovel_id uuid,
  p_novo_telefone text,
  p_marcar_anterior_errado boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_telefone_limpo text := nullif(trim(coalesce(p_novo_telefone, '')), '');
  v_novo_canonico text;
  v_imovel_nome text;
  v_contato_id uuid;
  v_outro_contato uuid;
  v_tel_existente_id uuid;
  v_vinculo_outro_id uuid;
begin
  if v_user_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'nao-autenticado');
  end if;

  if v_telefone_limpo is null then
    return jsonb_build_object('ok', false, 'motivo', 'telefone-vazio');
  end if;

  v_novo_canonico := public.telefone_canonico(v_telefone_limpo);
  if v_novo_canonico is null then
    return jsonb_build_object('ok', false, 'motivo', 'telefone-invalido');
  end if;

  select i.proprietario_nome into v_imovel_nome
    from public.imoveis i
   where i.id = p_imovel_id and i.user_id = v_user_id;

  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'imovel-nao-encontrado');
  end if;

  -- Contato vigente principal do imóvel (ou proprietário mais antigo)
  select v.contato_id into v_contato_id
    from public.imoveis_contatos v
   where v.imovel_id = p_imovel_id
     and v.user_id = v_user_id
     and v.encerrado_em is null
   order by v.principal desc, (v.papel = 'proprietario') desc, v.vinculado_em asc, v.id
   limit 1;

  -- Verifica se o novo telefone já está ativo em algum contato da conta
  select t.contato_id into v_outro_contato
    from public.contatos_telefones t
   where t.user_id = v_user_id
     and t.telefone_canonico = v_novo_canonico
     and t.desativado_em is null
   limit 1;

  if v_contato_id is null then
    -- Imóvel ainda não tem vínculo vigente: vincula ao contato existente ou cria um novo
    if v_outro_contato is not null then
      v_contato_id := v_outro_contato;
    else
      insert into public.contatos (user_id, nome, origem)
      values (v_user_id, nullif(trim(coalesce(v_imovel_nome, '')), ''), 'cadastro')
      returning id into v_contato_id;

      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values (v_contato_id, v_user_id, v_telefone_limpo, true, 'cadastro');
    end if;

    insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal, origem)
    values (p_imovel_id, v_contato_id, v_user_id, 'proprietario', true, 'cadastro');

  elsif v_outro_contato is not null and v_outro_contato <> v_contato_id then
    -- O novo número pertence a outro contato ativo da conta: aponta este imóvel para ele
    update public.imoveis_contatos
       set principal = false,
           encerrado_em = now(),
           encerramento_motivo = 'troca-telefone-principal'
     where imovel_id = p_imovel_id
       and user_id = v_user_id
       and contato_id = v_contato_id
       and encerrado_em is null;

    select v.id into v_vinculo_outro_id
      from public.imoveis_contatos v
     where v.imovel_id = p_imovel_id
       and v.user_id = v_user_id
       and v.contato_id = v_outro_contato
       and v.encerrado_em is null
     limit 1;

    if v_vinculo_outro_id is not null then
      update public.imoveis_contatos
         set principal = true
       where id = v_vinculo_outro_id;
    else
      insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal, origem)
      values (p_imovel_id, v_outro_contato, v_user_id, 'proprietario', true, 'cadastro');
    end if;

    update public.contatos_revisoes
       set estado = 'resolvida',
           decisao = 'pessoas-diferentes',
           resolvido_por = v_user_id,
           resolvido_em = now()
     where user_id = v_user_id
       and imovel_id = p_imovel_id
       and tipo = 'telefone-alterado-legado'
       and estado = 'pendente';

    v_contato_id := v_outro_contato;

  else
    -- Mesmo contato: atualiza canal principal sem perder histórico
    if p_marcar_anterior_errado then
      update public.contatos_telefones
         set principal = false,
             desativado_em = now(),
             motivo = 'numero-errado'
       where contato_id = v_contato_id
         and user_id = v_user_id
         and principal = true
         and desativado_em is null
         and telefone_canonico is distinct from v_novo_canonico;
    else
      update public.contatos_telefones
         set principal = false
       where contato_id = v_contato_id
         and user_id = v_user_id
         and principal = true
         and desativado_em is null
         and telefone_canonico is distinct from v_novo_canonico;
    end if;

    -- Reativa se já existiu neste contato, ou insere novo canal principal
    select t.id into v_tel_existente_id
      from public.contatos_telefones t
     where t.contato_id = v_contato_id
       and t.user_id = v_user_id
       and t.telefone_canonico = v_novo_canonico
     order by (t.desativado_em is null) desc, t.created_at desc
     limit 1;

    if v_tel_existente_id is not null then
      update public.contatos_telefones
         set telefone = v_telefone_limpo,
             principal = true,
             desativado_em = null,
             motivo = 'corrigido'
       where id = v_tel_existente_id;
    else
      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values (v_contato_id, v_user_id, v_telefone_limpo, true, 'corrigido');
    end if;

    update public.contatos_revisoes
       set estado = 'resolvida',
           decisao = 'mesma-pessoa',
           resolvido_por = v_user_id,
           resolvido_em = now()
     where user_id = v_user_id
       and imovel_id = p_imovel_id
       and tipo = 'telefone-alterado-legado'
       and estado = 'pendente';
  end if;

  update public.imoveis
     set proprietario_telefone = v_telefone_limpo
   where id = p_imovel_id
     and user_id = v_user_id
     and proprietario_telefone is distinct from v_telefone_limpo;

  return jsonb_build_object(
    'ok', true,
    'contatoId', v_contato_id,
    'telefoneCanonico', v_novo_canonico
  );
end;
$$;

revoke all on function public.sincronizar_telefone_principal_contato(uuid, text, boolean) from public, anon;
grant execute on function public.sincronizar_telefone_principal_contato(uuid, text, boolean) to authenticated;
