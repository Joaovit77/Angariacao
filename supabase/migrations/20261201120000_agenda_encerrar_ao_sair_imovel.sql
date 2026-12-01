-- ============================================================
-- ENCERRAMENTO AUTOMÁTICO DE COMPROMISSOS NA AGENDA AO SAIR IMÓVEL
--
-- Quando um imóvel sai da fila ativa (retirado, arquivado, Perdido ou
-- Cancelado), conclui automaticamente todos os compromissos pendentes
-- vinculados a ele (`done = true`, `completion_origin = 'automacao'`,
-- `completion_reason = 'imovel_*'`), preservando o histórico.
--
-- Quando o imóvel vira `Locado`, mantém compromissos manuais pós-locação
-- (ex.: vistoria, entrega de chaves, assinatura) e conclui apenas
-- compromissos de prospecção (`Follow-up` e `Visita`).
--
-- Lembretes de verificação de disponibilidade (`is_verificacao_disponibilidade`)
-- continuam sob a régua própria de `trg_disponibilidade_imovel`.
-- ============================================================

create or replace function private.motivo_encerramento_agenda_imovel(
  p_old public.imoveis,
  p_new public.imoveis
)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when not coalesce(p_old.retirado, false) and coalesce(p_new.retirado, false)
      then 'imovel_retirado'
    when not coalesce(p_old.arquivado, false) and coalesce(p_new.arquivado, false)
      then 'imovel_arquivado'
    when p_old.status is distinct from 'Perdido' and p_new.status = 'Perdido'
      then 'imovel_perdido'
    when p_old.status is distinct from 'Cancelado' and p_new.status = 'Cancelado'
      then 'imovel_cancelado'
    when p_old.status is distinct from 'Locado' and p_new.status = 'Locado'
      then 'imovel_locado'
    else null
  end;
$$;
revoke all on function private.motivo_encerramento_agenda_imovel(public.imoveis, public.imoveis) from public, anon, authenticated;

create or replace function private.encerrar_agenda_imovel_inativo()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_motivo text;
begin
  v_motivo := private.motivo_encerramento_agenda_imovel(old, new);
  if v_motivo is null then
    return new;
  end if;

  perform pg_catalog.set_config('angario.agenda_source', 'automacao', true);
  perform pg_catalog.set_config('angario.agenda_reason', v_motivo, true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  if v_motivo = 'imovel_locado' then
    update public.agenda a
       set done = true
     where a.user_id = new.user_id
       and a.imovel_id = new.id
       and coalesce(a.done, false) = false
       and coalesce(a.is_verificacao_disponibilidade, false) = false
       and a.type in ('Follow-up', 'Visita');
  else
    update public.agenda a
       set done = true
     where a.user_id = new.user_id
       and a.imovel_id = new.id
       and coalesce(a.done, false) = false
       and (
         coalesce(a.is_verificacao_disponibilidade, false) = false
         or v_motivo = 'imovel_arquivado'
       );
  end if;

  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  return new;
end;
$$;
revoke all on function private.encerrar_agenda_imovel_inativo() from public, anon, authenticated;

create or replace trigger trg_encerrar_agenda_imovel_inativo
  after update of status, retirado, arquivado
  on public.imoveis
  for each row execute function private.encerrar_agenda_imovel_inativo();

-- Limpeza idempotente de compromissos antigos pendentes em imóveis que já saíram.
do $$
declare
  v_motivo text;
begin
  for v_motivo in
    select unnest(array[
      'imovel_retirado',
      'imovel_arquivado',
      'imovel_perdido',
      'imovel_cancelado',
      'imovel_locado'
    ])
  loop
    perform pg_catalog.set_config('angario.agenda_source', 'automacao', true);
    perform pg_catalog.set_config('angario.agenda_reason', v_motivo, true);
    perform pg_catalog.set_config('angario.agenda_action_id', '', true);

    if v_motivo = 'imovel_locado' then
      update public.agenda a
         set done = true
        from public.imoveis i
       where a.imovel_id = i.id
         and a.user_id = i.user_id
         and coalesce(a.done, false) = false
         and coalesce(a.is_verificacao_disponibilidade, false) = false
         and a.type in ('Follow-up', 'Visita')
         and not coalesce(i.retirado, false)
         and not coalesce(i.arquivado, false)
         and i.status = 'Locado';
    else
      update public.agenda a
         set done = true
        from public.imoveis i
       where a.imovel_id = i.id
         and a.user_id = i.user_id
         and coalesce(a.done, false) = false
         and (
           coalesce(a.is_verificacao_disponibilidade, false) = false
           or v_motivo = 'imovel_arquivado'
         )
         and (
           (v_motivo = 'imovel_retirado' and coalesce(i.retirado, false))
           or (v_motivo = 'imovel_arquivado' and coalesce(i.arquivado, false))
           or (v_motivo = 'imovel_perdido' and not coalesce(i.retirado, false) and not coalesce(i.arquivado, false) and i.status = 'Perdido')
           or (v_motivo = 'imovel_cancelado' and not coalesce(i.retirado, false) and not coalesce(i.arquivado, false) and i.status = 'Cancelado')
         );
    end if;

    perform pg_catalog.set_config('angario.agenda_source', '', true);
    perform pg_catalog.set_config('angario.agenda_reason', '', true);
    perform pg_catalog.set_config('angario.agenda_action_id', '', true);
  end loop;
end $$;
