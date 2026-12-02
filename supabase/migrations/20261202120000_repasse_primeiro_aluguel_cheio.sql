-- ============================================================
-- REPASSES: REGRA "PRIMEIRO ALUGUEL CHEIO" (PULA PROPORCIONAL)
--
-- Quando o imóvel é locado após o dia de vencimento escolhido
-- (ex.: locado 20/11 com vencimento dia 10), o vencimento do mês
-- seguinte (10/12) corresponde apenas ao aluguel proporcional,
-- repassado ao proprietário. A comissão/repasse do angariador só
-- vence sobre o primeiro aluguel cheio (10/01 -> repasse 15/01).
-- ============================================================

alter table public.politicas_repasse
  drop constraint if exists politicas_repasse_regra_primeiro_vencimento_check;

alter table public.politicas_repasse
  add constraint politicas_repasse_regra_primeiro_vencimento_check
  check (regra_primeiro_vencimento in (
    'mes_seguinte',
    'proximo_vencimento',
    'primeiro_aluguel_cheio',
    'informado_manualmente'
  ));

create or replace function private.calcular_datas_repasse(
  p_data_locacao date,
  p_politica public.politicas_repasse,
  p_dia_vencimento integer,
  p_primeiro_vencimento_manual date,
  p_data_prevista_manual date
)
returns table(primeiro_vencimento date, data_prevista date)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_mes date;
  v_ultimo_dia integer;
  v_primeiro date;
  v_base date;
  v_prevista date;
begin
  if p_politica.evento_origem <> 'locacao' then
    raise exception 'O evento de origem desta política ainda não é suportado.';
  end if;
  if p_politica.ajuste_feriado <> 'manter' then
    raise exception 'Ajuste por feriados exige um calendário confiável e ainda não está disponível.';
  end if;
  if p_politica.tipo_prazo = 'apos_recebimento' then
    raise exception 'Prazo após recebimento ainda não é suportado.';
  end if;

  if p_politica.regra_primeiro_vencimento = 'informado_manualmente' then
    if p_primeiro_vencimento_manual is null then
      raise exception 'Informe o primeiro vencimento.';
    end if;
    v_primeiro := p_primeiro_vencimento_manual;
  else
    if p_dia_vencimento is null or not (p_dia_vencimento = any(p_politica.dias_vencimento)) then
      raise exception 'Escolha um dia de vencimento permitido pela política.';
    end if;
    v_mes := date_trunc('month', p_data_locacao)::date;
    if p_politica.regra_primeiro_vencimento in ('mes_seguinte', 'primeiro_aluguel_cheio') then
      v_mes := (v_mes + interval '1 month')::date;
    end if;
    v_ultimo_dia := extract(day from (v_mes + interval '1 month - 1 day')::date)::integer;
    v_primeiro := make_date(
      extract(year from v_mes)::integer,
      extract(month from v_mes)::integer,
      least(p_dia_vencimento, v_ultimo_dia)
    );
    if p_politica.regra_primeiro_vencimento = 'proximo_vencimento' and v_primeiro < p_data_locacao then
      v_mes := (v_mes + interval '1 month')::date;
      v_ultimo_dia := extract(day from (v_mes + interval '1 month - 1 day')::date)::integer;
      v_primeiro := make_date(
        extract(year from v_mes)::integer,
        extract(month from v_mes)::integer,
        least(p_dia_vencimento, v_ultimo_dia)
      );
    elsif p_politica.regra_primeiro_vencimento = 'primeiro_aluguel_cheio'
      and v_primeiro < (p_data_locacao + interval '1 month')::date then
      v_mes := (v_mes + interval '1 month')::date;
      v_ultimo_dia := extract(day from (v_mes + interval '1 month - 1 day')::date)::integer;
      v_primeiro := make_date(
        extract(year from v_mes)::integer,
        extract(month from v_mes)::integer,
        least(p_dia_vencimento, v_ultimo_dia)
      );
    end if;
  end if;

  if p_politica.tipo_prazo = 'manual' then
    if p_data_prevista_manual is null then raise exception 'Informe a previsão do repasse.'; end if;
    v_prevista := p_data_prevista_manual;
  else
    v_base := case p_politica.tipo_prazo
      when 'apos_locacao' then p_data_locacao
      else v_primeiro
    end;
    v_prevista := case p_politica.tipo_contagem
      when 'uteis' then private.adicionar_dias_uteis(v_base, p_politica.quantidade_dias)
      else v_base + p_politica.quantidade_dias
    end;
    v_prevista := private.ajustar_fim_semana(v_prevista, p_politica.ajuste_fim_semana);
  end if;

  return query select v_primeiro, v_prevista;
end;
$$;
