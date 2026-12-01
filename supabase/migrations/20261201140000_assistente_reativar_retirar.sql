-- ============================================================
-- ASSISTENTE: REATIVAR LEADS ARQUIVADOS + RETIRAR IMÓVEL DA CARTEIRA
--
-- Adiciona duas ações de alto risco com confirmação explícita:
-- 1. `reativar_leads_em_lote`: reativa leads arquivados de volta para o
--    Pipeline ativo sem alterar status nem histórico.
-- 2. `retirar_imovel_da_carteira`: retira um imóvel captado e não locado
--    da carteira com motivo da lista fechada (acionando automaticamente o
--    encerramento dos compromissos pendentes na Agenda).
-- ============================================================

do $$
begin
  if exists (
    select 1
      from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_action_type_check'
       and conrelid = 'public.assistente_acoes'::regclass
       and pg_catalog.pg_get_constraintdef(oid) not like '%retirar_imovel_da_carteira%'
  ) then
    alter table public.assistente_acoes
      drop constraint assistente_acoes_action_type_check;
  end if;
  if not exists (
    select 1
      from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_action_type_check'
       and conrelid = 'public.assistente_acoes'::regclass
  ) then
    alter table public.assistente_acoes
      add constraint assistente_acoes_action_type_check
      check (action_type in (
        'agendar_visita', 'criar_compromisso', 'alterar_status_sem_resposta_em_lote',
        'arquivar_leads_em_lote', 'reativar_leads_em_lote', 'retirar_imovel_da_carteira',
        'registrar_tentativa', 'criar_followup', 'reagendar_followup',
        'concluir_followup', 'concluir_followups_por_resposta'
      ));
  end if;
end $$;

create or replace function private.imovel_elegivel_retirada_assistente(p_imovel public.imoveis)
returns boolean
language sql
stable
set search_path = ''
as $$
  select
    not coalesce(p_imovel.retirado, false)
    and not coalesce(p_imovel.arquivado, false)
    and p_imovel.status in ('Angariado', 'Autorização assinada', 'Publicado')
    and (
      p_imovel.status = 'Autorização assinada'
      or exists (
        select 1
          from jsonb_array_elements(coalesce(p_imovel.status_history, '[]'::jsonb)) h
         where h->>'status' in ('Angariado', 'Autorização assinada')
      )
    );
$$;
revoke all on function private.imovel_elegivel_retirada_assistente(public.imoveis) from public, anon, authenticated;

