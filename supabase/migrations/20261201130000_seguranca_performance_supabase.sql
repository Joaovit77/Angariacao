-- ============================================================
-- PACOTE DE SEGURANÇA E PERFORMANCE (Supabase Advisors)
--
-- 1. Revoga execução de `public.rls_auto_enable()` para `public`/`anon`/`authenticated`.
-- 2. Fixa `set search_path = ''` nas 5 funções legadas (com tabelas qualificadas).
-- 3. Otimiza 26 políticas de RLS trocando `auth.uid()` por `(select auth.uid())`
--    in-place via ALTER POLICY (sem DROP POLICY, sem janela desprotegida).
-- 4. Cria índices de cobertura nas chaves estrangeiras mais consultadas.
-- ============================================================

-- 1. Segurança: rls_auto_enable não deve ser executável via Data API
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;

-- 2. Segurança: search_path imutável nas 5 funções legadas
alter function public.set_updated_at() set search_path = '';
alter function public.telefone_canonico(text) set search_path = '';

create or replace function public.registrar_nota_imovel(
  p_imovel_id uuid,
  p_user_id uuid,
  p_nota jsonb
)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  afetadas int;
begin
  update public.imoveis
     set notas = coalesce(notas, '[]'::jsonb) || p_nota
   where id = p_imovel_id
     and user_id = p_user_id
     and not exists (
       select 1
       from jsonb_array_elements(coalesce(notas, '[]'::jsonb)) as n
       where n->>'id' = p_nota->>'id'
     );
  get diagnostics afetadas = row_count;
  return afetadas > 0;
end;
$$;

create or replace function public.registrar_nota_whatsapp(
  p_imovel_id uuid,
  p_user_id uuid,
  p_nota jsonb
)
returns boolean
language sql
set search_path = ''
as $$
  select public.registrar_nota_imovel(p_imovel_id, p_user_id, p_nota);
$$;

create or replace function public.limpar_registros_antigos(p_dias integer default 180)
returns table(logs_apagados bigint, usos_apagados bigint)
language plpgsql
set search_path = ''
as $$
declare
  corte timestamptz := now() - make_interval(days => p_dias);
  n_logs bigint;
  n_usos bigint;
begin
  delete from public.log_eventos where criado_em < corte;
  get diagnostics n_logs = row_count;
  delete from public.ia_uso where criado_em < corte;
  get diagnostics n_usos = row_count;
  return query select n_logs, n_usos;
end;
$$;

-- 3. Performance: RLS initplan (avaliação única por query em vez de por linha)
alter policy "select_own_imoveis" on public.imoveis using ((select auth.uid()) = user_id);
alter policy "insert_own_imoveis" on public.imoveis with check ((select auth.uid()) = user_id);
alter policy "update_own_imoveis" on public.imoveis using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
alter policy "delete_own_imoveis" on public.imoveis using ((select auth.uid()) = user_id);

alter policy "select_own_agenda" on public.agenda using ((select auth.uid()) = user_id);
alter policy "insert_own_agenda" on public.agenda with check ((select auth.uid()) = user_id);
alter policy "update_own_agenda" on public.agenda using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
alter policy "delete_own_agenda" on public.agenda using ((select auth.uid()) = user_id);

alter policy "select_own_metas" on public.metas using ((select auth.uid()) = user_id);
alter policy "insert_own_metas" on public.metas with check ((select auth.uid()) = user_id);
alter policy "update_own_metas" on public.metas using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
alter policy "delete_own_metas" on public.metas using ((select auth.uid()) = user_id);

alter policy "select_own_abordagens" on public.abordagens using ((select auth.uid()) = user_id);
alter policy "insert_own_abordagens" on public.abordagens with check ((select auth.uid()) = user_id);
alter policy "update_own_abordagens" on public.abordagens using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
alter policy "delete_own_abordagens" on public.abordagens using ((select auth.uid()) = user_id);

alter policy "select_own_config" on public.user_config using ((select auth.uid()) = user_id);
alter policy "insert_own_config" on public.user_config with check ((select auth.uid()) = user_id);
alter policy "update_own_config" on public.user_config using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

alter policy "select_own_ia" on public.ia_permissoes using ((select auth.uid()) = user_id);

alter policy "select_own_aceite" on public.aceites_termos using ((select auth.uid()) = user_id);
alter policy "insert_own_aceite" on public.aceites_termos with check ((select auth.uid()) = user_id);

alter policy "select_own_protocolos" on public.protocolos using ((select auth.uid()) = user_id);
alter policy "insert_own_protocolos" on public.protocolos with check ((select auth.uid()) = user_id);
alter policy "update_own_protocolos" on public.protocolos using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
alter policy "delete_own_protocolos" on public.protocolos using ((select auth.uid()) = user_id);

-- 4. Performance: índices de cobertura nas FKs operacionais mais consultadas
create index if not exists idx_agenda_imovel_id
  on public.agenda (imovel_id)
  where imovel_id is not null;

create index if not exists idx_imoveis_imovel_principal_id
  on public.imoveis (imovel_principal_id)
  where imovel_principal_id is not null;

create index if not exists idx_locacoes_imovel_id
  on public.locacoes (imovel_id);

create index if not exists idx_locacoes_politica_id
  on public.locacoes (politica_id);

create index if not exists idx_repasses_imovel_id
  on public.repasses (imovel_id);

create index if not exists idx_repasses_politica_id
  on public.repasses (politica_id);

create index if not exists idx_ia_sugestoes_imovel_id
  on public.ia_sugestoes (imovel_id);

create index if not exists idx_imoveis_contatos_imovel_user
  on public.imoveis_contatos (imovel_id, user_id);

create index if not exists idx_imoveis_contatos_contato_user
  on public.imoveis_contatos (contato_id, user_id);

create index if not exists idx_contatos_telefones_contato_user
  on public.contatos_telefones (contato_id, user_id);

create index if not exists idx_mensagens_agendadas_agenda_user
  on public.mensagens_agendadas (agenda_id, user_id)
  where agenda_id is not null;