create or replace function private.assistente_acao_json(p_acao public.assistente_acoes)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_acao.id,
    'tipo', p_acao.action_type,
    'estado', p_acao.status,
    'expiraEm', p_acao.expires_at,
    'origem', p_acao.origin,
    'nivelAutonomia', p_acao.autonomy_level,
    'requerConfirmacao', p_acao.confirmation_required,
    'motivo', jsonb_build_object(
      'codigo', p_acao.reason_code,
      'descricao', case p_acao.reason_code
        when 'tres_tentativas_sem_resposta' then 'O imóvel possui pelo menos 3 tentativas e nenhuma resposta observada.'
        when 'arquivamento_leads_solicitado_usuario' then 'O usuário pediu para arquivar leads não angariados, mantendo status e histórico intactos.'
        when 'reativacao_leads_solicitada_usuario' then 'O usuário pediu para reativar leads arquivados de volta para o Pipeline ativo.'
        when 'retirada_carteira_solicitada_usuario' then 'O usuário pediu para retirar este imóvel captado da carteira.'
        when 'tentativa_informada_usuario' then 'O usuário pediu explicitamente o registro desta tentativa.'
        when 'followup_solicitado_usuario' then 'O usuário pediu explicitamente este acompanhamento.'
        when 'followup_reagendado_usuario' then 'O usuário informou uma nova data para o acompanhamento.'
        when 'followup_concluido_usuario' then 'O usuário informou que este acompanhamento pode ser concluído.'
        when 'proprietario_respondeu' then 'O proprietário respondeu e o acompanhamento automático anterior perdeu sentido.'
        else 'Ação solicitada explicitamente pelo usuário.'
      end,
      'dados', p_acao.reason_data
    ),
    'operacao', case p_acao.action_type
      when 'criar_compromisso' then 'Criar compromisso'
      when 'alterar_status_sem_resposta_em_lote' then 'Alterar status em lote'
      when 'arquivar_leads_em_lote' then 'Arquivar leads em lote'
      when 'reativar_leads_em_lote' then 'Reativar leads arquivados'
      when 'retirar_imovel_da_carteira' then 'Retirar imóvel da carteira'
      when 'registrar_tentativa' then 'Registrar tentativa de contato'
      when 'criar_followup' then 'Criar follow-up'
      when 'reagendar_followup' then 'Reagendar follow-up'
      when 'concluir_followup' then 'Concluir follow-up'
      when 'concluir_followups_por_resposta' then 'Concluir follow-ups após resposta'
      else 'Agendar visita'
    end,
    'impacto', case p_acao.action_type
      when 'alterar_status_sem_resposta_em_lote' then
        (p_acao.payload->>'quantidade') || case
          when (p_acao.payload->>'quantidade')::integer = 1
            then ' imóvel terá o status alterado para Sem resposta.'
          else ' imóveis terão o status alterado para Sem resposta.'
        end
      when 'arquivar_leads_em_lote' then
        (p_acao.payload->>'quantidade') || case
          when (p_acao.payload->>'quantidade')::integer = 1
            then ' lead não angariado será arquivado, mantendo status e histórico no banco.'
          else ' leads não angariados serão arquivados, mantendo status e histórico no banco.'
        end
      when 'reativar_leads_em_lote' then
        (p_acao.payload->>'quantidade') || case
          when (p_acao.payload->>'quantidade')::integer = 1
            then ' lead arquivado voltará para o Pipeline ativo no mesmo status.'
          else ' leads arquivados voltarão para o Pipeline ativo nos mesmos status.'
        end
      when 'retirar_imovel_da_carteira' then 'O imóvel sairá do Pipeline ativo para a aba Retirados e compromissos pendentes dele serão encerrados automaticamente.'
      when 'registrar_tentativa' then 'Uma tentativa real será adicionada ao histórico do imóvel após confirmação.'
      when 'criar_followup' then 'Um follow-up interno será criado automaticamente na agenda.'
      when 'reagendar_followup' then 'A data do follow-up interno será atualizada automaticamente.'
      when 'concluir_followup' then 'O follow-up interno será marcado como concluído automaticamente.'
      when 'concluir_followups_por_resposta' then 'Follow-ups automáticos que aguardavam resposta serão concluídos.'
      else 'Será criado um compromisso real na agenda.'
    end,
    'entidade', case p_acao.action_type
      when 'alterar_status_sem_resposta_em_lote' then jsonb_build_object('imoveis', p_acao.payload->'imoveis')
      when 'arquivar_leads_em_lote' then jsonb_build_object('imoveis', p_acao.payload->'imoveis')
      when 'reativar_leads_em_lote' then jsonb_build_object('imoveis', p_acao.payload->'imoveis')
      else jsonb_build_object(
        'imovelId', p_acao.payload->>'imovelId',
        'codigo', p_acao.payload->>'codigo',
        'endereco', p_acao.payload->>'endereco',
        'responsavel', p_acao.payload->>'responsavel',
        'agendaId', p_acao.payload->>'agendaId'
      )
    end,
    'dados', case p_acao.action_type
      when 'alterar_status_sem_resposta_em_lote' then jsonb_build_object(
        'statusDestino', p_acao.payload->>'statusDestino',
        'quantidade', (p_acao.payload->>'quantidade')::integer
      )
      when 'arquivar_leads_em_lote' then jsonb_build_object(
        'quantidade', (p_acao.payload->>'quantidade')::integer
      )
      when 'reativar_leads_em_lote' then jsonb_build_object(
        'quantidade', (p_acao.payload->>'quantidade')::integer
      )
      when 'retirar_imovel_da_carteira' then jsonb_build_object(
        'motivo', p_acao.payload->>'motivo',
        'observacao', p_acao.payload->>'observacao'
      )
      when 'registrar_tentativa' then jsonb_build_object(
        'tentativaId', p_acao.payload->>'tentativaId',
        'canal', p_acao.payload->>'canal',
        'resultado', p_acao.payload->>'resultado',
        'observacao', p_acao.payload->>'observacao'
      )
      when 'reagendar_followup' then jsonb_build_object(
        'titulo', p_acao.payload->>'title',
        'dataAnterior', p_acao.payload->>'dataAnterior',
        'horaAnterior', p_acao.payload->>'horaAnterior',
        'data', p_acao.payload->>'date',
        'hora', p_acao.payload->>'hora'
      )
      else jsonb_build_object(
        'titulo', p_acao.payload->>'title',
        'tipo', p_acao.payload->>'type',
        'data', p_acao.payload->>'date',
        'hora', p_acao.payload->>'hora',
        'observacao', p_acao.payload->>'notes'
      )
    end,
    'resultado', case
      when p_acao.result is null then null
      when p_acao.action_type in ('alterar_status_sem_resposta_em_lote', 'arquivar_leads_em_lote', 'reativar_leads_em_lote', 'retirar_imovel_da_carteira', 'registrar_tentativa', 'concluir_followups_por_resposta') then p_acao.result
      else jsonb_build_object('agendaId', p_acao.result->>'agendaId')
    end,
    'erro', case p_acao.error_code
      when 'imovel_indisponivel' then 'O imóvel não está mais disponível para esta ação.'
      when 'acao_expirada' then 'A confirmação expirou. Prepare a ação novamente.'
      when 'payload_invalido' then 'A ação preparada não passou na validação de segurança.'
      when 'estado_incompativel' then 'O registro mudou e a ação não é mais compatível com o estado atual.'
      else null
    end
  );
$$;
revoke all on function private.assistente_acao_json(public.assistente_acoes) from public, anon, authenticated;

create or replace function preparar_acao_assistente_reativar_leads(
  p_sessao_id uuid,
  p_imovel_ids uuid[] default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_imoveis jsonb;
  v_quantidade integer;
  v_acao public.assistente_acoes;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'codigo', 'nao_autenticado', 'erro', 'Sessão inválida ou expirada.');
  end if;
  if not exists (
    select 1 from public.ia_permissoes p
     where p.user_id = v_user and p.liberado = true
  ) then
    return jsonb_build_object('ok', false, 'codigo', 'sem_permissao', 'erro', 'Sua conta não tem permissão para usar o Assistente.');
  end if;
  if p_sessao_id is null then
    return jsonb_build_object('ok', false, 'codigo', 'sessao_invalida', 'erro', 'A sessão da conversa é inválida.');
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user::text || ':' || p_sessao_id::text, 0)
  );

  update public.assistente_acoes
     set status = 'cancelled', error_code = 'substituida', updated_at = now()
   where user_id = v_user
     and sessao_id = p_sessao_id
     and status = 'ready_for_confirmation';

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id,
           'codigo', coalesce(nullif(trim(i.codigo), ''), 'Sem código'),
           'endereco', coalesce(nullif(concat_ws(', ',
             nullif(trim(i.endereco), ''),
             nullif(trim(i.bairro), ''),
             nullif(trim(i.cidade), '')
           ), ''), 'Endereço não informado'),
           'statusPreparado', i.status
         ) order by i.codigo nulls last, i.id), '[]'::jsonb),
         count(*)::integer
    into v_imoveis, v_quantidade
    from public.imoveis i
   where i.user_id = v_user
     and coalesce(i.arquivado, false) = true
     and (
       p_imovel_ids is null
       or array_length(p_imovel_ids, 1) is null
       or i.id = any(p_imovel_ids)
     );

  if v_quantidade = 0 then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'sem_elegiveis',
      'erro', 'Não encontrei leads arquivados elegíveis para reativação.'
    );
  end if;

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'reativar_leads_em_lote',
    'ready_for_confirmation',
    jsonb_build_object(
      'quantidade', v_quantidade,
      'imoveis', v_imoveis
    ), 'assistente', 'high', true, 'reativacao_leads_solicitada_usuario',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function preparar_acao_assistente_reativar_leads(uuid, uuid[]) from public, anon;
grant execute on function preparar_acao_assistente_reativar_leads(uuid, uuid[]) to authenticated;

create or replace function preparar_acao_assistente_retirar_imovel(
  p_sessao_id uuid,
  p_imovel_id uuid,
  p_motivo text,
  p_observacao text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_imovel public.imoveis;
  v_acao public.assistente_acoes;
  v_obs text := nullif(left(btrim(coalesce(p_observacao, '')), 1000), '');
  v_endereco text;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'codigo', 'nao_autenticado', 'erro', 'Sessão inválida ou expirada.');
  end if;
  if not exists (
    select 1 from public.ia_permissoes p
     where p.user_id = v_user and p.liberado = true
  ) then
    return jsonb_build_object('ok', false, 'codigo', 'sem_permissao', 'erro', 'Sua conta não tem permissão para usar o Assistente.');
  end if;
  if p_sessao_id is null then
    return jsonb_build_object('ok', false, 'codigo', 'sessao_invalida', 'erro', 'A sessão da conversa é inválida.');
  end if;
  if p_motivo not in (
    'locado-proprietario', 'locado-outra-imobiliaria', 'reservado-outra-imobiliaria',
    'vendido', 'desistiu', 'nao-e-mais-proprietario', 'outro'
  ) then
    return jsonb_build_object('ok', false, 'codigo', 'motivo_invalido', 'erro', 'Informe um motivo de retirada válido.');
  end if;
  if p_motivo = 'outro' and v_obs is null then
    return jsonb_build_object('ok', false, 'codigo', 'observacao_obrigatoria', 'erro', 'Quando o motivo for Outro, informe uma breve observação.');
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user::text || ':' || p_sessao_id::text, 0)
  );

  select * into v_imovel
    from public.imoveis i
   where i.id = p_imovel_id and i.user_id = v_user;
  if not found then
    return jsonb_build_object('ok', false, 'codigo', 'imovel_nao_encontrado', 'erro', 'O imóvel não foi encontrado na sua carteira.');
  end if;
  if not private.imovel_elegivel_retirada_assistente(v_imovel) then
    return jsonb_build_object('ok', false, 'codigo', 'estado_incompativel', 'erro', 'Só um imóvel captado e ainda não locado pode ser retirado da carteira.');
  end if;

  update public.assistente_acoes
     set status = 'cancelled', error_code = 'substituida', updated_at = now()
   where user_id = v_user
     and sessao_id = p_sessao_id
     and status = 'ready_for_confirmation';

  v_endereco := coalesce(nullif(concat_ws(', ',
    nullif(trim(v_imovel.endereco), ''), nullif(trim(v_imovel.bairro), ''), nullif(trim(v_imovel.cidade), '')
  ), ''), 'Endereço não informado');

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'retirar_imovel_da_carteira',
    'ready_for_confirmation',
    jsonb_build_object(
      'imovelId', v_imovel.id,
      'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), 'Sem código'),
      'endereco', v_endereco,
      'responsavel', coalesce(nullif(trim(v_imovel.responsavel), ''), 'Não informado'),
      'motivo', p_motivo,
      'observacao', v_obs
    ), 'assistente', 'high', true, 'retirada_carteira_solicitada_usuario',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function preparar_acao_assistente_retirar_imovel(uuid, uuid, text, text) from public, anon;
grant execute on function preparar_acao_assistente_retirar_imovel(uuid, uuid, text, text) to authenticated;

create or replace function confirmar_acao_assistente(p_acao_id uuid, p_sessao_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_acao public.assistente_acoes;
  v_imovel_id uuid;
  v_agenda_id uuid;
  v_item jsonb;
  v_imovel public.imoveis;
  v_alterados jsonb := '[]'::jsonb;
  v_ignorados jsonb := '[]'::jsonb;
  v_codigo text;
  v_tentativas jsonb;
  v_tentativa jsonb;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'codigo', 'nao_autenticado', 'erro', 'Sessão inválida ou expirada.');
  end if;
  if not exists (
    select 1 from public.ia_permissoes p
     where p.user_id = v_user and p.liberado = true
  ) then
    return jsonb_build_object('ok', false, 'codigo', 'sem_permissao', 'erro', 'Sua conta não tem permissão para usar o Assistente.');
  end if;

  select * into v_acao
    from public.assistente_acoes a
   where a.id = p_acao_id and a.user_id = v_user and a.sessao_id = p_sessao_id
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'codigo', 'acao_nao_encontrada', 'erro', 'A ação não foi encontrada.');
  end if;

  if v_acao.status = 'succeeded' then
    return jsonb_build_object('ok', true, 'repetida', true, 'acao', private.assistente_acao_json(v_acao));
  end if;
  if v_acao.status <> 'ready_for_confirmation' then
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;
  if v_acao.expires_at is null or v_acao.expires_at <= now() then
    update public.assistente_acoes
       set status = 'expired', error_code = 'acao_expirada', updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.confirmation_required is distinct from true
     or v_acao.autonomy_level not in ('high', 'critical') then
    update public.assistente_acoes
       set status = 'failed', error_code = 'payload_invalido', updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'registrar_tentativa' then
    if coalesce(v_acao.payload->>'tentativaId', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
       or v_acao.payload->>'canal' not in ('Ligação telefônica', 'WhatsApp', 'Visita presencial', 'Indicação', 'Panfletagem', 'E-mail', 'Rede social', 'Outro')
       or v_acao.payload->>'resultado' not in ('sem-resposta', 'respondeu', 'vai-retornar', 'agendou', 'recusou', 'outro-contato', 'numero-errado') then
      update public.assistente_acoes
         set status = 'failed', error_code = 'payload_invalido', updated_at = now()
       where id = v_acao.id
       returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    v_imovel_id := (v_acao.payload->>'imovelId')::uuid;
    select * into v_imovel
      from public.imoveis i
     where i.id = v_imovel_id and i.user_id = v_user
     for update;
    if not found or coalesce(v_imovel.retirado, false) or coalesce(v_imovel.arquivado, false) then
      update public.assistente_acoes
         set status = 'failed', error_code = 'estado_incompativel', updated_at = now()
       where id = v_acao.id
       returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    v_tentativas := coalesce(v_imovel.tentativas, '[]'::jsonb);
    if jsonb_typeof(v_tentativas) is distinct from 'array' then
      v_tentativas := '[]'::jsonb;
    end if;
    v_tentativa := jsonb_strip_nulls(jsonb_build_object(
      'id', v_acao.payload->>'tentativaId',
      'data', v_acao.payload->>'data',
      'abordagemId', null,
      'canal', v_acao.payload->>'canal',
      'resultado', v_acao.payload->>'resultado',
      'observacao', v_acao.payload->>'observacao',
      'origem', 'assistente',
      'acaoId', v_acao.id
    ));
    if not exists (
      select 1 from jsonb_array_elements(v_tentativas) t
       where t->>'id' = v_acao.payload->>'tentativaId'
    ) then
      update public.imoveis
         set tentativas = v_tentativas || jsonb_build_array(v_tentativa),
             forma_abordagem = case
               when nullif(trim(coalesce(forma_abordagem, '')), '') is null then v_acao.payload->>'canal'
               else forma_abordagem
             end
       where id = v_imovel.id and user_id = v_user;
    end if;

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object('tentativaId', v_acao.payload->>'tentativaId', 'imovelId', v_imovel.id),
           error_code = null, executed_at = now(), confirmed_by = v_user,
           confirmed_at = now(), updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'alterar_status_sem_resposta_em_lote' then
    if v_acao.payload->>'statusDestino' is distinct from 'Sem resposta'
       or jsonb_typeof(v_acao.payload->'imoveis') is distinct from 'array' then
      update public.assistente_acoes
         set status = 'failed', error_code = 'payload_invalido', updated_at = now()
       where id = v_acao.id
       returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    perform pg_catalog.set_config('angario.status_history_source', 'assistente', true);
    for v_item in
      select value from jsonb_array_elements(v_acao.payload->'imoveis') order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');
      select * into v_imovel from public.imoveis i where i.id = v_imovel_id and i.user_id = v_user for update;
      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel_id, 'codigo', v_codigo, 'motivo', 'imovel_indisponivel'));
      elsif v_imovel.status is distinct from v_item->>'statusPreparado' then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo), 'motivo', 'status_alterado'));
      elsif not private.imovel_elegivel_status_sem_resposta(v_imovel) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo), 'motivo', 'nao_elegivel'));
      else
        update public.imoveis set status = 'Sem resposta' where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)));
      end if;
    end loop;
    perform pg_catalog.set_config('angario.status_history_source', '', true);

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object('alterados', v_alterados, 'ignorados', v_ignorados, 'totalAlterados', jsonb_array_length(v_alterados), 'totalIgnorados', jsonb_array_length(v_ignorados)),
           error_code = null, executed_at = now(), confirmed_by = v_user, confirmed_at = now(), updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'arquivar_leads_em_lote' then
    if jsonb_typeof(v_acao.payload->'imoveis') is distinct from 'array' then
      update public.assistente_acoes set status = 'failed', error_code = 'payload_invalido', updated_at = now() where id = v_acao.id returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    for v_item in
      select value from jsonb_array_elements(v_acao.payload->'imoveis') order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');
      select * into v_imovel from public.imoveis i where i.id = v_imovel_id and i.user_id = v_user for update;
      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel_id, 'codigo', v_codigo, 'motivo', 'imovel_indisponivel'));
      elsif not private.imovel_elegivel_arquivamento(v_imovel) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo), 'motivo', 'nao_elegivel'));
      else
        update public.imoveis set arquivado = true where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)));
      end if;
    end loop;

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object('arquivados', v_alterados, 'ignorados', v_ignorados, 'totalArquivados', jsonb_array_length(v_alterados), 'totalIgnorados', jsonb_array_length(v_ignorados)),
           error_code = null, executed_at = now(), confirmed_by = v_user, confirmed_at = now(), updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'reativar_leads_em_lote' then
    if jsonb_typeof(v_acao.payload->'imoveis') is distinct from 'array' then
      update public.assistente_acoes set status = 'failed', error_code = 'payload_invalido', updated_at = now() where id = v_acao.id returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    for v_item in
      select value from jsonb_array_elements(v_acao.payload->'imoveis') order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');
      select * into v_imovel from public.imoveis i where i.id = v_imovel_id and i.user_id = v_user for update;
      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel_id, 'codigo', v_codigo, 'motivo', 'imovel_indisponivel'));
      elsif not coalesce(v_imovel.arquivado, false) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo), 'motivo', 'nao_elegivel'));
      else
        update public.imoveis set arquivado = false where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object('id', v_imovel.id, 'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)));
      end if;
    end loop;

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object('reativados', v_alterados, 'ignorados', v_ignorados, 'totalReativados', jsonb_array_length(v_alterados), 'totalIgnorados', jsonb_array_length(v_ignorados)),
           error_code = null, executed_at = now(), confirmed_by = v_user, confirmed_at = now(), updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'retirar_imovel_da_carteira' then
    v_imovel_id := (v_acao.payload->>'imovelId')::uuid;
    select * into v_imovel from public.imoveis i where i.id = v_imovel_id and i.user_id = v_user for update;
    if not found or not private.imovel_elegivel_retirada_assistente(v_imovel) then
      update public.assistente_acoes set status = 'failed', error_code = 'estado_incompativel', updated_at = now() where id = v_acao.id returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    update public.imoveis
       set retirado = true,
           retirado_em = v_hoje,
           retirado_motivo = v_acao.payload->>'motivo',
           retirado_observacao = nullif(btrim(coalesce(v_acao.payload->>'observacao', '')), '')
     where id = v_imovel.id and user_id = v_user;

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object('imovelId', v_imovel.id, 'retiradoEm', v_hoje::text, 'motivo', v_acao.payload->>'motivo'),
           error_code = null, executed_at = now(), confirmed_by = v_user, confirmed_at = now(), updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  v_imovel_id := nullif(v_acao.payload->>'imovelId', '')::uuid;
  v_agenda_id := (v_acao.payload->>'agendaId')::uuid;
  if v_imovel_id is not null and not exists (
    select 1 from public.imoveis i where i.id = v_imovel_id and i.user_id = v_user
  ) then
    update public.assistente_acoes set status = 'failed', error_code = 'imovel_indisponivel', updated_at = now() where id = v_acao.id returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  perform pg_catalog.set_config('angario.agenda_source', 'assistente', true);
  perform pg_catalog.set_config('angario.agenda_reason', v_acao.reason_code, true);
  perform pg_catalog.set_config('angario.agenda_action_id', v_acao.id::text, true);
  insert into public.agenda (
    id, user_id, title, type, date, hora, imovel_id, notes, done, is_verificacao_disponibilidade
  ) values (
    v_agenda_id, v_user, v_acao.payload->>'title', v_acao.payload->>'type',
    (v_acao.payload->>'date')::date, v_acao.payload->>'hora', v_imovel_id, v_acao.payload->>'notes', false, false
  );
  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  update public.assistente_acoes
     set status = 'succeeded', result = jsonb_build_object('agendaId', v_agenda_id),
         error_code = null, executed_at = now(), confirmed_by = v_user, confirmed_at = now(), updated_at = now()
   where id = v_acao.id
   returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function confirmar_acao_assistente(uuid, uuid) from public, anon;
grant execute on function confirmar_acao_assistente(uuid, uuid) to authenticated;
