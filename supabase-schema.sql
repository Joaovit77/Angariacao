-- ============================================================
-- SCHEMA: Angario — Supabase
-- ============================================================
-- Como usar:
-- 1. Crie um projeto gratuito em https://supabase.com
-- 2. No painel do projeto, vá em "SQL Editor"
-- 3. Cole todo este arquivo e clique em "Run"
-- 4. Pronto — as tabelas, segurança e políticas de acesso
--    já ficam configuradas automaticamente.
--
-- Segurança: Row Level Security (RLS) garante que cada usuário
-- só enxerga e só consegue alterar as próprias linhas. Isso é
-- obrigatório aqui, já que o app expõe a "anon key" publicamente
-- no código — sem RLS, qualquer pessoa poderia ler os dados de
-- todo mundo. Com RLS ativado, o banco recusa qualquer leitura
-- ou escrita que não seja do dono da linha (auth.uid()).
--
-- Este script pode ser rodado quantas vezes precisar sem erro
-- (é "idempotente"): tabelas só são criadas se não existirem, e
-- políticas são removidas e recriadas a cada execução.
-- ============================================================

create schema if not exists extensions;
create extension if not exists "pgcrypto";
create extension if not exists vector with schema extensions;

-- O plano Hobby da Vercel so aceita Cron diario, mas mensagens podem ser
-- marcadas para qualquer minuto. O relogio fica no Supabase: pg_cron dispara
-- e pg_net chama a rota protegida que ja processa a fila na Vercel.
create extension if not exists pg_cron with schema pg_catalog;
create extension if not exists pg_net;

-- ------------------------------------------------------------
-- IMÓVEIS
-- ------------------------------------------------------------
create table if not exists imoveis (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  codigo text,
  referencia_crm text,
  cep text,
  endereco text not null,
  bairro text,
  cidade text,
  estado text,
  tipo text,
  quartos int,
  banheiros int,
  vagas int,
  valor_aluguel numeric default 0,
  valor_condominio numeric default 0,
  proprietario_nome text,
  proprietario_telefone text,
  forma_abordagem text,
  origem_imovel text,
  -- Idade do ANÚNCIO (em dias) no momento em que o imóvel foi garimpado.
  -- Congelada de propósito: a pergunta é se anúncio velho converte, e para
  -- isso vale a idade na descoberta, não a de hoje.
  anuncio_idade_dias integer,
  imobiliaria_concorrente text,
  latitude double precision,
  longitude double precision,
  data_angariacao date,
  responsavel text,
  status text not null default 'Novo contato',
  observacoes text,
  status_history jsonb not null default '[]'::jsonb,
  notas jsonb not null default '[]'::jsonb,
  pausado_ate date,
  motivo_perda text,
  motivo_perda_outro text,
  comissao_recebida boolean default false,
  comissao_recebida_valor numeric,
  comissao_recebida_data date,
  pre_cadastro boolean not null default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Cobre quem já tinha a tabela "imoveis" criada antes dessa coluna existir
-- (referência gerada pelo CRM da imobiliária). "add column if not exists" é
-- seguro de rodar várias vezes.
alter table imoveis add column if not exists referencia_crm text;

-- UF do endereço ("PR", "SP", ...). Rua e número continuam juntos em
-- `endereco`; esta coluna existe porque o formulário passou a receber os
-- dados estruturados do ViaCEP e a UF não tinha onde persistir.
alter table imoveis add column if not exists estado text;

-- Área útil (privativa/construída) e área total em m² — opcionais, alimentam
-- o cadastro de imóveis e o preenchimento automático da Avaliação.
alter table imoveis add column if not exists area_util_m2 numeric
  check (area_util_m2 is null or (area_util_m2 >= 1 and area_util_m2 <= 100000));
alter table imoveis add column if not exists area_total_m2 numeric
  check (area_total_m2 is null or (area_total_m2 >= 1 and area_total_m2 <= 1000000));

-- Histórico de interações (notas) com o proprietário — mesmo padrão do
-- status_history: jsonb na própria linha, herdando as políticas de RLS.
alter table imoveis add column if not exists notas jsonb not null default '[]'::jsonb;

-- Pré-cadastro pendente de confirmação (disparo rápido de WhatsApp): o imóvel
-- nasce marcado e é "confirmado" quando editado/salvo pelo modal completo.
alter table imoveis add column if not exists pre_cadastro boolean not null default false;

-- Veio de planilha importada, não de trabalho feito dentro do app. Existe por
-- causa do selo "parado": uma carteira histórica entra com datas de meses ou
-- anos atrás, e sem esta marca o painel abre acusando estagnação em tudo — o
-- que transforma o card de imóveis parados em ruído no primeiro acesso.
-- Ver `isStale` em web/lib/calculo/motor.ts.
alter table imoveis add column if not exists importado boolean not null default false;

-- O proprietário retirou o imóvel da carteira (locou por conta própria,
-- desistiu, tirou da imobiliária). Não é "Perdido": ali a captação falhou,
-- aqui ela foi GANHA e depois encerrada. Vem da coluna RECEBIMENTO do CRM na
-- importação e sai do Pipeline ativo — ver PipelineViewMode "retirados".
alter table imoveis add column if not exists retirado boolean not null default false;

-- Valor cobrado quando o aluguel ATRASA: o anunciado mais o acréscimo da
-- campanha. Não substitui `valor_aluguel`, que é o que o proprietário quer
-- receber e o que vai ao anúncio — o CRM exporta o valor cheio e foi assim
-- que 147 imóveis entraram com o valor errado na coluna errada.
-- É guardado, e não derivado por ×1,2, porque o percentual varia (medido:
-- 20% em 278 de 279, e 21,6% em um). Só a solicitação de recebimento de
-- angariação usa este valor.
alter table imoveis add column if not exists valor_aluguel_atraso numeric;

-- O texto do anúncio, como o proprietário (ou a imobiliária concorrente) o
-- escreveu, colado no pré-cadastro durante o garimpo.
--
-- Ele já passava pelo sistema todos os dias e era JOGADO FORA: o
-- ModalPreCadastro o mandava para a IA extrair os campos e o descartava num
-- `useState`. O que se perdia é justamente o que o cadastro não tem — área em
-- m², andar, mobília, o que há no condomínio —, e é disso que um anúncio
-- decente é feito.
--
-- Guardar aqui, e não virar campos de cadastro, é decisão: a FICHA do imóvel
-- captado é montada no Sistema Principal (Sophia), e recriar os campos dela
-- aqui faria digitar tudo duas vezes e criaria duas fontes de verdade sobre o
-- mesmo imóvel — o que a integração inteira existe para evitar.
--
-- É a fonte com PROCEDÊNCIA do gerador de título e descrição: ali a IA só pode
-- afirmar o que saiu do cadastro ou deste texto. Sem ele, ela preencheria o
-- vazio com "amplo" e "recém-reformado" — invenção que, num anúncio de portal,
-- é oferta pública com o nome da imobiliária junto.
alter table imoveis add column if not exists texto_anuncio text;

-- Tentativas de abordagem: cada contato feito com o proprietário, com o roteiro
-- usado (abordagem_id -> tabela `abordagens`), o canal e o resultado. Mesmo
-- padrão de `notas`: jsonb na própria linha, herdando o RLS do imóvel.
-- Um imóvel tem VÁRIAS tentativas de propósito — é o que permite separar o
-- roteiro que abre a conversa do que fecha o contrato.
alter table imoveis add column if not exists tentativas jsonb not null default '[]'::jsonb;

-- Endereçamento dentro do prédio/condomínio. Não é só descritivo: `unidade` e
-- `bloco` entram na identidade do imóvel (calculo/duplicidade.ts), porque no
-- mesmo endereço o ap 101 e o ap 202 são imóveis diferentes.
alter table imoveis add column if not exists unidade text;
alter table imoveis add column if not exists bloco text;
alter table imoveis add column if not exists edificio text;

-- Desdobramento: um espaço captado que virou várias unidades (o galpão que o
-- proprietário aceita dividir em salas comerciais). Cada unidade é uma linha,
-- porque cada uma tem aluguel, contrato e comissão próprios — mas todas
-- vieram de UMA conversa ganha, e quem aponta para um principal fica fora das
-- métricas de esforço de captação (ver imoveisDeCaptacao em calculo/motor.ts).
--
-- `on delete set null`, não cascade: excluir o galpão não pode levar junto as
-- salas, que a essa altura podem ter contrato ativo. Sem o principal, cada
-- unidade volta a ser uma captação própria — que é a leitura menos errada
-- possível quando o vínculo se perdeu.
alter table imoveis add column if not exists imovel_principal_id uuid
  references imoveis(id) on delete set null;

create index if not exists imoveis_principal_idx
  on imoveis(user_id, imovel_principal_id)
  where imovel_principal_id is not null;

-- ------------------------------------------------------------
-- OS FATOS QUE VÊM DO SISTEMA PRINCIPAL (Sophia)
--
-- Assinatura da Autorização de Locação, locação efetivada e pagamento
-- da comissão acontecem LÁ. Aqui eles só chegam, pela rota
-- /api/sophia/eventos, e o painel nunca os inventa — ver
-- web/lib/calculo/sistemaPrincipal.ts.
--
-- São colunas, e não texto dentro de `observacoes`, porque o dashboard
-- soma comissão pendente e valor recebido a partir delas. É a mesma
-- decisão de `retirado`: dado que a tela consulta não pode viver numa
-- string que a próxima edição apaga.
--
-- Todas anuláveis: o evento do Sistema Principal declara o número do
-- contrato e a forma de pagamento como opcionais, e inventar valor para
-- não deixar nulo é como se grava um contrato que não existe.
-- ------------------------------------------------------------
alter table imoveis add column if not exists autorizacao_assinada_em date;
alter table imoveis add column if not exists autorizacao_responsavel text;
alter table imoveis add column if not exists locado_em date;
alter table imoveis add column if not exists contrato_numero text;
alter table imoveis add column if not exists comissao_forma_pagamento text;
alter table imoveis add column if not exists comissao_observacao text;

-- A chave de casamento dos eventos. `referencia_crm` já existia como campo
-- digitado à mão; com a integração ela vira o ID COMPARTILHADO entre os dois
-- sistemas, e é o evento de assinatura que a carimba (medido: a referência
-- nasce no Sistema Principal na hora da assinatura — 101 de 101 "Locado" da
-- carteira real têm uma, contra 3 de 497 "Angariado").
--
-- O índice é por user_id + referência, e não único: a unicidade real é do
-- Sistema Principal, e uma constraint aqui recusaria a linha inteira num
-- cadastro manual repetido, transformando um aviso de duplicidade em erro de
-- gravação. Quem trata ambiguidade é `localizarAngariacao`, que prefere não
-- agir a agir no imóvel errado.
create index if not exists imoveis_referencia_crm_idx
  on imoveis(user_id, referencia_crm)
  where referencia_crm is not null and referencia_crm <> '';

-- Busca da referência SEM user_id: é por ela que a rota descobre de quem é o
-- imóvel, já que o evento do Sistema Principal não diz (e não deve dizer) a
-- qual corretor pertence — o `user_id` nunca vem da requisição.
create index if not exists imoveis_referencia_crm_global_idx
  on imoveis(referencia_crm)
  where referencia_crm is not null and referencia_crm <> '';

alter table imoveis enable row level security;

drop policy if exists "select_own_imoveis" on imoveis;
create policy "select_own_imoveis" on imoveis
  for select using (auth.uid() = user_id);
drop policy if exists "insert_own_imoveis" on imoveis;
create policy "insert_own_imoveis" on imoveis
  for insert with check (auth.uid() = user_id);
drop policy if exists "update_own_imoveis" on imoveis;
create policy "update_own_imoveis" on imoveis
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "delete_own_imoveis" on imoveis;
create policy "delete_own_imoveis" on imoveis
  for delete using (auth.uid() = user_id);

create index if not exists imoveis_user_id_idx on imoveis(user_id);

-- Chave única composta (id, user_id): `id` já é PK, então é redundante para
-- os dados e existe só para o Postgres aceitar FKs compostas por tenant
-- (`references imoveis (id, user_id)`) nas tabelas filhas futuras. Espelho
-- da migration 20260921173129_imoveis_unique_id_user_id.
do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'imoveis_id_user_id_key'
       and conrelid = 'public.imoveis'::regclass
  ) then
    alter table public.imoveis
      add constraint imoveis_id_user_id_key unique (id, user_id);
  end if;
end $$;

-- ------------------------------------------------------------
-- MENSAGENS AGENDADAS
-- O destinatário é sempre um imóvel da carteira do usuário. Nome e telefone
-- são fotografados no agendamento para que o histórico continue fiel mesmo
-- se o cadastro mudar depois. O worker usa `claim_mensagens_agendadas`: o
-- UPDATE com SKIP LOCKED torna duas execuções simultâneas incapazes de obter
-- a mesma mensagem.
-- ------------------------------------------------------------
create table if not exists mensagens_agendadas (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid references imoveis(id) on delete set null,
  tipo text not null default 'livre'
    check (tipo in ('livre', 'verificacao-disponibilidade')),
  agenda_id uuid,
  nome_proprietario text not null,
  telefone text not null,
  mensagem text not null check (char_length(trim(mensagem)) > 0),
  data_envio timestamptz not null,
  status text not null default 'agendada'
    check (status in ('agendada', 'processando', 'enviada', 'erro', 'cancelada')),
  enviado_em timestamptz,
  erro text,
  cancelamento_motivo text,
  cancelamento_origem text,
  cancelada_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Compatibilidade com bancos criados antes do modelo estruturado de M1.
-- Linhas antigas ficam `livre`: texto isolado não prova a origem da mensagem.
alter table mensagens_agendadas add column if not exists tipo text not null default 'livre';
alter table mensagens_agendadas add column if not exists agenda_id uuid;
alter table mensagens_agendadas add column if not exists cancelamento_motivo text;
alter table mensagens_agendadas add column if not exists cancelamento_origem text;
alter table mensagens_agendadas add column if not exists cancelada_em timestamptz;

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_tipo_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_tipo_check
      check (tipo in ('livre', 'verificacao-disponibilidade'));
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_cancelamento_motivo_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_cancelamento_motivo_check
      check (
        cancelamento_motivo is null
        or cancelamento_motivo in (
          'usuario',
          'imovel-indisponivel',
          'disponibilidade-confirmada',
          'imovel-excluido'
        )
      );
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_cancelamento_origem_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_cancelamento_origem_check
      check (
        cancelamento_origem is null
        or cancelamento_origem in ('usuario', 'automacao', 'worker')
      );
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_cancelamento_auditavel_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_cancelamento_auditavel_check
      check (
        (
          cancelamento_motivo is null
          and cancelamento_origem is null
          and cancelada_em is null
        )
        or (
          status = 'cancelada'
          and cancelamento_motivo is not null
          and cancelamento_origem is not null
          and cancelada_em is not null
        )
      );
  end if;
end $$;

alter table mensagens_agendadas enable row level security;

drop policy if exists "select_own_mensagens_agendadas" on mensagens_agendadas;
create policy "select_own_mensagens_agendadas" on mensagens_agendadas
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_mensagens_agendadas" on mensagens_agendadas;
create policy "insert_own_mensagens_agendadas" on mensagens_agendadas
  for insert to authenticated with check (
    (select auth.uid()) = user_id and status = 'agendada' and data_envio > now()
    and cancelamento_motivo is null and cancelamento_origem is null and cancelada_em is null
    and (imovel_id is null or exists (select 1 from imoveis i where i.id = imovel_id and i.user_id = (select auth.uid())))
  );
drop policy if exists "update_own_mensagens_agendadas" on mensagens_agendadas;
create policy "update_own_mensagens_agendadas" on mensagens_agendadas
  for update to authenticated
  using ((select auth.uid()) = user_id and status = 'agendada')
  with check (
    (select auth.uid()) = user_id and status in ('agendada', 'cancelada')
    and (status = 'cancelada' or data_envio > now())
    and (imovel_id is null or exists (select 1 from imoveis i where i.id = imovel_id and i.user_id = (select auth.uid())))
    and (
      (status = 'agendada' and cancelamento_motivo is null and cancelamento_origem is null and cancelada_em is null)
      or (status = 'cancelada' and cancelamento_motivo = 'usuario' and cancelamento_origem = 'usuario' and cancelada_em is not null)
    )
  );

create index if not exists mensagens_agendadas_pendentes_idx
  on mensagens_agendadas (data_envio, id) where status = 'agendada';
create index if not exists mensagens_agendadas_usuario_idx
  on mensagens_agendadas (user_id, data_envio desc);
create index if not exists mensagens_agendadas_imovel_idx
  on mensagens_agendadas (imovel_id);
create index if not exists mensagens_agendadas_disponibilidade_pendente_idx
  on mensagens_agendadas (imovel_id)
  where status = 'agendada' and tipo = 'verificacao-disponibilidade';

-- O browser escolhe somente `imovel_id`; o destinatário nunca é confiado ao
-- payload do cliente. Mesmo uma chamada manual à Data API tem nome/telefone
-- substituídos pelos valores do imóvel que pertence ao mesmo usuário.
create or replace function preencher_destinatario_mensagem_agendada()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  dono uuid;
  nome text;
  fone text;
begin
  if new.imovel_id is null then
    new.nome_proprietario := nullif(trim(new.nome_proprietario), '');
    new.telefone := nullif(trim(new.telefone), '');
    if new.nome_proprietario is null then raise exception 'Informe o nome do proprietário.'; end if;
    if new.telefone is null or char_length(regexp_replace(new.telefone, '[^0-9]', '', 'g')) not between 10 and 13 then
      raise exception 'Telefone inválido.';
    end if;
    new.updated_at := now();
    return new;
  end if;
  select i.user_id, nullif(trim(i.proprietario_nome), ''), nullif(trim(i.proprietario_telefone), '')
    into dono, nome, fone from imoveis i where i.id = new.imovel_id;
  if dono is null or dono <> new.user_id then
    raise exception 'Imóvel não pertence ao usuário.';
  end if;
  if fone is null then raise exception 'Proprietário sem telefone.'; end if;
  new.nome_proprietario := coalesce(nome, 'Proprietário');
  new.telefone := fone;
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function preencher_destinatario_mensagem_agendada() from public, anon, authenticated;
drop trigger if exists trg_destinatario_mensagem_agendada on mensagens_agendadas;
create trigger trg_destinatario_mensagem_agendada
before insert or update of user_id, imovel_id, nome_proprietario, telefone
on mensagens_agendadas for each row execute function preencher_destinatario_mensagem_agendada();

create or replace function claim_mensagens_agendadas(p_limite integer default 20)
returns setof mensagens_agendadas
language sql
security definer
set search_path = public, pg_temp
as $$
  -- Uma indisponibilidade nunca pode transformar uma mensagem de ontem em
  -- um disparo surpresa hoje. Antes de obter o lote, vence o que perdeu a
  -- janela operacional. Dez minutos cobrem atraso do scheduler/deploy sem
  -- fingir que uma mensagem antiga ainda saiu no horario combinado.
  with expiradas as (
    update mensagens_agendadas
       set status = 'erro', erro = 'janela-expirada', updated_at = now()
     where status = 'agendada'
       and data_envio < now() - interval '10 minutes'
    returning id
  ),
  -- Reserva de consolidação órfã (M3): candidata reservada por um worker que
  -- morreu entre reservar, enviar a mensagem única e efetivar. Não é um envio
  -- individual: o texto único pode ter saído com a âncora, então não volta à
  -- fila; e não há prova de contato, então não vira `contato-consolidado`.
  -- Vira erro com semântica própria e o vínculo com a âncora fica.
  reservas_interrompidas as (
    update mensagens_agendadas
       set status = 'erro', erro = 'consolidacao-interrompida', updated_at = now()
     where status = 'processando'
       and reservada_para_mensagem_id is not null
       and updated_at < now() - interval '10 minutes'
    returning id
  ),
  -- Linha reclamada por um worker que nao concluiu (resposta do claim
  -- perdida, funcao encerrada). Dez minutos apos o claim ele ja morreu;
  -- vira erro, nunca volta a fila: o envio pode ter saido antes.
  interrompidas as (
    update mensagens_agendadas
       set status = 'erro', erro = 'processamento-interrompido', updated_at = now()
     where status = 'processando'
       and reservada_para_mensagem_id is null
       and updated_at < now() - interval '10 minutes'
    returning id
  ),
  candidatas as (
    select id
      from mensagens_agendadas
     where status = 'agendada'
       and data_envio >= now() - interval '10 minutes'
       and data_envio <= now()
     order by data_envio, id
     for update skip locked
     limit greatest(1, least(coalesce(p_limite, 20), 100))
  )
  update mensagens_agendadas m
     set status = 'processando', updated_at = now(), erro = null
    from candidatas c
   where m.id = c.id
  returning m.*;
$$;

revoke all on function claim_mensagens_agendadas(integer) from public, anon, authenticated;
grant execute on function claim_mensagens_agendadas(integer) to service_role;

-- O job nasce somente depois que o deploy cadastrar os dois valores no Vault:
--   mensagens_cron_url    = https://<dominio>/api/cron/mensagens
--   mensagens_cron_secret = o mesmo CRON_SECRET da Vercel
-- Assim o schema continua reexecutavel sem colocar segredo no Git. Reexecutar
-- substitui a definicao anterior, em vez de acumular jobs duplicados.
-- Configuracao chamada apenas por service_role. Recebe o segredo pelo backend,
-- grava no Vault e devolve somente o id do job; o valor nunca aparece em log.
create or replace function configurar_cron_mensagens(p_url text, p_segredo text)
returns bigint
language plpgsql
security definer
set search_path = public, vault, cron, net, pg_temp
as $$
declare
  url_id uuid;
  segredo_id uuid;
  job_id bigint;
begin
  if p_url is null or p_url !~ '^https://[A-Za-z0-9.-]+/api/cron/mensagens$' then
    raise exception 'URL do cron invalida.';
  end if;
  if p_segredo is null or char_length(p_segredo) < 16 then
    raise exception 'Segredo do cron invalido.';
  end if;

  select id into url_id from vault.secrets where name = 'mensagens_cron_url';
  if url_id is null then
    select vault.create_secret(p_url, 'mensagens_cron_url', 'Endpoint do worker de mensagens')
      into url_id;
  else
    perform vault.update_secret(url_id, p_url, 'mensagens_cron_url', 'Endpoint do worker de mensagens');
  end if;

  select id into segredo_id from vault.secrets where name = 'mensagens_cron_secret';
  if segredo_id is null then
    select vault.create_secret(p_segredo, 'mensagens_cron_secret', 'CRON_SECRET compartilhado com a Vercel')
      into segredo_id;
  else
    perform vault.update_secret(
      segredo_id,
      p_segredo,
      'mensagens_cron_secret',
      'CRON_SECRET compartilhado com a Vercel'
    );
  end if;

  if exists (select 1 from cron.job where jobname = 'processar-mensagens-agendadas') then
    perform cron.unschedule('processar-mensagens-agendadas');
  end if;

  select cron.schedule(
    'processar-mensagens-agendadas',
    '* * * * *',
    $job$
      select net.http_get(
        url := (
          select decrypted_secret from vault.decrypted_secrets
           where name = 'mensagens_cron_url'
        ),
        headers := jsonb_build_object(
          'Authorization', 'Bearer ' || (
            select decrypted_secret from vault.decrypted_secrets
             where name = 'mensagens_cron_secret'
          )
        ),
        timeout_milliseconds := 120000
      );
    $job$
  ) into job_id;

  return job_id;
end;
$$;

revoke all on function configurar_cron_mensagens(text, text) from public, anon, authenticated;
grant execute on function configurar_cron_mensagens(text, text) to service_role;
do $$
begin
  if exists (select 1 from vault.secrets where name = 'mensagens_cron_url')
     and exists (select 1 from vault.secrets where name = 'mensagens_cron_secret') then
    if exists (select 1 from cron.job where jobname = 'processar-mensagens-agendadas') then
      perform cron.unschedule('processar-mensagens-agendadas');
    end if;

    perform cron.schedule(
      'processar-mensagens-agendadas',
      '* * * * *',
      $job$
        select net.http_get(
          url := (
            select decrypted_secret from vault.decrypted_secrets
             where name = 'mensagens_cron_url'
          ),
          headers := jsonb_build_object(
            'Authorization', 'Bearer ' || (
              select decrypted_secret from vault.decrypted_secrets
               where name = 'mensagens_cron_secret'
            )
          ),
          timeout_milliseconds := 120000
        );
      $job$
    );
  end if;
end;
$$;

-- Realtime: o banco AVISA o painel quando esta tabela muda, em vez de o painel
-- ficar perguntando. É o que faz a resposta do proprietário aparecer na hora.
--
-- Sem isto, quem escreve é o webhook (no servidor) e quem lê é o painel, que
-- carregava o estado uma vez por sessão: numa aba aberta desde cedo, a caixa
-- de respostas marcava zero enquanto as mensagens se acumulavam no banco.
--
-- A RLS continua valendo — o Realtime respeita as políticas de select acima, e
-- cada corretor só recebe as próprias linhas. Publicar a tabela NÃO abre nada:
-- sem uma sessão válida não chega evento nenhum.
--
-- Só `imoveis` porque só ela recebe escrita de fora do painel (o webhook do
-- WhatsApp). As outras quatro só mudam pelas mãos do próprio usuário, na
-- própria aba — publicá-las seria tráfego para reenviar ao painel o que ele
-- acabou de mandar.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'imoveis'
  ) then
    alter publication supabase_realtime add table public.imoveis;
  end if;
end $$;

-- ------------------------------------------------------------
-- METAS (uma linha por usuário + mês)
-- ------------------------------------------------------------
create table if not exists metas (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  month_key text not null,
  angariacoes int default 0,
  locados int default 0,
  comissao numeric default 0,
  faturamento numeric default 0,
  unique (user_id, month_key)
);

-- Meta de faturamento estimado em contratos (soma dos aluguéis dos imóveis
-- locados no mês) — cobre quem já tinha a tabela criada antes da coluna.
alter table metas add column if not exists faturamento numeric default 0;

alter table metas enable row level security;

drop policy if exists "select_own_metas" on metas;
create policy "select_own_metas" on metas
  for select using (auth.uid() = user_id);
drop policy if exists "insert_own_metas" on metas;
create policy "insert_own_metas" on metas
  for insert with check (auth.uid() = user_id);
drop policy if exists "update_own_metas" on metas;
create policy "update_own_metas" on metas
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "delete_own_metas" on metas;
create policy "delete_own_metas" on metas
  for delete using (auth.uid() = user_id);

-- ------------------------------------------------------------
-- AGENDA
-- ------------------------------------------------------------
create table if not exists agenda (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  type text not null,
  date date not null,
  hora text,
  imovel_id uuid references imoveis(id) on delete set null,
  notes text,
  done boolean default false,
  is_verificacao_disponibilidade boolean not null default false,
  origin text not null default 'usuario',
  reason_code text,
  source_action_id uuid,
  completed_at timestamptz,
  completion_reason text,
  completion_origin text,
  created_at timestamptz default now(),
  updated_at timestamptz not null default now()
);

-- Cobre o caso de quem já tinha a tabela "agenda" criada antes dessas
-- colunas existirem — "add column if not exists" não falha se já rodou.
alter table agenda add column if not exists is_verificacao_disponibilidade boolean not null default false;
-- Hora "HH:MM" (24h) do compromisso; nula = "dia inteiro" (compat. retroativa).
alter table agenda add column if not exists hora text;
alter table agenda add column if not exists origin text not null default 'usuario';
alter table agenda add column if not exists reason_code text;
alter table agenda add column if not exists source_action_id uuid;
alter table agenda add column if not exists completed_at timestamptz;
alter table agenda add column if not exists completion_reason text;
alter table agenda add column if not exists completion_origin text;
alter table agenda add column if not exists updated_at timestamptz not null default now();

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'agenda_origin_check'
       and conrelid = 'public.agenda'::regclass
  ) then
    alter table public.agenda add constraint agenda_origin_check
      check (origin in ('usuario', 'assistente', 'automacao', 'evento_whatsapp'));
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'agenda_completion_origin_check'
       and conrelid = 'public.agenda'::regclass
  ) then
    alter table public.agenda add constraint agenda_completion_origin_check
      check (completion_origin is null or completion_origin in ('usuario', 'assistente', 'automacao', 'evento_whatsapp'));
  end if;
end $$;

-- O browser continua podendo manter a Agenda pelo RLS, mas não pode se
-- atribuir autoria do Assistente nem forjar o motivo de uma automação. RPCs
-- fechadas marcam a origem confiável apenas durante a própria transação.
create or replace function proteger_auditoria_agenda()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_origem text := nullif(pg_catalog.current_setting('angario.agenda_source', true), '');
  v_motivo text := nullif(pg_catalog.current_setting('angario.agenda_reason', true), '');
  v_acao text := nullif(pg_catalog.current_setting('angario.agenda_action_id', true), '');
begin
  new.updated_at := now();
  if tg_op = 'INSERT' then
    if v_origem is null then
      if auth.role() = 'service_role' and new.origin in ('automacao', 'evento_whatsapp') then
        new.reason_code := nullif(trim(coalesce(new.reason_code, '')), '');
      else
        new.origin := 'usuario';
        new.reason_code := null;
      end if;
      new.source_action_id := null;
    else
      new.origin := v_origem;
      new.reason_code := v_motivo;
      new.source_action_id := v_acao::uuid;
    end if;
  else
    new.origin := old.origin;
    new.reason_code := old.reason_code;
    new.source_action_id := old.source_action_id;
  end if;

  if tg_op = 'INSERT' then
    if coalesce(new.done, false) then
      new.completed_at := now();
      new.completion_origin := coalesce(v_origem, 'usuario');
      new.completion_reason := v_motivo;
    end if;
  elsif coalesce(old.done, false) = false and coalesce(new.done, false) = true then
    new.completed_at := now();
    new.completion_origin := coalesce(v_origem, 'usuario');
    new.completion_reason := v_motivo;
  elsif coalesce(old.done, false) = true and coalesce(new.done, false) = false then
    new.completed_at := null;
    new.completion_origin := null;
    new.completion_reason := null;
  else
    new.completed_at := old.completed_at;
    new.completion_origin := old.completion_origin;
    new.completion_reason := old.completion_reason;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_proteger_auditoria_agenda on agenda;
create trigger trg_proteger_auditoria_agenda
before insert or update on agenda
for each row execute function proteger_auditoria_agenda();
revoke all on function proteger_auditoria_agenda() from public, anon, authenticated;

alter table agenda enable row level security;

drop policy if exists "select_own_agenda" on agenda;
create policy "select_own_agenda" on agenda
  for select using (auth.uid() = user_id);
drop policy if exists "insert_own_agenda" on agenda;
create policy "insert_own_agenda" on agenda
  for insert with check (auth.uid() = user_id);
drop policy if exists "update_own_agenda" on agenda;
create policy "update_own_agenda" on agenda
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "delete_own_agenda" on agenda;
create policy "delete_own_agenda" on agenda
  for delete using (auth.uid() = user_id);

create index if not exists agenda_user_id_idx on agenda(user_id);
create index if not exists agenda_followup_pendente_imovel_idx
  on agenda (user_id, imovel_id, date, id)
  where type = 'Follow-up' and done = false;

-- A FK composta mantém o vínculo da mensagem dentro da mesma conta mesmo em
-- escritas privilegiadas. Ao excluir o compromisso, só o vínculo é limpo;
-- a mensagem e o seu user_id permanecem intactos.
do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'agenda_id_user_id_key'
       and conrelid = 'public.agenda'::regclass
  ) then
    alter table public.agenda
      add constraint agenda_id_user_id_key unique (id, user_id);
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_agenda_usuario_fkey'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_agenda_usuario_fkey
      foreign key (agenda_id, user_id)
      references public.agenda (id, user_id)
      on delete set null (agenda_id)
      not valid;
  end if;
end $$;

alter table public.mensagens_agendadas
  validate constraint mensagens_agendadas_agenda_usuario_fkey;

create index if not exists mensagens_agendadas_agenda_idx
  on mensagens_agendadas (agenda_id)
  where agenda_id is not null;

-- Recriada depois de `agenda` existir para que o próprio RLS valide também o
-- vínculo opcional. A FK composta continua sendo a barreira independente de
-- RLS para clientes privilegiados e futuras rotinas de servidor.
drop policy if exists "insert_own_mensagens_agendadas" on mensagens_agendadas;
create policy "insert_own_mensagens_agendadas" on mensagens_agendadas
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and status = 'agendada'
    and data_envio > now()
    and cancelamento_motivo is null
    and cancelamento_origem is null
    and cancelada_em is null
    and (imovel_id is null or exists (
      select 1 from imoveis i
       where i.id = imovel_id and i.user_id = (select auth.uid())
    ))
    and (agenda_id is null or exists (
      select 1 from agenda a
       where a.id = agenda_id and a.user_id = (select auth.uid())
    ))
  );

drop policy if exists "update_own_mensagens_agendadas" on mensagens_agendadas;
create policy "update_own_mensagens_agendadas" on mensagens_agendadas
  for update to authenticated
  using ((select auth.uid()) = user_id and status = 'agendada')
  with check (
    (select auth.uid()) = user_id
    and status in ('agendada', 'cancelada')
    and (status = 'cancelada' or data_envio > now())
    and (imovel_id is null or exists (
      select 1 from imoveis i
       where i.id = imovel_id and i.user_id = (select auth.uid())
    ))
    and (agenda_id is null or exists (
      select 1 from agenda a
       where a.id = agenda_id and a.user_id = (select auth.uid())
    ))
    and (
      (status = 'agendada' and cancelamento_motivo is null and cancelamento_origem is null and cancelada_em is null)
      or (status = 'cancelada' and cancelamento_motivo = 'usuario' and cancelamento_origem = 'usuario' and cancelada_em is not null)
    )
  );

-- Excluir o imóvel, seus compromissos e a possibilidade de disparos futuros
-- é uma única transação. A função é SECURITY DEFINER somente para poder
-- serializar com uma mensagem que o worker já marcou como `processando`;
-- o dono nunca vem do cliente e todas as escritas repetem o user_id validado.
create or replace function excluir_imovel_com_dependencias(p_imovel_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  usuario_atual uuid := (select auth.uid());
  dono_imovel uuid;
  mensagens_excluidas integer := 0;
  compromissos_excluidos integer := 0;
begin
  if usuario_atual is null then
    raise exception 'Sessão inválida.' using errcode = '42501';
  end if;

  select i.user_id
    into dono_imovel
    from public.imoveis i
   where i.id = p_imovel_id
   for update;

  if dono_imovel is null or dono_imovel <> usuario_atual then
    raise exception 'Imóvel não encontrado.' using errcode = 'P0002';
  end if;

  -- Serializa a exclusão com o claim do worker. Se ele ganhou a corrida e
  -- já iniciou um envio, falhar a exclusão inteira é a única resposta que
  -- garante que ela nunca conclua enquanto o efeito externo ainda pode sair.
  perform 1
    from public.mensagens_agendadas
   where imovel_id = p_imovel_id
     and user_id = usuario_atual
     and status in ('agendada', 'processando')
   for update;

  if exists (
    select 1
      from public.mensagens_agendadas
     where imovel_id = p_imovel_id
       and user_id = usuario_atual
       and status = 'processando'
  ) then
    raise exception 'Há uma mensagem em processamento. Aguarde o envio terminar e tente novamente.'
      using errcode = '55000';
  end if;

  delete from public.mensagens_agendadas
   where imovel_id = p_imovel_id
     and user_id = usuario_atual
     and status = 'agendada';
  get diagnostics mensagens_excluidas = row_count;

  delete from public.agenda
   where imovel_id = p_imovel_id
     and user_id = usuario_atual;
  get diagnostics compromissos_excluidos = row_count;

  delete from public.imoveis
   where id = p_imovel_id
     and user_id = usuario_atual;

  return jsonb_build_object(
    'mensagens_excluidas', mensagens_excluidas,
    'compromissos_excluidos', compromissos_excluidos
  );
end;
$$;

revoke all on function excluir_imovel_com_dependencias(uuid) from public, anon, authenticated, service_role;
grant execute on function excluir_imovel_com_dependencias(uuid) to authenticated;

-- ------------------------------------------------------------
-- ABORDAGENS (catálogo de roteiros de captação do usuário)
-- ------------------------------------------------------------
-- Uma abordagem é o ROTEIRO — o que você diz ao proprietário
-- ("ofereço avaliação gratuita do aluguel"). Não confundir com
-- `imoveis.forma_abordagem`, que é o CANAL (WhatsApp, ligação,
-- visita). São eixos independentes: o mesmo roteiro roda em
-- canais diferentes, e o mesmo canal carrega roteiros diferentes.
--
-- As TENTATIVAS ficam em `imoveis.tentativas` (jsonb), no mesmo
-- padrão de `notas`/`status_history` — histórico por imóvel viaja
-- junto com a linha do imóvel e herda o RLS dela.
create table if not exists abordagens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  nome text not null,
  roteiro text,
  canal_sugerido text,
  -- Arquivar em vez de excluir: uma abordagem usada em 40 tentativas
  -- ainda é a chave de leitura desse histórico. Arquivada some dos
  -- seletores, mas continua nomeando as tentativas antigas.
  arquivada boolean not null default false,
  created_at timestamptz default now()
);

-- Origens de imóvel que este roteiro atende (rótulos de ORIGENS_IMOVEL ou os
-- que o corretor criou em user_config.origens_extras).
--
-- Existe porque o follow-up em lote manda uma mensagem só para dez
-- proprietários, e a abertura da conversa depende de COMO o imóvel foi
-- encontrado: anúncio em site de outra imobiliária está declaradamente para
-- locação, enquanto do Copel só se sabe que o imóvel está desocupado. Sem
-- isto, o lote de 03/08/2026 mandou "vi que o imóvel está disponível para
-- locação" a quatro proprietários de imóvel apenas desocupado.
--
-- É a DECLARAÇÃO do corretor, e não uma tabela de premissas no código, porque
-- as origens que mais importam são as que ele mesmo criou (Copel desocupado,
-- Chaves na mão, Wimoveis) e nenhuma constante nossa as conhece. Ver
-- web/lib/calculo/lotePorOrigem.ts.
alter table abordagens add column if not exists origens jsonb not null default '[]'::jsonb;

alter table abordagens enable row level security;

drop policy if exists "select_own_abordagens" on abordagens;
create policy "select_own_abordagens" on abordagens
  for select using (auth.uid() = user_id);
drop policy if exists "insert_own_abordagens" on abordagens;
create policy "insert_own_abordagens" on abordagens
  for insert with check (auth.uid() = user_id);
drop policy if exists "update_own_abordagens" on abordagens;
create policy "update_own_abordagens" on abordagens
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "delete_own_abordagens" on abordagens;
create policy "delete_own_abordagens" on abordagens
  for delete using (auth.uid() = user_id);

create index if not exists abordagens_user_id_idx on abordagens(user_id);

-- ------------------------------------------------------------
-- CONFIGURAÇÕES (uma linha por usuário)
-- ------------------------------------------------------------
create table if not exists user_config (
  user_id uuid primary key references auth.users(id) on delete cascade,
  comissao_percent numeric default 100,
  agenda_tipos jsonb not null default '[]'::jsonb,
  whatsapp_modelos jsonb not null default '[]'::jsonb,
  perfil_comunicacao jsonb not null default '{"formalidade":"natural","tamanho":"curto","emojis":"poucos","tratamento":"voce","expressoesPreferidas":[],"expressoesEvitar":[]}'::jsonb,
  cidade_padrao text,
  uf_padrao text,
  constraint user_config_cidade_uf_padrao_validos check (
    (cidade_padrao is null and uf_padrao is null)
    or (
      cidade_padrao is not null
      and uf_padrao is not null
      and char_length(trim(cidade_padrao)) between 1 and 100
      and cidade_padrao = trim(cidade_padrao)
      and uf_padrao = any (array[
        'AC', 'AL', 'AP', 'AM', 'BA', 'CE', 'DF', 'ES', 'GO', 'MA',
        'MT', 'MS', 'MG', 'PA', 'PB', 'PR', 'PE', 'PI', 'RJ', 'RN',
        'RS', 'RO', 'RR', 'SC', 'SP', 'SE', 'TO'
      ]::text[])
    )
  )
);

-- Tipos de compromisso personalizados do usuário (além dos fixos do app).
alter table user_config add column if not exists agenda_tipos jsonb not null default '[]'::jsonb;

-- Modelos de mensagem de WhatsApp criados pelo usuário (ex.: "Falar mais tarde").
alter table user_config add column if not exists whatsapp_modelos jsonb not null default '[]'::jsonb;

-- Nome da empresa/imobiliária do usuário. Usado nas sugestões de abordagem
-- por IA ("meu nome é X e falo da Y") — cada conta tem a sua, pensando em
-- múltiplas imobiliárias usando o sistema.
alter table user_config add column if not exists empresa text;

-- Portais de prospecção que o corretor cadastrou além dos fixos (ORIGENS_IMOVEL).
-- Alimentam o seletor de origem do imóvel e o "Foco do dia" do Dashboard. É o
-- gêmeo do agenda_tipos: lista de extras, sem política RLS própria (as policies
-- da tabela já escopam a linha inteira ao dono).
alter table user_config add column if not exists origens_extras jsonb not null default '[]'::jsonb;

-- Conta bancária ou chave PIX do corretor, para onde o financeiro da
-- imobiliária transfere a comissão da angariação. Entra na "Solicitação de
-- recebimento de angariação de locação" (web/lib/calculo/solicitacaoAngariacao.ts).
--
-- Fica na config, e não no imóvel, porque é dado do CORRETOR: é o mesmo em toda
-- solicitação, e um dígito errado manda o dinheiro para a conta de outra pessoa
-- — o tipo de campo que não se deve redigitar a cada contrato. Texto livre: o
-- documento aceita conta, agência/conta ou chave PIX em qualquer formato.
alter table user_config add column if not exists dados_pagamento text;

-- Preferências pessoais de redação do rascunho assistido. Regras e fatos da
-- imobiliária continuam em protocolos; este JSONB não é um editor de prompt.
alter table user_config add column if not exists perfil_comunicacao jsonb not null
  default '{"formalidade":"natural","tamanho":"curto","emojis":"poucos","tratamento":"voce","expressoesPreferidas":[],"expressoesEvitar":[]}'::jsonb;

-- Cidade/UF escolhidas explicitamente para sugestões futuras. São opcionais,
-- sempre formam um par e nunca limitam o cadastro de imóveis em outras cidades.
-- A inferência da carteira acontece somente na aplicação e não escreve aqui.
alter table user_config add column if not exists cidade_padrao text;
alter table user_config add column if not exists uf_padrao text;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'user_config_cidade_uf_padrao_validos'
      and conrelid = 'public.user_config'::regclass
  ) then
    alter table public.user_config
      add constraint user_config_cidade_uf_padrao_validos check (
        (cidade_padrao is null and uf_padrao is null)
        or (
          cidade_padrao is not null
          and uf_padrao is not null
          and char_length(trim(cidade_padrao)) between 1 and 100
          and cidade_padrao = trim(cidade_padrao)
          and uf_padrao = any (array[
            'AC', 'AL', 'AP', 'AM', 'BA', 'CE', 'DF', 'ES', 'GO', 'MA',
            'MT', 'MS', 'MG', 'PA', 'PB', 'PR', 'PE', 'PI', 'RJ', 'RN',
            'RS', 'RO', 'RR', 'SC', 'SP', 'SE', 'TO'
          ]::text[])
        )
      );
  end if;
end
$$;

comment on column public.user_config.cidade_padrao is
  'Cidade escolhida explicitamente pelo usuário como sugestão padrão; não restringe imóveis de outras cidades.';
comment on column public.user_config.uf_padrao is
  'UF da cidade padrão explícita. Nula junto com cidade_padrao quando não configurada.';

alter table user_config enable row level security;

drop policy if exists "select_own_config" on user_config;
create policy "select_own_config" on user_config
  for select using (auth.uid() = user_id);
drop policy if exists "insert_own_config" on user_config;
create policy "insert_own_config" on user_config
  for insert with check (auth.uid() = user_id);
drop policy if exists "update_own_config" on user_config;
create policy "update_own_config" on user_config
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- ------------------------------------------------------------
-- PERMISSÃO DE USO DA IA (uma linha por usuário liberado)
--
-- Diferente de todas as outras tabelas daqui: esta NÃO é dado do
-- usuário, é uma decisão do dono do sistema sobre ele. Por isso a
-- assimetria proposital nas políticas abaixo — o usuário LÊ a própria
-- linha (o app precisa saber se mostra os botões) e não escreve nada.
--
-- Repare no que está FALTANDO: não há política de insert, update nem
-- delete. Com RLS ligada, a ausência de política é o próprio bloqueio —
-- ninguém escreve aqui pelo browser, nem na própria linha. É isso que
-- impede alguém de se autoliberar com a anon key, que é pública por
-- design. Se um dia alguém acrescentar "update_own_ia" por simetria com
-- as outras tabelas, o controle inteiro cai.
--
-- Para liberar/revogar: a tela `/admin` (ou o Table Editor do Supabase,
-- que usa a service role e passa por cima da RLS). Sem deploy, sem
-- mexer em código.
--
-- `teto_usd` é o alerta de gasto, e mora AQUI e não numa tabela nova
-- pela mesma razão que o `liberado`: é decisão do dono do sistema sobre
-- aquela conta, e esta já é a tabela dessa decisão. Ele **não bloqueia**
-- — avisa. Cortar a IA no meio do mês transformaria um estouro de conta
-- num incidente para o corretor, que não escolheu o teto e não pode
-- mudá-lo; o painel acende a linha e quem decide é quem opera. Nulo =
-- sem teto, que é o padrão.
-- ------------------------------------------------------------
create table if not exists ia_permissoes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  liberado boolean not null default false,
  observacao text,
  criado_em timestamptz not null default now()
);

alter table ia_permissoes add column if not exists teto_usd numeric;

alter table ia_permissoes enable row level security;

drop policy if exists "select_own_ia" on ia_permissoes;
create policy "select_own_ia" on ia_permissoes
  for select using (auth.uid() = user_id);

-- ------------------------------------------------------------
-- FEEDBACK DE MENSAGENS SUGERIDAS PELA IA (FASE 1)
--
-- A sugestão é a evidência imutável do texto que o sistema ofereceu; o
-- feedback é um único estado atual por sugestão. Repetir a mesma ação ou
-- enviar depois uma versão editada atualiza essa linha, sem duplicar contagem.
--
-- `imovel_id` é a referência da conversa/lead neste CRM. `contexto` recebe
-- somente metadados compactos (intenção/estado ou pontos objetivos do
-- anúncio), nunca conversa completa, prompt ou conteúdo dos Protocolos.
-- O dataset não é consumido por nenhum prompt nesta fase.
-- ------------------------------------------------------------
create table if not exists ia_sugestoes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid references imoveis(id) on delete set null,
  tipo text not null check (tipo in ('prospeccao', 'resposta', 'outro')),
  texto_sugerido text not null
    check (char_length(trim(texto_sugerido)) between 1 and 4000),
  contexto jsonb not null default '{}'::jsonb
    check (jsonb_typeof(contexto) = 'object'),
  origem text not null check (origem in (
    'central-mensagens', 'caixa-respostas', 'notas', 'assistente',
    'pipeline-anuncio', 'outro'
  )),
  modelo text check (modelo is null or char_length(modelo) <= 100),
  created_at timestamptz not null default now(),
  unique (id, user_id)
);

create table if not exists ia_feedbacks (
  id uuid primary key default gen_random_uuid(),
  sugestao_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  resultado text not null check (resultado in ('aprovado', 'editado', 'rejeitado')),
  motivo text check (motivo is null or motivo in (
    'muito-formal', 'muito-longo', 'muito-generico', 'tom-inadequado',
    'informacao-incorreta', 'outro'
  )),
  comentario text check (comentario is null or char_length(comentario) <= 500),
  texto_final text check (
    texto_final is null or char_length(trim(texto_final)) between 1 and 4000
  ),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint ia_feedbacks_sugestao_unica unique (sugestao_id),
  constraint ia_feedbacks_sugestao_usuario_fkey
    foreign key (sugestao_id, user_id)
    references ia_sugestoes(id, user_id) on delete cascade,
  constraint ia_feedbacks_resultado_campos_check check (
    (resultado = 'aprovado' and motivo is null and comentario is null and texto_final is null)
    or (resultado = 'editado' and motivo is null and comentario is null and texto_final is not null)
    or (resultado = 'rejeitado' and texto_final is null)
  )
);

alter table ia_sugestoes enable row level security;
alter table ia_feedbacks enable row level security;

drop policy if exists "select_own_ia_sugestoes" on ia_sugestoes;
create policy "select_own_ia_sugestoes" on ia_sugestoes
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_ia_sugestoes" on ia_sugestoes;
create policy "insert_own_ia_sugestoes" on ia_sugestoes
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and (
      imovel_id is null
      or exists (
        select 1 from imoveis imovel
        where imovel.id = imovel_id
          and imovel.user_id = (select auth.uid())
      )
    )
  );

drop policy if exists "select_own_ia_feedbacks" on ia_feedbacks;
create policy "select_own_ia_feedbacks" on ia_feedbacks
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_ia_feedbacks" on ia_feedbacks;
create policy "insert_own_ia_feedbacks" on ia_feedbacks
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from ia_sugestoes sugestao
      where sugestao.id = sugestao_id
        and sugestao.user_id = (select auth.uid())
    )
  );
drop policy if exists "update_own_ia_feedbacks" on ia_feedbacks;
create policy "update_own_ia_feedbacks" on ia_feedbacks
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from ia_sugestoes sugestao
      where sugestao.id = sugestao_id
        and sugestao.user_id = (select auth.uid())
    )
  );

create index if not exists ia_sugestoes_usuario_data_idx
  on ia_sugestoes (user_id, created_at desc);
create index if not exists ia_sugestoes_imovel_data_idx
  on ia_sugestoes (user_id, imovel_id, created_at desc)
  where imovel_id is not null;
create index if not exists ia_feedbacks_usuario_resultado_data_idx
  on ia_feedbacks (user_id, resultado, updated_at desc);

-- ------------------------------------------------------------
-- AÇÕES CONGELADAS DO ASSISTENTE
--
-- O modelo nunca escreve nesta tabela e o browser não recebe permissão de
-- insert/update. A preparação e a confirmação passam por funções fechadas:
-- a primeira monta um payload tipado; a segunda bloqueia a linha e executa
-- exatamente esse payload. O mesmo id de agenda nasce no preview e na
-- execução, tornando retry, duplo clique e refresh idempotentes.
-- ------------------------------------------------------------
create table if not exists assistente_acoes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  sessao_id uuid,
  action_type text not null,
  status text not null default 'ready_for_confirmation'
    check (status in ('ready_for_confirmation', 'succeeded', 'cancelled', 'expired', 'failed')),
  payload jsonb not null,
  result jsonb,
  error_code text,
  origin text not null default 'assistente',
  autonomy_level text not null default 'high',
  confirmation_required boolean not null default true,
  reason_code text not null default 'pedido_explicito_usuario',
  reason_data jsonb not null default '{}'::jsonb,
  source_event_key text,
  expires_at timestamptz,
  confirmed_by uuid references auth.users(id) on delete set null,
  confirmed_at timestamptz,
  executed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table assistente_acoes alter column sessao_id drop not null;
alter table assistente_acoes alter column expires_at drop not null;
alter table assistente_acoes add column if not exists origin text not null default 'assistente';
alter table assistente_acoes add column if not exists autonomy_level text not null default 'high';
alter table assistente_acoes add column if not exists confirmation_required boolean not null default true;
alter table assistente_acoes add column if not exists reason_code text not null default 'pedido_explicito_usuario';
alter table assistente_acoes add column if not exists reason_data jsonb not null default '{}'::jsonb;
alter table assistente_acoes add column if not exists source_event_key text;
alter table assistente_acoes add column if not exists confirmed_by uuid references auth.users(id) on delete set null;
alter table assistente_acoes add column if not exists confirmed_at timestamptz;

-- Atualiza instalações que já possuíam a restrição da primeira versão,
-- limitada a visitas, sem recriá-la em reaplicações idempotentes do schema.
do $$
begin
  if exists (
    select 1
      from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_action_type_check'
       and conrelid = 'public.assistente_acoes'::regclass
       and pg_catalog.pg_get_constraintdef(oid) not like '%concluir_followups_por_resposta%'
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
        'registrar_tentativa', 'criar_followup', 'reagendar_followup',
        'concluir_followup', 'concluir_followups_por_resposta'
      ));
  end if;
end $$;

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_origin_check'
       and conrelid = 'public.assistente_acoes'::regclass
  ) then
    alter table public.assistente_acoes add constraint assistente_acoes_origin_check
      check (origin in ('assistente', 'automacao', 'evento_whatsapp'));
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_autonomy_level_check'
       and conrelid = 'public.assistente_acoes'::regclass
  ) then
    alter table public.assistente_acoes add constraint assistente_acoes_autonomy_level_check
      check (autonomy_level in ('low', 'medium', 'high', 'critical'));
  end if;
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_confirmation_contract_check'
       and conrelid = 'public.assistente_acoes'::regclass
  ) then
    alter table public.assistente_acoes add constraint assistente_acoes_confirmation_contract_check
      check (
        status <> 'ready_for_confirmation'
        or (confirmation_required = true and sessao_id is not null and expires_at is not null)
      );
  end if;
end $$;

alter table assistente_acoes enable row level security;

-- Ausência deliberada de políticas: nem mesmo o dono altera o payload pelo
-- Data API. As funções abaixo descobrem o ator por auth.uid() e são a única
-- porta autenticada para preparar, confirmar ou cancelar.
create index if not exists assistente_acoes_usuario_sessao_idx
  on assistente_acoes (user_id, sessao_id, created_at desc);
create unique index if not exists assistente_acoes_pendente_sessao_idx
  on assistente_acoes (user_id, sessao_id)
  where status = 'ready_for_confirmation' and sessao_id is not null;
create unique index if not exists assistente_acoes_evento_idempotente_idx
  on assistente_acoes (user_id, origin, source_event_key, action_type)
  where source_event_key is not null;
create index if not exists assistente_acoes_confirmado_por_idx
  on assistente_acoes (confirmed_by)
  where confirmed_by is not null;

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'agenda_source_action_id_fkey'
       and conrelid = 'public.agenda'::regclass
  ) then
    alter table public.agenda add constraint agenda_source_action_id_fkey
      foreign key (source_action_id) references public.assistente_acoes(id) on delete set null;
  end if;
end $$;

create index if not exists agenda_acao_origem_idx
  on agenda (source_action_id)
  where source_action_id is not null;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

-- Regra canônica da ação pontual de status do Assistente. A preparação e a
-- confirmação chamam a mesma função para não divergirem entre o preview e a
-- execução. Tentativa é o registro operacional; mensagem enviada, sozinha,
-- não entra. Qualquer resposta observada encerra a hipótese de silêncio.
create or replace function private.imovel_elegivel_status_sem_resposta(p_imovel public.imoveis)
returns boolean
language sql
stable
set search_path = ''
as $$
  select
    p_imovel.status = 'Novo contato'
    and not coalesce(p_imovel.retirado, false)
    and not coalesce(p_imovel.pre_cadastro, false)
    and jsonb_typeof(coalesce(p_imovel.tentativas, '[]'::jsonb)) = 'array'
    and jsonb_array_length(coalesce(p_imovel.tentativas, '[]'::jsonb)) >= 3
    and not exists (
      select 1
        from jsonb_array_elements(coalesce(p_imovel.tentativas, '[]'::jsonb)) tentativa
       where tentativa->>'resultado' in ('respondeu', 'vai-retornar', 'agendou', 'recusou', 'outro-contato')
    )
    and not exists (
      select 1
        from jsonb_array_elements(coalesce(p_imovel.notas, '[]'::jsonb)) nota
       where (
         coalesce(nota->>'id', '') like 'wa:%'
         and coalesce(nota->>'id', '') not like '%:encerrado'
         and regexp_replace(lower(coalesce(nota->>'tipo', '')), '[[:space:]_.-]', '', 'g')
             not in ('reaction', 'reactionmessage')
       ) or (
         nota->>'origem' = 'importacao-evolution'
         and nota->>'direcao' = 'recebida'
         and coalesce(nota->>'id', '') like 'wa-contexto-recebida:%'
       )
    );
$$;
revoke all on function private.imovel_elegivel_status_sem_resposta(public.imoveis) from public, anon, authenticated;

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
      when 'registrar_tentativa' then 'Uma tentativa real será adicionada ao histórico do imóvel após confirmação.'
      when 'criar_followup' then 'Um follow-up interno será criado automaticamente na agenda.'
      when 'reagendar_followup' then 'A data do follow-up interno será atualizada automaticamente.'
      when 'concluir_followup' then 'O follow-up interno será marcado como concluído automaticamente.'
      when 'concluir_followups_por_resposta' then 'Follow-ups automáticos que aguardavam resposta serão concluídos.'
      else 'Será criado um compromisso real na agenda.'
    end,
    'entidade', case p_acao.action_type
      when 'alterar_status_sem_resposta_em_lote' then jsonb_build_object(
        'imoveis', p_acao.payload->'imoveis'
      )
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
      when p_acao.action_type = 'alterar_status_sem_resposta_em_lote' then p_acao.result
      when p_acao.action_type = 'registrar_tentativa' then p_acao.result
      when p_acao.action_type = 'concluir_followups_por_resposta' then p_acao.result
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

create or replace function preparar_acao_assistente_criar_compromisso(
  p_titulo text,
  p_tipo text,
  p_data date,
  p_hora text,
  p_imovel_id uuid,
  p_observacao text,
  p_sessao_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_imovel_id uuid;
  v_codigo text;
  v_responsavel text;
  v_acao public.assistente_acoes;
  v_agenda_id uuid := gen_random_uuid();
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
  if nullif(trim(p_titulo), '') is null then
    return jsonb_build_object('ok', false, 'codigo', 'titulo_invalido', 'erro', 'Informe o título do compromisso.');
  end if;
  if nullif(trim(p_tipo), '') is null then
    return jsonb_build_object('ok', false, 'codigo', 'tipo_invalido', 'erro', 'Informe o tipo do compromisso.');
  end if;
  if p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date then
    return jsonb_build_object('ok', false, 'codigo', 'data_invalida', 'erro', 'A data do compromisso não pode estar no passado.');
  end if;
  if nullif(trim(coalesce(p_hora, '')), '') is not null
     and trim(p_hora) !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    return jsonb_build_object('ok', false, 'codigo', 'hora_invalida', 'erro', 'Informe um horário válido no formato HH:MM.');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user::text || ':' || p_sessao_id::text, 0)
  );

  if p_imovel_id is not null then
    select i.id, i.codigo, i.responsavel,
           concat_ws(', ',
             nullif(trim(i.endereco), ''),
             nullif(trim(i.bairro), ''),
             nullif(trim(i.cidade), '')
           )
      into v_imovel_id, v_codigo, v_responsavel, v_endereco
      from public.imoveis i
     where i.id = p_imovel_id and i.user_id = v_user;
    if not found then
      return jsonb_build_object('ok', false, 'codigo', 'imovel_nao_encontrado', 'erro', 'O imóvel não foi encontrado na sua carteira.');
    end if;
  end if;

  update public.assistente_acoes
     set status = 'cancelled', error_code = 'substituida', updated_at = now()
   where user_id = v_user
     and sessao_id = p_sessao_id
     and status = 'ready_for_confirmation';

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'criar_compromisso',
    'ready_for_confirmation',
    jsonb_build_object(
      'agendaId', v_agenda_id,
      'imovelId', v_imovel_id,
      'codigo', case when p_imovel_id is null then null else coalesce(nullif(trim(v_codigo), ''), 'Sem código') end,
      'endereco', case when p_imovel_id is null then null else coalesce(nullif(v_endereco, ''), 'Endereço não informado') end,
      'responsavel', case when p_imovel_id is null then null else coalesce(nullif(trim(v_responsavel), ''), 'Não informado') end,
      'title', trim(p_titulo),
      'type', trim(p_tipo),
      'date', p_data::text,
      'hora', nullif(trim(coalesce(p_hora, '')), ''),
      'notes', nullif(trim(coalesce(p_observacao, '')), ''),
      'done', false,
      'isVerificacaoDisponibilidade', false
    ), 'assistente', 'high', true, 'pedido_explicito_usuario',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function private.assistente_acao_json(public.assistente_acoes) from public, anon, authenticated;

create or replace function preparar_acao_assistente_agendar_visita(
  p_imovel_id uuid,
  p_data date,
  p_hora text,
  p_sessao_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_imovel record;
  v_acao public.assistente_acoes;
  v_agenda_id uuid := gen_random_uuid();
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
  if p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date then
    return jsonb_build_object('ok', false, 'codigo', 'data_invalida', 'erro', 'A data da visita não pode estar no passado.');
  end if;
  if p_hora is null or p_hora !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    return jsonb_build_object('ok', false, 'codigo', 'hora_invalida', 'erro', 'Informe um horário válido no formato HH:MM.');
  end if;

  -- Serializa preparações da mesma conversa. Sem isto, dois requests que
  -- cheguem juntos poderiam cancelar o estado antigo e criar dois previews.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user::text || ':' || p_sessao_id::text, 0)
  );

  select i.id, i.codigo, i.endereco, i.bairro, i.cidade, i.responsavel
    into v_imovel
    from public.imoveis i
   where i.id = p_imovel_id and i.user_id = v_user;
  if not found then
    return jsonb_build_object('ok', false, 'codigo', 'imovel_nao_encontrado', 'erro', 'O imóvel não foi encontrado na sua carteira.');
  end if;

  v_endereco := concat_ws(', ',
    nullif(trim(v_imovel.endereco), ''),
    nullif(trim(v_imovel.bairro), ''),
    nullif(trim(v_imovel.cidade), '')
  );

  update public.assistente_acoes
     set status = 'cancelled', error_code = 'substituida', updated_at = now()
   where user_id = v_user
     and sessao_id = p_sessao_id
     and status = 'ready_for_confirmation';

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'agendar_visita',
    'ready_for_confirmation',
    jsonb_build_object(
      'agendaId', v_agenda_id,
      'imovelId', v_imovel.id,
      'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), 'Sem código'),
      'endereco', coalesce(nullif(v_endereco, ''), 'Endereço não informado'),
      'responsavel', coalesce(nullif(trim(v_imovel.responsavel), ''), 'Não informado'),
      'title', 'Visita ao imóvel ' || coalesce(nullif(trim(v_imovel.codigo), ''), 'sem código'),
      'type', 'Visita',
      'date', p_data::text,
      'hora', p_hora,
      'notes', 'Agendada pelo Assistente após confirmação explícita do usuário.',
      'done', false,
      'isVerificacaoDisponibilidade', false
    ), 'assistente', 'high', true, 'pedido_explicito_usuario',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;

create or replace function preparar_acao_assistente_status_sem_resposta(
  p_sessao_id uuid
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

  -- Um novo pedido operacional substitui qualquer preview anterior da mesma
  -- conversa, mesmo quando a nova consulta não encontra alvos elegíveis.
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
           'statusPreparado', i.status,
           'tentativas', jsonb_array_length(coalesce(i.tentativas, '[]'::jsonb))
         ) order by i.codigo nulls last, i.id), '[]'::jsonb),
         count(*)::integer
    into v_imoveis, v_quantidade
    from public.imoveis i
   where i.user_id = v_user
     and private.imovel_elegivel_status_sem_resposta(i);

  if v_quantidade = 0 then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'sem_elegiveis',
      'erro', 'Não encontrei imóveis em Novo contato com pelo menos 3 tentativas registradas e sem resposta do proprietário.'
    );
  end if;

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'alterar_status_sem_resposta_em_lote',
    'ready_for_confirmation',
    jsonb_build_object(
      'statusDestino', 'Sem resposta',
      'quantidade', v_quantidade,
      'imoveis', v_imoveis
    ), 'assistente', 'high', true, 'tres_tentativas_sem_resposta',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;

-- Porta única das primeiras ações de acompanhamento. Os parâmetros são
-- fechados e o banco decide a política: tentativa é preparada; follow-ups
-- internos de baixo risco são executados na mesma transação e auditados.
create or replace function operar_acao_assistente_acompanhamento(
  p_operacao text,
  p_sessao_id uuid,
  p_imovel_id uuid default null,
  p_agenda_id uuid default null,
  p_data date default null,
  p_hora text default null,
  p_canal text default null,
  p_resultado text default null,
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
  v_agenda public.agenda;
  v_acao public.assistente_acoes;
  v_acao_id uuid := gen_random_uuid();
  v_agenda_id uuid;
  v_tentativa_id uuid := gen_random_uuid();
  v_endereco text;
  v_titulo text;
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
  if p_operacao not in ('registrar_tentativa', 'criar_followup', 'reagendar_followup', 'concluir_followup') then
    return jsonb_build_object('ok', false, 'codigo', 'operacao_indisponivel', 'erro', 'Esta operação não está disponível para o Assistente.');
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user::text || ':' || p_sessao_id::text, 0)
  );

  if p_operacao in ('reagendar_followup', 'concluir_followup') then
    select * into v_agenda
      from public.agenda a
     where a.id = p_agenda_id
       and a.user_id = v_user
       and a.type = 'Follow-up'
       and a.done = false
     for update;
    if not found then
      return jsonb_build_object('ok', false, 'codigo', 'followup_indisponivel', 'erro', 'O follow-up não existe, já foi concluído ou mudou de estado.');
    end if;
    p_imovel_id := v_agenda.imovel_id;
  end if;

  select * into v_imovel
    from public.imoveis i
   where i.id = p_imovel_id and i.user_id = v_user
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'codigo', 'imovel_nao_encontrado', 'erro', 'O imóvel não foi encontrado na sua carteira.');
  end if;
  if coalesce(v_imovel.retirado, false) then
    return jsonb_build_object('ok', false, 'codigo', 'estado_incompativel', 'erro', 'O imóvel foi retirado e não aceita novas ações de acompanhamento.');
  end if;

  v_endereco := coalesce(nullif(concat_ws(', ',
    nullif(trim(v_imovel.endereco), ''), nullif(trim(v_imovel.bairro), ''), nullif(trim(v_imovel.cidade), '')
  ), ''), 'Endereço não informado');

  if p_operacao = 'registrar_tentativa' then
    if p_canal not in ('Ligação telefônica', 'WhatsApp', 'Visita presencial', 'Indicação', 'Panfletagem', 'E-mail', 'Rede social', 'Outro') then
      return jsonb_build_object('ok', false, 'codigo', 'canal_invalido', 'erro', 'Informe um canal de contato válido.');
    end if;
    if p_resultado not in ('sem-resposta', 'respondeu', 'vai-retornar', 'agendou', 'recusou', 'outro-contato', 'numero-errado') then
      return jsonb_build_object('ok', false, 'codigo', 'resultado_invalido', 'erro', 'Informe um resultado de tentativa válido.');
    end if;

    update public.assistente_acoes
       set status = 'cancelled', error_code = 'substituida', updated_at = now()
     where user_id = v_user and sessao_id = p_sessao_id and status = 'ready_for_confirmation';

    insert into public.assistente_acoes (
      id, user_id, sessao_id, action_type, status, payload, origin,
      autonomy_level, confirmation_required, reason_code, expires_at
    ) values (
      v_acao_id, v_user, p_sessao_id, p_operacao, 'ready_for_confirmation',
      jsonb_build_object(
        'imovelId', v_imovel.id,
        'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), 'Sem código'),
        'endereco', v_endereco,
        'responsavel', coalesce(nullif(trim(v_imovel.responsavel), ''), 'Não informado'),
        'tentativaId', v_tentativa_id,
        'data', to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD"T"HH24:MI'),
        'canal', p_canal,
        'resultado', p_resultado,
        'observacao', nullif(left(trim(coalesce(p_observacao, '')), 2000), '')
      ),
      'assistente', 'high', true, 'tentativa_informada_usuario', now() + interval '15 minutes'
    ) returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if p_operacao in ('criar_followup', 'reagendar_followup') then
    if p_data is null or p_data < (now() at time zone 'America/Sao_Paulo')::date then
      return jsonb_build_object('ok', false, 'codigo', 'data_invalida', 'erro', 'A data do follow-up não pode estar no passado.');
    end if;
    if nullif(trim(coalesce(p_hora, '')), '') is not null
       and trim(p_hora) !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
      return jsonb_build_object('ok', false, 'codigo', 'hora_invalida', 'erro', 'Informe um horário válido no formato HH:MM.');
    end if;
  end if;

  v_agenda_id := case when p_operacao = 'criar_followup' then gen_random_uuid() else v_agenda.id end;
  v_titulo := case
    when p_operacao = 'criar_followup' then 'Follow-up — ' || coalesce(nullif(trim(v_imovel.codigo), ''), 'imóvel sem código')
    else v_agenda.title
  end;
  insert into public.assistente_acoes (
    id, user_id, sessao_id, action_type, status, payload, result, origin,
    autonomy_level, confirmation_required, reason_code, expires_at, executed_at
  ) values (
    v_acao_id, v_user, p_sessao_id, p_operacao, 'succeeded',
    jsonb_build_object(
      'agendaId', v_agenda_id,
      'imovelId', v_imovel.id,
      'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), 'Sem código'),
      'endereco', v_endereco,
      'responsavel', coalesce(nullif(trim(v_imovel.responsavel), ''), 'Não informado'),
      'title', v_titulo,
      'type', 'Follow-up',
      'dataAnterior', case when p_operacao = 'reagendar_followup' then v_agenda.date::text else null end,
      'horaAnterior', case when p_operacao = 'reagendar_followup' then v_agenda.hora else null end,
      'date', case when p_operacao = 'concluir_followup' then v_agenda.date::text else p_data::text end,
      'hora', case when p_operacao = 'concluir_followup' then v_agenda.hora else nullif(trim(coalesce(p_hora, '')), '') end,
      'notes', case when p_operacao = 'criar_followup' then 'Criado pelo Assistente para acompanhar uma resposta do proprietário.' else v_agenda.notes end
    ),
    jsonb_build_object('agendaId', v_agenda_id),
    'assistente', 'low', false,
    case p_operacao
      when 'criar_followup' then 'followup_solicitado_usuario'
      when 'reagendar_followup' then 'followup_reagendado_usuario'
      else 'followup_concluido_usuario'
    end,
    null, now()
  ) returning * into v_acao;

  perform pg_catalog.set_config('angario.agenda_source', 'assistente', true);
  perform pg_catalog.set_config(
    'angario.agenda_reason',
    case when p_operacao = 'criar_followup' then 'aguardando_resposta' else v_acao.reason_code end,
    true
  );
  perform pg_catalog.set_config('angario.agenda_action_id', v_acao.id::text, true);
  if p_operacao = 'criar_followup' then
    insert into public.agenda (
      id, user_id, title, type, date, hora, imovel_id, notes, done, is_verificacao_disponibilidade
    ) values (
      v_agenda_id, v_user, v_titulo, 'Follow-up', p_data,
      nullif(trim(coalesce(p_hora, '')), ''), v_imovel.id,
      'Criado pelo Assistente para acompanhar uma resposta do proprietário.', false, false
    );
  elsif p_operacao = 'reagendar_followup' then
    update public.agenda
       set date = p_data, hora = nullif(trim(coalesce(p_hora, '')), '')
     where id = v_agenda.id and user_id = v_user and done = false;
    if not found then
      raise exception 'O follow-up mudou durante a operação.' using errcode = '40001';
    end if;
  else
    update public.agenda set done = true
     where id = v_agenda.id and user_id = v_user and done = false;
    if not found then
      raise exception 'O follow-up mudou durante a operação.' using errcode = '40001';
    end if;
  end if;
  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;

drop function if exists confirmar_acao_assistente(uuid);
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
    if not found or coalesce(v_imovel.retirado, false) then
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

    -- O trigger continua sendo o único autor do status_history. A marca local
    -- apenas informa a origem confiável desta transação; o usuário e a sessão
    -- já foram validados e o navegador não escreve na tabela de ações.
    perform pg_catalog.set_config('angario.status_history_source', 'assistente', true);
    for v_item in
      select value
        from jsonb_array_elements(v_acao.payload->'imoveis')
       order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');

      select * into v_imovel
        from public.imoveis i
       where i.id = v_imovel_id and i.user_id = v_user
       for update;

      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel_id,
          'codigo', v_codigo,
          'motivo', 'imovel_indisponivel'
        ));
      elsif v_imovel.status is distinct from v_item->>'statusPreparado' then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo),
          'motivo', 'status_alterado'
        ));
      elsif not private.imovel_elegivel_status_sem_resposta(v_imovel) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo),
          'motivo', 'nao_elegivel'
        ));
      else
        update public.imoveis
           set status = 'Sem resposta'
         where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)
        ));
      end if;
    end loop;
    perform pg_catalog.set_config('angario.status_history_source', '', true);

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object(
             'alterados', v_alterados,
             'ignorados', v_ignorados,
             'totalAlterados', jsonb_array_length(v_alterados),
             'totalIgnorados', jsonb_array_length(v_ignorados)
           ),
           error_code = null,
           executed_at = now(),
           confirmed_by = v_user,
           confirmed_at = now(),
           updated_at = now()
     where id = v_acao.id
     returning * into v_acao;

    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  v_imovel_id := nullif(v_acao.payload->>'imovelId', '')::uuid;
  v_agenda_id := (v_acao.payload->>'agendaId')::uuid;
  if v_imovel_id is not null and not exists (
    select 1 from public.imoveis i
     where i.id = v_imovel_id and i.user_id = v_user
  ) then
    update public.assistente_acoes
       set status = 'failed', error_code = 'imovel_indisponivel', updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  perform pg_catalog.set_config('angario.agenda_source', 'assistente', true);
  perform pg_catalog.set_config('angario.agenda_reason', v_acao.reason_code, true);
  perform pg_catalog.set_config('angario.agenda_action_id', v_acao.id::text, true);
  insert into public.agenda (
    id, user_id, title, type, date, hora, imovel_id, notes, done,
    is_verificacao_disponibilidade
  ) values (
    v_agenda_id,
    v_user,
    v_acao.payload->>'title',
    v_acao.payload->>'type',
    (v_acao.payload->>'date')::date,
    v_acao.payload->>'hora',
    v_imovel_id,
    v_acao.payload->>'notes',
    false,
    false
  );
  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  update public.assistente_acoes
     set status = 'succeeded',
         result = jsonb_build_object('agendaId', v_agenda_id),
         error_code = null,
         executed_at = now(),
         confirmed_by = v_user,
         confirmed_at = now(),
         updated_at = now()
   where id = v_acao.id
   returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;

drop function if exists cancelar_acao_assistente(uuid);
create or replace function cancelar_acao_assistente(p_acao_id uuid, p_sessao_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_acao public.assistente_acoes;
begin
  if v_user is null then
    return jsonb_build_object('ok', false, 'codigo', 'nao_autenticado', 'erro', 'Sessão inválida ou expirada.');
  end if;

  select * into v_acao
    from public.assistente_acoes a
   where a.id = p_acao_id and a.user_id = v_user and a.sessao_id = p_sessao_id
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'codigo', 'acao_nao_encontrada', 'erro', 'A ação não foi encontrada.');
  end if;

  if v_acao.status = 'ready_for_confirmation' then
    update public.assistente_acoes
       set status = case when expires_at <= now() then 'expired' else 'cancelled' end,
           error_code = case when expires_at <= now() then 'acao_expirada' else null end,
           updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
  end if;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;

-- Evento determinístico do webhook. A service role recebe o usuário a partir
-- da instância já autenticada, e a função repete o filtro por user_id. Só
-- conclui follow-ups criados pelo Assistente para aguardar uma resposta;
-- compromissos manuais e mensagens externas permanecem intocados.
create or replace function processar_evento_resposta_acompanhamento(
  p_user_id uuid,
  p_imovel_id uuid,
  p_evento_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_acao public.assistente_acoes;
  v_ids jsonb := '[]'::jsonb;
  v_total integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Operação disponível somente para o serviço.' using errcode = '42501';
  end if;
  if p_user_id is null or p_imovel_id is null or nullif(trim(coalesce(p_evento_id, '')), '') is null then
    raise exception 'Evento de resposta inválido.' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.imoveis i where i.id = p_imovel_id and i.user_id = p_user_id
  ) then
    raise exception 'Imóvel não encontrado para este usuário.' using errcode = 'P0002';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_user_id::text || ':resposta:' || p_evento_id, 0)
  );
  select * into v_acao
    from public.assistente_acoes a
   where a.user_id = p_user_id
     and a.origin = 'evento_whatsapp'
     and a.source_event_key = p_evento_id
     and a.action_type = 'concluir_followups_por_resposta';
  if found then
    return jsonb_build_object('ok', true, 'repetido', true, 'agendaIds', coalesce(v_acao.result->'agendaIds', '[]'::jsonb), 'total', coalesce((v_acao.result->>'total')::integer, 0));
  end if;

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, result, origin,
    autonomy_level, confirmation_required, reason_code, reason_data,
    source_event_key, expires_at, executed_at
  ) values (
    p_user_id, null, 'concluir_followups_por_resposta', 'succeeded',
    jsonb_build_object('imovelId', p_imovel_id, 'eventoId', p_evento_id),
    jsonb_build_object('agendaIds', '[]'::jsonb, 'total', 0),
    'evento_whatsapp', 'low', false, 'proprietario_respondeu',
    jsonb_build_object('eventoId', p_evento_id), p_evento_id, null, now()
  ) returning * into v_acao;

  perform pg_catalog.set_config('angario.agenda_source', 'evento_whatsapp', true);
  perform pg_catalog.set_config('angario.agenda_reason', 'proprietario_respondeu', true);
  perform pg_catalog.set_config('angario.agenda_action_id', v_acao.id::text, true);
  with atualizados as (
    update public.agenda a
       set done = true
     where a.user_id = p_user_id
       and a.imovel_id = p_imovel_id
       and a.type = 'Follow-up'
       and a.done = false
       and a.origin in ('assistente', 'automacao')
       and a.reason_code = 'aguardando_resposta'
     returning a.id
  )
  select coalesce(jsonb_agg(id order by id), '[]'::jsonb), count(*)::integer
    into v_ids, v_total
    from atualizados;
  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  update public.assistente_acoes
     set result = jsonb_build_object('agendaIds', v_ids, 'total', v_total), updated_at = now()
   where id = v_acao.id;
  return jsonb_build_object('ok', true, 'repetido', false, 'agendaIds', v_ids, 'total', v_total, 'acaoId', v_acao.id);
end;
$$;

revoke all on function preparar_acao_assistente_agendar_visita(uuid, date, text, uuid) from public, anon;
revoke all on function preparar_acao_assistente_criar_compromisso(text, text, date, text, uuid, text, uuid) from public, anon;
revoke all on function preparar_acao_assistente_status_sem_resposta(uuid) from public, anon;
revoke all on function confirmar_acao_assistente(uuid, uuid) from public, anon;
revoke all on function cancelar_acao_assistente(uuid, uuid) from public, anon;
revoke all on function operar_acao_assistente_acompanhamento(text, uuid, uuid, uuid, date, text, text, text, text) from public, anon;
revoke all on function processar_evento_resposta_acompanhamento(uuid, uuid, text) from public, anon, authenticated;
grant execute on function preparar_acao_assistente_agendar_visita(uuid, date, text, uuid) to authenticated;
grant execute on function preparar_acao_assistente_criar_compromisso(text, text, date, text, uuid, text, uuid) to authenticated;
grant execute on function preparar_acao_assistente_status_sem_resposta(uuid) to authenticated;
grant execute on function confirmar_acao_assistente(uuid, uuid) to authenticated;
grant execute on function cancelar_acao_assistente(uuid, uuid) to authenticated;
grant execute on function operar_acao_assistente_acompanhamento(text, uuid, uuid, uuid, date, text, text, text, text) to authenticated;
grant execute on function processar_evento_resposta_acompanhamento(uuid, uuid, text) to service_role;

-- ------------------------------------------------------------
-- CONFIGURAÇÃO GLOBAL DA IA (versões imutáveis)
--
-- Cada alteração feita no Centro de IA do ADM cria uma linha nova. A
-- maior `id` é a versão ativa; linhas antigas formam o histórico e
-- permitem reconstruir exatamente qual roteamento estava em vigor.
--
-- Não existe política para anon/authenticated e os privilégios são
-- revogados explicitamente. Esta configuração pode mudar o comportamento
-- do sistema inteiro, portanto só rotas de servidor, após `exigirAdmin`,
-- leem ou gravam com a service role. A instrução complementar não substitui
-- as regras permanentes do prompt nem os protocolos da imobiliária.
-- ------------------------------------------------------------
create table if not exists ia_configuracoes (
  id bigserial primary key,
  modelo_operacoes text not null,
  esforco_operacoes text not null check (esforco_operacoes in ('none', 'low', 'medium', 'high', 'xhigh')),
  modelo_classificacao text not null,
  esforco_classificacao text not null check (esforco_classificacao in ('none', 'low', 'medium', 'high', 'xhigh')),
  modelo_atendimento text not null,
  esforco_atendimento text not null check (esforco_atendimento in ('none', 'low', 'medium', 'high', 'xhigh')),
  modelo_assistente text not null,
  esforco_assistente text not null check (esforco_assistente in ('none', 'low', 'medium', 'high', 'xhigh')),
  instrucao_atendimento text not null default '' check (char_length(instrucao_atendimento) <= 1200),
  alterado_por uuid references auth.users(id) on delete set null,
  criado_em timestamptz not null default now()
);

alter table ia_configuracoes enable row level security;
revoke all on table ia_configuracoes from anon, authenticated;
revoke all on sequence ia_configuracoes_id_seq from anon, authenticated;
grant select, insert on table ia_configuracoes to service_role;
grant usage, select on sequence ia_configuracoes_id_seq to service_role;

create index if not exists idx_ia_configuracoes_alterado_por
  on ia_configuracoes (alterado_por);

-- ------------------------------------------------------------
-- INSTÂNCIAS DE WHATSAPP (uma linha por corretor)
--
-- De quem é esta conversa? Quando o proprietário responde, a Evolution
-- avisa o app (app/api/whatsapp/webhook) e manda o NOME DA INSTÂNCIA no
-- evento. Esta tabela é o que traduz esse nome para um usuário.
--
-- Sem ela o casamento teria de ser só pelo telefone — e dois corretores
-- podem ter o MESMO proprietário na carteira (mesmo prédio, mesmo
-- investidor: é comum). Aí a resposta de um atualizaria a tentativa do
-- outro, que é escrever na carteira alheia. A instância desempata porque
-- a mensagem chegou num número, e o número é de uma pessoa só.
--
-- Um número por corretor, então `user_id` é a própria chave primária. Se
-- um dia alguém tiver dois números, isto vira `id` + unique em `user_id`
-- — e é só aqui que muda.
--
-- REPARE NO QUE ESTÁ FALTANDO: RLS ligada e NENHUMA política. Como em
-- `ia_permissoes`, a ausência é o bloqueio — e aqui ela vale para leitura
-- também, por dois motivos:
--
--   1. `token` é segredo. Com uma política de select, qualquer usuário
--      leria o próprio token pelo DevTools com a anon key (que é pública
--      por design) e passaria a mandar mensagem pela instância por fora
--      do app. Segredo não chega ao browser — a mesma regra das env vars
--      da Evolution.
--   2. Se houvesse política de escrita, um usuário poderia apontar a
--      própria linha para a instância de OUTRO e passar a receber as
--      respostas dos proprietários dele.
--
-- Quem lê são as rotas de servidor, com a service role, sempre a partir
-- de um user_id já verificado por auth.getUser() — nunca de um id vindo
-- do browser. Preenche-se/edita-se pelo Table Editor do Supabase, como a
-- liberação de IA: sem deploy.
-- ------------------------------------------------------------
create table if not exists whatsapp_instancias (
  user_id uuid primary key references auth.users(id) on delete cascade,
  -- Nome da instância na Evolution, exatamente como vem no campo "instance"
  -- do evento. Unique porque é a chave da tradução: duas linhas com o mesmo
  -- nome tornariam o dono ambíguo, que é justamente o que a tabela evita.
  instancia text not null unique,
  -- Token DA INSTÂNCIA (não a global api key). Fica aqui para o envio deixar
  -- de depender da env var única EVOLUTION_INSTANCE/EVOLUTION_TOKEN, que hoje
  -- faria todo corretor mandar mensagem pelo mesmo número.
  token text,
  observacao text,
  criado_em timestamptz not null default now()
);

alter table whatsapp_instancias enable row level security;

-- ------------------------------------------------------------
-- GOOGLE AGENDA (conexão OAuth por corretor)
-- ------------------------------------------------------------
-- Guarda o refresh token que permite ao servidor criar eventos na
-- Agenda do Google DO CORRETOR. Uma linha por conta, então `user_id`
-- é a chave primária — mesma decisão de `whatsapp_instancias`.
--
-- RLS ligada e NENHUMA política, pela mesma razão daquela tabela e com
-- um agravante: o refresh token não expira sozinho e vale para SEMPRE
-- até ser revogado. Com uma política de select, o dono leria o próprio
-- token pelo DevTools com a anon key; vazado, ele dá acesso contínuo à
-- agenda pessoal da pessoa — bem além do que este app precisa. Segredo
-- não chega ao browser.
--
-- Diferente da tabela do WhatsApp num ponto: esta é preenchida pelo
-- PRÓPRIO APP (a rota /api/google/callback, com service role), e não à
-- mão no Table Editor. O user_id vem sempre de uma sessão já verificada,
-- nunca da requisição.
create table if not exists google_contas (
  user_id uuid primary key references auth.users(id) on delete cascade,
  -- O que realmente importa: troca-se por access tokens indefinidamente.
  refresh_token text not null,
  -- Qual conta do Google foi conectada. Só para a UI dizer "conectado como
  -- fulano@gmail.com" — sem isto, quem tem duas contas não sabe em qual
  -- os compromissos estão caindo.
  email text,
  -- Agenda de destino. "primary" é a principal da conta; fica configurável
  -- para quem quiser uma agenda separada só de trabalho.
  calendar_id text not null default 'primary',
  criado_em timestamptz not null default now()
);

alter table google_contas enable row level security;

-- Liga o compromisso do painel ao evento criado no Google. Sem isto, cada
-- salvamento criaria um evento NOVO em vez de atualizar o que já existe, e
-- uma visita remarcada três vezes viraria três eventos no celular.
--
-- Vive na própria linha da agenda (e não em tabela à parte) porque some
-- junto com ela: excluído o compromisso, não sobra ponteiro órfão. Herda o
-- RLS de `agenda` — e pode, porque id de evento não é segredo.
alter table agenda add column if not exists google_event_id text;

-- ------------------------------------------------------------
-- TELEFONE EM FORMA CANÔNICA (para casar a resposta com o imóvel)
--
-- O evento traz o jid ("554398024316@s.whatsapp.net"); o banco guarda o
-- telefone como a pessoa digitou ("(43) 99802-4316"). Comparar os dois
-- exige normalizar, e normalizar aqui — em coluna indexada — em vez de no
-- código: o webhook roda com service role, então varrer imóveis em memória
-- significaria carregar a carteira de TODO MUNDO a cada mensagem recebida.
--
-- A regra que importa é o nono dígito. O WhatsApp guarda muitos celulares
-- brasileiros SEM ele: em Londrina, 5543998024316 e 554398024316 são a
-- MESMA conta (é o mesmo fato que a rota de envio resolve consultando o jid
-- canônico — ver lib/calculo/whatsapp.ts). A forma canônica aqui é DDD +
-- assinante SEM o 9, para as duas grafias caírem no mesmo valor:
--
--   (43) 99802-4316  ->  4398024316
--   5543998024316    ->  4398024316
--   554398024316     ->  4398024316
--   (43) 3324-5678   ->  4333245678   (fixo, intocado)
--
-- Devolve null para o que não é telefone brasileiro plausível — inclusive o
-- estrangeiro que ganhou um "55" na frente (+1 415 555 2671 vira
-- 5514155552671, que PARECE nacional). Null nunca casa com nada, que é o
-- comportamento certo: melhor não achar do que achar o imóvel errado.
-- ------------------------------------------------------------
create or replace function telefone_canonico(telefone text)
returns text
language sql
immutable
as $$
  select case
           -- 11 dígitos = DDD + celular com o nono; tira o 9 para bater com
           -- a forma de 10 que o WhatsApp costuma devolver.
           when length(n.nac) = 11 and substr(n.nac, 3, 1) = '9'
             then left(n.nac, 2) || substr(n.nac, 4)
           when length(n.nac) = 10 then n.nac
           else null
         end
  from (
    select case
             -- DDI 55 na frente (12 ou 13 dígitos): fora.
             when length(g.d) in (12, 13) and left(g.d, 2) = '55' then substr(g.d, 3)
             else g.d
           end as nac
    from (
      -- Só dígitos, e sem o zero de "0 43 9..." — nenhum número válido
      -- começa com zero, então isso não estraga nada.
      select regexp_replace(
               regexp_replace(coalesce(telefone, ''), '[^0-9]', '', 'g'),
               '^0+', ''
             ) as d
    ) g
  ) n
$$;

-- Coluna GERADA: o banco mantém em dia sozinho a cada insert/update, então
-- não há como o app salvar um telefone e esquecer de atualizar a chave de
-- busca. Ela não pode ser escrita — e não é: o toDbImovel lista as colunas
-- uma a uma e não a inclui.
--
-- Atenção ao mexer na regra: mudar `telefone_canonico` NÃO recalcula o que
-- já está gravado (coluna stored). Se a função mudar, é preciso dropar e
-- recriar a coluna para reprocessar a base.
alter table imoveis
  add column if not exists proprietario_telefone_canonico text
  generated always as (telefone_canonico(proprietario_telefone)) stored;

-- Índice do casamento do webhook: chega (instância -> user_id) + telefone.
-- Parcial porque imóvel sem telefone nunca é resposta de ninguém — e são
-- muitos, então deixá-los fora encolhe o índice de graça.
create index if not exists imoveis_telefone_canonico_idx
  on imoveis(user_id, proprietario_telefone_canonico)
  where proprietario_telefone_canonico is not null;

-- ------------------------------------------------------------
-- GRAVAÇÃO DA RESPOSTA RECEBIDA (webhook do WhatsApp)
--
-- Duas coisas que o app NÃO consegue fazer com um read-modify-write no
-- cliente, e que são exatamente o que quebra aqui:
--
-- 1. IDEMPOTÊNCIA. A Evolution reentrega evento (retentativa, endpoint
--    lento). Ler as notas, ver que não tem, e gravar deixa uma janela
--    entre a leitura e a escrita — duas entregas simultâneas passam as
--    duas pela verificação e criam nota duplicada. Aqui a checagem e a
--    escrita são UMA instrução: o `not exists` é avaliado com a linha
--    travada, então a segunda entrega não afeta linha nenhuma.
--
-- 2. MENSAGENS EM RAJADA. No WhatsApp as pessoas mandam três mensagens
--    curtas seguidas, e não uma longa. Isso vira três requisições quase
--    simultâneas. Com read-modify-write, a última a gravar sobrescreve
--    o array que as outras acabaram de montar, e as notas somem sem
--    erro nenhum. O `notas || nova` acontece dentro do UPDATE, sobre o
--    valor corrente da linha, então as três se acumulam.
--
-- Devolve true quando gravou, false quando era reentrega. A rota só
-- fecha a tentativa quando isto devolve true — para não reprocessar.
--
-- `p_user_id` não é redundante com o id do imóvel: é a mesma disciplina
-- da rota, onde toda consulta é filtrada pelo dono descoberto a partir
-- da instância. Um id de imóvel trocado não atravessa para outra conta.
-- ------------------------------------------------------------
-- O nome genérico é o CANÔNICO: a mesma primitiva passou a ter um segundo
-- chamador — a rota que recebe os eventos do Sistema Principal, cuja nota
-- (`sophia:<id do evento>`) precisa exatamente da mesma idempotência, porque
-- um webhook que reentrega é a regra e não a exceção.
create or replace function registrar_nota_imovel(
  p_imovel_id uuid,
  p_user_id uuid,
  p_nota jsonb
)
returns boolean
language plpgsql
as $$
declare
  afetadas int;
begin
  update imoveis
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

-- O nome antigo, mantido como CASCA que delega — nunca como segunda cópia do
-- corpo. Duas funções com a mesma regra é o par que diverge em silêncio (o
-- aviso vale aqui tanto quanto para `telefone_canonico`/`telefoneCanonico`), e
-- apagá-la de vez quebraria a rota do WhatsApp na janela entre rodar este
-- schema e o deploy do código novo — o schema é aplicado à mão, o código sai
-- na Vercel, e a ordem não é garantida.
create or replace function registrar_nota_whatsapp(
  p_imovel_id uuid,
  p_user_id uuid,
  p_nota jsonb
)
returns boolean
language sql
as $$
  select registrar_nota_imovel(p_imovel_id, p_user_id, p_nota);
$$;

-- ------------------------------------------------------------
-- IDENTIDADE DA MENSAGEM POR CONTA (Fase 1a-C2.1b.1)
-- Migration: supabase/migrations/20260929210000_registrar_nota_whatsapp_conta.sql
--
-- `registrar_nota_imovel` acima deduplica POR LINHA e continua sendo a
-- primitiva de quem replica de propósito (consolidação M3/M4, importação).
-- As funções abaixo deduplicam POR CONTA: o webhook grava uma vez por
-- conta, e o envio do próprio Angario (origem conhecida) vence o eco
-- `fromMe`. As duas serializam pelo mesmo advisory lock
-- (user_id + id externo). Security invoker, só service_role executa.
-- ------------------------------------------------------------
-- A família de identidade de uma nota do WhatsApp. É a mesma regra de
-- `idExternoDaNotaWhatsapp` (web/lib/calculo/importacaoConversaWhatsapp.ts),
-- e um teste confere as duas. `wa:<id>:encerrado` devolve null: é a nota
-- que o sistema escreve sobre a mensagem, não a mensagem.
create or replace function public.whatsapp_mensagem_externa_id(p_nota_id text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(
    case
      when p_nota_id like 'wa-contexto-recebida:%' then pg_catalog.substr(p_nota_id, 22)
      when p_nota_id like 'wa-contexto-enviada:%' then pg_catalog.substr(p_nota_id, 21)
      when p_nota_id like 'wa-enviada:%' then pg_catalog.substr(p_nota_id, 12)
      when p_nota_id like 'wa:%' and p_nota_id not like '%:encerrado' then pg_catalog.substr(p_nota_id, 4)
      else null
    end,
    ''
  );
$$;

revoke all on function public.whatsapp_mensagem_externa_id(text) from public, anon, authenticated;
grant execute on function public.whatsapp_mensagem_externa_id(text) to service_role;

-- Ingresso pelo webhook (recebida `wa:` e eco/saída `fromMe` `wa-enviada:`).
-- Grava no imóvel operacional que a atribuição escolheu SE a mensagem não
-- existe em nenhum imóvel da conta; senão, não grava. Nunca remove nada:
-- quem pode desfazer um eco é só a origem.
create or replace function public.registrar_nota_whatsapp_conta(
  p_user_id uuid,
  p_imovel_id uuid,
  p_nota jsonb
)
returns text
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_id text;
  v_mid text;
  v_existente uuid;
  v_afetadas integer;
begin
  if p_user_id is null or p_imovel_id is null or p_nota is null
     or pg_catalog.jsonb_typeof(p_nota) <> 'object' then
    raise exception 'Nota de WhatsApp inválida.' using errcode = '22023';
  end if;
  v_id := p_nota->>'id';
  if not (v_id like 'wa:%' or v_id like 'wa-enviada:%') then
    raise exception 'Só o ingresso do webhook usa esta função.' using errcode = '22023';
  end if;
  v_mid := public.whatsapp_mensagem_externa_id(v_id);
  if v_mid is null then
    raise exception 'Nota sem identidade externa.' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('wa-msg:' || p_user_id::text || ':' || v_mid, 0)
  );

  select i.id
    into v_existente
    from public.imoveis as i
   where i.user_id = p_user_id
     and exists (
       select 1
         from pg_catalog.jsonb_array_elements(coalesce(i.notas, '[]'::jsonb)) as n(nota)
        where public.whatsapp_mensagem_externa_id(n.nota->>'id') = v_mid
     )
   order by (i.id = p_imovel_id) desc, i.id
   limit 1;

  if v_existente is not null then
    return case when v_existente = p_imovel_id
      then 'duplicada-mesmo-imovel'
      else 'duplicada-outro-imovel'
    end;
  end if;

  update public.imoveis
     set notas = coalesce(notas, '[]'::jsonb) || pg_catalog.jsonb_build_array(p_nota)
   where id = p_imovel_id
     and user_id = p_user_id;
  get diagnostics v_afetadas = row_count;
  return case when v_afetadas > 0 then 'gravada' else 'imovel-inexistente' end;
end;
$$;

revoke all on function public.registrar_nota_whatsapp_conta(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.registrar_nota_whatsapp_conta(uuid, uuid, jsonb) to service_role;

-- Envio feito pelo Angario (painel, cron sem consolidação), que conhece o
-- conjunto de imóveis de destino. A ORIGEM VENCE O ECO:
--
--   A. nada na conta             -> grava a nota da origem no conjunto
--   B. nota da origem no conjunto -> idempotente
--   C. eco dentro do conjunto    -> substitui o eco, no lugar, pela nota
--                                   da origem (mais rica: confirmacaoVisita)
--   D. eco fora do conjunto      -> remove o eco e grava no conjunto
--   E. qualquer outra ocorrência fora do conjunto -> `conflito`: nada é
--      removido, movido nem gravado
--
-- "Eco" é estritamente `wa-enviada:<mesmo id>` com origem
-- `webhook-evolution`. Recebida, importada, outra origem ou nota sem origem
-- nunca se movem: isto não é reatribuição de mensagem.
--
-- Devolve `{ resultado, imoveis_eco }`, onde `imoveis_eco` são os imóveis
-- FORA do conjunto de onde um eco saiu (para a observabilidade).
create or replace function public.registrar_nota_whatsapp_origem(
  p_user_id uuid,
  p_imovel_ids uuid[],
  p_nota jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_id text;
  v_mid text;
  v_conjunto uuid[];
  v_fora uuid[];
  v_fora_invalida boolean;
  v_alvo uuid;
  v_afetadas integer;
  v_substituiu boolean := false;
  v_gravou boolean := false;
begin
  if p_user_id is null or p_nota is null or pg_catalog.jsonb_typeof(p_nota) <> 'object' then
    raise exception 'Nota de WhatsApp inválida.' using errcode = '22023';
  end if;
  v_id := p_nota->>'id';
  if not (v_id like 'wa-enviada:%') then
    raise exception 'A origem só registra mensagem enviada.' using errcode = '22023';
  end if;
  v_mid := public.whatsapp_mensagem_externa_id(v_id);
  if v_mid is null then
    raise exception 'Nota sem identidade externa.' using errcode = '22023';
  end if;
  v_conjunto := array(
    select distinct c.id from pg_catalog.unnest(p_imovel_ids) as c(id) where c.id is not null order by c.id
  );
  if coalesce(pg_catalog.cardinality(v_conjunto), 0) = 0 then
    raise exception 'Conjunto de imóveis vazio.' using errcode = '22023';
  end if;
  if exists (
    select 1 from pg_catalog.unnest(v_conjunto) as c(id)
     where not exists (select 1 from public.imoveis as i where i.id = c.id and i.user_id = p_user_id)
  ) then
    return pg_catalog.jsonb_build_object('resultado', 'imovel-inexistente', 'imoveis_eco', '[]'::jsonb);
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('wa-msg:' || p_user_id::text || ':' || v_mid, 0)
  );

  -- Trava, em ordem de id, as linhas que esta decisão pode tocar: o
  -- conjunto e toda linha da conta que já tem a mensagem. Um writer por
  -- linha concorrente (que não usa o advisory lock) espera aqui.
  perform 1
     from public.imoveis as i
    where i.user_id = p_user_id
      and (
        i.id = any (v_conjunto)
        or exists (
          select 1
            from pg_catalog.jsonb_array_elements(coalesce(i.notas, '[]'::jsonb)) as n(nota)
           where public.whatsapp_mensagem_externa_id(n.nota->>'id') = v_mid
        )
      )
    order by i.id
    for update;

  -- Fora do conjunto: só eco reconciliável; qualquer outra coisa é conflito.
  select pg_catalog.array_agg(distinct i.id order by i.id),
         pg_catalog.bool_or(not coalesce(n.nota->>'id' = v_id and n.nota->>'origem' = 'webhook-evolution', false))
    into v_fora, v_fora_invalida
    from public.imoveis as i
    cross join lateral pg_catalog.jsonb_array_elements(coalesce(i.notas, '[]'::jsonb)) as n(nota)
   where i.user_id = p_user_id
     and not (i.id = any (v_conjunto))
     and public.whatsapp_mensagem_externa_id(n.nota->>'id') = v_mid;

  if coalesce(v_fora_invalida, false) then
    return pg_catalog.jsonb_build_object('resultado', 'conflito', 'imoveis_eco', '[]'::jsonb);
  end if;

  if coalesce(pg_catalog.cardinality(v_fora), 0) > 0 then
    update public.imoveis as i
       set notas = coalesce((
             select pg_catalog.jsonb_agg(t.e order by t.o)
               from pg_catalog.jsonb_array_elements(i.notas) with ordinality as t(e, o)
              where not coalesce(t.e->>'id' = v_id and t.e->>'origem' = 'webhook-evolution', false)
           ), '[]'::jsonb)
     where i.user_id = p_user_id
       and i.id = any (v_fora);
  end if;

  foreach v_alvo in array v_conjunto loop
    -- C. eco no próprio alvo: a nota da origem toma o lugar dele.
    update public.imoveis as i
       set notas = (
             select pg_catalog.jsonb_agg(
                      case when coalesce(t.e->>'id' = v_id and t.e->>'origem' = 'webhook-evolution', false)
                           then p_nota else t.e end
                      order by t.o)
               from pg_catalog.jsonb_array_elements(i.notas) with ordinality as t(e, o)
           )
     where i.id = v_alvo
       and i.user_id = p_user_id
       and exists (
         select 1
           from pg_catalog.jsonb_array_elements(coalesce(i.notas, '[]'::jsonb)) as n(nota)
          where n.nota->>'id' = v_id and n.nota->>'origem' = 'webhook-evolution'
       );
    get diagnostics v_afetadas = row_count;
    if v_afetadas > 0 then
      v_substituiu := true;
      continue;
    end if;

    -- A/B. grava só se o alvo ainda não tem a mensagem.
    update public.imoveis as i
       set notas = coalesce(i.notas, '[]'::jsonb) || pg_catalog.jsonb_build_array(p_nota)
     where i.id = v_alvo
       and i.user_id = p_user_id
       and not exists (
         select 1
           from pg_catalog.jsonb_array_elements(coalesce(i.notas, '[]'::jsonb)) as n(nota)
          where public.whatsapp_mensagem_externa_id(n.nota->>'id') = v_mid
       );
    get diagnostics v_afetadas = row_count;
    if v_afetadas > 0 then
      v_gravou := true;
    end if;
  end loop;

  return pg_catalog.jsonb_build_object(
    'resultado',
    case
      when coalesce(pg_catalog.cardinality(v_fora), 0) > 0 or v_substituiu then 'origem-reconciliou-eco'
      when v_gravou then 'gravada'
      else 'duplicada'
    end,
    'imoveis_eco',
    pg_catalog.to_jsonb(coalesce(v_fora, '{}'::uuid[]))
  );
end;
$$;

revoke all on function public.registrar_nota_whatsapp_origem(uuid, uuid[], jsonb) from public, anon, authenticated;
grant execute on function public.registrar_nota_whatsapp_origem(uuid, uuid[], jsonb) to service_role;

-- Marca notas como lidas sem transportar o array pelo browser. O lock da linha
-- serializa esta transformação com os appends de `registrar_nota_imovel`: se a
-- mensagem chegou antes do lock, ela participa do valor corrente; se chegou
-- depois, o append parte do histórico já marcado. Em nenhum dos dois casos uma
-- escrita recompõe `notas` a partir de um snapshot antigo.
--
-- `p_classe` é deliberadamente fechado. Respostas e eventos compartilham a
-- primitiva atômica, mas continuam com critérios separados para limpar uma
-- caixa nunca apagar a pendência da outra.
create or replace function marcar_notas_imovel_lidas(
  p_imovel_id uuid,
  p_classe text
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_notas_atuais jsonb;
  v_notas_novas jsonb;
  v_alteradas integer;
begin
  if p_classe not in ('resposta', 'evento') then
    raise exception 'Classe de nota inválida';
  end if;

  select coalesce(i.notas, '[]'::jsonb)
    into v_notas_atuais
    from public.imoveis as i
   where i.id = p_imovel_id
     and i.user_id = (select auth.uid())
   for update;

  if not found then
    return jsonb_build_object(
      'encontrado', false,
      'alteradas', 0,
      'notas', null
    );
  end if;

  select count(*)::integer
    into v_alteradas
    from jsonb_array_elements(v_notas_atuais) as item(nota)
   where item.nota->'lida' is distinct from 'true'::jsonb
     and (
       (
         p_classe = 'resposta'
         and coalesce(item.nota->>'id', '') like 'wa:%'
         and coalesce(item.nota->>'id', '') not like '%:encerrado'
         and regexp_replace(
           lower(trim(coalesce(item.nota->>'tipo', ''))),
           '[[:space:]._-]',
           '',
           'g'
         ) not in ('reaction', 'reactionmessage')
       )
       or (
         p_classe = 'evento'
         and coalesce(item.nota->>'id', '') like 'sophia:%'
       )
     );

  if v_alteradas > 0 then
    select coalesce(
      jsonb_agg(
        case
          when item.nota->'lida' is distinct from 'true'::jsonb
            and (
              (
                p_classe = 'resposta'
                and coalesce(item.nota->>'id', '') like 'wa:%'
                and coalesce(item.nota->>'id', '') not like '%:encerrado'
                and regexp_replace(
                  lower(trim(coalesce(item.nota->>'tipo', ''))),
                  '[[:space:]._-]',
                  '',
                  'g'
                ) not in ('reaction', 'reactionmessage')
              )
              or (
                p_classe = 'evento'
                and coalesce(item.nota->>'id', '') like 'sophia:%'
              )
            )
            then jsonb_set(item.nota, '{lida}', 'true'::jsonb, true)
          else item.nota
        end
        order by item.ordem
      ),
      '[]'::jsonb
    )
      into v_notas_novas
      from jsonb_array_elements(v_notas_atuais) with ordinality as item(nota, ordem);

    update public.imoveis as i
       set notas = v_notas_novas
     where i.id = p_imovel_id
       and i.user_id = (select auth.uid());

    v_notas_atuais := v_notas_novas;
  end if;

  return jsonb_build_object(
    'encontrado', true,
    'alteradas', v_alteradas,
    'notas', v_notas_atuais
  );
end;
$$;

revoke all on function marcar_notas_imovel_lidas(uuid, text) from public, anon, authenticated, service_role;
grant execute on function marcar_notas_imovel_lidas(uuid, text) to authenticated;

-- ------------------------------------------------------------
-- MARCOS PERMANENTES DO FUNIL
--
-- `status` responde onde o imóvel está agora. `status_history` responde por
-- onde ele passou. As entradas em Angariado, Publicado e Locado são, portanto,
-- os marcos históricos canônicos — sem tabela ou colunas duplicadas.
--
-- O trigger abaixo fecha duas brechas do antigo read-modify-write do browser:
-- uma edição comum não pode apagar/reescrever a trilha, e uma escrita direta
-- de `status` não pode deixar o novo estado sem o evento correspondente. O
-- status e o append acontecem na mesma instrução/linha, portanto são atômicos.
-- Para sessões autenticadas, a autoria vem de auth.uid(), nunca do JSON que o
-- cliente enviou. Service role pode preservar a procedência Sophia e o nome
-- informado pelo evento, pois ela não representa um auth.users confiável.
--
-- Não há backfill inventado aqui. Entradas legadas já presentes continuam
-- válidas; imóveis sem uma transição datada permanecem incompletos.
-- ------------------------------------------------------------
create or replace function proteger_status_history_imovel()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  ator uuid := auth.uid();
  proposta jsonb;
  evento jsonb;
  data_evento text;
  historico_sanitizado jsonb;
begin
  if tg_op = 'INSERT' then
    if ator is not null and jsonb_array_length(coalesce(new.status_history, '[]'::jsonb)) > 0 then
      select coalesce(
        jsonb_agg(
          case
            when entrada ? 'status' and entrada ? 'date' then
              (entrada - 'userId' - 'authorName' - 'source') ||
              jsonb_build_object('userId', ator::text, 'source', 'usuario')
            else entrada
          end
          order by ordem
        ),
        '[]'::jsonb
      )
      into historico_sanitizado
      from jsonb_array_elements(coalesce(new.status_history, '[]'::jsonb))
        with ordinality as historico(entrada, ordem);
      new.status_history := historico_sanitizado;
    end if;
    return new;
  end if;

  if new.status is not distinct from old.status then
    -- Não existe operação administrativa de correção desta trilha. Uma edição
    -- comum preserva exatamente o que já estava gravado.
    new.status_history := coalesce(old.status_history, '[]'::jsonb);
    return new;
  end if;

  -- Só aceita metadados propostos quando o chamador realmente acrescentou
  -- uma entrada nova no fim. Num UPDATE direto apenas de `status`, NEW traz o
  -- histórico antigo inteiro; reutilizar uma ocorrência antiga daria à nova
  -- transição a data da primeira passagem, em vez de hoje.
  if jsonb_array_length(coalesce(new.status_history, '[]'::jsonb)) >
     jsonb_array_length(coalesce(old.status_history, '[]'::jsonb)) then
    proposta := new.status_history->-1;
    if proposta->>'status' is distinct from new.status then proposta := null; end if;
  end if;

  data_evento := case
    when coalesce(proposta->>'date', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then proposta->>'date'
    else current_date::text
  end;
  evento := jsonb_build_object('status', new.status, 'date', data_evento);

  if ator is not null then
    evento := evento || jsonb_build_object(
      'userId', ator::text,
      'source', case
        when current_setting('angario.status_history_source', true) = 'assistente' then 'assistente'
        else 'usuario'
      end
    );
  elsif proposta is not null then
    -- Eventos externos não ganham um user_id fictício. Conserva apenas os
    -- metadados explicitamente fornecidos pela integração confiável.
    if proposta ? 'userId' then evento := evento || jsonb_build_object('userId', proposta->'userId'); end if;
    if proposta ? 'authorName' then evento := evento || jsonb_build_object('authorName', proposta->'authorName'); end if;
    if proposta ? 'source' then evento := evento || jsonb_build_object('source', proposta->'source'); end if;
  end if;

  new.status_history := coalesce(old.status_history, '[]'::jsonb) || jsonb_build_array(evento);
  return new;
end;
$$;

drop trigger if exists trg_imoveis_status_history on imoveis;
create trigger trg_imoveis_status_history
  before insert or update on imoveis
  for each row execute function proteger_status_history_imovel();

-- ------------------------------------------------------------
-- Atualiza updated_at automaticamente nos imóveis
-- ------------------------------------------------------------
create or replace function set_updated_at()
returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

drop trigger if exists trg_imoveis_updated_at on imoveis;
create trigger trg_imoveis_updated_at
  before update on imoveis
  for each row execute function set_updated_at();

-- ============================================================
-- SUPER ADMIN — quem opera o sistema, e não a carteira
--
-- As tabelas acima são todas do CORRETOR: cada linha pertence a um
-- `user_id` e a RLS a escopa. As três seguintes são de quem OPERA o
-- sistema — quem libera uma conta nova, vê quanto cada corretor está
-- custando em IA e descobre que o webhook de alguém parou.
--
-- Elas existem porque, até aqui, isso era feito abrindo o Table Editor
-- do Supabase à mão: liberar IA é inserir linha em `ia_permissoes`,
-- cadastrar o número é inserir em `whatsapp_instancias`. Com um usuário
-- isso funciona. Com dez, o cliente novo entra e lê "fale com o
-- responsável pelo sistema" enquanto espera alguém abrir o banco.
-- ============================================================

-- ------------------------------------------------------------
-- ADMINS (quem tem o cargo)
--
-- REPARE NO QUE ESTÁ FALTANDO, de novo: RLS ligada e NENHUMA política
-- — nem de select. É a diferença desta tabela para `ia_permissoes`,
-- que deixa o dono ler o próprio flag.
--
-- Lá isso é inofensivo: saber que você tem IA não dá IA a ninguém, e a
-- rota confere de novo antes de gastar token. Aqui, uma política de
-- select devolveria ao browser a LISTA de quem manda no sistema — que
-- é reconhecimento gratuito para quem quiser atacar a conta certa. E
-- uma política de escrita, ainda que "só na própria linha", seria a
-- autopromoção a administrador com a anon key, que é pública por
-- design.
--
-- Então como a UI sabe se mostra o menu Admin? Perguntando ao servidor
-- (`GET /api/admin/eu`), que confere com a service role. O browser
-- nunca decide — ele só recebe um sim/não que a rota já decidiu, e
-- toda rota de admin reconfere por conta própria. Esconder o menu é
-- conveniência; a trava está no servidor.
--
-- O PRIMEIRO ADMIN entra à mão, pelo Table Editor (é o único jeito:
-- não há admin para promovê-lo). Ver DEPLOY.md. Do segundo em diante,
-- quem promove é a própria tela (`POST /api/admin/cargo`).
--
-- `opera_carteira` SEPARA DUAS COISAS que o app tratava como uma só:
-- ter o cargo e trabalhar angariação. São eixos independentes, e
-- confundi-los erra dos dois lados. Um operador puro via as dez telas
-- do corretor abrirem numa parede de zeros — pior que inútil, porque
-- uma caixa de respostas vazia diz "nada chegou" quando significa "esta
-- conta não tem número de WhatsApp e nunca vai receber nada". E a regra
-- oposta ("admin não vê o painel") tiraria o Pipeline de quem
-- administra o sistema E trabalha a própria carteira, que é o caso
-- normal numa imobiliária pequena.
--
-- Default `true` de propósito: quem já era admin quando a coluna nasceu
-- estava usando o painel inteiro, e um default `false` os trancaria
-- fora do próprio trabalho no primeiro deploy. Quem só opera é marcado
-- à mão (ou pela tela) — a exceção se declara, a regra não.
-- ------------------------------------------------------------
create table if not exists admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  observacao text,
  criado_em timestamptz not null default now()
);

alter table admins add column if not exists opera_carteira boolean not null default true;

alter table admins enable row level security;

-- ------------------------------------------------------------
-- USO DE IA (o gasto, chamada a chamada)
--
-- Cada chamada à OpenAI é cobrada por token na NOSSA conta, e até aqui
-- ninguém sabia de quem era o gasto. `ia_permissoes` é um booleano:
-- liga e desliga, sem cota e sem conta. Um corretor entusiasmado
-- transcrevendo 40 áudios por dia aparecia só na fatura, no fim do mês,
-- misturado com todos os outros.
--
-- O que se GRAVA aqui é o fato observado — o modelo e os tokens que a
-- própria API devolveu. O preço não fica no banco de propósito: ele
-- muda por decisão da OpenAI, e um preço gravado em linha antiga
-- congelaria a tabela inteira em valores de meses atrás. O custo é
-- calculado na LEITURA, por `lib/calculo/custoIa.ts` — mesma disciplina
-- de `resultadoObservado.ts`: derivar em vez de gravar deixa a correção
-- de um preço errado ser a edição de uma constante, sem migração.
--
-- `on delete set null` (não cascade): conta encerrada não pode apagar a
-- contabilidade do mês em que ela existiu. O painel mostra os órfãos
-- como "(conta removida)".
-- ------------------------------------------------------------
create table if not exists ia_uso (
  id bigserial primary key,
  user_id uuid references auth.users(id) on delete set null,
  -- O `tipo` da chamada ("resumo-dia", "transcricao", "classificar-resposta"
  -- …). É o que responde "o gasto foi em quê", e não só "quanto".
  tipo text not null,
  modelo text not null,
  tokens_entrada integer not null default 0,
  -- Quantos dos `tokens_entrada` vieram do CACHE da OpenAI. Ela cobra
  -- dez vezes menos por eles, e cacheia sozinha prompts longos que se
  -- repetem. Coluna separada (e não um `tokens_entrada` já líquido)
  -- porque `prompt_tokens` da API JÁ INCLUI os cacheados: guardar o
  -- total e a parte cacheada preserva o que a API disse, e deixa a
  -- subtração para a leitura — se o preço do cache mudar, corrige-se a
  -- constante e todo o histórico se corrige junto.
  tokens_entrada_cache integer not null default 0,
  -- GPT-5.6 também reporta tokens gravados no cache; eles custam 1,25x
  -- a entrada comum e precisam ficar separados para a conta não subestimar.
  tokens_entrada_cache_gravacao integer not null default 0,
  tokens_saida integer not null default 0,
  criado_em timestamptz not null default now()
);

alter table ia_uso add column if not exists tokens_entrada_cache_gravacao integer not null default 0;

alter table ia_uso enable row level security;

-- O painel sempre pergunta por período, e quase sempre por corretor.
create index if not exists idx_ia_uso_user_data on ia_uso (user_id, criado_em desc);
create index if not exists idx_ia_uso_data on ia_uso (criado_em desc);

-- IA-M1c-A: metadados da chamada. Uma linha continua significando só
-- "o provedor respondeu com usage e houve consumo registrado", não que a
-- funcionalidade conseguiu usar a resposta. Aditivo e anulável; check só
-- nos valores que o código produz (ver a migration 20260930200000).
alter table ia_uso
  add column if not exists execucao_id uuid,
  add column if not exists rota text,
  add column if not exists esforco text,
  add column if not exists config_origem text,
  add column if not exists config_versao bigint,
  add column if not exists modelo_servido text,
  add column if not exists requisicao_provedor_id text,
  add column if not exists duracao_ms integer,
  add column if not exists motivo_fim text,
  add column if not exists recusa boolean,
  add column if not exists tokens_raciocinio integer;

alter table ia_uso
  drop constraint if exists ia_uso_rota_check,
  drop constraint if exists ia_uso_esforco_check,
  drop constraint if exists ia_uso_config_origem_check,
  drop constraint if exists ia_uso_duracao_ms_check;

alter table ia_uso
  add constraint ia_uso_rota_check
    check (rota in ('operacoes', 'classificacao', 'atendimento', 'assistente')),
  add constraint ia_uso_esforco_check
    check (esforco in ('none', 'low', 'medium', 'high', 'xhigh')),
  add constraint ia_uso_config_origem_check
    check (config_origem in ('banco', 'padrao')),
  add constraint ia_uso_duracao_ms_check
    check (duracao_ms >= 0);

create index if not exists idx_ia_uso_execucao on ia_uso (execucao_id) where execucao_id is not null;

-- ------------------------------------------------------------
-- LOG DE EVENTOS (o que quebrou, e na conta de quem)
--
-- O buraco que esta tabela tapa: hoje, quando a instância de WhatsApp
-- de um corretor cai, quando o refresh token do Google dele expira ou
-- quando a transcrição falha, isso vai para o `console.error` do
-- servidor — que na Vercel é um fluxo único, sem dono, que ninguém lê.
-- O corretor descobre pelo toast de falha no meio de um lote, e quem
-- opera o sistema descobre pelo corretor reclamando.
--
-- NÃO é log de auditoria nem trilha de tudo que acontece: só o que
-- alguém precisaria AGIR para consertar, mais os envios (que são o
-- volume que justifica a fatura). Registrar cada leitura encheria a
-- tabela de ruído, e log que ninguém consegue ler é o mesmo que não ter
-- log — o erro que matou a faixa de "imóvel parado" no termômetro.
--
-- `detalhe` é texto, não jsonb: é para uma pessoa LER na tela. E é onde
-- mora a regra que não dá para relaxar depois — **nunca gravar aqui o
-- conteúdo da conversa nem o telefone do proprietário**. O log é lido
-- por quem opera o sistema, que não é o dono daquela carteira; motivo
-- classificado ("sem-whatsapp", "instancia-desconectada") basta para
-- agir e não expõe dado pessoal de terceiro que nunca aceitou nada.
-- ------------------------------------------------------------
create table if not exists log_eventos (
  id bigserial primary key,
  -- Nulo quando o evento não é de ninguém em particular (ou a conta
  -- foi removida depois).
  user_id uuid references auth.users(id) on delete set null,
  -- "whatsapp" | "ia" | "webhook" | "google" | "admin"
  categoria text not null,
  -- "erro" | "aviso" | "info"
  nivel text not null default 'info',
  -- O que aconteceu, em vocabulário fechado ("envio-ok", "sem-whatsapp").
  evento text not null,
  detalhe text,
  criado_em timestamptz not null default now()
);

alter table log_eventos enable row level security;

create index if not exists idx_log_user_data on log_eventos (user_id, criado_em desc);
create index if not exists idx_log_nivel_data on log_eventos (nivel, criado_em desc);
create index if not exists idx_log_data on log_eventos (criado_em desc);

-- ------------------------------------------------------------
-- Limpeza. Log e uso crescem para sempre se ninguém apagar — e o
-- volume vem do envio, que é justamente o que mais se registra.
--
-- Não roda sozinho de propósito: agendamento exige pg_cron ligado no
-- projeto, e uma instalação que não o tenha ficaria com uma função
-- silenciosamente morta. O painel de admin mostra o tamanho das duas
-- tabelas e oferece o botão; para automatizar, ver DEPLOY.md.
--
-- 180 dias mantém o ano fiscal pela metade e duas temporadas de
-- captação — o suficiente para comparar "este mês contra o mesmo mês".
-- ------------------------------------------------------------
create or replace function limpar_registros_antigos(p_dias int default 180)
returns table (logs_apagados bigint, usos_apagados bigint)
language plpgsql
as $$
declare
  corte timestamptz := now() - make_interval(days => p_dias);
  n_logs bigint;
  n_usos bigint;
begin
  delete from log_eventos where criado_em < corte;
  get diagnostics n_logs = row_count;
  delete from ia_uso where criado_em < corte;
  get diagnostics n_usos = row_count;
  return query select n_logs, n_usos;
end;
$$;

-- ------------------------------------------------------------
-- ACEITE DOS TERMOS
--
-- O que esta tabela guarda não é "fulano aceitou", e sim "fulano
-- aceitou ESTA VERSÃO, nesta data". Sem a versão, a afirmação não
-- significa nada: o texto pode ter mudado três vezes desde então, e
-- não haveria como saber ao que a pessoa disse sim — que é justamente
-- a pergunta que se faz quando o aceite importa.
--
-- Uma linha POR VERSÃO (e não uma por usuário, atualizada no lugar):
-- o histórico é o registro. Sobrescrever apagaria a prova de que a
-- pessoa aceitou a versão anterior enquanto ela valia.
--
-- RLS no padrão das tabelas do corretor — `auth.uid() = user_id` —,
-- mas repare: há select e insert, e NÃO há update nem delete. Aceite
-- não se edita nem se apaga; se os termos mudam, nasce outra linha.
--
-- Sem IP e sem user agent de propósito. Eles são o reflexo de guardar
-- "prova" e viram mais dado pessoal para proteger, num sistema cujo
-- problema é justamente ter dado pessoal demais. A data e a versão
-- respondem o que precisa ser respondido.
-- ------------------------------------------------------------
create table if not exists aceites_termos (
  id bigserial primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  -- A `VERSAO_TERMOS` de web/lib/legal/identidade.ts no momento do aceite.
  versao text not null,
  aceito_em timestamptz not null default now(),
  unique (user_id, versao)
);

alter table aceites_termos enable row level security;

drop policy if exists "select_own_aceite" on aceites_termos;
create policy "select_own_aceite" on aceites_termos
  for select using (auth.uid() = user_id);

drop policy if exists "insert_own_aceite" on aceites_termos;
create policy "insert_own_aceite" on aceites_termos
  for insert with check (auth.uid() = user_id);

create index if not exists idx_aceites_user on aceites_termos (user_id, aceito_em desc);

-- ------------------------------------------------------------
-- PROTOCOLOS DA IMOBILIÁRIA
--
-- Há duas categorias com contratos diferentes. Informações comerciais são
-- fatos oficiais recuperados conforme o assunto. Regras de conduta controlam
-- permanentemente como a IA conversa e nunca são apresentadas como fatos.
--
-- Existem porque o rascunho de resposta por IA é PROIBIDO de afirmar
-- qualquer coisa (ver promptRascunharResposta em web/lib/calculo/ia.ts):
-- sem uma fonte de verdade ele só sabe empurrar para uma ligação. Medido
-- na carteira real em 04/08/2026: das 49 respostas de proprietário com
-- pergunta, ~18 eram sobre a empresa e não sobre o imóvel, e 12 delas
-- estavam no LD-156 — o único imóvel que chegou a assinar contrato. Não
-- é pergunta rara: é pergunta da fase que fecha o negócio.
--
-- O que NÃO entra aqui é fato do IMÓVEL (tem garagem, aceita pet, qual o
-- condomínio daquele apartamento). Isso varia por imóvel, o painel não
-- tem o dado, e a trava do prompt contra inventar fato continua inteira.
--
-- Por usuário, como `abordagens` e `user_config`. Protocolo é da
-- imobiliária, não do corretor, mas não existe conceito de organização no
-- schema; quando existir, esta é a tabela que vira compartilhada.
-- ------------------------------------------------------------
create table if not exists protocolos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  tipo text not null default 'informacao_comercial'
    constraint protocolos_tipo_check check (tipo in ('informacao_comercial', 'regra_conduta')),
  -- Assunto comercial ou nome interno curto da regra de conduta.
  titulo text not null,
  -- Fato oficial ou instrução obrigatória, conforme a categoria.
  conteudo text not null,
  -- Arquivar em vez de excluir, pelo motivo de `abordagens.arquivada`: a
  -- taxa que mudou este ano ainda descreve o contrato assinado no ano
  -- passado. Arquivado sai do prompt e da tela, sem perder o texto.
  arquivado boolean not null default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

-- Compatibilidade com bases anteriores à classificação. A coluna nasce
-- nullable para permitir classificar os registros antes de exigir o contrato.
alter table protocolos add column if not exists tipo text;

-- O registro atual de visita mistura um serviço oferecido com a regra de
-- quando sugeri-lo. Só dividimos a variante conhecida, por título E conteúdo;
-- textos personalizados de outras contas nunca são sobrescritos por suposição.
insert into protocolos (
  id, user_id, tipo, titulo, conteudo, arquivado, created_at, updated_at
)
select
  gen_random_uuid(),
  protocolo.user_id,
  'informacao_comercial',
  'Visita ao imóvel para divulgação',
  'A Imobiliária pode visitar o imóvel, conhecê-lo e produzir fotos e vídeos para divulgação.',
  protocolo.arquivado,
  protocolo.created_at,
  now()
from protocolos protocolo
where protocolo.tipo is null
  and lower(btrim(protocolo.titulo)) = 'agendamento de visita'
  and btrim(protocolo.conteudo) = 'Quando houver autorização para divulgação, a IA pode sugerir o agendamento de uma visita ao imóvel para conhecer o imóvel, tirar fotos e vídeos e preparar a divulgação.'
  and not exists (
    select 1
    from protocolos existente
    where existente.user_id = protocolo.user_id
      and lower(btrim(existente.titulo)) = 'visita ao imóvel para divulgação'
  );

update protocolos
set
  tipo = 'regra_conduta',
  conteudo = 'Quando houver autorização para divulgação, a IA pode conduzir a conversa para o agendamento da visita.',
  updated_at = now()
where tipo is null
  and lower(btrim(titulo)) = 'agendamento de visita'
  and btrim(conteudo) = 'Quando houver autorização para divulgação, a IA pode sugerir o agendamento de uma visita ao imóvel para conhecer o imóvel, tirar fotos e vídeos e preparar a divulgação.';

-- Classificação conservadora dos títulos de conduta já existentes. Qualquer
-- título desconhecido mantém a semântica anterior de informação oficial.
update protocolos
set tipo = 'regra_conduta'
where tipo is null
  and lower(btrim(titulo)) in (
    'não repetir informações',
    'proprietário interessado',
    'outra imobiliária',
    'outra imobiliária com contrato de exclusividade',
    'outra imobiliaria contrato de exclusividade',
    'sem interesse',
    'imóvel com reparos',
    'informação não cadastrada',
    'estilo de resposta',
    'agendamento de visita'
  );

update protocolos
set tipo = 'informacao_comercial'
where tipo is null;

alter table protocolos alter column tipo set default 'informacao_comercial';
alter table protocolos alter column tipo set not null;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'protocolos_tipo_check'
      and conrelid = 'protocolos'::regclass
  ) then
    alter table protocolos
      add constraint protocolos_tipo_check
      check (tipo in ('informacao_comercial', 'regra_conduta'));
  end if;
end $$;

alter table protocolos enable row level security;

drop policy if exists "select_own_protocolos" on protocolos;
create policy "select_own_protocolos" on protocolos
  for select using (auth.uid() = user_id);

drop policy if exists "insert_own_protocolos" on protocolos;
create policy "insert_own_protocolos" on protocolos
  for insert with check (auth.uid() = user_id);

drop policy if exists "update_own_protocolos" on protocolos;
create policy "update_own_protocolos" on protocolos
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists "delete_own_protocolos" on protocolos;
create policy "delete_own_protocolos" on protocolos
  for delete using (auth.uid() = user_id);

create index if not exists idx_protocolos_user on protocolos (user_id, created_at);
create index if not exists idx_protocolos_ativos_tipo
  on protocolos (user_id, tipo, created_at)
  where arquivado = false;

-- ------------------------------------------------------------
-- AVALIAÇÕES RÁPIDAS DE IMÓVEIS
--
-- Cada linha é uma fotografia imutável do cálculo no instante em que ele foi
-- feito. Entrada, metodologia e comparáveis ficam juntos para que uma mudança
-- futura nos pesos não reescreva o passado. O valor pretendido pelo
-- proprietário é guardado apenas para comparação posterior; o motor de preço
-- não o recebe como insumo.
-- ------------------------------------------------------------
create table if not exists avaliacoes_imoveis (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid references imoveis(id) on delete set null,
  finalidade text not null check (finalidade in ('locacao', 'venda')),
  valor_proprietario numeric check (valor_proprietario is null or valor_proprietario >= 0),
  valor_minimo numeric check (valor_minimo is null or valor_minimo >= 0),
  valor_recomendado numeric check (valor_recomendado is null or valor_recomendado >= 0),
  valor_maximo numeric check (valor_maximo is null or valor_maximo >= 0),
  nivel_confianca text not null check (nivel_confianca in ('Baixa', 'Moderada', 'Boa', 'Alta')),
  score_confianca smallint not null check (score_confianca between 0 and 100),
  quantidade_comparaveis integer not null check (quantidade_comparaveis >= 0),
  dados_entrada jsonb not null,
  metodologia jsonb not null,
  comparaveis_snapshot jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);

alter table avaliacoes_imoveis enable row level security;

drop policy if exists "select_own_avaliacoes_imoveis" on avaliacoes_imoveis;
create policy "select_own_avaliacoes_imoveis" on avaliacoes_imoveis
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "insert_own_avaliacoes_imoveis" on avaliacoes_imoveis;
create policy "insert_own_avaliacoes_imoveis" on avaliacoes_imoveis
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and (
      imovel_id is null
      or exists (
        select 1 from imoveis imovel
        where imovel.id = imovel_id
          and imovel.user_id = (select auth.uid())
      )
    )
  );

create index if not exists idx_avaliacoes_imoveis_user_data
  on avaliacoes_imoveis (user_id, created_at desc);
create index if not exists idx_avaliacoes_imoveis_imovel_data
  on avaliacoes_imoveis (user_id, imovel_id, created_at desc)
  where imovel_id is not null;
create index if not exists idx_avaliacoes_imoveis_imovel
  on avaliacoes_imoveis (imovel_id)
  where imovel_id is not null;

-- O cálculo permanece imutável. Quando o corretor adota outro valor comercial,
-- registramos uma nova decisão em vez de reescrever a referência calculada.
create table if not exists ajustes_valor_avaliacao (
  id uuid primary key default gen_random_uuid(),
  avaliacao_id uuid not null references avaliacoes_imoveis(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  valor_final numeric not null check (valor_final > 0),
  justificativa text check (justificativa is null or char_length(justificativa) <= 500),
  created_at timestamptz not null default now()
);

alter table ajustes_valor_avaliacao enable row level security;

drop policy if exists "select_own_ajustes_valor_avaliacao" on ajustes_valor_avaliacao;
create policy "select_own_ajustes_valor_avaliacao" on ajustes_valor_avaliacao
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "insert_own_ajustes_valor_avaliacao" on ajustes_valor_avaliacao;
create policy "insert_own_ajustes_valor_avaliacao" on ajustes_valor_avaliacao
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from avaliacoes_imoveis avaliacao
      where avaliacao.id = avaliacao_id
        and avaliacao.user_id = (select auth.uid())
    )
  );

create index if not exists idx_ajustes_valor_avaliacao_user_avaliacao_data
  on ajustes_valor_avaliacao (user_id, avaliacao_id, created_at desc);
create index if not exists idx_ajustes_valor_avaliacao_avaliacao
  on ajustes_valor_avaliacao (avaliacao_id);

-- ------------------------------------------------------------
-- MERCADOS MONITORADOS
--
-- Configuração independente da Central e do Radar. Nesta fase os campos
-- operacionais ficam inertes: criar um mercado não agenda nem executa coleta.
-- ------------------------------------------------------------
create table if not exists mercados_monitorados (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  cidade text not null check (char_length(trim(cidade)) between 1 and 100),
  estado text not null check (
    estado = upper(trim(estado))
    and estado ~ '^(AC|AL|AP|AM|BA|CE|DF|ES|GO|MA|MT|MS|MG|PA|PB|PR|PE|PI|RJ|RN|RS|RO|RR|SC|SP|SE|TO)$'
  ),
  cidade_chave text generated always as (
    lower(translate(
      regexp_replace(normalize(trim(cidade), NFC), '[[:space:]]+', ' ', 'g'),
      'ÁÀÃÂÄÉÈÊËÍÌÎÏÓÒÕÔÖÚÙÛÜÇáàãâäéèêëíìîïóòõôöúùûüç',
      'AAAAAEEEEIIIIOOOOOUUUUCaaaaaeeeeiiiiooooouuuuc'
    ))
  ) stored not null,
  finalidade text not null default 'locacao'
    check (finalidade in ('locacao', 'venda')),
  segmento text not null default 'residencial'
    check (segmento in ('residencial', 'comercial')),
  ativo boolean not null default true,
  frequencia_dias smallint not null default 30
    check (frequencia_dias between 1 and 365),
  proxima_execucao_em timestamptz,
  ultima_tentativa_em timestamptz,
  ultimo_sucesso_em timestamptz,
  falhas_consecutivas integer not null default 0
    check (falhas_consecutivas >= 0),
  ultimo_erro_codigo text check (
    ultimo_erro_codigo is null or char_length(ultimo_erro_codigo) between 1 and 120
  ),
  lease_token uuid,
  lease_expira_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint mercados_monitorados_identidade_unique
    unique (user_id, estado, cidade_chave, finalidade, segmento),
  constraint mercados_monitorados_lease_coerente
    check ((lease_token is null) = (lease_expira_em is null))
);

alter table mercados_monitorados enable row level security;

drop trigger if exists trg_mercados_monitorados_updated_at on mercados_monitorados;
create trigger trg_mercados_monitorados_updated_at
  before update on mercados_monitorados
  for each row execute function set_updated_at();

drop policy if exists "select_own_mercados_monitorados" on mercados_monitorados;
create policy "select_own_mercados_monitorados" on mercados_monitorados
  for select to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "insert_own_mercados_monitorados" on mercados_monitorados;
create policy "insert_own_mercados_monitorados" on mercados_monitorados
  for insert to authenticated with check ((select auth.uid()) = user_id);

drop policy if exists "update_own_mercados_monitorados" on mercados_monitorados;
create policy "update_own_mercados_monitorados" on mercados_monitorados
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "delete_own_mercados_monitorados" on mercados_monitorados;
create policy "delete_own_mercados_monitorados" on mercados_monitorados
  for delete to authenticated using ((select auth.uid()) = user_id);

create index if not exists idx_mercados_monitorados_user_ativo
  on mercados_monitorados (user_id, ativo);
create index if not exists idx_mercados_monitorados_ativos_vencidos
  on mercados_monitorados (proxima_execucao_em)
  where ativo;

revoke all on table mercados_monitorados from anon, authenticated, service_role;
grant select, insert, update, delete on table mercados_monitorados to authenticated;


-- ------------------------------------------------------------
-- BASE HISTÓRICA DE COMPARÁVEIS DO MERCADO
--
-- A Central atualiza anúncios observados nos portais; a Avaliação apenas lê
-- esta base. Assim uma coleta paga pode sustentar muitas avaliações e o
-- histórico não desaparece ao excluir uma busca do Radar.
-- ------------------------------------------------------------
create table if not exists comparaveis_mercado (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  portal text not null check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap')),
  id_externo text not null,
  url text not null,
  finalidade text not null default 'locacao' check (finalidade in ('locacao', 'venda')),
  titulo text not null,
  tipo text,
  endereco text,
  bairro text,
  cidade text not null,
  estado text check (estado is null or char_length(estado) = 2),
  cidade_chave text not null,
  bairro_chave text,
  area_m2 numeric check (area_m2 is null or area_m2 between 10 and 10000),
  quartos smallint check (quartos is null or quartos between 0 and 30),
  banheiros smallint check (banheiros is null or banheiros between 0 and 30),
  vagas smallint check (vagas is null or vagas between 0 and 30),
  valor_anunciado numeric not null check (valor_anunciado > 0),
  publicado_em timestamptz,
  primeiro_visto_em timestamptz not null default now(),
  ultimo_visto_em timestamptz not null default now(),
  dados_originais jsonb not null default '{}'::jsonb,
  constraint comparaveis_mercado_oferta_key unique (user_id, portal, id_externo, finalidade)
);

alter table comparaveis_mercado drop constraint if exists comparaveis_mercado_user_id_portal_id_externo_key;
do $$ begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.comparaveis_mercado'::regclass and conname = 'comparaveis_mercado_oferta_key') then
    alter table comparaveis_mercado add constraint comparaveis_mercado_oferta_key unique (user_id, portal, id_externo, finalidade);
  end if;
end $$;

-- A tabela nasceu na V2 com o conjunto mínimo usado pela Central. As colunas
-- abaixo preservam essa mesma entidade e acrescentam identidade composta,
-- dados objetivos, estado temporal e a representação vetorial da V3.
alter table comparaveis_mercado add column if not exists url_canonica text;
alter table comparaveis_mercado add column if not exists anuncio_fingerprint text;
alter table comparaveis_mercado add column if not exists fingerprint_forte boolean not null default false;
alter table comparaveis_mercado add column if not exists descricao text;
alter table comparaveis_mercado add column if not exists tipo_familia text;
alter table comparaveis_mercado add column if not exists regiao text;
alter table comparaveis_mercado add column if not exists endereco_chave text;
alter table comparaveis_mercado add column if not exists logradouro text;
alter table comparaveis_mercado add column if not exists numero text;
alter table comparaveis_mercado add column if not exists latitude double precision;
alter table comparaveis_mercado add column if not exists longitude double precision;
alter table comparaveis_mercado add column if not exists area_privativa_m2 numeric
  check (area_privativa_m2 is null or area_privativa_m2 between 10 and 10000);
alter table comparaveis_mercado add column if not exists area_total_m2 numeric
  check (area_total_m2 is null or area_total_m2 between 10 and 100000);
alter table comparaveis_mercado add column if not exists area_terreno_m2 numeric
  check (area_terreno_m2 is null or area_terreno_m2 between 10 and 1000000);
alter table comparaveis_mercado add column if not exists suites smallint
  check (suites is null or suites between 0 and 30);
alter table comparaveis_mercado add column if not exists andar smallint
  check (andar is null or andar between -10 and 300);
alter table comparaveis_mercado add column if not exists pavimentos smallint
  check (pavimentos is null or pavimentos between 1 and 300);
alter table comparaveis_mercado add column if not exists mobiliado boolean;
alter table comparaveis_mercado add column if not exists valor_condominio numeric
  check (valor_condominio is null or valor_condominio >= 0);
alter table comparaveis_mercado add column if not exists valor_iptu numeric
  check (valor_iptu is null or valor_iptu >= 0);
alter table comparaveis_mercado add column if not exists anunciante_tipo text
  check (anunciante_tipo is null or anunciante_tipo in ('proprietario', 'imobiliaria', 'incerto'));
alter table comparaveis_mercado add column if not exists anunciante_nome text;
alter table comparaveis_mercado add column if not exists status_anuncio text not null default 'ativo'
  check (status_anuncio in (
    'ativo', 'nao_encontrado', 'removido', 'historico',
    'possivel_negociado', 'desconhecido'
  ));
alter table comparaveis_mercado add column if not exists status_atualizado_em timestamptz not null default now();
alter table comparaveis_mercado add column if not exists embedding_texto text;
alter table comparaveis_mercado add column if not exists embedding_hash text;
alter table comparaveis_mercado add column if not exists embedding_modelo text;
alter table comparaveis_mercado add column if not exists embedding_dimensoes smallint
  check (embedding_dimensoes is null or embedding_dimensoes = 512);
alter table comparaveis_mercado add column if not exists embedding extensions.vector(512);
alter table comparaveis_mercado add column if not exists embedding_gerado_em timestamptz;

-- Backfill sem inferir o que a V2 não conhecia. A URL original continua sendo
-- uma identidade válida e area_m2 já representava a área privativa disponível.
update comparaveis_mercado set url_canonica = url where url_canonica is null;
update comparaveis_mercado
set area_privativa_m2 = area_m2
where area_privativa_m2 is null and area_m2 is not null;
update comparaveis_mercado
set tipo_familia = case
  when lower(tipo) in ('apartamento', 'kitnet/studio') then 'apartamento'
  when lower(tipo) in ('casa', 'casa de condomínio', 'casa de condominio', 'sobrado') then 'casa'
  when lower(tipo) in ('sala comercial', 'galpão', 'galpao') then 'comercial'
  else lower(trim(tipo))
end
where tipo_familia is null and tipo is not null;

alter table comparaveis_mercado enable row level security;

-- Canonicaliza somente UFs já explicitamente persistidas. NULL permanece
-- NULL: não há inferência de Paraná para linhas antigas sem evidência.
update comparaveis_mercado
set estado = upper(trim(estado))
where estado is not null
  and estado <> upper(trim(estado))
  and upper(trim(estado)) ~ '^(AC|AL|AP|AM|BA|CE|DF|ES|GO|MA|MT|MS|MG|PA|PB|PR|PE|PI|RJ|RN|RS|RO|RR|SC|SP|SE|TO)$';

drop policy if exists "select_own_comparaveis_mercado" on comparaveis_mercado;
drop policy if exists "select_catalogo_comparaveis_mercado" on comparaveis_mercado;
create policy "select_catalogo_comparaveis_mercado" on comparaveis_mercado
  for select to authenticated using (true);

drop policy if exists "insert_own_comparaveis_mercado" on comparaveis_mercado;
create policy "insert_own_comparaveis_mercado" on comparaveis_mercado
  for insert to authenticated with check ((select auth.uid()) = user_id);

drop policy if exists "update_own_comparaveis_mercado" on comparaveis_mercado;
create policy "update_own_comparaveis_mercado" on comparaveis_mercado
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create index if not exists idx_comparaveis_mercado_busca
  on comparaveis_mercado (user_id, estado, cidade_chave, finalidade, ultimo_visto_em desc);
create index if not exists idx_comparaveis_mercado_bairro_tipo
  on comparaveis_mercado (user_id, estado, cidade_chave, bairro_chave, tipo);
create index if not exists idx_comparaveis_mercado_identidade_url
  on comparaveis_mercado (user_id, finalidade, url_canonica)
  where url_canonica is not null;
create index if not exists idx_comparaveis_mercado_identidade_fingerprint
  on comparaveis_mercado (user_id, finalidade, anuncio_fingerprint)
  where fingerprint_forte and anuncio_fingerprint is not null;
create index if not exists idx_comparaveis_mercado_filtros_vetor
  on comparaveis_mercado (
    user_id, embedding_modelo, finalidade, estado, cidade_chave, tipo_familia, area_privativa_m2
  );
create index if not exists idx_comparaveis_mercado_status_recencia
  on comparaveis_mercado (user_id, status_anuncio, ultimo_visto_em desc);
create index if not exists idx_comparaveis_mercado_embedding_hnsw
  on comparaveis_mercado using hnsw (embedding extensions.vector_cosine_ops)
  where embedding is not null;
create index if not exists idx_comparaveis_mercado_catalogo_busca
  on comparaveis_mercado (estado, cidade_chave, finalidade, ultimo_visto_em desc);
create index if not exists idx_comparaveis_mercado_catalogo_bairro_tipo
  on comparaveis_mercado (estado, cidade_chave, bairro_chave, tipo);

-- Uma única transação escolhe a identidade existente e a atualiza. A função
-- é invoker: a RLS e os privilégios do chamador continuam valendo, e o user_id
-- autenticado nunca é aceito do corpo da requisição.
-- A finalidade e a autoria pertencem à identidade estável da oferta.
-- Uma nova finalidade exige outra linha; nunca reclassifica o histórico existente.
create or replace function private.proteger_identidade_oferta_comparavel()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if new.finalidade is distinct from old.finalidade
    or new.user_id is distinct from old.user_id then
    raise exception 'Finalidade e autoria da oferta são imutáveis.' using errcode = '22023';
  end if;
  return new;
end;
$$;
revoke all on function private.proteger_identidade_oferta_comparavel() from public;
drop trigger if exists trg_proteger_identidade_oferta_comparavel on public.comparaveis_mercado;
create trigger trg_proteger_identidade_oferta_comparavel
before update on public.comparaveis_mercado
for each row execute function private.proteger_identidade_oferta_comparavel();

create or replace function registrar_comparavel_mercado(p_dados jsonb)
returns table (id uuid, criado boolean, precisa_embedding boolean)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_user_id uuid := (select auth.uid());
  v_finalidade text := coalesce(p_dados->>'finalidade', 'locacao');
  v_observada text := p_dados->>'finalidade_observada';
  v_original text := p_dados->'dados_originais'->>'finalidade';
  v_original_observada text := p_dados->'dados_originais'->>'finalidadeObservada';
  v_id uuid;
  v_criado boolean := false;
  v_precisa_embedding boolean := true;
  v_url_canonica text := nullif(trim(p_dados->>'url_canonica'), '');
  v_fingerprint text := nullif(trim(p_dados->>'anuncio_fingerprint'), '');
  v_fingerprint_forte boolean := coalesce((p_dados->>'fingerprint_forte')::boolean, false);
  v_observado_em timestamptz := coalesce((p_dados->>'observado_em')::timestamptz, now());
  v_embedding_hash text := nullif(p_dados->>'embedding_hash', '');
  v_embedding_modelo text := nullif(p_dados->>'embedding_modelo', '');
  v_embedding_dimensoes smallint := (p_dados->>'embedding_dimensoes')::smallint;
begin
  if v_user_id is null and current_user = 'service_role' then
    v_user_id := nullif(p_dados->>'user_id', '')::uuid;
  end if;
  if v_user_id is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;

  -- O legado de Locação pode omitir evidência. Venda exige observação explícita.
  if v_finalidade not in ('locacao', 'venda')
    or (v_observada is not null and v_observada is distinct from v_finalidade)
    or (v_original is not null and v_original is distinct from v_finalidade)
    or (v_original_observada is not null and v_original_observada is distinct from v_finalidade)
    or (v_finalidade = 'venda' and v_observada is distinct from 'venda') then
    raise exception 'Finalidade observada incompatível com a oferta.' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    -- Serializa todos os aliases da oferta dentro do usuário/finalidade.
    v_user_id::text || '|' || v_finalidade,
    0
  ));

  select
    c.id,
    c.embedding is null
      or c.embedding_hash is distinct from v_embedding_hash
      or c.embedding_modelo is distinct from v_embedding_modelo
      or c.embedding_dimensoes is distinct from v_embedding_dimensoes
  into v_id, v_precisa_embedding
  from public.comparaveis_mercado c
  where c.user_id = v_user_id
    and c.finalidade = v_finalidade
    and (
      (c.portal = p_dados->>'portal' and c.id_externo = p_dados->>'id_externo')
      or (v_url_canonica is not null and c.url_canonica = v_url_canonica)
      or (
        v_fingerprint_forte and c.fingerprint_forte and v_fingerprint is not null
        and c.anuncio_fingerprint = v_fingerprint
      )
    )
  order by
    case
      when c.portal = p_dados->>'portal' and c.id_externo = p_dados->>'id_externo' then 0
      when v_url_canonica is not null and c.url_canonica = v_url_canonica then 1
      else 2
    end,
    c.ultimo_visto_em desc
  limit 1
  for update;

  if v_id is null then
    insert into public.comparaveis_mercado as inserido (
      user_id, portal, id_externo, url, url_canonica, anuncio_fingerprint,
      fingerprint_forte, finalidade, titulo, descricao, tipo, tipo_familia,
      endereco, endereco_chave, logradouro, numero, bairro, cidade, estado,
      cidade_chave, bairro_chave, area_m2, area_privativa_m2, area_total_m2,
      area_terreno_m2, quartos, suites, banheiros, vagas, andar, pavimentos,
      mobiliado, valor_anunciado, valor_condominio, valor_iptu, publicado_em,
      primeiro_visto_em, ultimo_visto_em, anunciante_tipo, anunciante_nome,
      status_anuncio, status_atualizado_em, embedding_texto, embedding_hash,
      embedding_modelo, embedding_dimensoes, dados_originais
    ) values (
      v_user_id, p_dados->>'portal', p_dados->>'id_externo', p_dados->>'url',
      v_url_canonica, v_fingerprint, v_fingerprint_forte,
      v_finalidade, p_dados->>'titulo',
      nullif(p_dados->>'descricao', ''), nullif(p_dados->>'tipo', ''),
      nullif(p_dados->>'tipo_familia', ''), nullif(p_dados->>'endereco', ''),
      nullif(p_dados->>'endereco_chave', ''), nullif(p_dados->>'logradouro', ''),
      nullif(p_dados->>'numero', ''), nullif(p_dados->>'bairro', ''),
      p_dados->>'cidade', nullif(p_dados->>'estado', ''), p_dados->>'cidade_chave',
      nullif(p_dados->>'bairro_chave', ''), nullif(p_dados->>'area_m2', '')::numeric,
      nullif(p_dados->>'area_privativa_m2', '')::numeric,
      nullif(p_dados->>'area_total_m2', '')::numeric,
      nullif(p_dados->>'area_terreno_m2', '')::numeric,
      nullif(p_dados->>'quartos', '')::smallint, nullif(p_dados->>'suites', '')::smallint,
      nullif(p_dados->>'banheiros', '')::smallint, nullif(p_dados->>'vagas', '')::smallint,
      nullif(p_dados->>'andar', '')::smallint, nullif(p_dados->>'pavimentos', '')::smallint,
      nullif(p_dados->>'mobiliado', '')::boolean, (p_dados->>'valor_anunciado')::numeric,
      nullif(p_dados->>'valor_condominio', '')::numeric,
      nullif(p_dados->>'valor_iptu', '')::numeric,
      nullif(p_dados->>'publicado_em', '')::timestamptz, v_observado_em, v_observado_em,
      nullif(p_dados->>'anunciante_tipo', ''), nullif(p_dados->>'anunciante_nome', ''),
      coalesce(p_dados->>'status_anuncio', 'ativo'), v_observado_em,
      nullif(p_dados->>'embedding_texto', ''), v_embedding_hash, v_embedding_modelo,
      v_embedding_dimensoes, coalesce(p_dados->'dados_originais', '{}'::jsonb)
    )
    returning inserido.id into v_id;
    v_criado := true;
    v_precisa_embedding := true;
  else
    update public.comparaveis_mercado c
    set
      url = p_dados->>'url',
      url_canonica = coalesce(v_url_canonica, c.url_canonica),
      anuncio_fingerprint = coalesce(v_fingerprint, c.anuncio_fingerprint),
      fingerprint_forte = c.fingerprint_forte or v_fingerprint_forte,
      titulo = p_dados->>'titulo',
      descricao = coalesce(nullif(p_dados->>'descricao', ''), c.descricao),
      tipo = coalesce(nullif(p_dados->>'tipo', ''), c.tipo),
      tipo_familia = coalesce(nullif(p_dados->>'tipo_familia', ''), c.tipo_familia),
      endereco = coalesce(nullif(p_dados->>'endereco', ''), c.endereco),
      endereco_chave = coalesce(nullif(p_dados->>'endereco_chave', ''), c.endereco_chave),
      logradouro = coalesce(nullif(p_dados->>'logradouro', ''), c.logradouro),
      numero = coalesce(nullif(p_dados->>'numero', ''), c.numero),
      bairro = coalesce(nullif(p_dados->>'bairro', ''), c.bairro),
      cidade = p_dados->>'cidade',
      estado = coalesce(nullif(p_dados->>'estado', ''), c.estado),
      cidade_chave = p_dados->>'cidade_chave',
      bairro_chave = coalesce(nullif(p_dados->>'bairro_chave', ''), c.bairro_chave),
      area_m2 = coalesce(nullif(p_dados->>'area_m2', '')::numeric, c.area_m2),
      area_privativa_m2 = coalesce(nullif(p_dados->>'area_privativa_m2', '')::numeric, c.area_privativa_m2),
      area_total_m2 = coalesce(nullif(p_dados->>'area_total_m2', '')::numeric, c.area_total_m2),
      area_terreno_m2 = coalesce(nullif(p_dados->>'area_terreno_m2', '')::numeric, c.area_terreno_m2),
      quartos = coalesce(nullif(p_dados->>'quartos', '')::smallint, c.quartos),
      suites = coalesce(nullif(p_dados->>'suites', '')::smallint, c.suites),
      banheiros = coalesce(nullif(p_dados->>'banheiros', '')::smallint, c.banheiros),
      vagas = coalesce(nullif(p_dados->>'vagas', '')::smallint, c.vagas),
      andar = coalesce(nullif(p_dados->>'andar', '')::smallint, c.andar),
      pavimentos = coalesce(nullif(p_dados->>'pavimentos', '')::smallint, c.pavimentos),
      mobiliado = coalesce(nullif(p_dados->>'mobiliado', '')::boolean, c.mobiliado),
      valor_anunciado = (p_dados->>'valor_anunciado')::numeric,
      valor_condominio = coalesce(nullif(p_dados->>'valor_condominio', '')::numeric, c.valor_condominio),
      valor_iptu = coalesce(nullif(p_dados->>'valor_iptu', '')::numeric, c.valor_iptu),
      publicado_em = coalesce(nullif(p_dados->>'publicado_em', '')::timestamptz, c.publicado_em),
      ultimo_visto_em = v_observado_em,
      anunciante_tipo = coalesce(nullif(p_dados->>'anunciante_tipo', ''), c.anunciante_tipo),
      anunciante_nome = coalesce(nullif(p_dados->>'anunciante_nome', ''), c.anunciante_nome),
      status_anuncio = coalesce(p_dados->>'status_anuncio', 'ativo'),
      status_atualizado_em = case
        when c.status_anuncio is distinct from coalesce(p_dados->>'status_anuncio', 'ativo')
          then v_observado_em
        else c.status_atualizado_em
      end,
      embedding_texto = nullif(p_dados->>'embedding_texto', ''),
      embedding_hash = v_embedding_hash,
      embedding_modelo = v_embedding_modelo,
      embedding_dimensoes = v_embedding_dimensoes,
      embedding = case when v_precisa_embedding then null else c.embedding end,
      embedding_gerado_em = case when v_precisa_embedding then null else c.embedding_gerado_em end,
      dados_originais = coalesce(p_dados->'dados_originais', c.dados_originais)
    where c.id = v_id and c.user_id = v_user_id;
  end if;

  return query select v_id, v_criado, v_precisa_embedding;
end;
$$;

revoke all on function registrar_comparavel_mercado(jsonb) from public;
grant execute on function registrar_comparavel_mercado(jsonb) to authenticated, service_role;

-- Histórico append-only de observações. A linha corrente permite busca
-- eficiente; esta tabela conserva mudanças de preço/status e confirmações
-- diárias sem transformar ausência em negócio concluído.
create table if not exists observacoes_comparaveis_mercado (
  id bigint generated always as identity primary key,
  comparavel_id uuid not null references comparaveis_mercado(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  observado_em timestamptz not null,
  tipo_evento text not null check (tipo_evento in (
    'novo', 'reobservado', 'preco_alterado', 'status_alterado',
    'preco_e_status_alterados', 'reapareceu'
  )),
  valor_anunciado numeric not null check (valor_anunciado > 0),
  valor_condominio numeric check (valor_condominio is null or valor_condominio >= 0),
  valor_iptu numeric check (valor_iptu is null or valor_iptu >= 0),
  status_anuncio text not null,
  dados_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table observacoes_comparaveis_mercado enable row level security;

drop policy if exists "select_own_observacoes_comparaveis_mercado" on observacoes_comparaveis_mercado;
create policy "select_own_observacoes_comparaveis_mercado" on observacoes_comparaveis_mercado
  for select to authenticated using ((select auth.uid()) = user_id);

create index if not exists idx_observacoes_comparavel_data
  on observacoes_comparaveis_mercado (comparavel_id, observado_em desc);
create index if not exists idx_observacoes_user_data
  on observacoes_comparaveis_mercado (user_id, observado_em desc);

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create or replace function private.registrar_observacao_comparavel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_evento text;
begin
  if tg_op = 'INSERT' then
    v_evento := 'novo';
  elsif old.valor_anunciado is distinct from new.valor_anunciado
    and old.status_anuncio is distinct from new.status_anuncio then
    v_evento := case
      when new.status_anuncio = 'ativo' and old.status_anuncio <> 'ativo' then 'reapareceu'
      else 'preco_e_status_alterados'
    end;
  elsif old.valor_anunciado is distinct from new.valor_anunciado then
    v_evento := 'preco_alterado';
  elsif old.status_anuncio is distinct from new.status_anuncio then
    v_evento := case
      when new.status_anuncio = 'ativo' and old.status_anuncio <> 'ativo' then 'reapareceu'
      else 'status_alterado'
    end;
  elsif old.ultimo_visto_em::date < new.ultimo_visto_em::date then
    v_evento := 'reobservado';
  else
    return new;
  end if;

  insert into public.observacoes_comparaveis_mercado (
    comparavel_id, user_id, observado_em, tipo_evento, valor_anunciado,
    valor_condominio, valor_iptu, status_anuncio, dados_snapshot
  ) values (
    new.id, new.user_id, new.ultimo_visto_em, v_evento, new.valor_anunciado,
    new.valor_condominio, new.valor_iptu, new.status_anuncio,
    jsonb_build_object(
      'url', new.url, 'titulo', new.titulo, 'tipo', new.tipo,
      'endereco', new.endereco, 'bairro', new.bairro, 'cidade', new.cidade,
      'estado', new.estado,
      'areaPrivativaM2', new.area_privativa_m2, 'quartos', new.quartos,
      'banheiros', new.banheiros, 'vagas', new.vagas,
      'valorAnterior', case when tg_op = 'UPDATE' then old.valor_anunciado else null end,
      'statusAnterior', case when tg_op = 'UPDATE' then old.status_anuncio else null end
    )
  );
  return new;
end;
$$;

revoke all on function private.registrar_observacao_comparavel() from public;
drop trigger if exists trg_observar_comparavel_mercado on comparaveis_mercado;
create trigger trg_observar_comparavel_mercado
after insert or update on comparaveis_mercado
for each row execute function private.registrar_observacao_comparavel();

-- Os filtros objetivos estão dentro da função, antes do ORDER BY vetorial.
-- SECURITY INVOKER mantém a RLS ativa. O catálogo é legível por qualquer
-- conta autenticada, enquanto as políticas de escrita continuam por dono.
drop function if exists buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, text, text, numeric, numeric, integer, integer, integer
);

-- Overload temporário de compatibilidade para deployments anteriores à Fase 5A.
-- A versão nova, logo abaixo, exige UF; a remoção desta assinatura antiga é
-- uma etapa de contract futura, após a estabilização do deploy em Production.
create or replace function buscar_comparaveis_mercado_hibridos(
  p_query_embedding extensions.vector(512),
  p_embedding_modelo text,
  p_embedding_dimensoes integer,
  p_finalidade text,
  p_cidade_chave text,
  p_tipo_familia text,
  p_area_min numeric,
  p_area_max numeric,
  p_quartos_min integer,
  p_quartos_max integer,
  p_limite integer default 80
)
returns table (
  id uuid, portal text, id_externo text, url text, titulo text, tipo text,
  endereco text, bairro text, cidade text, area_m2 numeric, quartos smallint,
  banheiros smallint, vagas smallint, latitude double precision,
  longitude double precision, valor_anunciado numeric, publicado_em timestamptz,
  ultimo_visto_em timestamptz, status_anuncio text,
  similaridade_vetorial double precision
)
language sql
stable
security invoker
set search_path = ''
as $$
  with filtrados as (
    select distinct on (c.portal, c.id_externo) c.*
    from public.comparaveis_mercado c
    where c.finalidade = p_finalidade
      and c.embedding_modelo = p_embedding_modelo
      and c.embedding_dimensoes = p_embedding_dimensoes
      and c.cidade_chave = p_cidade_chave
      and c.tipo_familia = p_tipo_familia
      and coalesce(c.area_privativa_m2, c.area_m2) between p_area_min and p_area_max
      and c.quartos between p_quartos_min and p_quartos_max
      and c.embedding is not null
    order by c.portal, c.id_externo, c.ultimo_visto_em desc
  )
  select
    c.id, c.portal, c.id_externo, c.url, c.titulo, c.tipo, c.endereco,
    c.bairro, c.cidade, coalesce(c.area_privativa_m2, c.area_m2),
    c.quartos, c.banheiros, c.vagas, c.latitude, c.longitude,
    c.valor_anunciado, c.publicado_em, c.ultimo_visto_em, c.status_anuncio,
    greatest(-1::double precision, least(
      1::double precision,
      1 - (c.embedding OPERATOR(extensions.<=>) p_query_embedding)
    )) as similaridade_vetorial
  from filtrados c
  order by c.embedding OPERATOR(extensions.<=>) p_query_embedding
  limit least(greatest(p_limite, 1), 200);
$$;

revoke all on function buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, integer, text, text, text, numeric, numeric, integer, integer, integer
) from public;
grant execute on function buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, integer, text, text, text, numeric, numeric, integer, integer, integer
) to authenticated, service_role;

drop function if exists buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, integer, text, text, text, text, numeric, numeric, integer, integer, integer
);
create or replace function buscar_comparaveis_mercado_hibridos(
  p_query_embedding extensions.vector(512),
  p_embedding_modelo text,
  p_embedding_dimensoes integer,
  p_finalidade text,
  p_estado text,
  p_cidade_chave text,
  p_tipo_familia text,
  p_area_min numeric,
  p_area_max numeric,
  p_quartos_min integer,
  p_quartos_max integer,
  p_limite integer default 80
)
returns table (
  id uuid, portal text, id_externo text, url text, titulo text, tipo text,
  endereco text, bairro text, cidade text, estado text, area_m2 numeric, quartos smallint,
  banheiros smallint, vagas smallint, latitude double precision,
  longitude double precision, valor_anunciado numeric, publicado_em timestamptz,
  ultimo_visto_em timestamptz, status_anuncio text,
  similaridade_vetorial double precision
)
language sql
stable
security invoker
set search_path = ''
as $$
  with filtrados as (
    select distinct on (c.portal, c.id_externo) c.*
    from public.comparaveis_mercado c
    where c.finalidade = p_finalidade
      and c.embedding_modelo = p_embedding_modelo
      and c.embedding_dimensoes = p_embedding_dimensoes
      and c.estado = upper(trim(p_estado))
      and c.cidade_chave = p_cidade_chave
      and c.tipo_familia = p_tipo_familia
      and coalesce(c.area_privativa_m2, c.area_m2) between p_area_min and p_area_max
      and c.quartos between p_quartos_min and p_quartos_max
      and c.embedding is not null
    order by c.portal, c.id_externo, c.ultimo_visto_em desc
  )
  select
    c.id, c.portal, c.id_externo, c.url, c.titulo, c.tipo, c.endereco,
    c.bairro, c.cidade, c.estado, coalesce(c.area_privativa_m2, c.area_m2),
    c.quartos, c.banheiros, c.vagas, c.latitude, c.longitude,
    c.valor_anunciado, c.publicado_em, c.ultimo_visto_em, c.status_anuncio,
    greatest(-1::double precision, least(
      1::double precision,
      1 - (c.embedding OPERATOR(extensions.<=>) p_query_embedding)
    )) as similaridade_vetorial
  from filtrados c
  order by c.embedding OPERATOR(extensions.<=>) p_query_embedding
  limit least(greatest(p_limite, 1), 200);
$$;

revoke all on function buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, integer, text, text, text, text, numeric, numeric, integer, integer, integer
) from public;
grant execute on function buscar_comparaveis_mercado_hibridos(
  extensions.vector, text, integer, text, text, text, text, numeric, numeric, integer, integer, integer
) to authenticated, service_role;

-- ------------------------------------------------------------
-- RADAR DE ANGARIAÇÃO
--
-- Uma busca salva pertence a um usuário e guarda somente os filtros da
-- Central. Os anúncios conhecidos formam a referência que permite avisar
-- apenas o que surgiu depois, sem repetir resultados antigos.
-- ------------------------------------------------------------
create table if not exists radar_buscas (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  nome text not null check (char_length(trim(nome)) between 1 and 120),
  filtros jsonb not null default '{}'::jsonb,
  ativo boolean not null default true,
  ultimo_check timestamptz,
  ultimo_check_automatico timestamptz,
  ultimo_check_origem text check (ultimo_check_origem in ('manual', 'navegador', 'cron')),
  created_at timestamptz not null default now()
);

-- A service role registra o cron. O browser pode registrar somente as duas
-- origens interativas e nunca alterar o relógio reservado ao agendamento.
create or replace function private.proteger_execucao_automatica_radar()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if current_user = 'authenticated' then
    if tg_op = 'INSERT' then
      if new.ultimo_check_automatico is not null or new.ultimo_check_origem = 'cron' then
        raise exception 'Execução automática do Radar reservada ao servidor' using errcode = '42501';
      end if;
    elsif new.ultimo_check_automatico is distinct from old.ultimo_check_automatico
      or (new.ultimo_check_origem = 'cron'
        and new.ultimo_check_origem is distinct from old.ultimo_check_origem) then
      raise exception 'Execução automática do Radar reservada ao servidor' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.proteger_execucao_automatica_radar()
  from public, anon, authenticated, service_role;
drop trigger if exists trg_radar_buscas_execucao_automatica on public.radar_buscas;
create trigger trg_radar_buscas_execucao_automatica
  before insert or update on public.radar_buscas
  for each row execute function private.proteger_execucao_automatica_radar();

create table if not exists radar_anuncios (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  busca_id uuid not null references radar_buscas(id) on delete cascade,
  portal text not null check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap')),
  id_externo text not null,
  url text not null,
  dados jsonb not null default '{}'::jsonb,
  visto boolean not null default false,
  encontrado_em timestamptz not null default now(),
  unique (busca_id, portal, id_externo)
);

alter table radar_buscas enable row level security;
alter table radar_anuncios enable row level security;

drop policy if exists "select_own_radar_buscas" on radar_buscas;
create policy "select_own_radar_buscas" on radar_buscas
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_radar_buscas" on radar_buscas;
create policy "insert_own_radar_buscas" on radar_buscas
  for insert to authenticated with check ((select auth.uid()) = user_id);
drop policy if exists "update_own_radar_buscas" on radar_buscas;
create policy "update_own_radar_buscas" on radar_buscas
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);
drop policy if exists "delete_own_radar_buscas" on radar_buscas;
create policy "delete_own_radar_buscas" on radar_buscas
  for delete to authenticated using ((select auth.uid()) = user_id);

drop policy if exists "select_own_radar_anuncios" on radar_anuncios;
create policy "select_own_radar_anuncios" on radar_anuncios
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_radar_anuncios" on radar_anuncios;
create policy "insert_own_radar_anuncios" on radar_anuncios
  for insert to authenticated with check (
    (select auth.uid()) = user_id
    and exists (
      select 1 from radar_buscas busca
      where busca.id = busca_id and busca.user_id = (select auth.uid())
    )
  );
drop policy if exists "update_own_radar_anuncios" on radar_anuncios;
create policy "update_own_radar_anuncios" on radar_anuncios
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);
drop policy if exists "delete_own_radar_anuncios" on radar_anuncios;
create policy "delete_own_radar_anuncios" on radar_anuncios
  for delete to authenticated using ((select auth.uid()) = user_id);

grant select, insert, update, delete on radar_buscas to authenticated;
grant select, insert, update, delete on radar_anuncios to authenticated;

create index if not exists idx_radar_buscas_user_ativo
  on radar_buscas (user_id, ativo, ultimo_check);
create index if not exists idx_radar_buscas_automatico_ativo
  on radar_buscas (ultimo_check_automatico, created_at) where ativo;
create index if not exists idx_radar_anuncios_user_visto
  on radar_anuncios (user_id, visto, encontrado_em desc);
create index if not exists idx_radar_anuncios_busca
  on radar_anuncios (busca_id, encontrado_em desc);

-- ------------------------------------------------------------
-- HISTÓRICO DE ANÚNCIOS VISUALIZADOS NA CENTRAL
--
-- A identidade é portal + id externo por usuário. A URL fica guardada para
-- auditoria e pode mudar sem criar uma segunda visualização do mesmo anúncio.
-- ------------------------------------------------------------
create table if not exists central_anuncios_visualizados (
  user_id uuid not null references auth.users(id) on delete cascade,
  portal text not null check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap')),
  id_externo text not null,
  url text not null,
  visualizado_em timestamptz not null default now(),
  primary key (user_id, portal, id_externo)
);

-- Radar R4.2g: portais CONHECIDOS pelo banco. `zap` é conhecido e ainda
-- inerte (a aplicação só o coleta a partir do R4.2h). O CREATE TABLE acima
-- não altera a CHECK de uma tabela que já existe; este bloco converge o banco
-- existente para os mesmos cinco valores, mantendo os nomes das constraints.
-- Espelha supabase/migrations/20260928140000_radar_portais_conhecidos_zap.sql.
alter table public.radar_anuncios
  drop constraint if exists radar_anuncios_portal_check;
alter table public.radar_anuncios
  add constraint radar_anuncios_portal_check
  check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap'));
alter table public.central_anuncios_visualizados
  drop constraint if exists central_anuncios_visualizados_portal_check;
alter table public.central_anuncios_visualizados
  add constraint central_anuncios_visualizados_portal_check
  check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap'));
alter table public.comparaveis_mercado
  drop constraint if exists comparaveis_mercado_portal_check;
alter table public.comparaveis_mercado
  add constraint comparaveis_mercado_portal_check
  check (portal in ('olx', 'chaves-na-mao', 'wimoveis', 'viva-real', 'zap'));

alter table central_anuncios_visualizados enable row level security;

drop policy if exists "select_own_central_anuncios_visualizados" on central_anuncios_visualizados;
create policy "select_own_central_anuncios_visualizados" on central_anuncios_visualizados
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_central_anuncios_visualizados" on central_anuncios_visualizados;
create policy "insert_own_central_anuncios_visualizados" on central_anuncios_visualizados
  for insert to authenticated with check ((select auth.uid()) = user_id);
drop policy if exists "update_own_central_anuncios_visualizados" on central_anuncios_visualizados;
create policy "update_own_central_anuncios_visualizados" on central_anuncios_visualizados
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

grant select, insert, update on central_anuncios_visualizados to authenticated;

create index if not exists idx_central_anuncios_visualizados_user_data
  on central_anuncios_visualizados (user_id, visualizado_em desc);

-- R4: candidatos a pendência do Radar (visto = false e sem visualização pela
-- identidade user_id + portal + id_externo). "No pipeline" continua decidido
-- no TypeScript por `situacaoRepeticaoCentral`; esta função só lê.
create or replace function public.candidatos_pendentes_radar()
returns table (
  id uuid,
  busca_id uuid,
  portal text,
  id_externo text,
  url text,
  titulo text,
  descricao text,
  endereco text,
  cidade text,
  estado text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    r.id,
    r.busca_id,
    r.portal,
    r.id_externo,
    r.url,
    r.dados ->> 'titulo',
    r.dados ->> 'descricao',
    r.dados ->> 'endereco',
    r.dados ->> 'cidade',
    r.dados ->> 'estado'
  from public.radar_anuncios r
  where r.user_id = (select auth.uid())
    and r.visto = false
    and not exists (
      select 1
      from public.central_anuncios_visualizados v
      where v.user_id = r.user_id
        and v.portal = r.portal
        and v.id_externo = r.id_externo
    )
  order by r.encontrado_em desc, r.id;
$$;

revoke all on function public.candidatos_pendentes_radar() from public, anon, authenticated, service_role;
grant execute on function public.candidatos_pendentes_radar() to authenticated;

-- ------------------------------------------------------------
-- PRIVILÉGIOS EXPLÍCITOS DA DATA API
--
-- Projetos novos não podem depender dos grants implícitos/históricos do
-- Supabase. RLS continua sendo a segunda barreira e restringe cada linha;
-- estes grants dizem somente quais operações cada papel pode tentar.
-- ------------------------------------------------------------
revoke all on table
  imoveis, mensagens_agendadas, metas, agenda, abordagens, user_config,
  ia_permissoes, ia_sugestoes, ia_feedbacks, assistente_acoes, whatsapp_instancias, google_contas, admins, ia_uso,
  log_eventos, aceites_termos, protocolos, radar_buscas, radar_anuncios,
  central_anuncios_visualizados, avaliacoes_imoveis, ajustes_valor_avaliacao, comparaveis_mercado,
  observacoes_comparaveis_mercado, mercados_monitorados
from public, anon, authenticated, service_role;

grant select, insert, update, delete on table imoveis to authenticated;
grant select, insert, update on table mensagens_agendadas to authenticated;
grant select, insert, update, delete on table metas to authenticated;
grant select, insert, update, delete on table agenda to authenticated;
grant select, insert, update, delete on table abordagens to authenticated;
grant select, insert, update on table user_config to authenticated;
grant select on table ia_permissoes to authenticated;
grant select, insert on table ia_sugestoes to authenticated;
grant select, insert, update on table ia_feedbacks to authenticated;
grant select, insert on table aceites_termos to authenticated;
grant select, insert, update, delete on table protocolos to authenticated;
grant select, insert, update, delete on table radar_buscas to authenticated;
grant select, insert, update, delete on table radar_anuncios to authenticated;
grant select, insert, update on table central_anuncios_visualizados to authenticated;
grant select, insert on table avaliacoes_imoveis to authenticated;
grant select, insert on table ajustes_valor_avaliacao to authenticated;
grant select, insert, update on table comparaveis_mercado to authenticated;
grant select on table observacoes_comparaveis_mercado to authenticated;
grant select, insert, update, delete on table mercados_monitorados to authenticated;

-- Somente código server-side possui a service role. Não concedemos
-- TRUNCATE, REFERENCES ou TRIGGER, que o aplicativo não utiliza.
grant select, insert, update, delete on table
  imoveis, mensagens_agendadas, metas, agenda, abordagens, user_config,
  ia_permissoes, ia_sugestoes, ia_feedbacks, assistente_acoes, whatsapp_instancias, google_contas, admins, ia_uso,
  log_eventos, aceites_termos, protocolos, radar_buscas, radar_anuncios,
  central_anuncios_visualizados
to service_role;
grant select, insert on table avaliacoes_imoveis to service_role;
grant select, insert on table ajustes_valor_avaliacao to service_role;
grant select, insert, update on table comparaveis_mercado to service_role;
grant select, insert on table observacoes_comparaveis_mercado to service_role;
grant select, insert, update, delete on table mercados_monitorados to service_role;

-- Fase 5B: somente funções e proteção do estado operacional já existente.
-- Não cria tabelas, jobs SQL, eventos históricos nem altera a RPC da Avaliação.

-- Mantém compatibilidade com o cliente 5A (INSERT com próxima execução NULL e
-- UPDATE de updated_at), mas impede que o browser manipule o scheduler/lease.
create or replace function private.proteger_operacao_mercado_monitorado()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if current_user = 'authenticated' then
    if tg_op = 'INSERT' then
      if new.proxima_execucao_em is not null
        or new.ultima_tentativa_em is not null or new.ultimo_sucesso_em is not null
        or new.falhas_consecutivas <> 0 or new.ultimo_erro_codigo is not null
        or new.lease_token is not null or new.lease_expira_em is not null then
        raise exception 'Estado operacional reservado ao servidor' using errcode = '42501';
      end if;
    elsif row(new.proxima_execucao_em, new.ultima_tentativa_em, new.ultimo_sucesso_em,
      new.falhas_consecutivas, new.ultimo_erro_codigo, new.lease_token, new.lease_expira_em)
      is distinct from
      row(old.proxima_execucao_em, old.ultima_tentativa_em, old.ultimo_sucesso_em,
      old.falhas_consecutivas, old.ultimo_erro_codigo, old.lease_token, old.lease_expira_em) then
      raise exception 'Estado operacional reservado ao servidor' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.proteger_operacao_mercado_monitorado()
  from public, anon, authenticated, service_role;
drop trigger if exists trg_mercados_monitorados_operacao on public.mercados_monitorados;
create trigger trg_mercados_monitorados_operacao
  before insert or update on public.mercados_monitorados
  for each row execute function private.proteger_operacao_mercado_monitorado();

create or replace function public.claim_mercados_monitorados(p_limite integer default 1)
returns setof public.mercados_monitorados
language sql
volatile
security invoker
set search_path = ''
as $$
  with candidatos as (
    select m.id
    from public.mercados_monitorados m
    where m.ativo
      -- NULL representa a primeira coleta, nunca disparada pelo INSERT.
      and (m.proxima_execucao_em is null or m.proxima_execucao_em <= now())
      and (m.lease_expira_em is null or m.lease_expira_em <= now())
    order by m.proxima_execucao_em nulls first, m.created_at, m.id
    limit least(greatest(coalesce(p_limite, 1), 1), 2)
    for update skip locked
  )
  update public.mercados_monitorados m
  set lease_token = gen_random_uuid(),
      lease_expira_em = now() + interval '10 minutes',
      ultima_tentativa_em = now()
  from candidatos c
  where m.id = c.id
  returning m.*;
$$;

create or replace function public.concluir_mercado_monitorado(
  p_mercado_id uuid,
  p_lease_token uuid,
  p_sucesso boolean,
  p_erro_codigo text default null
)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_alteradas integer;
  v_erro text;
begin
  if p_sucesso is null then
    raise exception 'Resultado da execução obrigatório' using errcode = '22023';
  end if;
  -- Lista fechada: mensagens, URLs, tokens e stacks jamais são persistidos.
  v_erro := case when p_erro_codigo in (
    'sem_portal_suportado', 'mercado_nao_suportado', 'saldo_insuficiente',
    'saldo_indisponivel', 'firecrawl_429', 'firecrawl_timeout',
    'firecrawl_indisponivel', 'parser_falhou', 'persistencia_falhou',
    'sem_resultados', 'limite_tempo', 'falha_total', 'lease_perdido'
  ) then p_erro_codigo else 'falha_total' end;

  update public.mercados_monitorados m
  set ultimo_sucesso_em = case when p_sucesso then now() else m.ultimo_sucesso_em end,
      falhas_consecutivas = case when p_sucesso then 0
        else least(m.falhas_consecutivas::bigint + 1, 2147483647)::integer end,
      ultimo_erro_codigo = case when p_sucesso then null else v_erro end,
      -- Intervalo contado a partir da observação bem-sucedida; sem catch-up pago.
      proxima_execucao_em = now() + make_interval(days => case
        when p_sucesso then m.frequencia_dias
        when m.falhas_consecutivas = 0 then 1
        when m.falhas_consecutivas = 1 then 2
        when m.falhas_consecutivas = 2 then 4
        else 7 end),
      lease_token = null,
      lease_expira_em = null
  where m.id = p_mercado_id
    and m.lease_token = p_lease_token
    and m.lease_expira_em > now();
  get diagnostics v_alteradas = row_count;
  return v_alteradas = 1;
end;
$$;

revoke all on function public.claim_mercados_monitorados(integer)
  from public, anon, authenticated, service_role;
revoke all on function public.concluir_mercado_monitorado(uuid, uuid, boolean, text)
  from public, anon, authenticated, service_role;
grant execute on function public.claim_mercados_monitorados(integer) to service_role;
grant execute on function public.concluir_mercado_monitorado(uuid, uuid, boolean, text) to service_role;

-- CRUD e RLS da 5A permanecem; nenhum grant nas tabelas antigas é modificado.
notify pgrst, 'reload schema';

-- Garimpo em Campo — C2a: somente tabelas, constraints e índices.
-- Policies, grants, triggers, RPCs e Storage pertencem aos próximos checkpoints.

create table if not exists public.imoveis_identificados (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  situacao text not null default 'identificado'
    constraint imoveis_identificados_situacao_check check (
      situacao in ('identificado', 'investigando', 'promovendo', 'promovido', 'descartado', 'fundido')
    ),
  logradouro text
    constraint imoveis_identificados_logradouro_check check (
      logradouro is null or char_length(trim(logradouro)) between 1 and 200
    ),
  numero text,
  unidade text,
  bloco text,
  edificio text,
  bairro text,
  cidade text,
  estado text
    constraint imoveis_identificados_estado_check check (
      estado is null or (
        estado = upper(trim(estado))
        and estado ~ '^(AC|AL|AP|AM|BA|CE|DF|ES|GO|MA|MT|MS|MG|PA|PB|PR|PE|PI|RJ|RN|RS|RO|RR|SC|SP|SE|TO)$'
      )
    ),
  cep text,
  ponto_referencia text,
  endereco_chave text not null default '',
  cidade_chave text not null default '',
  bairro_chave text not null default '',
  latitude double precision
    constraint imoveis_identificados_latitude_check check (
      latitude is null or latitude between -90 and 90
    ),
  longitude double precision
    constraint imoveis_identificados_longitude_check check (
      longitude is null or longitude between -180 and 180
    ),
  acuracia_metros numeric
    constraint imoveis_identificados_acuracia_check check (
      acuracia_metros is null or acuracia_metros > 0
    ),
  precisao_localizacao text not null default 'desconhecida'
    constraint imoveis_identificados_precisao_check check (
      precisao_localizacao in ('gps', 'mapa', 'geocodificado', 'desconhecida')
    ),
  tipo text
    constraint imoveis_identificados_tipo_check check (
      tipo is null or tipo in (
        'Apartamento', 'Casa', 'Casa de Condomínio', 'Kitnet/Studio', 'Sobrado',
        'Sala Comercial', 'Galpão', 'Terreno', 'Outro'
      )
    ),
  tipo_origem text
    constraint imoveis_identificados_tipo_origem_check check (
      tipo_origem is null or tipo_origem in ('manual', 'ia-texto', 'carteira')
    ),
  tipo_confianca smallint
    constraint imoveis_identificados_tipo_confianca_check check (
      tipo_confianca is null or tipo_confianca between 0 and 100
    ),
  tipo_estado text
    constraint imoveis_identificados_tipo_estado_check check (
      tipo_estado is null or tipo_estado in ('declarado', 'inferido', 'confirmado')
    ),
  tipo_definido_em timestamptz,
  tipo_classificacao_id uuid,
  tipo_avistamento_id uuid,
  tipo_confirmado_por uuid references auth.users(id) on delete set null,
  tipo_confirmado_em timestamptz,
  primeiro_avistamento_em timestamptz,
  ultimo_avistamento_em timestamptz,
  avistamentos_total integer not null default 0
    constraint imoveis_identificados_avistamentos_total_check check (avistamentos_total >= 0),
  avistamento_corrente_id uuid,
  origem_identificacao text not null default 'campo'
    constraint imoveis_identificados_origem_check check (
      origem_identificacao in ('campo', 'placa')
    ),
  ultima_investigacao_em timestamptz,
  imovel_id uuid references public.imoveis(id) on delete set null,
  promovido_em timestamptz,
  descartado_em timestamptz,
  descartado_motivo text,
  fundido_em timestamptz,
  fundido_em_imovel_id uuid,
  exclusao_solicitada_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint imoveis_identificados_fundido_destino_check check (
    fundido_em_imovel_id is null or fundido_em_imovel_id <> id
  ),
  constraint imoveis_identificados_fundido_coerente_check check (
    (situacao = 'fundido') = (fundido_em is not null and fundido_em_imovel_id is not null)
  ),
  constraint imoveis_identificados_promovido_coerente_check check (
    situacao <> 'promovido'
    or (imovel_id is not null and promovido_em is not null and fundido_em is null)
  ),
  constraint imoveis_identificados_promovendo_coerente_check check (
    situacao <> 'promovendo' or (imovel_id is null and promovido_em is null)
  ),
  constraint imoveis_identificados_descartado_coerente_check check (
    situacao <> 'descartado' or descartado_em is not null
  ),
  constraint imoveis_identificados_tipo_metadados_check check (
    (
      tipo is null
      and tipo_origem is null
      and tipo_confianca is null
      and tipo_estado is null
      and tipo_definido_em is null
      and tipo_classificacao_id is null
      and tipo_avistamento_id is null
      and tipo_confirmado_por is null
      and tipo_confirmado_em is null
    )
    or (
      tipo is not null
      and tipo_origem is not null
      and tipo_estado is not null
      and tipo_definido_em is not null
    )
  ),
  constraint imoveis_identificados_tipo_ia_check check (
    tipo_origem <> 'ia-texto'
    or (
      tipo_confianca is not null
      and tipo_classificacao_id is not null
      and tipo_avistamento_id is not null
    )
  ),
  constraint imoveis_identificados_tipo_manual_check check (
    tipo_origem <> 'manual'
    or (
      tipo_confianca is null
      and tipo_classificacao_id is null
      and tipo_avistamento_id is null
    )
  ),
  constraint imoveis_identificados_tipo_confirmado_check check (
    (tipo_estado = 'confirmado')
    = (tipo_confirmado_por is not null and tipo_confirmado_em is not null)
  )
);

create table if not exists public.imoveis_identificados_avistamentos (
  id uuid primary key default gen_random_uuid(),
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  observado_em timestamptz not null,
  latitude double precision
    constraint imoveis_identificados_avistamentos_latitude_check check (
      latitude is null or latitude between -90 and 90
    ),
  longitude double precision
    constraint imoveis_identificados_avistamentos_longitude_check check (
      longitude is null or longitude between -180 and 180
    ),
  acuracia_metros numeric
    constraint imoveis_identificados_avistamentos_acuracia_check check (
      acuracia_metros is null or acuracia_metros > 0
    ),
  precisao_localizacao text not null default 'desconhecida'
    constraint imoveis_identificados_avistamentos_precisao_check check (
      precisao_localizacao in ('gps', 'mapa', 'geocodificado', 'desconhecida')
    ),
  observacao text not null default ''
    constraint imoveis_identificados_avistamentos_observacao_check check (
      char_length(observacao) <= 2000
    ),
  observacao_revisao integer not null default 1
    constraint imoveis_identificados_avistamentos_revisao_check check (
      observacao_revisao >= 1
    ),
  revisao_conflito_em timestamptz,
  classificacao_estado text not null default 'pendente'
    constraint imoveis_identificados_avistamentos_classificacao_estado_check check (
      classificacao_estado in ('pendente', 'concluida', 'indisponivel', 'nao_aplicavel')
    ),
  classificacao_id uuid,
  classificacao_em timestamptz,
  fingerprint text,
  created_at timestamptz not null default now(),
  constraint imoveis_identificados_avistamentos_classificacao_coerente_check check (
    (classificacao_estado = 'concluida')
    = (classificacao_id is not null and classificacao_em is not null and fingerprint is not null)
  )
);

create table if not exists public.imoveis_identificados_fotos (
  id uuid primary key default gen_random_uuid(),
  avistamento_id uuid not null
    references public.imoveis_identificados_avistamentos(id) on delete cascade,
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  estado text not null default 'reservada'
    constraint imoveis_identificados_fotos_estado_check check (estado in ('reservada', 'ativa')),
  caminho text not null unique,
  caminho_miniatura text not null unique,
  largura integer not null
    constraint imoveis_identificados_fotos_largura_check check (largura > 0),
  altura integer not null
    constraint imoveis_identificados_fotos_altura_check check (altura > 0),
  bytes integer not null
    constraint imoveis_identificados_fotos_bytes_check check (bytes > 0 and bytes <= 5242880),
  capturada_em timestamptz,
  reservada_em timestamptz not null default now(),
  ativada_em timestamptz,
  created_at timestamptz not null default now(),
  constraint imoveis_identificados_fotos_estado_coerente_check check (
    (estado = 'ativa') = (ativada_em is not null)
  )
);

create table if not exists public.imoveis_identificados_classificacoes (
  id uuid primary key default gen_random_uuid(),
  avistamento_id uuid not null
    references public.imoveis_identificados_avistamentos(id) on delete cascade,
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  estado text not null default 'processando'
    constraint imoveis_identificados_classificacoes_estado_check check (
      estado in ('processando', 'concluida', 'falhou', 'abandonada')
    ),
  modo text not null
    constraint imoveis_identificados_classificacoes_modo_check check (modo in ('modelo', 'reuso')),
  reusada_de_classificacao_id uuid
    references public.imoveis_identificados_classificacoes(id) on delete set null,
  observacao_revisao integer not null
    constraint imoveis_identificados_classificacoes_revisao_check check (observacao_revisao >= 1),
  fingerprint text not null,
  modelo text,
  esforco text,
  versao_catalogo integer not null
    constraint imoveis_identificados_classificacoes_versao_catalogo_check check (versao_catalogo > 0),
  versao_classificador integer not null
    constraint imoveis_identificados_classificacoes_versao_classificador_check check (
      versao_classificador > 0
    ),
  confianca_minima smallint not null
    constraint imoveis_identificados_classificacoes_confianca_minima_check check (
      confianca_minima between 0 and 100
    ),
  tipo_sugerido text
    constraint imoveis_identificados_classificacoes_tipo_check check (
      tipo_sugerido is null or tipo_sugerido in (
        'Apartamento', 'Casa', 'Casa de Condomínio', 'Kitnet/Studio', 'Sobrado',
        'Sala Comercial', 'Galpão', 'Terreno', 'Outro'
      )
    ),
  tipo_confianca smallint
    constraint imoveis_identificados_classificacoes_tipo_confianca_check check (
      tipo_confianca is null or tipo_confianca between 0 and 100
    ),
  snapshot_aplicado boolean not null default false,
  sugeridas integer not null default 0 check (sugeridas >= 0),
  aplicadas integer not null default 0 check (aplicadas >= 0),
  abaixo_do_piso integer not null default 0 check (abaixo_do_piso >= 0),
  fora_do_catalogo integer not null default 0 check (fora_do_catalogo >= 0),
  sem_evidencia integer not null default 0 check (sem_evidencia >= 0),
  ja_confirmada integer not null default 0 check (ja_confirmada >= 0),
  falha_codigo text
    constraint imoveis_identificados_classificacoes_falha_codigo_check check (
      falha_codigo is null or falha_codigo in (
        'nao-configurado', 'sem-permissao', 'sessao-expirada', 'requisicao-invalida',
        'sem-dados', 'intervencao-humana', 'historico-insuficiente', 'contexto-incompleto',
        'baixa-confianca', 'geracao-reprovada', 'protocolo-inadequado',
        'falha-carregamento-contexto', 'falha-modelo', 'limite-excedido', 'falha-ia',
        'indisponivel', 'limite-diario', 'saida-invalida'
      )
    ),
  iniciada_em timestamptz not null default now(),
  concluida_em timestamptz,
  lease_token uuid,
  lease_expira_em timestamptz,
  constraint imoveis_identificados_classificacoes_reuso_check check (
    (modo = 'reuso') = (reusada_de_classificacao_id is not null)
  ),
  constraint imoveis_identificados_classificacoes_lease_check check (
    (lease_token is null) = (lease_expira_em is null)
  ),
  constraint imoveis_identificados_classificacoes_concluida_check check (
    estado <> 'concluida' or concluida_em is not null
  ),
  constraint imoveis_identificados_classificacoes_falhou_check check (
    estado <> 'falhou' or falha_codigo is not null
  ),
  constraint imoveis_identificados_classificacoes_reuso_sem_falha_check check (
    modo <> 'reuso' or falha_codigo is null
  )
);

create table if not exists public.imoveis_identificados_etiquetas (
  id bigint generated always as identity primary key,
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  avistamento_id uuid
    references public.imoveis_identificados_avistamentos(id) on delete cascade,
  classificacao_id uuid
    references public.imoveis_identificados_classificacoes(id) on delete set null,
  user_id uuid not null references auth.users(id) on delete cascade,
  categoria text not null,
  codigo text not null,
  origem text not null
    constraint imoveis_identificados_etiquetas_origem_check check (
      origem in ('manual', 'ia-texto', 'ia-visao')
    ),
  confianca smallint
    constraint imoveis_identificados_etiquetas_confianca_check check (
      confianca is null or confianca between 0 and 100
    ),
  estado text not null default 'inferida'
    constraint imoveis_identificados_etiquetas_estado_check check (
      estado in ('inferida', 'confirmada', 'contestada', 'substituida', 'desatualizada')
    ),
  modelo text,
  versao_catalogo integer not null
    constraint imoveis_identificados_etiquetas_versao_catalogo_check check (versao_catalogo > 0),
  versao_classificador integer
    constraint imoveis_identificados_etiquetas_versao_classificador_check check (
      versao_classificador is null or versao_classificador > 0
    ),
  revisao_observacao integer
    constraint imoveis_identificados_etiquetas_revisao_check check (
      revisao_observacao is null or revisao_observacao >= 1
    ),
  observado_em timestamptz,
  confirmada_por uuid references auth.users(id) on delete set null,
  confirmada_em timestamptz,
  substituida_em timestamptz,
  substituida_por_classificacao_id uuid
    references public.imoveis_identificados_classificacoes(id),
  desatualizada_em timestamptz,
  created_at timestamptz not null default now(),
  constraint imoveis_identificados_etiquetas_confirmada_check check (
    estado <> 'confirmada' or (confirmada_por is not null and confirmada_em is not null)
  ),
  constraint imoveis_identificados_etiquetas_ia_texto_check check (
    origem <> 'ia-texto'
    or (
      confianca is not null
      and modelo is not null
      and classificacao_id is not null
      and avistamento_id is not null
      and revisao_observacao is not null
    )
  ),
  constraint imoveis_identificados_etiquetas_manual_check check (
    origem <> 'manual' or (confianca is null and modelo is null)
  ),
  constraint imoveis_identificados_etiquetas_substituida_check check (
    estado <> 'substituida'
    or (substituida_em is not null and substituida_por_classificacao_id is not null)
  ),
  constraint imoveis_identificados_etiquetas_desatualizada_check check (
    estado <> 'desatualizada' or desatualizada_em is not null
  )
);

-- FKs cíclicas entram depois que as cinco relações existem.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'imoveis_identificados_tipo_classificacao_fkey'
      and conrelid = 'public.imoveis_identificados'::regclass
  ) then
    alter table public.imoveis_identificados
      add constraint imoveis_identificados_tipo_classificacao_fkey
      foreign key (tipo_classificacao_id)
      references public.imoveis_identificados_classificacoes(id) on delete set null;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'imoveis_identificados_tipo_avistamento_fkey'
      and conrelid = 'public.imoveis_identificados'::regclass
  ) then
    alter table public.imoveis_identificados
      add constraint imoveis_identificados_tipo_avistamento_fkey
      foreign key (tipo_avistamento_id)
      references public.imoveis_identificados_avistamentos(id) on delete set null;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'imoveis_identificados_avistamento_corrente_fkey'
      and conrelid = 'public.imoveis_identificados'::regclass
  ) then
    alter table public.imoveis_identificados
      add constraint imoveis_identificados_avistamento_corrente_fkey
      foreign key (avistamento_corrente_id)
      references public.imoveis_identificados_avistamentos(id) on delete set null;
  end if;
  if not exists (
    select 1 from pg_constraint
    where conname = 'imoveis_identificados_avistamentos_classificacao_fkey'
      and conrelid = 'public.imoveis_identificados_avistamentos'::regclass
  ) then
    alter table public.imoveis_identificados_avistamentos
      add constraint imoveis_identificados_avistamentos_classificacao_fkey
      foreign key (classificacao_id)
      references public.imoveis_identificados_classificacoes(id) on delete set null;
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'imoveis_identificados_fundido_em_imovel_fkey'
      and conrelid = 'public.imoveis_identificados'::regclass
  ) then
    alter table public.imoveis_identificados
      add constraint imoveis_identificados_fundido_em_imovel_fkey
      foreign key (fundido_em_imovel_id)
      references public.imoveis_identificados(id) on delete cascade;
  end if;
end;
$$;

create index if not exists idx_imoveis_identificados_user_situacao_ultimo
  on public.imoveis_identificados (user_id, situacao, ultimo_avistamento_em desc);
create index if not exists idx_imoveis_identificados_user_cidade_bairro
  on public.imoveis_identificados (user_id, cidade_chave, bairro_chave);
create index if not exists idx_imoveis_identificados_user_coordenadas
  on public.imoveis_identificados (user_id, latitude, longitude)
  where latitude is not null;
create index if not exists idx_imoveis_identificados_user_endereco
  on public.imoveis_identificados (user_id, endereco_chave)
  where endereco_chave <> '';
create index if not exists idx_imoveis_identificados_imovel
  on public.imoveis_identificados (imovel_id)
  where imovel_id is not null;
create index if not exists idx_imoveis_identificados_avistamento_corrente
  on public.imoveis_identificados (avistamento_corrente_id);
create index if not exists idx_imoveis_identificados_fundido_destino
  on public.imoveis_identificados (fundido_em_imovel_id)
  where fundido_em_imovel_id is not null;
create index if not exists idx_imoveis_identificados_exclusao_pendente
  on public.imoveis_identificados (user_id)
  where exclusao_solicitada_em is not null;
create index if not exists idx_imoveis_identificados_promocao_pendente
  on public.imoveis_identificados (user_id)
  where situacao = 'promovendo';

create index if not exists idx_identificados_avistamentos_imovel_ordem
  on public.imoveis_identificados_avistamentos (
    imovel_identificado_id, observado_em desc, created_at desc, id desc
  );
create index if not exists idx_identificados_avistamentos_user_observado
  on public.imoveis_identificados_avistamentos (user_id, observado_em desc);
create index if not exists idx_identificados_avistamentos_pendentes
  on public.imoveis_identificados_avistamentos (user_id, classificacao_estado)
  where classificacao_estado = 'pendente';

create unique index if not exists idx_identificados_fotos_avistamento_unico
  on public.imoveis_identificados_fotos (avistamento_id);
create index if not exists idx_identificados_fotos_imovel_capturada
  on public.imoveis_identificados_fotos (imovel_identificado_id, capturada_em desc);
create index if not exists idx_identificados_fotos_reservadas
  on public.imoveis_identificados_fotos (user_id)
  where estado = 'reservada';

create unique index if not exists idx_identificados_classificacoes_processando
  on public.imoveis_identificados_classificacoes (avistamento_id)
  where estado = 'processando';
create unique index if not exists idx_identificados_classificacoes_concluida
  on public.imoveis_identificados_classificacoes (
    avistamento_id, observacao_revisao, fingerprint
  ) where estado = 'concluida';
create index if not exists idx_identificados_classificacoes_avistamento_inicio
  on public.imoveis_identificados_classificacoes (avistamento_id, iniciada_em desc);
create index if not exists idx_identificados_classificacoes_reuso
  on public.imoveis_identificados_classificacoes (imovel_identificado_id, fingerprint)
  where estado = 'concluida';
create index if not exists idx_identificados_classificacoes_user_inicio
  on public.imoveis_identificados_classificacoes (user_id, iniciada_em desc);

create unique index if not exists idx_identificados_etiquetas_avistamento_vigente
  on public.imoveis_identificados_etiquetas (avistamento_id, categoria, codigo)
  where avistamento_id is not null and estado in ('inferida', 'confirmada');
create unique index if not exists idx_identificados_etiquetas_imovel_vigente
  on public.imoveis_identificados_etiquetas (imovel_identificado_id, categoria, codigo)
  where avistamento_id is null and estado in ('inferida', 'confirmada');
create index if not exists idx_identificados_etiquetas_analiticas
  on public.imoveis_identificados_etiquetas (user_id, categoria, codigo)
  where estado in ('inferida', 'confirmada');
create index if not exists idx_identificados_etiquetas_avistamento_estado
  on public.imoveis_identificados_etiquetas (avistamento_id, estado);
create index if not exists idx_identificados_etiquetas_imovel_estado_observado
  on public.imoveis_identificados_etiquetas (
    imovel_identificado_id, estado, observado_em desc
  );
create index if not exists idx_identificados_etiquetas_classificacao
  on public.imoveis_identificados_etiquetas (classificacao_id);

-- A proteção fica ligada no mesmo arquivo da criação. As policies e os
-- grants continuam reservados integralmente ao C2b.
alter table public.imoveis_identificados enable row level security;
alter table public.imoveis_identificados_avistamentos enable row level security;
alter table public.imoveis_identificados_fotos enable row level security;
alter table public.imoveis_identificados_classificacoes enable row level security;
alter table public.imoveis_identificados_etiquetas enable row level security;

notify pgrst, 'reload schema';

-- Garimpo em Campo — C2b: somente RLS e grants explícitos.
-- Triggers, RPCs e Storage permanecem reservados aos checkpoints seguintes.

drop policy if exists "select_own_imoveis_identificados" on public.imoveis_identificados;
create policy "select_own_imoveis_identificados" on public.imoveis_identificados
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "insert_own_imoveis_identificados" on public.imoveis_identificados;
create policy "insert_own_imoveis_identificados" on public.imoveis_identificados
  for insert to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "update_own_imoveis_identificados" on public.imoveis_identificados;
create policy "update_own_imoveis_identificados" on public.imoveis_identificados
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check (
    (select auth.uid()) = user_id
    and (
      imoveis_identificados.imovel_id is null
      or exists (
        select 1
        from public.imoveis carteira
        where carteira.id = imoveis_identificados.imovel_id
          and carteira.user_id = (select auth.uid())
      )
    )
  );

drop policy if exists "select_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos;
create policy "select_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "insert_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos;
create policy "insert_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos
  for insert to authenticated
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1
      from public.imoveis_identificados pai
      where pai.id = imoveis_identificados_avistamentos.imovel_identificado_id
        and pai.user_id = (select auth.uid())
        and pai.situacao not in ('fundido', 'promovido', 'promovendo')
        and pai.exclusao_solicitada_em is null
    )
  );

drop policy if exists "update_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos;
create policy "update_own_imoveis_identificados_avistamentos"
  on public.imoveis_identificados_avistamentos
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check (
    (select auth.uid()) = user_id
    and exists (
      select 1
      from public.imoveis_identificados pai
      where pai.id = imoveis_identificados_avistamentos.imovel_identificado_id
        and pai.user_id = (select auth.uid())
    )
  );

drop policy if exists "select_own_imoveis_identificados_fotos"
  on public.imoveis_identificados_fotos;
create policy "select_own_imoveis_identificados_fotos"
  on public.imoveis_identificados_fotos
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "select_own_imoveis_identificados_classificacoes"
  on public.imoveis_identificados_classificacoes;
create policy "select_own_imoveis_identificados_classificacoes"
  on public.imoveis_identificados_classificacoes
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "select_own_imoveis_identificados_etiquetas"
  on public.imoveis_identificados_etiquetas;
create policy "select_own_imoveis_identificados_etiquetas"
  on public.imoveis_identificados_etiquetas
  for select to authenticated
  using ((select auth.uid()) = user_id);

revoke all on table
  public.imoveis_identificados,
  public.imoveis_identificados_avistamentos,
  public.imoveis_identificados_fotos,
  public.imoveis_identificados_classificacoes,
  public.imoveis_identificados_etiquetas
from public, anon, authenticated, service_role;

grant select on table public.imoveis_identificados to authenticated;
grant insert (
  user_id, logradouro, numero, unidade, bloco, edificio, bairro, cidade,
  estado, cep, ponto_referencia, endereco_chave, cidade_chave,
  bairro_chave, origem_identificacao, tipo
) on table public.imoveis_identificados to authenticated;
grant update (
  logradouro, numero, unidade, bloco, edificio, bairro, cidade,
  estado, cep, ponto_referencia, endereco_chave, cidade_chave,
  bairro_chave, origem_identificacao, ultima_investigacao_em
) on table public.imoveis_identificados to authenticated;

grant select, insert on table public.imoveis_identificados_avistamentos to authenticated;
grant update (observacao)
  on table public.imoveis_identificados_avistamentos to authenticated;

grant select on table
  public.imoveis_identificados_fotos,
  public.imoveis_identificados_classificacoes,
  public.imoveis_identificados_etiquetas
to authenticated;

grant select, insert, update, delete on table
  public.imoveis_identificados,
  public.imoveis_identificados_avistamentos,
  public.imoveis_identificados_fotos,
  public.imoveis_identificados_classificacoes,
  public.imoveis_identificados_etiquetas
to service_role;

revoke all on sequence public.imoveis_identificados_etiquetas_id_seq
  from public, anon, authenticated, service_role;
grant usage, select on sequence public.imoveis_identificados_etiquetas_id_seq
  to service_role;

notify pgrst, 'reload schema';

-- Garimpo em Campo — C2c: somente triggers e a função privada de recálculo.
-- RPCs, Storage, bucket, APIs e UI permanecem reservados aos checkpoints seguintes.
--
-- Divisão de papéis que o plano fixa e este arquivo respeita:
--   grant  = autorização (fechada no C2b)
--   CHECK  = invariante de linha (fechado no C2a)
--   trigger = derivação, bloqueio e invalidação  ← é só isto que entra aqui
--
-- Três destas funções são `security definer` por necessidade, não por
-- conveniência: elas escrevem em colunas e tabelas que o C2b deliberadamente
-- NÃO concedeu ao cliente (agregados da identidade, etiquetas). Sem isso a
-- correção de uma observação falharia com 42501 para o próprio dono do
-- registro. Precedente idêntico: private.registrar_observacao_comparavel.

-- ============================================================
-- RECÁLCULO TOTAL DOS AGREGADOS DA IDENTIDADE
--
-- Total, nunca incremental. Recontar do zero é idempotente e auto-corretivo:
-- rodar de novo conserta qualquer divergência, inclusive a que um
-- reparenteamento de fusão poderia deixar. Precedente de recálculo total em
-- vez de soma: receber_repasses_em_lote refaz max(data_recebimento).
--
-- Corrente é o avistamento de maior `observado_em` — a DATA DO EVENTO —, com
-- desempate por `created_at` e `id`. É exatamente isso que impede um
-- avistamento antigo registrado hoje de virar o corrente e mover o snapshot.
--
-- A melhor localização é a do avistamento de MENOR `acuracia_metros`: um fix
-- de ±80 m nunca apaga um de ±7 m. Acurácia desconhecida fica por último
-- (`nulls last`) e só vence quando nenhuma é conhecida; aí decide o mais
-- recente. Avistamento sem coordenada não concorre.
--
-- Só escreve quando algum valor muda, então chamar à vontade é barato e uma
-- correção de observação não suja o `updated_at` da identidade. Identidade
-- inexistente é no-op: no cascade da exclusão o pai já foi embora quando o
-- gatilho do filho roda, e o UPDATE simplesmente não casa linha nenhuma.
-- ============================================================
create or replace function private.recalcular_agregados_identificado(p_imovel_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_total integer;
  v_primeiro timestamptz;
  v_ultimo timestamptz;
  v_corrente uuid;
  v_latitude double precision;
  v_longitude double precision;
  v_acuracia numeric;
  v_precisao text;
begin
  if p_imovel_id is null then
    return;
  end if;

  select count(*), min(a.observado_em), max(a.observado_em)
    into v_total, v_primeiro, v_ultimo
    from public.imoveis_identificados_avistamentos a
   where a.imovel_identificado_id = p_imovel_id;

  select a.id
    into v_corrente
    from public.imoveis_identificados_avistamentos a
   where a.imovel_identificado_id = p_imovel_id
   order by a.observado_em desc, a.created_at desc, a.id desc
   limit 1;

  select a.latitude, a.longitude, a.acuracia_metros, a.precisao_localizacao
    into v_latitude, v_longitude, v_acuracia, v_precisao
    from public.imoveis_identificados_avistamentos a
   where a.imovel_identificado_id = p_imovel_id
     and a.latitude is not null
     and a.longitude is not null
   order by a.acuracia_metros asc nulls last,
            a.observado_em desc, a.created_at desc, a.id desc
   limit 1;

  update public.imoveis_identificados i
     set primeiro_avistamento_em = v_primeiro,
         ultimo_avistamento_em = v_ultimo,
         avistamentos_total = coalesce(v_total, 0),
         avistamento_corrente_id = v_corrente,
         latitude = v_latitude,
         longitude = v_longitude,
         acuracia_metros = v_acuracia,
         precisao_localizacao = coalesce(v_precisao, 'desconhecida')
   where i.id = p_imovel_id
     and (
       i.primeiro_avistamento_em is distinct from v_primeiro
       or i.ultimo_avistamento_em is distinct from v_ultimo
       or i.avistamentos_total is distinct from coalesce(v_total, 0)
       or i.avistamento_corrente_id is distinct from v_corrente
       or i.latitude is distinct from v_latitude
       or i.longitude is distinct from v_longitude
       or i.acuracia_metros is distinct from v_acuracia
       or i.precisao_localizacao is distinct from coalesce(v_precisao, 'desconhecida')
     );
end;
$$;

-- ============================================================
-- SINCRONIZAÇÃO DA LINHA CORRENTE
--
-- `after insert or update or delete`: o UPDATE entra na lista porque o
-- reparenteamento da fusão muda `imovel_identificado_id`, e aí os DOIS lados
-- precisam ser recalculados — a origem fica com zero avistamentos e o destino
-- herda os eventos.
-- ============================================================
create or replace function private.sincronizar_avistamentos_identidade()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    perform private.recalcular_agregados_identificado(old.imovel_identificado_id);
    return old;
  end if;

  perform private.recalcular_agregados_identificado(new.imovel_identificado_id);

  if tg_op = 'UPDATE'
     and old.imovel_identificado_id is distinct from new.imovel_identificado_id then
    perform private.recalcular_agregados_identificado(old.imovel_identificado_id);
  end if;

  return new;
end;
$$;

-- ============================================================
-- O ÚNICO `before update` DO AVISTAMENTO
--
-- Proteção, bloqueio e invalidação numa função só, de propósito: dois
-- gatilhos `before update` na mesma tabela disparariam por ordem de NOME, e
-- correção que depende de ordem alfabética não é correção. Uma função tem
-- ordem interna garantida por construção.
--
-- A invalidação escreve em outra tabela daqui mesmo, e não num `after`
-- separado, porque um `after` teria de REDESCOBRIR "a observação mudou?"
-- comparando OLD/NEW outra vez — a mesma lógica em dois lugares, que é
-- justamente a fragilidade que se quer eliminar. O rollback continua atômico
-- porque tudo roda na transação do próprio UPDATE.
-- ============================================================
create or replace function private.proteger_avistamento()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pai public.imoveis_identificados;
  v_destino public.imoveis_identificados;
  v_observacao_mudou boolean;
  v_tem_confirmada boolean;
begin
  -- 1. O avistamento é evento: quando e onde são imutáveis.
  if new.id is distinct from old.id
     or new.user_id is distinct from old.user_id
     or new.observado_em is distinct from old.observado_em
     or new.latitude is distinct from old.latitude
     or new.longitude is distinct from old.longitude
     or new.acuracia_metros is distinct from old.acuracia_metros
     or new.precisao_localizacao is distinct from old.precisao_localizacao
     or new.created_at is distinct from old.created_at then
    raise exception
      'Avistamento é evento histórico: data, localização e autoria são imutáveis. Só a observação pode ser corrigida.'
      using errcode = '42501';
  end if;

  select * into v_pai
    from public.imoveis_identificados
   where id = old.imovel_identificado_id;

  if new.imovel_identificado_id is distinct from old.imovel_identificado_id then
    -- 2. Reparenteamento existe só para a fusão, e a autorização é a LÁPIDE:
    --    a origem precisa já estar `fundido` apontando exatamente o destino.
    --    Condição de DADO, não de sessão — fica no banco para sempre.
    select * into v_destino
      from public.imoveis_identificados
     where id = new.imovel_identificado_id;

    if v_pai.id is null
       or v_destino.id is null
       or v_pai.situacao is distinct from 'fundido'
       or v_pai.fundido_em_imovel_id is distinct from new.imovel_identificado_id
       or v_pai.user_id is distinct from v_destino.user_id
       or v_destino.user_id is distinct from new.user_id then
      raise exception
        'Avistamento só troca de imóvel pela fusão controlada, depois que a origem vira lápide apontando o destino.'
        using errcode = '42501';
    end if;

    if v_pai.exclusao_solicitada_em is not null
       or v_destino.exclusao_solicitada_em is not null then
      raise exception 'Registro com exclusão em andamento não participa de fusão.'
        using errcode = '42501';
    end if;
  elsif v_pai.exclusao_solicitada_em is not null then
    -- 3. Exclusão em andamento congela o avistamento: retomável, não mutável.
    raise exception
      'Registro com exclusão em andamento: o avistamento não aceita alteração até a exclusão terminar ou ser cancelada.'
      using errcode = '42501';
  end if;

  -- 4. A revisão é do gatilho, não do chamador. Sobrescrever o que veio de
  --    fora é o padrão de proteger_status_history_imovel, que troca o `userId`
  --    do navegador pelo `auth.uid()` real.
  v_observacao_mudou := new.observacao is distinct from old.observacao;
  new.observacao_revisao :=
    old.observacao_revisao + (case when v_observacao_mudou then 1 else 0 end);

  if not v_observacao_mudou then
    -- `revisao_conflito_em` fica como veio: quem revisa o conflito precisa
    -- poder limpá-lo sem mexer no texto.
    return new;
  end if;

  -- 5. Texto novo invalida a inferência que se apoiava no texto velho, na
  --    MESMA transação. Nunca existe a janela "texto novo + etiqueta antiga
  --    apresentada como atual".
  new.classificacao_estado := 'pendente';
  new.classificacao_id := null;
  new.classificacao_em := null;
  new.fingerprint := null;

  -- `desatualizada` e não `substituida`: fatos diferentes. Substituída é
  -- "outra execução a trocou"; desatualizada é "o texto que a embasava não
  -- existe mais". A linha CONTINUA na tabela — o histórico não encolhe.
  update public.imoveis_identificados_etiquetas
     set estado = 'desatualizada',
         desatualizada_em = now()
   where avistamento_id = old.id
     and estado = 'inferida';

  -- Confirmação humana NÃO é revogada: confirmar é afirmação sobre o mundo,
  -- não sobre o texto. Mas se o texto corrigido contradisser a confirmação, o
  -- sistema não tem como decidir — então avisa e deixa o humano resolver.
  select exists (
    select 1
      from public.imoveis_identificados_etiquetas
     where avistamento_id = old.id
       and estado = 'confirmada'
  ) into v_tem_confirmada;

  if v_tem_confirmada then
    new.revisao_conflito_em := now();
  end if;

  -- 6. Inferência de tipo cuja evidência desapareceu para de ser afirmada.
  --    Não é importar o passado para o presente: é parar de apresentar como
  --    atual algo que perdeu a base. Manual e confirmado ficam intactos.
  update public.imoveis_identificados i
     set tipo = null,
         tipo_origem = null,
         tipo_confianca = null,
         tipo_estado = null,
         tipo_definido_em = null,
         tipo_classificacao_id = null,
         tipo_avistamento_id = null,
         tipo_confirmado_por = null,
         tipo_confirmado_em = null
   where i.id = old.imovel_identificado_id
     and i.tipo_avistamento_id = old.id
     and i.tipo_origem = 'ia-texto'
     and i.tipo_estado = 'inferido';

  return new;
end;
$$;

-- ============================================================
-- O `before update` DA IDENTIDADE — só derivação e bloqueio
--
-- Assimetria deliberada em relação ao avistamento: ali existe gatilho de
-- IMUTABILIDADE porque a tabela é log append-only, e é onde o projeto sempre
-- põe gatilho (proteger_snapshot_repasse, proteger_status_history_imovel).
-- A identidade é linha corrente mutável: não há garantia de append-only a
-- defender, então a autorização fica inteira no grant de coluna do C2b e este
-- gatilho NÃO policia escrita — ele deriva. Policiar aqui obrigaria a
-- inventar "contextos de exceção" que cada RPC legítima teria de satisfazer,
-- que é onde esse tipo de desenho costuma falhar.
-- ============================================================
create or replace function private.proteger_identificado()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  -- O próprio flag (retomar/cancelar) e as colunas que o recálculo deriva.
  -- Comparar o resto por jsonb em vez de listar coluna por coluna mantém a
  -- regra correta quando uma coluna nova nascer: o padrão é BLOQUEAR.
  v_livres text[] := array[
    'exclusao_solicitada_em',
    'primeiro_avistamento_em', 'ultimo_avistamento_em', 'avistamentos_total',
    'avistamento_corrente_id', 'latitude', 'longitude', 'acuracia_metros',
    'precisao_localizacao', 'updated_at'
  ];
begin
  -- 1. Exclusão em andamento: retomável, não mutável.
  if old.exclusao_solicitada_em is not null
     and (to_jsonb(new) - v_livres) is distinct from (to_jsonb(old) - v_livres) then
    raise exception
      'Registro com exclusão em andamento: retome ou cancele a exclusão antes de alterar qualquer campo.'
      using errcode = '42501';
  end if;

  -- 2. A data da investigação é do servidor, não do navegador. A coluna está
  --    no grant para o fluxo poder marcá-la, mas o instante é sempre `now()` —
  --    mesmo padrão de proteger_status_history_imovel.
  if new.ultima_investigacao_em is distinct from old.ultima_investigacao_em then
    new.ultima_investigacao_em := now();
  end if;

  return new;
end;
$$;

-- ============================================================
-- TIPO DECLARADO NO CADASTRO
--
-- `before insert`, e sem nenhuma heurística para "descobrir" quem escreveu:
-- `concluir_classificacao` NUNCA insere identidade, então tipo presente num
-- INSERT é, por construção, declaração humana. As outras duas portas do tipo
-- (definir_tipo_manual e concluir_classificacao) são RPCs e pertencem aos
-- checkpoints seguintes.
-- ============================================================
create or replace function private.tipo_manual_no_cadastro()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.tipo is null then
    -- Sem tipo não há proveniência a guardar; o que vier é descartado.
    new.tipo_origem := null;
    new.tipo_estado := null;
    new.tipo_definido_em := null;
  else
    new.tipo_origem := 'manual';
    new.tipo_estado := 'declarado';
    new.tipo_definido_em := now();
  end if;

  -- Proveniência de IA não nasce num cadastro, em nenhuma hipótese.
  new.tipo_confianca := null;
  new.tipo_classificacao_id := null;
  new.tipo_avistamento_id := null;
  new.tipo_confirmado_por := null;
  new.tipo_confirmado_em := null;

  return new;
end;
$$;

-- ------------------------------------------------------------
-- Ligação dos gatilhos
-- ------------------------------------------------------------
drop trigger if exists trg_identificados_tipo_manual on public.imoveis_identificados;
create trigger trg_identificados_tipo_manual
  before insert on public.imoveis_identificados
  for each row execute function private.tipo_manual_no_cadastro();

drop trigger if exists trg_identificados_proteger on public.imoveis_identificados;
create trigger trg_identificados_proteger
  before update on public.imoveis_identificados
  for each row execute function private.proteger_identificado();

drop trigger if exists trg_identificados_updated_at on public.imoveis_identificados;
create trigger trg_identificados_updated_at
  before update on public.imoveis_identificados
  for each row execute function public.set_updated_at();

drop trigger if exists trg_identificados_avistamentos_proteger
  on public.imoveis_identificados_avistamentos;
create trigger trg_identificados_avistamentos_proteger
  before update on public.imoveis_identificados_avistamentos
  for each row execute function private.proteger_avistamento();

drop trigger if exists trg_identificados_avistamentos_sincronizar
  on public.imoveis_identificados_avistamentos;
create trigger trg_identificados_avistamentos_sincronizar
  after insert or update or delete on public.imoveis_identificados_avistamentos
  for each row execute function private.sincronizar_avistamentos_identidade();

-- ------------------------------------------------------------
-- Nenhuma destas funções é RPC. O schema `private` continua sem USAGE para
-- `anon`/`authenticated`, e o PostgREST não as expõe.
-- ------------------------------------------------------------
revoke all on function private.recalcular_agregados_identificado(uuid)
  from public, anon, authenticated, service_role;
revoke all on function private.sincronizar_avistamentos_identidade()
  from public, anon, authenticated, service_role;
revoke all on function private.proteger_avistamento()
  from public, anon, authenticated, service_role;
revoke all on function private.proteger_identificado()
  from public, anon, authenticated, service_role;
revoke all on function private.tipo_manual_no_cadastro()
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';

-- Garimpo em Campo — C2d: somente as três RPCs de classificação do modelo Servidor.
-- RPCs do navegador, exclusão, Storage, bucket, API HTTP e UI permanecem
-- reservados aos checkpoints seguintes.
--
-- MODELO DE IDENTIDADE — Servidor (as três usam, nenhuma mistura):
--   `p_user_id` explícito, descoberto por auth.getUser() sobre o Bearer na rota.
--   Nunca do corpo da requisição. Se houver JWT na conexão, ele tem de ser o
--   mesmo usuário. E o registro alvo precisa pertencer a `p_user_id`, senão o
--   erro é INDISTINGUÍVEL de "não existe" — nem a existência do registro de
--   outra conta é revelada. Precedente: registrar_comparavel_mercado, que usa
--   auth.uid() e só cai para o user_id do payload quando é service_role.
--
-- `concluir` jamais pode virar `authenticated`: ela grava origem='ia-texto'
-- com modelo e confiança. Com o lease_token em mãos, o navegador forjaria
-- proveniência de IA. Daí as três serem service_role.
--
-- SEPARAÇÃO DE ESTADOS: `processando` pertence à EXECUÇÃO. O avistamento não
-- tem esse estado e continua `pendente` durante a chamada — a bicondicional
-- criada no C2a (concluida ⇔ os três campos preenchidos) é respeitada, e
-- "está sendo classificado agora?" é derivado por `exists` na execução.

-- ============================================================
-- INICIAR — claim atômico, lease e decisão de reuso
--
-- O claim é forte porque o BANCO recusa o problema: os dois únicos parciais
-- do C2a (`where estado='processando'` e
-- `(avistamento_id, observacao_revisao, fingerprint) where estado='concluida'`)
-- não deixam janela entre "checa" e "escreve". O advisory lock existe para
-- transformar a colisão em RESPOSTA LIMPA em vez de erro de constraint.
--
-- Lease de 2 minutos, não 10: a chamada leva ~2 s, e lease longo travaria
-- reclassificação legítima depois de um crash.
-- ============================================================
create or replace function public.iniciar_classificacao(
  p_user_id uuid,
  p_avistamento_id uuid,
  p_fingerprint text,
  p_modelo text,
  p_esforco text,
  p_versao_catalogo integer,
  p_versao_classificador integer,
  p_confianca_minima smallint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_avistamento public.imoveis_identificados_avistamentos;
  v_exclusao timestamptz;
  v_concluida uuid;
  v_ocupada uuid;
  v_reuso uuid;
  v_modo text;
  v_lease uuid;
  v_run uuid;
begin
  if p_user_id is null then
    raise exception 'Usuário do servidor obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário do servidor divergente da sessão.' using errcode = '42501';
  end if;
  if p_avistamento_id is null or coalesce(trim(p_fingerprint), '') = ''
     or coalesce(trim(p_modelo), '') = ''
     or p_versao_catalogo is null or p_versao_classificador is null
     or p_confianca_minima is null then
    raise exception 'Dados de classificação incompletos.' using errcode = '22023';
  end if;

  -- Serializa a decisão por avistamento. Avistamentos diferentes do mesmo
  -- imóvel seguem em paralelo, o que é correto.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('classificar:' || p_user_id::text || ':' || p_avistamento_id::text, 0)
  );

  select a.* into v_avistamento
    from public.imoveis_identificados_avistamentos a
   where a.id = p_avistamento_id
     and a.user_id = p_user_id;

  -- Posse cruzada e inexistência caem no MESMO erro, de propósito.
  if v_avistamento.id is null then
    raise exception 'Avistamento não encontrado.' using errcode = 'P0002';
  end if;

  select i.exclusao_solicitada_em into v_exclusao
    from public.imoveis_identificados i
   where i.id = v_avistamento.imovel_identificado_id;

  if v_exclusao is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- Idempotência: mesma entrada, na revisão vigente, nunca roda duas vezes.
  select c.id into v_concluida
    from public.imoveis_identificados_classificacoes c
   where c.avistamento_id = p_avistamento_id
     and c.observacao_revisao = v_avistamento.observacao_revisao
     and c.fingerprint = p_fingerprint
     and c.estado = 'concluida'
   limit 1;

  if v_concluida is not null then
    return jsonb_build_object('ok', true, 'repetida', true, 'run_id', v_concluida);
  end if;

  -- Lease vencido é execução abandonada: libera o claim sem perder o evento.
  update public.imoveis_identificados_classificacoes c
     set estado = 'abandonada',
         lease_token = null,
         lease_expira_em = null
   where c.avistamento_id = p_avistamento_id
     and c.estado = 'processando'
     and c.lease_expira_em <= now();

  select c.id into v_ocupada
    from public.imoveis_identificados_classificacoes c
   where c.avistamento_id = p_avistamento_id
     and c.estado = 'processando'
   limit 1;

  if v_ocupada is not null then
    return jsonb_build_object('ok', false, 'ocupado', true, 'run_id', v_ocupada);
  end if;

  -- Reuso: mesmo fingerprint já concluído no MESMO imóvel — seja em outro
  -- avistamento, seja numa revisão anterior deste. Economiza token, nunca
  -- evento: o run de reuso é real e gera as próprias etiquetas.
  select c.id into v_reuso
    from public.imoveis_identificados_classificacoes c
   where c.user_id = p_user_id
     and c.imovel_identificado_id = v_avistamento.imovel_identificado_id
     and c.fingerprint = p_fingerprint
     and c.estado = 'concluida'
   order by c.concluida_em desc nulls last, c.iniciada_em desc
   limit 1;

  v_modo := case when v_reuso is null then 'modelo' else 'reuso' end;
  v_lease := gen_random_uuid();

  insert into public.imoveis_identificados_classificacoes (
    avistamento_id, imovel_identificado_id, user_id, estado, modo,
    reusada_de_classificacao_id, observacao_revisao, fingerprint, modelo, esforco,
    versao_catalogo, versao_classificador, confianca_minima,
    lease_token, lease_expira_em
  ) values (
    p_avistamento_id, v_avistamento.imovel_identificado_id, p_user_id, 'processando', v_modo,
    v_reuso, v_avistamento.observacao_revisao, p_fingerprint, p_modelo,
    nullif(trim(coalesce(p_esforco, '')), ''),
    p_versao_catalogo, p_versao_classificador, p_confianca_minima,
    v_lease, now() + interval '2 minutes'
  )
  returning id into v_run;

  return jsonb_build_object(
    'ok', true,
    'repetida', false,
    'ocupado', false,
    'run_id', v_run,
    'lease_token', v_lease,
    'modo', v_modo,
    'reusada_de', v_reuso
  );
end;
$$;

-- ============================================================
-- CONCLUIR — uma função, uma transação, tudo ou nada
--
-- Persiste num só ato: supersessão das etiquetas que a execução nova não
-- reafirmou, inserção das novas, contadores, estado do avistamento, snapshot
-- de tipo e fecho da execução. Uma chamada de função em Postgres É uma
-- transação: falha em qualquer ponto faz rollback integral, e não existe
-- "etiquetas gravadas com execução ainda processando".
--
-- O cliente não decide reuso nem proveniência: o `modo` já está na linha da
-- execução, e origem/estado/modelo/versões/revisão saem do run e do
-- avistamento — nunca do payload. No ramo de reuso o payload é IGNORADO e as
-- etiquetas são copiadas por `insert ... select` dentro do SQL.
-- ============================================================
create or replace function public.concluir_classificacao(
  p_user_id uuid,
  p_run_id uuid,
  p_lease_token uuid,
  p_tipo_sugerido text,
  p_tipo_confianca smallint,
  p_etiquetas jsonb,
  p_contadores jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_run public.imoveis_identificados_classificacoes;
  v_avistamento public.imoveis_identificados_avistamentos;
  v_identidade public.imoveis_identificados;
  v_etiquetas jsonb;
  v_tipo text;
  v_tipo_confianca smallint;
  v_corrente boolean;
  v_aplica_tipo boolean;
  v_ja_confirmada integer := 0;
  v_reafirmadas integer := 0;
  v_inseridas integer := 0;
begin
  if p_user_id is null then
    raise exception 'Usuário do servidor obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário do servidor divergente da sessão.' using errcode = '42501';
  end if;

  select c.* into v_run
    from public.imoveis_identificados_classificacoes c
   where c.id = p_run_id
     and c.user_id = p_user_id
   for update;

  if v_run.id is null then
    raise exception 'Execução de classificação não encontrada.' using errcode = 'P0002';
  end if;

  -- Idempotência do fecho: concluir de novo não duplica etiqueta nem contador.
  if v_run.estado = 'concluida' then
    return jsonb_build_object('ok', true, 'repetida', true, 'run_id', v_run.id);
  end if;

  if v_run.estado <> 'processando'
     or v_run.lease_token is null
     or v_run.lease_token <> p_lease_token
     or v_run.lease_expira_em <= now() then
    return jsonb_build_object('ok', false, 'codigo', 'lease_invalido');
  end if;

  select a.* into v_avistamento
    from public.imoveis_identificados_avistamentos a
   where a.id = v_run.avistamento_id;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_run.imovel_identificado_id
   for update;

  -- Exclusão iniciada depois do claim: não conclui, não toca o avistamento.
  if v_identidade.exclusao_solicitada_em is not null then
    update public.imoveis_identificados_classificacoes
       set estado = 'abandonada', lease_token = null, lease_expira_em = null
     where id = v_run.id;
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- A observação foi corrigida durante a chamada: o gatilho do C2c já subiu a
  -- revisão e devolveu o avistamento a `pendente`. Este resultado é de um
  -- texto que não existe mais.
  if v_avistamento.observacao_revisao <> v_run.observacao_revisao then
    update public.imoveis_identificados_classificacoes
       set estado = 'abandonada', lease_token = null, lease_expira_em = null
     where id = v_run.id;
    return jsonb_build_object('ok', false, 'codigo', 'revisao_desatualizada');
  end if;

  if v_run.modo = 'reuso' then
    -- Payload ignorado: copia o que a execução de origem ainda afirma.
    -- `estado` sempre 'inferida' — confirmação humana NUNCA é copiada.
    select coalesce(jsonb_agg(jsonb_build_object(
             'categoria', e.categoria,
             'codigo', e.codigo,
             'confianca', e.confianca,
             'modelo', e.modelo,
             'versao_classificador', e.versao_classificador
           )), '[]'::jsonb)
      into v_etiquetas
      from public.imoveis_identificados_etiquetas e
     where e.classificacao_id = v_run.reusada_de_classificacao_id
       and e.estado in ('inferida', 'confirmada');

    select o.tipo_sugerido, o.tipo_confianca
      into v_tipo, v_tipo_confianca
      from public.imoveis_identificados_classificacoes o
     where o.id = v_run.reusada_de_classificacao_id;
  else
    select coalesce(jsonb_agg(jsonb_build_object(
             'categoria', x.categoria,
             'codigo', x.codigo,
             'confianca', x.confianca,
             'modelo', v_run.modelo,
             'versao_classificador', v_run.versao_classificador
           )), '[]'::jsonb)
      into v_etiquetas
      from jsonb_to_recordset(coalesce(p_etiquetas, '[]'::jsonb))
           as x(categoria text, codigo text, confianca smallint)
     where coalesce(trim(x.categoria), '') <> ''
       and coalesce(trim(x.codigo), '') <> ''
       and x.confianca is not null;

    v_tipo := nullif(trim(coalesce(p_tipo_sugerido, '')), '');
    v_tipo_confianca := p_tipo_confianca;
  end if;

  -- Quantas do resultado já têm assinatura humana: não são tocadas.
  select count(*) into v_ja_confirmada
    from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
   where exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = x.categoria
        and e.codigo = x.codigo
        and e.estado = 'confirmada'
   );

  -- Supersessão: só o que esta execução NÃO reafirmou sai de vigente. O que
  -- ela reafirmou fica na linha antiga (não duplica), e a confirmada nunca é
  -- rebaixada. A linha substituída CONTINUA na tabela — histórico não encolhe.
  update public.imoveis_identificados_etiquetas e
     set estado = 'substituida',
         substituida_em = now(),
         substituida_por_classificacao_id = v_run.id
   where e.avistamento_id = v_run.avistamento_id
     and e.estado = 'inferida'
     and not exists (
       select 1 from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
        where x.categoria = e.categoria and x.codigo = e.codigo
     );

  select count(*) into v_reafirmadas
    from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
   where exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = x.categoria
        and e.codigo = x.codigo
        and e.estado = 'inferida'
   );

  with desejadas as (
    select distinct on (x.categoria, x.codigo)
           x.categoria, x.codigo, x.confianca, x.modelo, x.versao_classificador
      from jsonb_to_recordset(v_etiquetas)
           as x(categoria text, codigo text, confianca smallint,
                modelo text, versao_classificador integer)
     order by x.categoria, x.codigo, x.confianca desc nulls last
  )
  insert into public.imoveis_identificados_etiquetas (
    imovel_identificado_id, avistamento_id, classificacao_id, user_id,
    categoria, codigo, origem, confianca, estado, modelo,
    versao_catalogo, versao_classificador, revisao_observacao, observado_em
  )
  select v_run.imovel_identificado_id, v_run.avistamento_id, v_run.id, p_user_id,
         d.categoria, d.codigo, 'ia-texto', d.confianca, 'inferida', d.modelo,
         v_run.versao_catalogo, d.versao_classificador,
         v_run.observacao_revisao, v_avistamento.observado_em
    from desejadas d
   where not exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = d.categoria
        and e.codigo = d.codigo
        and e.estado in ('inferida', 'confirmada')
   );
  get diagnostics v_inseridas = row_count;

  -- O avistamento fecha com os quatro campos juntos: a bicondicional do C2a
  -- não admite meio estado.
  update public.imoveis_identificados_avistamentos a
     set classificacao_estado = 'concluida',
         classificacao_id = v_run.id,
         classificacao_em = now(),
         fingerprint = v_run.fingerprint
   where a.id = v_run.avistamento_id;

  -- SNAPSHOT TEMPORAL: reprocessar o passado não reescreve o presente.
  -- Só a execução do avistamento CORRENTE está autorizada a mover o snapshot.
  v_corrente := v_identidade.avistamento_corrente_id is not null
                and v_identidade.avistamento_corrente_id = v_run.avistamento_id;

  -- Tipo só pelas regras canônicas: manual e confirmado vencem inferência
  -- posterior, e sugestão nula não apaga tipo conhecido. A confiança é
  -- obrigatória porque o CHECK de `ia-texto` exige proveniência completa.
  v_aplica_tipo := v_corrente
                   and v_tipo is not null
                   and v_tipo_confianca is not null
                   and coalesce(v_identidade.tipo_origem, '') <> 'manual'
                   and coalesce(v_identidade.tipo_estado, '') <> 'confirmado';

  if v_aplica_tipo then
    update public.imoveis_identificados i
       set tipo = v_tipo,
           tipo_origem = 'ia-texto',
           tipo_confianca = v_tipo_confianca,
           tipo_estado = 'inferido',
           tipo_definido_em = now(),
           tipo_classificacao_id = v_run.id,
           tipo_avistamento_id = v_run.avistamento_id,
           tipo_confirmado_por = null,
           tipo_confirmado_em = null
     where i.id = v_run.imovel_identificado_id;
  end if;

  update public.imoveis_identificados_classificacoes c
     set estado = 'concluida',
         concluida_em = now(),
         lease_token = null,
         lease_expira_em = null,
         tipo_sugerido = v_tipo,
         tipo_confianca = v_tipo_confianca,
         snapshot_aplicado = v_corrente,
         sugeridas = greatest(
           coalesce((p_contadores->>'sugeridas')::integer, 0),
           v_inseridas + v_reafirmadas + v_ja_confirmada
         ),
         aplicadas = v_inseridas + v_reafirmadas,
         abaixo_do_piso = coalesce((p_contadores->>'abaixo_do_piso')::integer, 0),
         fora_do_catalogo = coalesce((p_contadores->>'fora_do_catalogo')::integer, 0),
         sem_evidencia = coalesce((p_contadores->>'sem_evidencia')::integer, 0),
         ja_confirmada = v_ja_confirmada
   where c.id = v_run.id;

  return jsonb_build_object(
    'ok', true,
    'repetida', false,
    'run_id', v_run.id,
    'modo', v_run.modo,
    'aplicadas', v_inseridas + v_reafirmadas,
    'inseridas', v_inseridas,
    'reafirmadas', v_reafirmadas,
    'ja_confirmada', v_ja_confirmada,
    'snapshot_aplicado', v_corrente,
    'tipo_aplicado', v_aplica_tipo
  );
end;
$$;

-- ============================================================
-- FALHAR — lista fechada, e o avistamento volta a um estado de produto
--
-- IA indisponível não é erro do usuário: a execução guarda o motivo
-- classificado e o avistamento fica `indisponivel` (ambiente/permissão não
-- liberam) ou `pendente` (transitório, vale tentar de novo). Em dev e Preview
-- esse é o caminho CORRETO, não uma falha a consertar.
-- ============================================================
create or replace function public.falhar_classificacao(
  p_user_id uuid,
  p_run_id uuid,
  p_lease_token uuid,
  p_falha_codigo text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_run public.imoveis_identificados_classificacoes;
  v_codigo text;
  v_estado_avistamento text;
begin
  if p_user_id is null then
    raise exception 'Usuário do servidor obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário do servidor divergente da sessão.' using errcode = '42501';
  end if;

  select c.* into v_run
    from public.imoveis_identificados_classificacoes c
   where c.id = p_run_id
     and c.user_id = p_user_id
   for update;

  if v_run.id is null then
    raise exception 'Execução de classificação não encontrada.' using errcode = 'P0002';
  end if;

  if v_run.estado = 'falhou' then
    return jsonb_build_object('ok', true, 'repetida', true, 'run_id', v_run.id);
  end if;

  if v_run.estado <> 'processando'
     or v_run.lease_token is null
     or v_run.lease_token <> p_lease_token
     or v_run.lease_expira_em <= now() then
    return jsonb_build_object('ok', false, 'codigo', 'lease_invalido');
  end if;

  -- Lista fechada, no molde de concluir_mercado_monitorado: mensagem, URL,
  -- token e stack jamais são persistidos. Código desconhecido cai em
  -- 'falha-ia' em vez de vazar texto livre.
  v_codigo := case
    when p_falha_codigo in (
      'nao-configurado', 'sem-permissao', 'sessao-expirada', 'requisicao-invalida',
      'sem-dados', 'intervencao-humana', 'historico-insuficiente', 'contexto-incompleto',
      'baixa-confianca', 'geracao-reprovada', 'protocolo-inadequado',
      'falha-carregamento-contexto', 'falha-modelo', 'limite-excedido', 'falha-ia',
      'indisponivel', 'limite-diario', 'saida-invalida'
    ) then p_falha_codigo
    else 'falha-ia'
  end;

  -- Ambiente/permissão não liberam: o produto diz "classificação
  -- indisponível". O resto é transitório e volta para a fila.
  v_estado_avistamento := case
    when v_codigo in (
      'nao-configurado', 'sem-permissao', 'indisponivel', 'limite-diario', 'limite-excedido'
    ) then 'indisponivel'
    else 'pendente'
  end;

  update public.imoveis_identificados_classificacoes c
     set estado = 'falhou',
         falha_codigo = v_codigo,
         concluida_em = now(),
         lease_token = null,
         lease_expira_em = null,
         snapshot_aplicado = false
   where c.id = v_run.id;

  -- Os três campos da bicondicional seguem nulos: falha não produz
  -- classificação, e o avistamento nunca fica meio concluído.
  update public.imoveis_identificados_avistamentos a
     set classificacao_estado = v_estado_avistamento,
         classificacao_id = null,
         classificacao_em = null,
         fingerprint = null
   where a.id = v_run.avistamento_id;

  return jsonb_build_object(
    'ok', true,
    'repetida', false,
    'run_id', v_run.id,
    'falha_codigo', v_codigo,
    'estado_avistamento', v_estado_avistamento
  );
end;
$$;

-- ------------------------------------------------------------
-- Só o servidor alcança as três. `authenticated` não recebe execute em
-- nenhuma: é o que impede o navegador de pegar um lease e concluir com
-- etiquetas fabricadas.
-- ------------------------------------------------------------
revoke all on function public.iniciar_classificacao(
  uuid, uuid, text, text, text, integer, integer, smallint
) from public, anon, authenticated, service_role;
revoke all on function public.concluir_classificacao(
  uuid, uuid, uuid, text, smallint, jsonb, jsonb
) from public, anon, authenticated, service_role;
revoke all on function public.falhar_classificacao(
  uuid, uuid, uuid, text
) from public, anon, authenticated, service_role;

grant execute on function public.iniciar_classificacao(
  uuid, uuid, text, text, text, integer, integer, smallint
) to service_role;
grant execute on function public.concluir_classificacao(
  uuid, uuid, uuid, text, smallint, jsonb, jsonb
) to service_role;
grant execute on function public.falhar_classificacao(
  uuid, uuid, uuid, text
) to service_role;

notify pgrst, 'reload schema';

-- Garimpo em Campo — C2e: somente as dez RPCs do modelo Navegador.
-- RPCs de exclusão do modelo Servidor, bucket, policies de Storage, rota HTTP,
-- fronteira lib/prospeccao.ts, APIs e UI permanecem reservados ao C2f em diante.
--
-- MODELO DE IDENTIDADE — Navegador (as dez usam, nenhuma mistura):
--   identidade por `(select auth.uid())`. NENHUMA recebe `p_user_id` — isso é do
--   modelo Servidor do C2d, e os dois modelos não se encontram em função alguma.
--   `grant execute` só para `authenticated`.
--
-- Todas são `security definer` por necessidade: escrevem em colunas e tabelas
-- que o C2b deliberadamente NÃO concedeu ao cliente — `..._fotos` e
-- `..._etiquetas` são `select` apenas, e na identidade o cliente não alcança
-- `situacao`, `imovel_id`, `fundido_*`, `exclusao_solicitada_em` nem a
-- proveniência de tipo. Como o definer passa por cima da RLS, CADA uma valida
-- a posse explicitamente por `auth.uid()`, e posse cruzada devolve o MESMO erro
-- de inexistência — nem a existência do registro alheio é revelada.
--
-- REGRA GLOBAL: toda operação mutável recusa enquanto
-- `exclusao_solicitada_em` estiver preenchido. A única exceção é o próprio
-- cancelamento da exclusão, que existe justamente para sair desse estado.

-- ============================================================
-- RESERVAR FOTO — a linha nasce ANTES do objeto, e é ela que gera o caminho
--
-- Inverter a ordem é o que torna impossível objeto órfão: se o processo morrer
-- no upload, a linha `reservada` já existe e o objeto continua descobrível.
-- E o caminho é gerado AQUI, nunca aceito do browser — é o que a policy de
-- insert do bucket vai exigir (C2f), e é o que torna caminho forjado
-- impossível em vez de apenas improvável.
-- ============================================================
create or replace function public.reservar_foto_avistamento(
  p_avistamento_id uuid,
  p_largura integer,
  p_altura integer,
  p_bytes integer
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_avistamento public.imoveis_identificados_avistamentos;
  v_identidade public.imoveis_identificados;
  v_foto public.imoveis_identificados_fotos;
  v_base text;
  v_uuid text;
  v_id uuid;
  v_caminho text;
  v_miniatura text;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_largura is null or p_largura <= 0
     or p_altura is null or p_altura <= 0
     or p_bytes is null or p_bytes <= 0 then
    raise exception 'Dimensões e tamanho da foto obrigatórios.' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('reservar-foto:' || p_avistamento_id::text, 0)
  );

  select a.* into v_avistamento
    from public.imoveis_identificados_avistamentos a
   where a.id = p_avistamento_id
     and a.user_id = v_user;

  if v_avistamento.id is null then
    raise exception 'Avistamento não encontrado.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_avistamento.imovel_identificado_id;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;

  -- Idempotente: a reserva aberta daquele avistamento é devolvida como está,
  -- com os MESMOS caminhos. Retry sobe o que falta e chama finalizar de novo.
  select f.* into v_foto
    from public.imoveis_identificados_fotos f
   where f.avistamento_id = p_avistamento_id;

  if v_foto.id is not null then
    if v_foto.estado = 'reservada' then
      return jsonb_build_object(
        'ok', true, 'repetida', true,
        'foto_id', v_foto.id,
        'caminho', v_foto.caminho,
        'caminho_miniatura', v_foto.caminho_miniatura
      );
    end if;
    -- Uma foto por avistamento é garantia do índice único do C2a. Trocar a
    -- foto é remover a atual pelo fluxo de exclusão e reservar outra — em
    -- sistema longitudinal, substituir evidência é ato deliberado.
    return jsonb_build_object('ok', false, 'codigo', 'foto_ja_ativa', 'foto_id', v_foto.id);
  end if;

  v_uuid := gen_random_uuid()::text;
  v_base := v_user::text || '/' || v_avistamento.imovel_identificado_id::text
            || '/' || p_avistamento_id::text || '/' || v_uuid;
  v_caminho := v_base || '.jpg';
  v_miniatura := v_base || '_thumb.jpg';

  insert into public.imoveis_identificados_fotos (
    avistamento_id, imovel_identificado_id, user_id, estado,
    caminho, caminho_miniatura, largura, altura, bytes, capturada_em
  ) values (
    p_avistamento_id, v_avistamento.imovel_identificado_id, v_user, 'reservada',
    v_caminho, v_miniatura, p_largura, p_altura, p_bytes, v_avistamento.observado_em
  )
  returning id into v_id;

  return jsonb_build_object(
    'ok', true, 'repetida', false,
    'foto_id', v_id, 'caminho', v_caminho, 'caminho_miniatura', v_miniatura
  );
end;
$$;

-- ============================================================
-- FINALIZAR FOTO — ativa só com PROVA, nunca por confiança no browser
--
-- Lê `storage.objects` e exige os DOIS caminhos exatos daquela reserva. Em
-- qualquer recusa a linha permanece `reservada`: estado recuperável, e o
-- objeto que já subiu continua descoberto pela linha.
--
-- Nunca escreve nem apaga objeto: só LÊ o catálogo do Storage.
-- ============================================================
create or replace function public.finalizar_foto_avistamento(p_foto_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_foto public.imoveis_identificados_fotos;
  v_identidade public.imoveis_identificados;
  v_tem_original boolean;
  v_tem_miniatura boolean;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;

  select f.* into v_foto
    from public.imoveis_identificados_fotos f
   where f.id = p_foto_id
     and f.user_id = v_user
   for update;

  if v_foto.id is null then
    raise exception 'Foto não encontrada.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_foto.imovel_identificado_id;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;

  -- Posse dos objetos é garantida pela construção do caminho: o primeiro
  -- segmento é o user_id, e a reserva já foi filtrada por `f.user_id = v_user`.
  select exists (
    select 1 from storage.objects o
     where o.bucket_id = 'fachadas' and o.name = v_foto.caminho
  ) into v_tem_original;

  select exists (
    select 1 from storage.objects o
     where o.bucket_id = 'fachadas' and o.name = v_foto.caminho_miniatura
  ) into v_tem_miniatura;

  if v_foto.estado = 'ativa' then
    if v_tem_original and v_tem_miniatura then
      return jsonb_build_object('ok', true, 'repetida', true, 'foto_id', v_foto.id);
    end if;
    -- Rebaixar `ativa` por ausência seria reescrever história a partir de uma
    -- leitura que pode ter falhado. Reporta, e a UI oferece o caminho honesto.
    return jsonb_build_object(
      'ok', false, 'codigo', 'objeto_ausente', 'foto_id', v_foto.id,
      'tem_original', v_tem_original, 'tem_miniatura', v_tem_miniatura
    );
  end if;

  if not v_tem_original and not v_tem_miniatura then
    return jsonb_build_object('ok', false, 'codigo', 'nenhum_objeto', 'foto_id', v_foto.id);
  end if;
  if v_tem_original and not v_tem_miniatura then
    return jsonb_build_object('ok', false, 'codigo', 'miniatura_ausente', 'foto_id', v_foto.id);
  end if;
  if v_tem_miniatura and not v_tem_original then
    return jsonb_build_object('ok', false, 'codigo', 'original_ausente', 'foto_id', v_foto.id);
  end if;

  update public.imoveis_identificados_fotos f
     set estado = 'ativa',
         ativada_em = now()
   where f.id = v_foto.id;

  return jsonb_build_object('ok', true, 'repetida', false, 'foto_id', v_foto.id);
end;
$$;

-- ============================================================
-- APLICAR ETIQUETA HUMANA
--
-- Codifica `origem='manual'` e não existe parâmetro de origem: o cliente não
-- tem onde escrever 'ia-texto'. Aplicar uma etiqueta à mão É assinar, então o
-- estado nasce `confirmada` com autoria de `auth.uid()` — nunca recebida.
--
-- `avistamento_id` nulo significa etiqueta sobre o LUGAR, não sobre um momento
-- (§6.1); quando vem preenchido, o avistamento tem de pertencer ao imóvel
-- informado, senão a etiqueta ficaria pendurada em duas identidades.
--
-- A VERSÃO DO CATÁLOGO NÃO VEM DO NAVEGADOR. O catálogo vive em código (D3) e
-- `VERSAO_CATALOGO_ETIQUETAS` é a fonte única; deixar o cliente informá-la
-- permitiria declarar que uma etiqueta nasceu sob um catálogo que não era o
-- vigente. A constante é resolvida aqui dentro, e o que impede as duas cópias
-- de divergirem é o mecanismo que o próprio plano usa para o schema do modelo:
-- um teste amarra este literal a `lib/calculo/catalogoEtiquetas.ts`. Ao subir a
-- versão lá, este número sobe junto — e o teste recusa esquecer.
-- ============================================================
create or replace function public.aplicar_etiqueta_humana(
  p_imovel_identificado_id uuid,
  p_avistamento_id uuid,
  p_categoria text,
  p_codigo text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_avistamento public.imoveis_identificados_avistamentos;
  v_categoria text := nullif(trim(coalesce(p_categoria, '')), '');
  v_codigo text := nullif(trim(coalesce(p_codigo, '')), '');
  -- Espelho de VERSAO_CATALOGO_ETIQUETAS (lib/calculo/catalogoEtiquetas.ts).
  -- Amarrado por teste: subir a versão lá obriga subir aqui.
  v_versao_catalogo constant integer := 1;
  v_existente bigint;
  v_id bigint;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if v_categoria is null or v_codigo is null then
    raise exception 'Categoria e código da etiqueta obrigatórios.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;

  if p_avistamento_id is not null then
    select a.* into v_avistamento
      from public.imoveis_identificados_avistamentos a
     where a.id = p_avistamento_id
       and a.user_id = v_user
       and a.imovel_identificado_id = p_imovel_identificado_id;

    if v_avistamento.id is null then
      raise exception 'Avistamento não encontrado.' using errcode = 'P0002';
    end if;
  end if;

  -- Vigente é `inferida` ou `confirmada`, e o único parcial do C2a garante um
  -- por escopo. Repetir a mesma etiqueta não cria segunda linha.
  select e.id into v_existente
    from public.imoveis_identificados_etiquetas e
   where e.categoria = v_categoria
     and e.codigo = v_codigo
     and e.estado in ('inferida', 'confirmada')
     and (
       (p_avistamento_id is not null and e.avistamento_id = p_avistamento_id)
       or (p_avistamento_id is null
           and e.avistamento_id is null
           and e.imovel_identificado_id = p_imovel_identificado_id)
     )
   limit 1;

  if v_existente is not null then
    return jsonb_build_object('ok', true, 'repetida', true, 'etiqueta_id', v_existente);
  end if;

  insert into public.imoveis_identificados_etiquetas (
    imovel_identificado_id, avistamento_id, classificacao_id, user_id,
    categoria, codigo, origem, confianca, estado, modelo,
    versao_catalogo, versao_classificador, revisao_observacao,
    observado_em, confirmada_por, confirmada_em
  ) values (
    p_imovel_identificado_id, p_avistamento_id, null, v_user,
    v_categoria, v_codigo, 'manual', null, 'confirmada', null,
    v_versao_catalogo, null,
    case when p_avistamento_id is null then null else v_avistamento.observacao_revisao end,
    coalesce(v_avistamento.observado_em, now()), v_user, now()
  )
  returning id into v_id;

  return jsonb_build_object('ok', true, 'repetida', false, 'etiqueta_id', v_id);
end;
$$;

-- ============================================================
-- DEFINIR ESTADO DA ETIQUETA — confirmar ou contestar
--
-- Autoria SEMPRE de `auth.uid()`: nenhum id vindo do navegador é confiado.
-- Precedentes literais: `recebido_por = v_user` em receber_repasses_em_lote e
-- proteger_status_history_imovel trocando o `userId` do cliente pelo real.
--
-- Só age sobre etiqueta VIGENTE: `substituida` e `desatualizada` são história,
-- e história não se reabre por aqui.
-- ============================================================
create or replace function public.definir_estado_etiqueta(
  p_etiqueta_id bigint,
  p_estado text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_etiqueta public.imoveis_identificados_etiquetas;
  v_identidade public.imoveis_identificados;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_estado is null or p_estado not in ('confirmada', 'contestada') then
    raise exception 'Estado humano inválido para etiqueta.' using errcode = '22023';
  end if;

  select e.* into v_etiqueta
    from public.imoveis_identificados_etiquetas e
   where e.id = p_etiqueta_id
     and e.user_id = v_user
   for update;

  if v_etiqueta.id is null then
    raise exception 'Etiqueta não encontrada.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_etiqueta.imovel_identificado_id;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  if v_etiqueta.estado = p_estado then
    return jsonb_build_object('ok', true, 'repetida', true, 'etiqueta_id', v_etiqueta.id);
  end if;

  if v_etiqueta.estado not in ('inferida', 'confirmada', 'contestada') then
    return jsonb_build_object(
      'ok', false, 'codigo', 'etiqueta_nao_vigente', 'estado', v_etiqueta.estado
    );
  end if;

  if p_estado = 'confirmada' then
    update public.imoveis_identificados_etiquetas e
       set estado = 'confirmada',
           confirmada_por = v_user,
           confirmada_em = now()
     where e.id = v_etiqueta.id;
  else
    -- Contestar não apaga a assinatura anterior: que alguém havia confirmado
    -- continua sendo fato. O que muda é a etiqueta deixar de valer.
    update public.imoveis_identificados_etiquetas e
       set estado = 'contestada'
     where e.id = v_etiqueta.id;
  end if;

  return jsonb_build_object(
    'ok', true, 'repetida', false, 'etiqueta_id', v_etiqueta.id, 'estado', p_estado
  );
end;
$$;

-- ============================================================
-- DEFINIR TIPO MANUAL — a porta humana do tipo
--
-- Uma das três portas nomeadas do tipo (§7.2), e a razão de `tipo` estar fora
-- do grant de `update` do cliente: sem porta ambígua, o gatilho não precisa
-- adivinhar quem escreveu. Manual SEMPRE vence — e ao vencer, zera a
-- proveniência de IA em vez de mascará-la.
--
-- `p_tipo` nulo limpa o tipo e todos os metadados: "não sei mais" é resposta
-- legítima, e o CHECK do C2a exige que tudo caia junto.
-- ============================================================
create or replace function public.definir_tipo_manual(
  p_imovel_identificado_id uuid,
  p_tipo text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_tipo text := nullif(trim(coalesce(p_tipo, '')), '');
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;

  update public.imoveis_identificados i
     set tipo = v_tipo,
         tipo_origem = case when v_tipo is null then null else 'manual' end,
         tipo_estado = case when v_tipo is null then null else 'declarado' end,
         tipo_definido_em = case when v_tipo is null then null else now() end,
         tipo_confianca = null,
         tipo_classificacao_id = null,
         tipo_avistamento_id = null,
         tipo_confirmado_por = null,
         tipo_confirmado_em = null
   where i.id = p_imovel_identificado_id;

  return jsonb_build_object('ok', true, 'imovel_identificado_id', p_imovel_identificado_id, 'tipo', v_tipo);
end;
$$;

-- ============================================================
-- CONFIRMAR TIPO INFERIDO — o humano assina a leitura da IA
--
-- Mantém `tipo_origem='ia-texto'` e a cadeia inteira de proveniência, de
-- propósito: a história "a IA sugeriu, o humano assinou" tem de sobreviver.
-- Só confirma inferência válida — tipo manual não tem o que confirmar.
-- ============================================================
create or replace function public.confirmar_tipo_identificado(p_imovel_identificado_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  if v_identidade.tipo_estado = 'confirmado' then
    return jsonb_build_object('ok', true, 'repetida', true);
  end if;

  if v_identidade.tipo is null
     or v_identidade.tipo_origem is distinct from 'ia-texto'
     or v_identidade.tipo_estado is distinct from 'inferido' then
    return jsonb_build_object('ok', false, 'codigo', 'tipo_nao_inferido');
  end if;

  update public.imoveis_identificados i
     set tipo_estado = 'confirmado',
         tipo_confirmado_por = v_user,
         tipo_confirmado_em = now()
   where i.id = p_imovel_identificado_id;

  return jsonb_build_object('ok', true, 'repetida', false, 'tipo', v_identidade.tipo);
end;
$$;

-- ============================================================
-- DEFINIR SITUAÇÃO — descartar, reativar, investigar, iniciar promoção
--
-- `promovido` e `fundido` são INALCANÇÁVEIS por aqui: o primeiro só nasce de
-- `vincular_promocao_imovel_identificado`, o segundo só da fusão. Descartar é
-- `update` de estado e preserva tudo — avistamentos, fotos, classificações,
-- etiquetas e datas.
--
-- `promovendo` é o estado transitório que impede uma segunda oportunidade
-- quando o vínculo falha no meio (§13.2); o CHECK do C2a exige `imovel_id` e
-- `promovido_em` nulos nele.
-- ============================================================
create or replace function public.definir_situacao_identificado(
  p_imovel_identificado_id uuid,
  p_situacao text,
  p_motivo text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_situacao is null
     or p_situacao not in ('identificado', 'investigando', 'promovendo', 'descartado') then
    raise exception 'Situação não definível pelo usuário.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;
  -- Despromover não é decisão deste módulo: a oportunidade vive no Pipeline.
  if v_identidade.situacao = 'promovido' then
    return jsonb_build_object('ok', false, 'codigo', 'ja_promovido');
  end if;

  if v_identidade.situacao = p_situacao then
    return jsonb_build_object('ok', true, 'repetida', true, 'situacao', p_situacao);
  end if;

  update public.imoveis_identificados i
     set situacao = p_situacao,
         descartado_em = case when p_situacao = 'descartado' then now() else null end,
         descartado_motivo = case when p_situacao = 'descartado' then v_motivo else null end
   where i.id = p_imovel_identificado_id;

  return jsonb_build_object('ok', true, 'repetida', false, 'situacao', p_situacao);
end;
$$;

-- ============================================================
-- VINCULAR PROMOÇÃO — o único caminho de `imovel_id`/`promovido_em`
--
-- NÃO cria `Imovel` e NÃO promove sozinha: o `Imovel` nasce no ModalImovel,
-- por ato humano, e esta função apenas grava o vínculo que já foi decidido.
-- É o que torna o invariante "nada promove automaticamente" verificável.
--
-- Idempotente com o MESMO `imovel_id` (é a recuperação de promoção parcial de
-- §13.2) e RECUSADA com outro: um registro promovido não troca de oportunidade
-- em silêncio. E um `Imovel` já vinculado a outro identificado é recusado,
-- senão dois registros reivindicariam a mesma oportunidade.
-- ============================================================
create or replace function public.vincular_promocao_imovel_identificado(
  p_imovel_identificado_id uuid,
  p_imovel_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_tem_imovel boolean;
  v_outro uuid;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_imovel_id is null then
    raise exception 'Oportunidade do Pipeline obrigatória.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_fundido');
  end if;

  -- Posse da ponta do Pipeline conferida explicitamente: o definer passa por
  -- cima da RLS, então a validação é desta função.
  select exists (
    select 1 from public.imoveis m
     where m.id = p_imovel_id and m.user_id = v_user
  ) into v_tem_imovel;

  if not v_tem_imovel then
    raise exception 'Oportunidade não encontrada.' using errcode = 'P0002';
  end if;

  if v_identidade.situacao = 'promovido' then
    if v_identidade.imovel_id = p_imovel_id then
      return jsonb_build_object(
        'ok', true, 'repetida', true,
        'imovel_id', v_identidade.imovel_id,
        'promovido_em', v_identidade.promovido_em
      );
    end if;
    return jsonb_build_object('ok', false, 'codigo', 'ja_promovido_em_outra');
  end if;

  if v_identidade.situacao = 'descartado' then
    return jsonb_build_object('ok', false, 'codigo', 'registro_descartado');
  end if;

  select o.id into v_outro
    from public.imoveis_identificados o
   where o.imovel_id = p_imovel_id
     and o.id <> p_imovel_identificado_id
   limit 1;

  if v_outro is not null then
    return jsonb_build_object('ok', false, 'codigo', 'imovel_ja_vinculado', 'vinculado_a', v_outro);
  end if;

  update public.imoveis_identificados i
     set situacao = 'promovido',
         imovel_id = p_imovel_id,
         promovido_em = now()
   where i.id = p_imovel_identificado_id;

  return jsonb_build_object(
    'ok', true, 'repetida', false, 'imovel_id', p_imovel_id
  );
end;
$$;

-- ============================================================
-- FUNDIR — reparenteamento controlado, nada apagado e recriado
--
-- O absorvido NÃO é apagado: vira lápide `fundido` apontando o sobrevivente.
-- Essa lápide é a própria AUTORIZAÇÃO do reparenteamento para o gatilho do
-- C2c — condição de DADO, não de sessão, que fica no banco para sempre.
--
-- Ponteiro canônico: ao fundir B em C, as lápides que apontavam para B são
-- repontuadas para C. Então `fundido_em_imovel_id` é sempre o sobrevivente
-- VIVO FINAL, resolução em um salto, sem recursão e sem lápide quebrada.
--
-- Uma função = uma transação: falha em qualquer ponto faz rollback integral,
-- e nenhuma metade fica migrada. Os caminhos do Storage NÃO se movem (o
-- caminho é identificador opaco e a policy decide pelo user_id); o que muda é
-- o `imovel_identificado_id` denormalizado na linha.
-- ============================================================
create or replace function public.fundir_imoveis_identificados(
  p_sobrevivente_id uuid,
  p_absorvido_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_sobrevivente public.imoveis_identificados;
  v_absorvido public.imoveis_identificados;
  v_movidos integer := 0;
  v_lapides integer := 0;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_sobrevivente_id is null or p_absorvido_id is null then
    raise exception 'Os dois registros da fusão são obrigatórios.' using errcode = '22023';
  end if;
  if p_sobrevivente_id = p_absorvido_id then
    return jsonb_build_object('ok', false, 'codigo', 'fusao_em_si_mesmo');
  end if;

  -- Ordem estável do lock: duas fusões cruzadas não se esperam em ciclo.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'fundir:' || v_user::text || ':' || least(p_sobrevivente_id::text, p_absorvido_id::text),
      0
    )
  );
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'fundir:' || v_user::text || ':' || greatest(p_sobrevivente_id::text, p_absorvido_id::text),
      0
    )
  );

  select i.* into v_sobrevivente
    from public.imoveis_identificados i
   where i.id = p_sobrevivente_id and i.user_id = v_user
   for update;
  select i.* into v_absorvido
    from public.imoveis_identificados i
   where i.id = p_absorvido_id and i.user_id = v_user
   for update;

  if v_sobrevivente.id is null or v_absorvido.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  -- Já fundido NESTE sobrevivente: idempotente.
  if v_absorvido.situacao = 'fundido'
     and v_absorvido.fundido_em_imovel_id = p_sobrevivente_id then
    return jsonb_build_object('ok', true, 'repetida', true,
      'sobrevivente_id', p_sobrevivente_id, 'absorvido_id', p_absorvido_id);
  end if;

  if v_sobrevivente.exclusao_solicitada_em is not null
     or v_absorvido.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- Lápide nem absorve nem é absorvida de novo; promovido/promovendo ficariam
  -- com o vínculo do Pipeline órfão. É o que torna cadeia e loop impossíveis.
  if v_sobrevivente.situacao in ('fundido', 'promovido', 'promovendo')
     or v_absorvido.situacao in ('fundido', 'promovido', 'promovendo') then
    return jsonb_build_object('ok', false, 'codigo', 'situacao_incompativel',
      'sobrevivente', v_sobrevivente.situacao, 'absorvido', v_absorvido.situacao);
  end if;

  -- 1. A lápide primeiro: é ela que autoriza o reparenteamento no gatilho.
  update public.imoveis_identificados i
     set situacao = 'fundido',
         fundido_em = now(),
         fundido_em_imovel_id = p_sobrevivente_id
   where i.id = p_absorvido_id;

  -- 2. Ponteiro canônico: quem apontava para o absorvido passa a apontar o
  --    sobrevivente. Nunca se forma cadeia A→B→C.
  update public.imoveis_identificados i
     set fundido_em_imovel_id = p_sobrevivente_id
   where i.user_id = v_user
     and i.fundido_em_imovel_id = p_absorvido_id
     and i.id <> p_absorvido_id;
  get diagnostics v_lapides = row_count;

  -- 3. Histórico muda de pai preservando `id`, `observado_em` e revisão. O
  --    gatilho do C2c recalcula os dois lados a cada linha movida.
  update public.imoveis_identificados_avistamentos a
     set imovel_identificado_id = p_sobrevivente_id
   where a.imovel_identificado_id = p_absorvido_id;
  get diagnostics v_movidos = row_count;

  -- 4. O denormalizado acompanha. Caminho de Storage NÃO muda.
  update public.imoveis_identificados_fotos f
     set imovel_identificado_id = p_sobrevivente_id
   where f.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_classificacoes c
     set imovel_identificado_id = p_sobrevivente_id
   where c.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_etiquetas e
     set imovel_identificado_id = p_sobrevivente_id
   where e.imovel_identificado_id = p_absorvido_id;

  -- 5. Recálculo explícito dos DOIS lados: determinístico mesmo quando zero
  --    avistamentos se moveram. É total, logo idempotente.
  perform private.recalcular_agregados_identificado(p_absorvido_id);
  perform private.recalcular_agregados_identificado(p_sobrevivente_id);

  -- 6. Tipo NÃO é reinferido: é decisão, não derivação. Só herda quando o
  --    sobrevivente não tinha nenhum, e aí a proveniência vem inteira.
  if v_sobrevivente.tipo is null and v_absorvido.tipo is not null then
    update public.imoveis_identificados i
       set tipo = v_absorvido.tipo,
           tipo_origem = v_absorvido.tipo_origem,
           tipo_confianca = v_absorvido.tipo_confianca,
           tipo_estado = v_absorvido.tipo_estado,
           tipo_definido_em = v_absorvido.tipo_definido_em,
           tipo_classificacao_id = v_absorvido.tipo_classificacao_id,
           tipo_avistamento_id = v_absorvido.tipo_avistamento_id,
           tipo_confirmado_por = v_absorvido.tipo_confirmado_por,
           tipo_confirmado_em = v_absorvido.tipo_confirmado_em
     where i.id = p_sobrevivente_id;
  end if;

  return jsonb_build_object(
    'ok', true, 'repetida', false,
    'sobrevivente_id', p_sobrevivente_id,
    'absorvido_id', p_absorvido_id,
    'avistamentos_movidos', v_movidos,
    'lapides_repontuadas', v_lapides
  );
end;
$$;

-- ============================================================
-- CANCELAR EXCLUSÃO — a única saída humana do estado congelado
--
-- Limpa somente `exclusao_solicitada_em`, que é o que o gatilho do C2c deixa
-- passar enquanto a exclusão está em andamento. NÃO restaura foto: objeto já
-- removido do Storage não volta, e a UI avisa isso antes de confirmar.
-- ============================================================
create or replace function public.cancelar_exclusao_imovel_identificado(
  p_imovel_identificado_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_fotos integer;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = v_user
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is null then
    return jsonb_build_object('ok', true, 'repetida', true);
  end if;

  select count(*) into v_fotos
    from public.imoveis_identificados_fotos f
   where f.imovel_identificado_id = p_imovel_identificado_id;

  update public.imoveis_identificados i
     set exclusao_solicitada_em = null
   where i.id = p_imovel_identificado_id;

  -- `fotos_restantes` é o que sobrou de verdade: o que a exclusão já removeu
  -- não é ressuscitado por este cancelamento.
  return jsonb_build_object('ok', true, 'repetida', false, 'fotos_restantes', v_fotos);
end;
$$;

-- ------------------------------------------------------------
-- Modelo Navegador: execute só para `authenticated`. `service_role` não entra
-- aqui — o caminho do servidor é o do C2d, com `p_user_id` explícito.
-- ------------------------------------------------------------
revoke all on function public.reservar_foto_avistamento(uuid, integer, integer, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.finalizar_foto_avistamento(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.aplicar_etiqueta_humana(uuid, uuid, text, text)
  from public, anon, authenticated, service_role;
revoke all on function public.definir_estado_etiqueta(bigint, text)
  from public, anon, authenticated, service_role;
revoke all on function public.definir_tipo_manual(uuid, text)
  from public, anon, authenticated, service_role;
revoke all on function public.confirmar_tipo_identificado(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.definir_situacao_identificado(uuid, text, text)
  from public, anon, authenticated, service_role;
revoke all on function public.vincular_promocao_imovel_identificado(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.fundir_imoveis_identificados(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.cancelar_exclusao_imovel_identificado(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.reservar_foto_avistamento(uuid, integer, integer, integer)
  to authenticated;
grant execute on function public.finalizar_foto_avistamento(uuid) to authenticated;
grant execute on function public.aplicar_etiqueta_humana(uuid, uuid, text, text) to authenticated;
grant execute on function public.definir_estado_etiqueta(bigint, text) to authenticated;
grant execute on function public.definir_tipo_manual(uuid, text) to authenticated;
grant execute on function public.confirmar_tipo_identificado(uuid) to authenticated;
grant execute on function public.definir_situacao_identificado(uuid, text, text) to authenticated;
grant execute on function public.vincular_promocao_imovel_identificado(uuid, uuid)
  to authenticated;
grant execute on function public.fundir_imoveis_identificados(uuid, uuid) to authenticated;
grant execute on function public.cancelar_exclusao_imovel_identificado(uuid) to authenticated;

notify pgrst, 'reload schema';

-- Garimpo em Campo — C2f: exclusão coordenada e Storage.
--
-- A migration só instala contratos. Arquivos físicos continuam sendo
-- removidos exclusivamente pela futura rota de servidor, via SDK do Storage.
-- Nenhuma função abaixo escreve em `storage.objects`.

-- ============================================================
-- INICIAR EXCLUSÃO — congela o pai e inventaria todas as fotos
-- ============================================================
create or replace function public.iniciar_exclusao_imovel_identificado(
  p_user_id uuid,
  p_imovel_identificado_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_fotos jsonb;
  v_lapides integer;
  v_repetida boolean;
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;
  if p_imovel_identificado_id is null then
    raise exception 'Imóvel identificado obrigatório.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = p_user_id
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  v_repetida := v_identidade.exclusao_solicitada_em is not null;
  if not v_repetida then
    update public.imoveis_identificados i
       set exclusao_solicitada_em = now()
     where i.id = p_imovel_identificado_id
       and i.user_id = p_user_id;
  end if;

  -- Inclui deliberadamente as reservas incompletas: a linha nasce antes do
  -- upload e é o inventário que impede objeto órfão em caso de interrupção.
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'foto_id', f.id,
        'caminho', f.caminho,
        'caminho_miniatura', f.caminho_miniatura
      ) order by f.id
    ),
    '[]'::jsonb
  ) into v_fotos
    from public.imoveis_identificados_fotos f
   where f.imovel_identificado_id = p_imovel_identificado_id
     and f.user_id = p_user_id;

  select count(*) into v_lapides
    from public.imoveis_identificados i
   where i.user_id = p_user_id
     and i.situacao = 'fundido'
     and i.fundido_em_imovel_id = p_imovel_identificado_id;

  return jsonb_build_object(
    'ok', true,
    'repetida', v_repetida,
    'imovel_identificado_id', p_imovel_identificado_id,
    'fotos', v_fotos,
    'fotos_total', jsonb_array_length(v_fotos),
    'lapides_total', v_lapides
  );
end;
$$;

-- ============================================================
-- CONFIRMAR OBJETO REMOVIDO — objeto primeiro, linha depois
-- ============================================================
create or replace function public.confirmar_objeto_removido(
  p_user_id uuid,
  p_foto_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_foto public.imoveis_identificados_fotos;
  v_original_presente boolean;
  v_miniatura_presente boolean;
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;
  if p_foto_id is null then
    raise exception 'Foto obrigatória.' using errcode = '22023';
  end if;

  select f.* into v_foto
    from public.imoveis_identificados_fotos f
   where f.id = p_foto_id
     and f.user_id = p_user_id
   for update;

  if v_foto.id is null then
    raise exception 'Foto não encontrada.' using errcode = 'P0002';
  end if;

  select exists (
    select 1 from storage.objects o
     where o.bucket_id = 'fachadas'
       and o.name = v_foto.caminho
  ) into v_original_presente;

  select exists (
    select 1 from storage.objects o
     where o.bucket_id = 'fachadas'
       and o.name = v_foto.caminho_miniatura
  ) into v_miniatura_presente;

  if v_original_presente or v_miniatura_presente then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'objeto_pendente',
      'foto_id', p_foto_id,
      'original_presente', v_original_presente,
      'miniatura_presente', v_miniatura_presente
    );
  end if;

  delete from public.imoveis_identificados_fotos f
   where f.id = p_foto_id
     and f.user_id = p_user_id;

  return jsonb_build_object('ok', true, 'foto_id', p_foto_id);
end;
$$;

-- ============================================================
-- CONCLUIR EXCLUSÃO — sem linha de foto, pai por último
-- ============================================================
create or replace function public.concluir_exclusao_imovel_identificado(
  p_user_id uuid,
  p_imovel_identificado_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_fotos_pendentes integer;
  v_lapides integer;
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;
  if p_imovel_identificado_id is null then
    raise exception 'Imóvel identificado obrigatório.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = p_user_id
   for update;

  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if v_identidade.exclusao_solicitada_em is null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_nao_iniciada');
  end if;

  select count(*) into v_fotos_pendentes
    from public.imoveis_identificados_fotos f
   where f.imovel_identificado_id = p_imovel_identificado_id
     and f.user_id = p_user_id;

  if v_fotos_pendentes > 0 then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'objetos_pendentes',
      'pendentes', v_fotos_pendentes
    );
  end if;

  select count(*) into v_lapides
    from public.imoveis_identificados i
   where i.user_id = p_user_id
     and i.situacao = 'fundido'
     and i.fundido_em_imovel_id = p_imovel_identificado_id;

  delete from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = p_user_id;

  return jsonb_build_object(
    'ok', true,
    'imovel_identificado_id', p_imovel_identificado_id,
    'lapides_removidas', v_lapides
  );
end;
$$;

-- ============================================================
-- APAGAR TODA A PROSPECÇÃO — versão em lote do mesmo contrato
-- ============================================================
create or replace function public.apagar_prospeccao_do_usuario(
  p_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_fotos_pendentes integer;
  v_identidades_removidas integer;
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;

  -- Serializa duas tentativas de apagar o módulo inteiro para o mesmo tenant.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('apagar-prospeccao:' || p_user_id::text, 0)
  );

  select count(*) into v_fotos_pendentes
    from public.imoveis_identificados_fotos f
   where f.user_id = p_user_id;

  if v_fotos_pendentes > 0 then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'objetos_pendentes',
      'pendentes', v_fotos_pendentes
    );
  end if;

  delete from public.imoveis_identificados i
   where i.user_id = p_user_id;
  get diagnostics v_identidades_removidas = row_count;

  return jsonb_build_object(
    'ok', true,
    'identidades_removidas', v_identidades_removidas
  );
end;
$$;

-- ============================================================
-- BACKSTOP — inventário exaustivo, sem paginação de Storage
-- ============================================================
create or replace function public.listar_objetos_do_usuario(
  p_user_id uuid,
  p_prefixo text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_prefixo_valido boolean;
  v_objetos jsonb;
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;
  if p_prefixo is null or p_prefixo = '' then
    raise exception 'Prefixo obrigatório.' using errcode = '22023';
  end if;

  -- Só há dois escopos legítimos: todo o tenant, ou uma identidade que ele
  -- possui. Um UUID alheio recebe o mesmo P0002 de um alvo inexistente.
  select
    p_prefixo = p_user_id::text || '/'
    or exists (
      select 1
        from public.imoveis_identificados i
       where i.user_id = p_user_id
         and p_prefixo = p_user_id::text || '/' || i.id::text || '/'
    )
    into v_prefixo_valido;

  if not v_prefixo_valido then
    raise exception 'Prefixo não encontrado.' using errcode = 'P0002';
  end if;

  select coalesce(jsonb_agg(o.name order by o.name), '[]'::jsonb)
    into v_objetos
    from storage.objects o
   where o.bucket_id = 'fachadas'
     and left(o.name, char_length(p_prefixo)) = p_prefixo;

  return jsonb_build_object(
    'ok', true,
    'prefixo', p_prefixo,
    'objetos', v_objetos,
    'total', jsonb_array_length(v_objetos)
  );
end;
$$;

-- ------------------------------------------------------------
-- Modelo Servidor: nenhuma RPC de exclusão é alcançável pelo navegador.
-- ------------------------------------------------------------
revoke all on function public.iniciar_exclusao_imovel_identificado(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.confirmar_objeto_removido(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.concluir_exclusao_imovel_identificado(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.apagar_prospeccao_do_usuario(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.listar_objetos_do_usuario(uuid, text)
  from public, anon, authenticated, service_role;

grant execute on function public.iniciar_exclusao_imovel_identificado(uuid, uuid)
  to service_role;
grant execute on function public.confirmar_objeto_removido(uuid, uuid)
  to service_role;
grant execute on function public.concluir_exclusao_imovel_identificado(uuid, uuid)
  to service_role;
grant execute on function public.apagar_prospeccao_do_usuario(uuid)
  to service_role;
grant execute on function public.listar_objetos_do_usuario(uuid, text)
  to service_role;

-- ============================================================
-- STORAGE — bucket privado e superfície mínima do navegador
-- ============================================================
insert into storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
)
values (
  'fachadas',
  'fachadas',
  false,
  5242880,
  array['image/jpeg', 'image/webp']
)
on conflict do nothing;

drop policy if exists "fachadas_select_proprio_prefixo" on storage.objects;
create policy "fachadas_select_proprio_prefixo"
  on storage.objects
  for select to authenticated
  using (
    bucket_id = 'fachadas'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

drop policy if exists "fachadas_insert_reserva_aberta" on storage.objects;
create policy "fachadas_insert_reserva_aberta"
  on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'fachadas'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and exists (
      select 1
        from public.imoveis_identificados_fotos f
        join public.imoveis_identificados_avistamentos a on a.id = f.avistamento_id
        join public.imoveis_identificados i on i.id = f.imovel_identificado_id
       where name in (f.caminho, f.caminho_miniatura)
         and f.estado = 'reservada'
         and f.user_id = (select auth.uid())
         and a.user_id = (select auth.uid())
         and i.user_id = (select auth.uid())
         and i.exclusao_solicitada_em is null
         and i.situacao <> 'fundido'
    )
  );

notify pgrst, 'reload schema';

-- ============================================================
-- REPASSES CONFIGURÁVEIS
-- ============================================================
-- Políticas configuráveis, ocorrências de locação e repasses previstos.
-- O tenant do Angario continua sendo `user_id`: hoje uma conta representa
-- uma imobiliária/carteira. Não há backfill dos campos financeiros legados.

create or replace function private.dias_vencimento_validos(p_dias smallint[])
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce((
    select count(*) = count(distinct dia) and bool_and(dia between 1 and 31)
      from unnest(p_dias) as u(dia)
  ), true);
$$;

create table if not exists public.politicas_repasse (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  nome text not null check (length(trim(nome)) between 1 and 120),
  descricao text,
  evento_origem text not null default 'locacao'
    check (evento_origem in ('locacao', 'primeiro_aluguel_pago', 'contrato_assinado', 'manual')),
  regra_primeiro_vencimento text not null default 'mes_seguinte'
    check (regra_primeiro_vencimento in ('mes_seguinte', 'proximo_vencimento', 'informado_manualmente')),
  dias_vencimento smallint[] not null default '{}'::smallint[],
  tipo_prazo text not null default 'apos_primeiro_vencimento'
    check (tipo_prazo in ('apos_primeiro_vencimento', 'apos_locacao', 'apos_recebimento', 'manual')),
  quantidade_dias smallint,
  tipo_contagem text not null default 'corridos'
    check (tipo_contagem in ('corridos', 'uteis')),
  ajuste_fim_semana text not null default 'manter'
    check (ajuste_fim_semana in ('manter', 'proximo_dia_util', 'dia_util_anterior')),
  -- Sem calendário confiável, o MVP só executa `manter`. A enumeração já
  -- preserva o contrato para uma futura fonte de feriados, sem fingir suporte.
  ajuste_feriado text not null default 'manter'
    check (ajuste_feriado in ('manter', 'proximo_dia_util', 'dia_util_anterior')),
  ajuste_dia_inexistente text not null default 'ultimo_dia_mes'
    check (ajuste_dia_inexistente = 'ultimo_dia_mes'),
  ativo boolean not null default true,
  padrao boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    regra_primeiro_vencimento = 'informado_manualmente'
    or cardinality(dias_vencimento) > 0
  ),
  check (
    tipo_prazo = 'manual'
    or (quantidade_dias is not null and quantidade_dias between 0 and 365)
  ),
  check (private.dias_vencimento_validos(dias_vencimento))
);

create unique index if not exists politicas_repasse_padrao_ativa_uidx
  on public.politicas_repasse(user_id)
  where ativo and padrao;
create index if not exists politicas_repasse_user_idx
  on public.politicas_repasse(user_id, ativo, nome);

drop trigger if exists trg_politicas_repasse_updated_at on public.politicas_repasse;
create trigger trg_politicas_repasse_updated_at
  before update on public.politicas_repasse
  for each row execute function public.set_updated_at();

create table if not exists public.locacoes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid not null references public.imoveis(id) on delete cascade,
  politica_id uuid references public.politicas_repasse(id) on delete restrict,
  operacao_id uuid not null,
  numero_ciclo integer not null check (numero_ciclo > 0),
  data_locacao date not null,
  dia_vencimento smallint check (dia_vencimento between 1 and 31),
  primeiro_vencimento date not null,
  origem text not null default 'usuario' check (origem in ('usuario', 'sophia', 'manual')),
  evento_origem_chave text,
  criado_por uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (user_id, operacao_id, imovel_id),
  unique (user_id, imovel_id, numero_ciclo)
);

create unique index if not exists locacoes_evento_origem_uidx
  on public.locacoes(user_id, evento_origem_chave)
  where evento_origem_chave is not null;
create index if not exists locacoes_imovel_idx
  on public.locacoes(user_id, imovel_id, numero_ciclo desc);

create table if not exists public.repasses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid not null references public.imoveis(id) on delete cascade,
  locacao_id uuid not null unique references public.locacoes(id) on delete cascade,
  politica_id uuid references public.politicas_repasse(id) on delete restrict,
  primeiro_vencimento date not null,
  data_prevista date not null,
  status text not null default 'pendente' check (status in ('pendente', 'recebido', 'cancelado')),
  valor_previsto numeric check (valor_previsto is null or valor_previsto >= 0),
  data_recebimento date,
  valor_recebido numeric check (valor_recebido is null or valor_recebido >= 0),
  recebido_por uuid references auth.users(id) on delete restrict,
  recebido_em timestamptz,
  recebimento_operacao_id uuid,
  politica_snapshot jsonb not null check (jsonb_typeof(politica_snapshot) = 'object'),
  criado_por uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  check (
    (status = 'recebido' and data_recebimento is not null and recebido_por is not null and recebido_em is not null)
    or (status <> 'recebido' and data_recebimento is null and recebido_por is null and recebido_em is null)
  )
);

create index if not exists repasses_pendentes_idx
  on public.repasses(user_id, data_prevista, id)
  where status = 'pendente';
create index if not exists repasses_imovel_idx
  on public.repasses(user_id, imovel_id, created_at desc);
create index if not exists repasses_recebimento_operacao_idx
  on public.repasses(user_id, recebimento_operacao_id)
  where recebimento_operacao_id is not null;

-- Defesa adicional para escritas privilegiadas ou futuras integrações: os
-- FKs simples garantem existência, e estes gatilhos garantem que todas as
-- pontas da relação pertencem ao mesmo tenant.
create or replace function private.validar_tenant_locacao()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.imoveis i where i.id = new.imovel_id and i.user_id = new.user_id
  ) then
    raise exception 'O imóvel não pertence à imobiliária da locação.' using errcode = '42501';
  end if;
  if new.politica_id is not null and not exists (
    select 1 from public.politicas_repasse p where p.id = new.politica_id and p.user_id = new.user_id
  ) then
    raise exception 'A política não pertence à imobiliária da locação.' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_locacoes_tenant on public.locacoes;
create trigger trg_locacoes_tenant
  before insert or update on public.locacoes
  for each row execute function private.validar_tenant_locacao();

create or replace function private.validar_tenant_repasse()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.locacoes l
     where l.id = new.locacao_id and l.user_id = new.user_id and l.imovel_id = new.imovel_id
  ) then
    raise exception 'A locação não pertence à imobiliária e ao imóvel do repasse.' using errcode = '42501';
  end if;
  if new.politica_id is not null and not exists (
    select 1 from public.politicas_repasse p where p.id = new.politica_id and p.user_id = new.user_id
  ) then
    raise exception 'A política não pertence à imobiliária do repasse.' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_repasses_tenant on public.repasses;
create trigger trg_repasses_tenant
  before insert or update on public.repasses
  for each row execute function private.validar_tenant_repasse();

alter table public.politicas_repasse enable row level security;
alter table public.locacoes enable row level security;
alter table public.repasses enable row level security;

drop policy if exists "select_own_politicas_repasse" on public.politicas_repasse;
create policy "select_own_politicas_repasse" on public.politicas_repasse
  for select to authenticated
  using ((select auth.uid()) = user_id);
drop policy if exists "insert_own_politicas_repasse" on public.politicas_repasse;
create policy "insert_own_politicas_repasse" on public.politicas_repasse
  for insert to authenticated
  with check ((select auth.uid()) = user_id);
drop policy if exists "update_own_politicas_repasse" on public.politicas_repasse;
create policy "update_own_politicas_repasse" on public.politicas_repasse
  for update to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "select_own_locacoes" on public.locacoes;
create policy "select_own_locacoes" on public.locacoes
  for select to authenticated
  using ((select auth.uid()) = user_id);
drop policy if exists "select_own_repasses" on public.repasses;
create policy "select_own_repasses" on public.repasses
  for select to authenticated
  using ((select auth.uid()) = user_id);

revoke all on table public.politicas_repasse, public.locacoes, public.repasses
  from public, anon, authenticated, service_role;
grant select, insert, update on table public.politicas_repasse to authenticated;
grant select on table public.locacoes, public.repasses to authenticated;
grant select, insert, update, delete on table public.politicas_repasse, public.locacoes, public.repasses
  to service_role;

create or replace function private.ler_data_iso(p_valor text)
returns date
language plpgsql
immutable
set search_path = ''
as $$
begin
  if coalesce(p_valor, '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    return null;
  end if;
  return p_valor::date;
exception when others then
  return null;
end;
$$;

create or replace function private.adicionar_dias_uteis(p_data date, p_quantidade integer)
returns date
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v_data date := p_data;
  v_restantes integer := p_quantidade;
begin
  while v_restantes > 0 loop
    v_data := v_data + 1;
    if extract(isodow from v_data) between 1 and 5 then
      v_restantes := v_restantes - 1;
    end if;
  end loop;
  return v_data;
end;
$$;

create or replace function private.ajustar_fim_semana(p_data date, p_ajuste text)
returns date
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v_data date := p_data;
begin
  if p_ajuste = 'manter' then return v_data; end if;
  if p_ajuste = 'proximo_dia_util' then
    while extract(isodow from v_data) in (6, 7) loop v_data := v_data + 1; end loop;
    return v_data;
  end if;
  while extract(isodow from v_data) in (6, 7) loop v_data := v_data - 1; end loop;
  return v_data;
end;
$$;

-- Fonte única do cálculo. Os dois RPCs (prévia e persistência) passam aqui.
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
    if p_politica.regra_primeiro_vencimento = 'mes_seguinte' then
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

create or replace function private.prever_locacoes(
  p_user_id uuid,
  p_politica_id uuid,
  p_itens jsonb,
  p_validar_status boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_politica public.politicas_repasse;
  v_item jsonb;
  v_imovel public.imoveis;
  v_id uuid;
  v_data date;
  v_dia integer;
  v_primeiro_manual date;
  v_prevista_manual date;
  v_datas record;
  v_itens jsonb := '[]'::jsonb;
  v_erros jsonb := '[]'::jsonb;
  v_vistos uuid[] := '{}'::uuid[];
begin
  select * into v_politica
    from public.politicas_repasse p
   where p.id = p_politica_id and p.user_id = p_user_id and p.ativo;
  if not found then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'politica_indisponivel', 'mensagem', 'A política de repasse não foi encontrada ou está inativa.'
    )));
  end if;
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'lote_vazio', 'mensagem', 'Selecione ao menos um imóvel.'
    )));
  end if;

  for v_item in select value from jsonb_array_elements(p_itens) loop
    begin
      v_id := nullif(v_item->>'imovel_id', '')::uuid;
    exception when others then
      v_id := null;
    end;
    if v_id is null then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'codigo', 'imovel_invalido', 'mensagem', 'Um item do lote possui imóvel inválido.'
      ));
      continue;
    end if;
    if v_id = any(v_vistos) then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'codigo', 'imovel_repetido', 'mensagem', 'O mesmo imóvel aparece mais de uma vez no lote.'
      ));
      continue;
    end if;
    v_vistos := array_append(v_vistos, v_id);

    select * into v_imovel from public.imoveis i
     where i.id = v_id and i.user_id = p_user_id;
    if not found then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'codigo', 'imovel_indisponivel', 'mensagem', 'Imóvel não encontrado nesta imobiliária.'
      ));
      continue;
    end if;
    if p_validar_status and v_imovel.status = 'Locado' then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'locacao_ativa', 'mensagem', 'Já possui uma locação ativa.'
      ));
      continue;
    end if;
    if p_validar_status and v_imovel.retirado then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'imovel_retirado',
        'mensagem', 'O imóvel foi retirado da carteira e não pode gerar uma locação da imobiliária.'
      ));
      continue;
    end if;

    v_data := private.ler_data_iso(v_item->>'data_locacao');
    v_primeiro_manual := private.ler_data_iso(v_item->>'primeiro_vencimento');
    v_prevista_manual := private.ler_data_iso(v_item->>'data_prevista');
    begin
      v_dia := nullif(v_item->>'dia_vencimento', '')::integer;
    exception when others then
      v_dia := null;
    end;
    if v_data is null then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'data_locacao_invalida', 'mensagem', 'Informe uma data de locação válida.'
      ));
      continue;
    end if;

    begin
      select * into v_datas from private.calcular_datas_repasse(
        v_data, v_politica, v_dia, v_primeiro_manual, v_prevista_manual
      );
      v_itens := v_itens || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_imovel.id,
        'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), nullif(trim(v_imovel.referencia_crm), ''), v_imovel.endereco),
        'endereco', v_imovel.endereco,
        'data_locacao', v_data,
        'dia_vencimento', v_dia,
        'primeiro_vencimento', v_datas.primeiro_vencimento,
        'data_prevista', v_datas.data_prevista
      ));
    exception when others then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'dados_invalidos', 'mensagem', sqlerrm
      ));
    end;
  end loop;

  return jsonb_build_object(
    'ok', jsonb_array_length(v_erros) = 0,
    'politica', jsonb_build_object('id', v_politica.id, 'nome', v_politica.nome),
    'itens', v_itens,
    'erros', v_erros
  );
end;
$$;

create or replace function public.prever_repasses_locacao(p_politica_id uuid, p_itens jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_user uuid := (select auth.uid());
begin
  if v_user is null then raise exception 'Sessão inválida.' using errcode = '42501'; end if;
  return private.prever_locacoes(v_user, p_politica_id, p_itens, true);
end;
$$;

create or replace function public.locar_imoveis_em_lote(
  p_operacao_id uuid,
  p_politica_id uuid,
  p_itens jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_previa jsonb;
  v_item jsonb;
  v_locacao_id uuid;
  v_repasse_id uuid;
  v_numero integer;
  v_snapshot jsonb;
  v_politica public.politicas_repasse;
  v_resultados jsonb := '[]'::jsonb;
begin
  if v_user is null then raise exception 'Sessão inválida.' using errcode = '42501'; end if;
  if p_operacao_id is null then raise exception 'Identificador da operação é obrigatório.'; end if;

  -- Duas confirmações simultâneas com a mesma chave esperam uma pela outra.
  -- Assim o retry só observa a transação concluída, inclusive entre políticas.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('locar:' || v_user::text || ':' || p_operacao_id::text, 0)
  );

  -- Retry da mesma confirmação devolve o lote já persistido, sem nova escrita.
  if exists (select 1 from public.locacoes l where l.user_id = v_user and l.operacao_id = p_operacao_id) then
    select coalesce(jsonb_agg(jsonb_build_object(
      'imovel_id', l.imovel_id, 'locacao_id', l.id, 'repasse_id', r.id,
      'primeiro_vencimento', r.primeiro_vencimento, 'data_prevista', r.data_prevista
    ) order by l.created_at, l.id), '[]'::jsonb)
      into v_resultados
      from public.locacoes l join public.repasses r on r.locacao_id = l.id
     where l.user_id = v_user and l.operacao_id = p_operacao_id;
    return jsonb_build_object('ok', true, 'repetida', true, 'itens', v_resultados);
  end if;

  select * into v_politica from public.politicas_repasse p
   where p.id = p_politica_id and p.user_id = v_user and p.ativo
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'politica_indisponivel', 'mensagem', 'A política de repasse não foi encontrada ou está inativa.'
    )));
  end if;

  -- Ordem estável evita deadlock quando dois lotes compartilham imóveis.
  perform 1 from public.imoveis i
   where i.user_id = v_user
     and i.id in (
       select (value->>'imovel_id')::uuid from jsonb_array_elements(p_itens)
       where coalesce(value->>'imovel_id', '') ~
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$'
     )
   order by i.id for update;

  v_previa := private.prever_locacoes(v_user, p_politica_id, p_itens, true);
  if not coalesce((v_previa->>'ok')::boolean, false) then return v_previa; end if;

  for v_item in select value from jsonb_array_elements(v_previa->'itens') loop
    select coalesce(max(l.numero_ciclo), 0) + 1 into v_numero
      from public.locacoes l
     where l.user_id = v_user and l.imovel_id = (v_item->>'imovel_id')::uuid;

    v_locacao_id := pg_catalog.gen_random_uuid();
    v_repasse_id := pg_catalog.gen_random_uuid();
    v_snapshot := jsonb_build_object(
      'politica_id', v_politica.id,
      'politica_nome', v_politica.nome,
      'evento_origem', v_politica.evento_origem,
      'regra_primeiro_vencimento', v_politica.regra_primeiro_vencimento,
      'dia_vencimento', nullif(v_item->>'dia_vencimento', '')::integer,
      'tipo_prazo', v_politica.tipo_prazo,
      'quantidade_dias', v_politica.quantidade_dias,
      'tipo_contagem', v_politica.tipo_contagem,
      'ajuste_fim_semana', v_politica.ajuste_fim_semana,
      'ajuste_feriado', v_politica.ajuste_feriado,
      'ajuste_dia_inexistente', v_politica.ajuste_dia_inexistente
    );

    insert into public.locacoes (
      id, user_id, imovel_id, politica_id, operacao_id, numero_ciclo,
      data_locacao, dia_vencimento, primeiro_vencimento, origem, criado_por
    ) values (
      v_locacao_id, v_user, (v_item->>'imovel_id')::uuid, v_politica.id,
      p_operacao_id, v_numero, (v_item->>'data_locacao')::date,
      nullif(v_item->>'dia_vencimento', '')::smallint,
      (v_item->>'primeiro_vencimento')::date, 'usuario', v_user
    );
    insert into public.repasses (
      id, user_id, imovel_id, locacao_id, politica_id, primeiro_vencimento,
      data_prevista, status, politica_snapshot, criado_por
    ) values (
      v_repasse_id, v_user, (v_item->>'imovel_id')::uuid, v_locacao_id,
      v_politica.id, (v_item->>'primeiro_vencimento')::date,
      (v_item->>'data_prevista')::date, 'pendente', v_snapshot, v_user
    );
    update public.imoveis
       set status = 'Locado', locado_em = (v_item->>'data_locacao')::date
     where id = (v_item->>'imovel_id')::uuid and user_id = v_user;

    v_resultados := v_resultados || jsonb_build_array(jsonb_build_object(
      'imovel_id', (v_item->>'imovel_id')::uuid,
      'locacao_id', v_locacao_id,
      'repasse_id', v_repasse_id,
      'primeiro_vencimento', v_item->>'primeiro_vencimento',
      'data_prevista', v_item->>'data_prevista'
    ));
  end loop;

  delete from public.agenda a
   where a.user_id = v_user and a.is_verificacao_disponibilidade and not a.done
     and a.imovel_id in (select (value->>'imovel_id')::uuid from jsonb_array_elements(v_previa->'itens'));

  return jsonb_build_object(
    'ok', true, 'repetida', false, 'politica', v_previa->'politica',
    'total_imoveis', jsonb_array_length(v_resultados),
    'total_repasses', jsonb_array_length(v_resultados), 'itens', v_resultados
  );
end;
$$;

create or replace function public.receber_repasses_em_lote(
  p_operacao_id uuid,
  p_repasse_ids uuid[],
  p_data_recebimento date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_total integer;
  v_invalidos jsonb;
  v_resultados jsonb;
begin
  if v_user is null then raise exception 'Sessão inválida.' using errcode = '42501'; end if;
  if p_operacao_id is null or p_data_recebimento is null or coalesce(cardinality(p_repasse_ids), 0) = 0 then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'dados_invalidos', 'mensagem', 'Selecione repasses e informe a data de recebimento.'
    )));
  end if;
  if cardinality(p_repasse_ids) <> (select count(distinct id) from unnest(p_repasse_ids) as u(id)) then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'repasse_repetido', 'mensagem', 'O mesmo repasse aparece mais de uma vez no lote.'
    )));
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('receber:' || v_user::text || ':' || p_operacao_id::text, 0)
  );

  perform 1 from public.repasses r
   where r.user_id = v_user and r.id = any(p_repasse_ids)
   order by r.id for update;

  select count(*) into v_total from public.repasses r
   where r.user_id = v_user and r.id = any(p_repasse_ids);
  if v_total <> cardinality(p_repasse_ids) then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'repasse_indisponivel', 'mensagem', 'Um ou mais repasses não pertencem a esta imobiliária ou não existem.'
    )));
  end if;

  if (select count(*) from public.repasses r
       where r.user_id = v_user and r.id = any(p_repasse_ids)
         and r.recebimento_operacao_id = p_operacao_id) = cardinality(p_repasse_ids)
     and (select count(*) from public.repasses r
           where r.user_id = v_user and r.recebimento_operacao_id = p_operacao_id) = cardinality(p_repasse_ids) then
    select coalesce(jsonb_agg(jsonb_build_object('repasse_id', r.id, 'imovel_id', r.imovel_id)), '[]'::jsonb)
      into v_resultados from public.repasses r
     where r.user_id = v_user and r.id = any(p_repasse_ids);
    return jsonb_build_object('ok', true, 'repetida', true, 'itens', v_resultados);
  end if;
  if exists (
    select 1 from public.repasses r
     where r.user_id = v_user and r.recebimento_operacao_id = p_operacao_id
  ) then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'operacao_reutilizada',
      'mensagem', 'Esta confirmação já foi usada com outro conjunto de repasses.'
    )));
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'repasse_id', r.id, 'codigo', 'estado_incompativel',
    'mensagem', 'O repasse já foi recebido ou cancelado.'
  )), '[]'::jsonb)
    into v_invalidos
    from public.repasses r
   where r.user_id = v_user and r.id = any(p_repasse_ids) and r.status <> 'pendente';
  if jsonb_array_length(v_invalidos) > 0 then
    return jsonb_build_object('ok', false, 'erros', v_invalidos);
  end if;

  update public.repasses r
     set status = 'recebido', data_recebimento = p_data_recebimento,
         recebido_por = v_user, recebido_em = now(), recebimento_operacao_id = p_operacao_id
   where r.user_id = v_user and r.id = any(p_repasse_ids);

  -- Compatibilidade: dashboards e integração antigos ainda leem o último fato
  -- financeiro do imóvel. Nenhum valor é inventado neste caminho.
  update public.imoveis i
     set comissao_recebida = true,
         comissao_recebida_data = recebido.ultima_data
    from (
      select r.imovel_id, max(r.data_recebimento) as ultima_data
        from public.repasses r
       where r.user_id = v_user and r.status = 'recebido'
         and r.imovel_id in (
           select selecionado.imovel_id from public.repasses selecionado
            where selecionado.user_id = v_user and selecionado.id = any(p_repasse_ids)
         )
       group by r.imovel_id
    ) recebido
   where i.user_id = v_user and i.id = recebido.imovel_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'repasse_id', r.id, 'imovel_id', r.imovel_id,
    'data_recebimento', r.data_recebimento
  ) order by r.id), '[]'::jsonb)
    into v_resultados from public.repasses r
   where r.user_id = v_user and r.id = any(p_repasse_ids);
  return jsonb_build_object(
    'ok', true, 'repetida', false, 'total_recebidos', cardinality(p_repasse_ids), 'itens', v_resultados
  );
end;
$$;

-- O snapshot e as datas previstas são fatos históricos; só os campos do
-- recebimento podem mudar depois da criação.
create or replace function private.proteger_snapshot_repasse()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.user_id is distinct from old.user_id
     or new.imovel_id is distinct from old.imovel_id
     or new.locacao_id is distinct from old.locacao_id
     or new.politica_id is distinct from old.politica_id
     or new.primeiro_vencimento is distinct from old.primeiro_vencimento
     or new.data_prevista is distinct from old.data_prevista
     or new.valor_previsto is distinct from old.valor_previsto
     or new.politica_snapshot is distinct from old.politica_snapshot
     or new.criado_por is distinct from old.criado_por
     or new.created_at is distinct from old.created_at then
    raise exception 'A regra e a previsão de um repasse existente são imutáveis.';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_repasses_snapshot_immutavel on public.repasses;
create trigger trg_repasses_snapshot_immutavel
  before update on public.repasses
  for each row execute function private.proteger_snapshot_repasse();

revoke all on function private.ler_data_iso(text) from public, anon, authenticated;
revoke all on function private.dias_vencimento_validos(smallint[]) from public, anon, authenticated;
-- Necessário para a CHECK de politicas_repasse rodar durante INSERT/UPDATE
-- autenticado. O schema private continua sem USAGE e a função não é exposta
-- como RPC pelo PostgREST.
grant execute on function private.dias_vencimento_validos(smallint[]) to authenticated, service_role;
revoke all on function private.adicionar_dias_uteis(date, integer) from public, anon, authenticated;
revoke all on function private.ajustar_fim_semana(date, text) from public, anon, authenticated;
revoke all on function private.calcular_datas_repasse(date, public.politicas_repasse, integer, date, date)
  from public, anon, authenticated;
revoke all on function private.prever_locacoes(uuid, uuid, jsonb, boolean) from public, anon, authenticated;
revoke all on function private.proteger_snapshot_repasse() from public, anon, authenticated;
revoke all on function private.validar_tenant_locacao() from public, anon, authenticated;
revoke all on function private.validar_tenant_repasse() from public, anon, authenticated;

revoke all on function public.prever_repasses_locacao(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.locar_imoveis_em_lote(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.receber_repasses_em_lote(uuid, uuid[], date) from public, anon, authenticated, service_role;
grant execute on function public.prever_repasses_locacao(uuid, jsonb) to authenticated;
grant execute on function public.locar_imoveis_em_lote(uuid, uuid, jsonb) to authenticated;
grant execute on function public.receber_repasses_em_lote(uuid, uuid[], date) to authenticated;


notify pgrst, 'reload schema';

-- Garimpo em Campo — correção contratual da RPC de merge (V7, §12.1).
-- Substitui somente o lock e a precedência das validações da definição C2e.
-- Uma chave user_id|menor_id|maior_id; exclusão bloqueia também a repetição.
-- Assinatura e permissões existentes são preservadas por CREATE OR REPLACE.
-- Lápide, histórico, denormalizados, agregados e tipo permanecem intactos.

create or replace function public.fundir_imoveis_identificados(
  p_sobrevivente_id uuid,
  p_absorvido_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_sobrevivente public.imoveis_identificados;
  v_absorvido public.imoveis_identificados;
  v_movidos integer := 0;
  v_lapides integer := 0;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_sobrevivente_id is null or p_absorvido_id is null then
    raise exception 'Os dois registros da fusão são obrigatórios.' using errcode = '22023';
  end if;
  -- Par canônico da V7: A/B e B/A disputam o mesmo lock transacional.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      v_user::text || '|' || least(p_sobrevivente_id::text, p_absorvido_id::text)
        || '|' || greatest(p_sobrevivente_id::text, p_absorvido_id::text),
      0
    )
  );

  select i.* into v_sobrevivente
    from public.imoveis_identificados i
   where i.id = p_sobrevivente_id and i.user_id = v_user
   for update;
  select i.* into v_absorvido
    from public.imoveis_identificados i
   where i.id = p_absorvido_id and i.user_id = v_user
   for update;

  if v_sobrevivente.id is null or v_absorvido.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if p_sobrevivente_id = p_absorvido_id then
    return jsonb_build_object('ok', false, 'codigo', 'fusao_em_si_mesmo');
  end if;

  -- Exclusão bloqueia os dois lados, inclusive uma repetição já concluída.
  if v_sobrevivente.exclusao_solicitada_em is not null
     or v_absorvido.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- Já fundido NESTE sobrevivente e sem exclusão pendente: idempotente.
  if v_absorvido.situacao = 'fundido'
     and v_absorvido.fundido_em_imovel_id = p_sobrevivente_id then
    return jsonb_build_object('ok', true, 'repetida', true,
      'sobrevivente_id', p_sobrevivente_id, 'absorvido_id', p_absorvido_id);
  end if;

  -- Lápide nem absorve nem é absorvida de novo; promovido/promovendo ficariam
  -- com o vínculo do Pipeline órfão. É o que torna cadeia e loop impossíveis.
  if v_sobrevivente.situacao in ('fundido', 'promovido', 'promovendo')
     or v_absorvido.situacao in ('fundido', 'promovido', 'promovendo') then
    return jsonb_build_object('ok', false, 'codigo', 'situacao_incompativel',
      'sobrevivente', v_sobrevivente.situacao, 'absorvido', v_absorvido.situacao);
  end if;

  -- 1. A lápide primeiro: é ela que autoriza o reparenteamento no gatilho.
  update public.imoveis_identificados i
     set situacao = 'fundido',
         fundido_em = now(),
         fundido_em_imovel_id = p_sobrevivente_id
   where i.id = p_absorvido_id;

  -- 2. Ponteiro canônico: quem apontava para o absorvido passa a apontar o
  --    sobrevivente. Nunca se forma cadeia A→B→C.
  update public.imoveis_identificados i
     set fundido_em_imovel_id = p_sobrevivente_id
   where i.user_id = v_user
     and i.fundido_em_imovel_id = p_absorvido_id
     and i.id <> p_absorvido_id;
  get diagnostics v_lapides = row_count;

  -- 3. Histórico muda de pai preservando `id`, `observado_em` e revisão. O
  --    gatilho do C2c recalcula os dois lados a cada linha movida.
  update public.imoveis_identificados_avistamentos a
     set imovel_identificado_id = p_sobrevivente_id
   where a.imovel_identificado_id = p_absorvido_id;
  get diagnostics v_movidos = row_count;

  -- 4. O denormalizado acompanha. Caminho de Storage NÃO muda.
  update public.imoveis_identificados_fotos f
     set imovel_identificado_id = p_sobrevivente_id
   where f.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_classificacoes c
     set imovel_identificado_id = p_sobrevivente_id
   where c.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_etiquetas e
     set imovel_identificado_id = p_sobrevivente_id
   where e.imovel_identificado_id = p_absorvido_id;

  -- 5. Recálculo explícito dos DOIS lados: determinístico mesmo quando zero
  --    avistamentos se moveram. É total, logo idempotente.
  perform private.recalcular_agregados_identificado(p_absorvido_id);
  perform private.recalcular_agregados_identificado(p_sobrevivente_id);

  -- 6. Tipo NÃO é reinferido: é decisão, não derivação. Só herda quando o
  --    sobrevivente não tinha nenhum, e aí a proveniência vem inteira.
  if v_sobrevivente.tipo is null and v_absorvido.tipo is not null then
    update public.imoveis_identificados i
       set tipo = v_absorvido.tipo,
           tipo_origem = v_absorvido.tipo_origem,
           tipo_confianca = v_absorvido.tipo_confianca,
           tipo_estado = v_absorvido.tipo_estado,
           tipo_definido_em = v_absorvido.tipo_definido_em,
           tipo_classificacao_id = v_absorvido.tipo_classificacao_id,
           tipo_avistamento_id = v_absorvido.tipo_avistamento_id,
           tipo_confirmado_por = v_absorvido.tipo_confirmado_por,
           tipo_confirmado_em = v_absorvido.tipo_confirmado_em
     where i.id = p_sobrevivente_id;
  end if;

  return jsonb_build_object(
    'ok', true, 'repetida', false,
    'sobrevivente_id', p_sobrevivente_id,
    'absorvido_id', p_absorvido_id,
    'avistamentos_movidos', v_movidos,
    'lapides_repontuadas', v_lapides
  );
end;
$$;

-- Garimpo em Campo — correção contratual do reuso em concluir_classificacao (V7, §8.3).
-- Substitui somente a seleção de origem do ramo `modo='reuso'` da definição C2d:
-- a fonte é a execução apontada por `reusada_de_classificacao_id`, e o estado
-- mutável das linhas dela deixa de condicionar a cópia. Caso que motivou: rev 1
-- classificada, rev 2 corrige o texto (etiquetas viram `desatualizada`), rev 3
-- volta ao texto original — o reuso concluía com zero etiquetas.
-- Assinatura, permissões, claim, supersessão, `ja_confirmada`, snapshot temporal
-- e o ramo modelo permanecem intactos por CREATE OR REPLACE.

create or replace function public.concluir_classificacao(
  p_user_id uuid,
  p_run_id uuid,
  p_lease_token uuid,
  p_tipo_sugerido text,
  p_tipo_confianca smallint,
  p_etiquetas jsonb,
  p_contadores jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_run public.imoveis_identificados_classificacoes;
  v_avistamento public.imoveis_identificados_avistamentos;
  v_identidade public.imoveis_identificados;
  v_etiquetas jsonb;
  v_tipo text;
  v_tipo_confianca smallint;
  v_corrente boolean;
  v_aplica_tipo boolean;
  v_ja_confirmada integer := 0;
  v_reafirmadas integer := 0;
  v_inseridas integer := 0;
begin
  if p_user_id is null then
    raise exception 'Usuário do servidor obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário do servidor divergente da sessão.' using errcode = '42501';
  end if;

  select c.* into v_run
    from public.imoveis_identificados_classificacoes c
   where c.id = p_run_id
     and c.user_id = p_user_id
   for update;

  if v_run.id is null then
    raise exception 'Execução de classificação não encontrada.' using errcode = 'P0002';
  end if;

  -- Idempotência do fecho: concluir de novo não duplica etiqueta nem contador.
  if v_run.estado = 'concluida' then
    return jsonb_build_object('ok', true, 'repetida', true, 'run_id', v_run.id);
  end if;

  if v_run.estado <> 'processando'
     or v_run.lease_token is null
     or v_run.lease_token <> p_lease_token
     or v_run.lease_expira_em <= now() then
    return jsonb_build_object('ok', false, 'codigo', 'lease_invalido');
  end if;

  select a.* into v_avistamento
    from public.imoveis_identificados_avistamentos a
   where a.id = v_run.avistamento_id;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_run.imovel_identificado_id
   for update;

  -- Exclusão iniciada depois do claim: não conclui, não toca o avistamento.
  if v_identidade.exclusao_solicitada_em is not null then
    update public.imoveis_identificados_classificacoes
       set estado = 'abandonada', lease_token = null, lease_expira_em = null
     where id = v_run.id;
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- A observação foi corrigida durante a chamada: o gatilho do C2c já subiu a
  -- revisão e devolveu o avistamento a `pendente`. Este resultado é de um
  -- texto que não existe mais.
  if v_avistamento.observacao_revisao <> v_run.observacao_revisao then
    update public.imoveis_identificados_classificacoes
       set estado = 'abandonada', lease_token = null, lease_expira_em = null
     where id = v_run.id;
    return jsonb_build_object('ok', false, 'codigo', 'revisao_desatualizada');
  end if;

  if v_run.modo = 'reuso' then
    -- Payload ignorado: reconstrói a SAÍDA da execução de origem, ancorada
    -- no `classificacao_id` que `iniciar_classificacao` escolheu. O estado
    -- atual de cada linha (`desatualizada`, `substituida`, `contestada`…) é
    -- ciclo de vida da afirmação histórica, não identidade do resultado:
    -- filtrar por ele fazia o reuso perder etiquetas quando a observação
    -- foi corrigida e depois voltou ao texto original. A linha nova nasce
    -- sempre 'inferida' — confirmação humana NUNCA é copiada.
    select coalesce(jsonb_agg(jsonb_build_object(
             'categoria', e.categoria,
             'codigo', e.codigo,
             'confianca', e.confianca,
             'modelo', e.modelo,
             'versao_classificador', e.versao_classificador
           )), '[]'::jsonb)
      into v_etiquetas
      from public.imoveis_identificados_etiquetas e
     where e.classificacao_id = v_run.reusada_de_classificacao_id;

    select o.tipo_sugerido, o.tipo_confianca
      into v_tipo, v_tipo_confianca
      from public.imoveis_identificados_classificacoes o
     where o.id = v_run.reusada_de_classificacao_id;
  else
    select coalesce(jsonb_agg(jsonb_build_object(
             'categoria', x.categoria,
             'codigo', x.codigo,
             'confianca', x.confianca,
             'modelo', v_run.modelo,
             'versao_classificador', v_run.versao_classificador
           )), '[]'::jsonb)
      into v_etiquetas
      from jsonb_to_recordset(coalesce(p_etiquetas, '[]'::jsonb))
           as x(categoria text, codigo text, confianca smallint)
     where coalesce(trim(x.categoria), '') <> ''
       and coalesce(trim(x.codigo), '') <> ''
       and x.confianca is not null;

    v_tipo := nullif(trim(coalesce(p_tipo_sugerido, '')), '');
    v_tipo_confianca := p_tipo_confianca;
  end if;

  -- Quantas do resultado já têm assinatura humana: não são tocadas.
  select count(*) into v_ja_confirmada
    from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
   where exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = x.categoria
        and e.codigo = x.codigo
        and e.estado = 'confirmada'
   );

  -- Supersessão: só o que esta execução NÃO reafirmou sai de vigente. O que
  -- ela reafirmou fica na linha antiga (não duplica), e a confirmada nunca é
  -- rebaixada. A linha substituída CONTINUA na tabela — histórico não encolhe.
  update public.imoveis_identificados_etiquetas e
     set estado = 'substituida',
         substituida_em = now(),
         substituida_por_classificacao_id = v_run.id
   where e.avistamento_id = v_run.avistamento_id
     and e.estado = 'inferida'
     and not exists (
       select 1 from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
        where x.categoria = e.categoria and x.codigo = e.codigo
     );

  select count(*) into v_reafirmadas
    from jsonb_to_recordset(v_etiquetas) as x(categoria text, codigo text)
   where exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = x.categoria
        and e.codigo = x.codigo
        and e.estado = 'inferida'
   );

  with desejadas as (
    select distinct on (x.categoria, x.codigo)
           x.categoria, x.codigo, x.confianca, x.modelo, x.versao_classificador
      from jsonb_to_recordset(v_etiquetas)
           as x(categoria text, codigo text, confianca smallint,
                modelo text, versao_classificador integer)
     order by x.categoria, x.codigo, x.confianca desc nulls last
  )
  insert into public.imoveis_identificados_etiquetas (
    imovel_identificado_id, avistamento_id, classificacao_id, user_id,
    categoria, codigo, origem, confianca, estado, modelo,
    versao_catalogo, versao_classificador, revisao_observacao, observado_em
  )
  select v_run.imovel_identificado_id, v_run.avistamento_id, v_run.id, p_user_id,
         d.categoria, d.codigo, 'ia-texto', d.confianca, 'inferida', d.modelo,
         v_run.versao_catalogo, d.versao_classificador,
         v_run.observacao_revisao, v_avistamento.observado_em
    from desejadas d
   where not exists (
     select 1 from public.imoveis_identificados_etiquetas e
      where e.avistamento_id = v_run.avistamento_id
        and e.categoria = d.categoria
        and e.codigo = d.codigo
        and e.estado in ('inferida', 'confirmada')
   );
  get diagnostics v_inseridas = row_count;

  -- O avistamento fecha com os quatro campos juntos: a bicondicional do C2a
  -- não admite meio estado.
  update public.imoveis_identificados_avistamentos a
     set classificacao_estado = 'concluida',
         classificacao_id = v_run.id,
         classificacao_em = now(),
         fingerprint = v_run.fingerprint
   where a.id = v_run.avistamento_id;

  -- SNAPSHOT TEMPORAL: reprocessar o passado não reescreve o presente.
  -- Só a execução do avistamento CORRENTE está autorizada a mover o snapshot.
  v_corrente := v_identidade.avistamento_corrente_id is not null
                and v_identidade.avistamento_corrente_id = v_run.avistamento_id;

  -- Tipo só pelas regras canônicas: manual e confirmado vencem inferência
  -- posterior, e sugestão nula não apaga tipo conhecido. A confiança é
  -- obrigatória porque o CHECK de `ia-texto` exige proveniência completa.
  v_aplica_tipo := v_corrente
                   and v_tipo is not null
                   and v_tipo_confianca is not null
                   and coalesce(v_identidade.tipo_origem, '') <> 'manual'
                   and coalesce(v_identidade.tipo_estado, '') <> 'confirmado';

  if v_aplica_tipo then
    update public.imoveis_identificados i
       set tipo = v_tipo,
           tipo_origem = 'ia-texto',
           tipo_confianca = v_tipo_confianca,
           tipo_estado = 'inferido',
           tipo_definido_em = now(),
           tipo_classificacao_id = v_run.id,
           tipo_avistamento_id = v_run.avistamento_id,
           tipo_confirmado_por = null,
           tipo_confirmado_em = null
     where i.id = v_run.imovel_identificado_id;
  end if;

  update public.imoveis_identificados_classificacoes c
     set estado = 'concluida',
         concluida_em = now(),
         lease_token = null,
         lease_expira_em = null,
         tipo_sugerido = v_tipo,
         tipo_confianca = v_tipo_confianca,
         snapshot_aplicado = v_corrente,
         sugeridas = greatest(
           coalesce((p_contadores->>'sugeridas')::integer, 0),
           v_inseridas + v_reafirmadas + v_ja_confirmada
         ),
         aplicadas = v_inseridas + v_reafirmadas,
         abaixo_do_piso = coalesce((p_contadores->>'abaixo_do_piso')::integer, 0),
         fora_do_catalogo = coalesce((p_contadores->>'fora_do_catalogo')::integer, 0),
         sem_evidencia = coalesce((p_contadores->>'sem_evidencia')::integer, 0),
         ja_confirmada = v_ja_confirmada
   where c.id = v_run.id;

  return jsonb_build_object(
    'ok', true,
    'repetida', false,
    'run_id', v_run.id,
    'modo', v_run.modo,
    'aplicadas', v_inseridas + v_reafirmadas,
    'inseridas', v_inseridas,
    'reafirmadas', v_reafirmadas,
    'ja_confirmada', v_ja_confirmada,
    'snapshot_aplicado', v_corrente,
    'tipo_aplicado', v_aplica_tipo
  );
end;
$$;

-- Garimpo em Campo — reuso restrito a execução reconstruível (V7, §8.3).
-- Substitui somente a busca de reuso de iniciar_classificacao da definição C2d:
-- a candidata precisa ter TODO o resultado materializado em linhas próprias
-- (`ja_confirmada = 0` e `aplicadas` = número de etiquetas com o seu
-- classificacao_id). Reuso é otimização: sem prova de reconstrução integral,
-- não há reuso parcial — cai para `modo='modelo'`. Claim, lease, advisory lock,
-- idempotência, exclusão e permissões permanecem intactos por CREATE OR REPLACE.

create or replace function public.iniciar_classificacao(
  p_user_id uuid,
  p_avistamento_id uuid,
  p_fingerprint text,
  p_modelo text,
  p_esforco text,
  p_versao_catalogo integer,
  p_versao_classificador integer,
  p_confianca_minima smallint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_avistamento public.imoveis_identificados_avistamentos;
  v_exclusao timestamptz;
  v_concluida uuid;
  v_ocupada uuid;
  v_reuso uuid;
  v_modo text;
  v_lease uuid;
  v_run uuid;
begin
  if p_user_id is null then
    raise exception 'Usuário do servidor obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário do servidor divergente da sessão.' using errcode = '42501';
  end if;
  if p_avistamento_id is null or coalesce(trim(p_fingerprint), '') = ''
     or coalesce(trim(p_modelo), '') = ''
     or p_versao_catalogo is null or p_versao_classificador is null
     or p_confianca_minima is null then
    raise exception 'Dados de classificação incompletos.' using errcode = '22023';
  end if;

  -- Serializa a decisão por avistamento. Avistamentos diferentes do mesmo
  -- imóvel seguem em paralelo, o que é correto.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('classificar:' || p_user_id::text || ':' || p_avistamento_id::text, 0)
  );

  select a.* into v_avistamento
    from public.imoveis_identificados_avistamentos a
   where a.id = p_avistamento_id
     and a.user_id = p_user_id;

  -- Posse cruzada e inexistência caem no MESMO erro, de propósito.
  if v_avistamento.id is null then
    raise exception 'Avistamento não encontrado.' using errcode = 'P0002';
  end if;

  select i.exclusao_solicitada_em into v_exclusao
    from public.imoveis_identificados i
   where i.id = v_avistamento.imovel_identificado_id;

  if v_exclusao is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- Idempotência: mesma entrada, na revisão vigente, nunca roda duas vezes.
  select c.id into v_concluida
    from public.imoveis_identificados_classificacoes c
   where c.avistamento_id = p_avistamento_id
     and c.observacao_revisao = v_avistamento.observacao_revisao
     and c.fingerprint = p_fingerprint
     and c.estado = 'concluida'
   limit 1;

  if v_concluida is not null then
    return jsonb_build_object('ok', true, 'repetida', true, 'run_id', v_concluida);
  end if;

  -- Lease vencido é execução abandonada: libera o claim sem perder o evento.
  update public.imoveis_identificados_classificacoes c
     set estado = 'abandonada',
         lease_token = null,
         lease_expira_em = null
   where c.avistamento_id = p_avistamento_id
     and c.estado = 'processando'
     and c.lease_expira_em <= now();

  select c.id into v_ocupada
    from public.imoveis_identificados_classificacoes c
   where c.avistamento_id = p_avistamento_id
     and c.estado = 'processando'
   limit 1;

  if v_ocupada is not null then
    return jsonb_build_object('ok', false, 'ocupado', true, 'run_id', v_ocupada);
  end if;

  -- Reuso: mesmo fingerprint já concluído no MESMO imóvel — seja em outro
  -- avistamento, seja numa revisão anterior deste. Economiza token, nunca
  -- evento: o run de reuso é real e gera as próprias etiquetas.
  --
  -- Só é fonte a execução cujo resultado o banco PROVA reconstruir inteiro
  -- pelas linhas dela (classificacao_id). `concluir_classificacao` não
  -- duplica etiqueta reafirmada (fica na linha do run anterior) nem toca a já
  -- confirmada — e não registra QUAL código foi reafirmado. Logo, um run com
  -- `ja_confirmada > 0` ou com `aplicadas` maior que o número de linhas
  -- próprias tem parte do resultado fora das suas linhas e não serve de
  -- fonte: cai para o modelo. Correção vale mais que token. As linhas de um
  -- run nunca somem (append-only, sem delete, o reuso copia em vez de mover),
  -- então a contagem é determinística. Entre as seguras, a mais recente.
  select c.id into v_reuso
    from public.imoveis_identificados_classificacoes c
   where c.user_id = p_user_id
     and c.imovel_identificado_id = v_avistamento.imovel_identificado_id
     and c.fingerprint = p_fingerprint
     and c.estado = 'concluida'
     and c.ja_confirmada = 0
     and c.aplicadas = (
       select count(*)
         from public.imoveis_identificados_etiquetas e
        where e.classificacao_id = c.id
     )
   order by c.concluida_em desc nulls last, c.iniciada_em desc
   limit 1;

  v_modo := case when v_reuso is null then 'modelo' else 'reuso' end;
  v_lease := gen_random_uuid();

  insert into public.imoveis_identificados_classificacoes (
    avistamento_id, imovel_identificado_id, user_id, estado, modo,
    reusada_de_classificacao_id, observacao_revisao, fingerprint, modelo, esforco,
    versao_catalogo, versao_classificador, confianca_minima,
    lease_token, lease_expira_em
  ) values (
    p_avistamento_id, v_avistamento.imovel_identificado_id, p_user_id, 'processando', v_modo,
    v_reuso, v_avistamento.observacao_revisao, p_fingerprint, p_modelo,
    nullif(trim(coalesce(p_esforco, '')), ''),
    p_versao_catalogo, p_versao_classificador, p_confianca_minima,
    v_lease, now() + interval '2 minutes'
  )
  returning id into v_run;

  return jsonb_build_object(
    'ok', true,
    'repetida', false,
    'ocupado', false,
    'run_id', v_run,
    'lease_token', v_lease,
    'modo', v_modo,
    'reusada_de', v_reuso
  );
end;
$$;

-- ============================================================
-- M3/M4 — TRANSIÇÃO DE DISPONIBILIDADE (função interna única, RPCs e trigger)
-- Espelho de supabase/migrations/20260921120000_transicao_disponibilidade.sql.
-- ============================================================
-- ------------------------------------------------------------
-- 1. Colunas e restrições
-- ------------------------------------------------------------
alter table public.mensagens_agendadas
  add column if not exists imoveis_consultados uuid[],
  add column if not exists consolidada_em_mensagem_id uuid,
  add column if not exists reagendada_em timestamptz,
  add column if not exists reagendamento_motivo text,
  add column if not exists data_envio_original timestamptz;

alter table public.mensagens_agendadas
  drop constraint if exists mensagens_agendadas_cancelamento_motivo_check;
alter table public.mensagens_agendadas
  add constraint mensagens_agendadas_cancelamento_motivo_check
  check (
    cancelamento_motivo is null
    or cancelamento_motivo in (
      'usuario',
      'imovel-indisponivel',
      'disponibilidade-confirmada',
      'imovel-excluido',
      'contato-consolidado'
    )
  );

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_consolidada_fkey'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_consolidada_fkey
      foreign key (consolidada_em_mensagem_id)
      references public.mensagens_agendadas (id)
      on delete set null;
  end if;

  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_consolidada_coerente_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_consolidada_coerente_check
      check (
        consolidada_em_mensagem_id is null
        or cancelamento_motivo = 'contato-consolidado'
      );
  end if;

  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_reagendamento_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_reagendamento_check
      check (
        (reagendada_em is null and reagendamento_motivo is null)
        or (
          reagendada_em is not null
          and reagendamento_motivo in ('disponibilidade-confirmada')
          and data_envio_original is not null
        )
      );
  end if;
end $$;

-- ------------------------------------------------------------
-- 2. Constantes gêmeas do TypeScript (há teste amarrando as duas)
-- ------------------------------------------------------------
create schema if not exists private;

-- Reserva de consolidação (M3, dois tempos). Enquanto a mensagem única do
-- proprietário ainda não saiu, cada candidata absorvível fica `processando`
-- com `reservada_para_mensagem_id` apontando para a âncora: é isso que
-- distingue, no banco, "reservada para uma consolidação" de "reclamada para
-- envio". A coluna nunca significa consolidação concluída: no sucesso ela é
-- limpa e `consolidada_em_mensagem_id` assume; na desistência antes do POST
-- ela é limpa e a linha volta a `agendada`; na interrupção/resultado incerto
-- a linha vira `erro` e o vínculo fica para auditoria. Sem default, sem
-- backfill: linhas existentes seguem nulas.
alter table public.mensagens_agendadas
  add column if not exists reservada_para_mensagem_id uuid;

do $$
begin
  -- Chave (id, user_id) para a FK composta respeitar o tenant, como
  -- `agenda_id_user_id_key` fez para a agenda no M1.
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_id_user_id_key'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_id_user_id_key unique (id, user_id);
  end if;

  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_reserva_usuario_fkey'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_reserva_usuario_fkey
      foreign key (reservada_para_mensagem_id, user_id)
      references public.mensagens_agendadas (id, user_id)
      on delete set null (reservada_para_mensagem_id);
  end if;

  -- Sem autorreserva, e só nos dois estados em que uma reserva faz sentido:
  -- `processando` (viva) ou `erro` (interrompida/incerta, vínculo de
  -- auditoria). `agendada`, `enviada` e `cancelada` nunca carregam reserva,
  -- o que também impede o navegador (RLS só escreve agendada/cancelada) de
  -- forjar uma.
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'mensagens_agendadas_reserva_coerente_check'
       and conrelid = 'public.mensagens_agendadas'::regclass
  ) then
    alter table public.mensagens_agendadas
      add constraint mensagens_agendadas_reserva_coerente_check
      check (
        reservada_para_mensagem_id is null
        or (
          reservada_para_mensagem_id <> id
          and status in ('processando', 'erro')
        )
      );
  end if;
end $$;

create index if not exists mensagens_agendadas_reserva_idx
  on public.mensagens_agendadas (reservada_para_mensagem_id)
  where reservada_para_mensagem_id is not null;

-- DISPONIBILIDADE_STATUS_ALVO em web/lib/calculo/followup.ts.
create or replace function private.disponibilidade_status_alvo()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['Angariado', 'Autorização assinada', 'Publicado']::text[];
$$;

-- VERIFICACAO_DISPONIBILIDADE_DIAS em web/lib/constantes.ts.
create or replace function private.verificacao_disponibilidade_dias()
returns integer
language sql
immutable
set search_path = ''
as $$
  select 60;
$$;

revoke all on function private.disponibilidade_status_alvo() from public, anon, authenticated;
revoke all on function private.verificacao_disponibilidade_dias() from public, anon, authenticated;

-- ------------------------------------------------------------
-- 3. A função interna única
-- ------------------------------------------------------------
-- Recebe o imóvel E o dono explicitamente. Toda leitura e escrita filtra
-- por p_user_id; um imóvel de outra conta é ignorado sem erro. Idempotente:
-- repetir a mesma chamada não cancela, reagenda nem cria nada de novo.
--
-- p_mensagem_processando: a linha que o worker já reclamou (`processando`)
-- e que precisa participar da transição na mesma transação. Só o servidor
-- passa esse argumento; a RPC pública o ignora para quem não é service_role.
create or replace function private.aplicar_transicao_disponibilidade(
  p_imovel_id uuid,
  p_user_id uuid,
  p_acao text,
  p_data_confirmacao date,
  p_origem text,
  p_motivo text,
  p_mensagem_processando uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_imovel record;
  v_alvo date;
  v_origem_agenda text;
  v_lembrete_id uuid;
  v_lembretes_removidos integer := 0;
  v_lembretes_concluidos integer := 0;
  v_mensagens_canceladas integer := 0;
  v_mensagens_reagendadas integer := 0;
  v_lembrete_criado boolean := false;
  v_primeira uuid;
begin
  if p_imovel_id is null or p_user_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'parametros-invalidos');
  end if;
  if p_origem is null or p_origem not in ('usuario', 'automacao', 'worker') then
    raise exception 'Origem de transição inválida.' using errcode = '22023';
  end if;
  if p_acao is null or p_acao not in ('encerrar', 'confirmar') then
    raise exception 'Ação de transição inválida.' using errcode = '22023';
  end if;

  select i.id, i.user_id, i.status, i.retirado, i.codigo, i.endereco
    into v_imovel
    from public.imoveis i
   where i.id = p_imovel_id
     and i.user_id = p_user_id
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'imovel-nao-encontrado');
  end if;

  -- A agenda não aceita origem 'worker'; para ela, tudo que não é pessoa é automação.
  v_origem_agenda := case when p_origem = 'usuario' then 'usuario' else 'automacao' end;

  if p_acao = 'encerrar' then
    with removidos as (
      delete from public.agenda a
       where a.user_id = p_user_id
         and a.imovel_id = p_imovel_id
         and a.is_verificacao_disponibilidade
         and coalesce(a.done, false) = false
      returning a.id
    )
    select count(*) into v_lembretes_removidos from removidos;

    with canceladas as (
      update public.mensagens_agendadas m
         set status = 'cancelada',
             cancelamento_motivo = coalesce(p_motivo, 'imovel-indisponivel'),
             cancelamento_origem = p_origem,
             cancelada_em = now(),
             updated_at = now()
       where m.user_id = p_user_id
         and m.imovel_id = p_imovel_id
         and m.tipo = 'verificacao-disponibilidade'
         and (
           m.status = 'agendada'
           or (p_mensagem_processando is not null and m.id = p_mensagem_processando and m.status = 'processando')
         )
      returning m.id
    )
    select count(*) into v_mensagens_canceladas from canceladas;

    return jsonb_build_object(
      'ok', true, 'acao', 'encerrar',
      'lembretes_removidos', v_lembretes_removidos,
      'mensagens_canceladas', v_mensagens_canceladas
    );
  end if;

  -- p_acao = 'confirmar'
  if p_data_confirmacao is null then
    raise exception 'Confirmação de disponibilidade exige a data da evidência.' using errcode = '22023';
  end if;
  if coalesce(v_imovel.retirado, false) or not (v_imovel.status = any (private.disponibilidade_status_alvo())) then
    return jsonb_build_object('ok', true, 'acao', 'ignorada', 'motivo', 'imovel-fora-do-alvo');
  end if;

  v_alvo := p_data_confirmacao + private.verificacao_disponibilidade_dias();

  -- Lembrete: nunca é movido para antes; se já existe um aberto em v_alvo ou
  -- depois, nada muda. Senão, os abertos são concluídos com o motivo e nasce
  -- um só em v_alvo.
  select a.id into v_lembrete_id
    from public.agenda a
   where a.user_id = p_user_id
     and a.imovel_id = p_imovel_id
     and a.is_verificacao_disponibilidade
     and coalesce(a.done, false) = false
     and a.date >= v_alvo
   order by a.date, a.id
   limit 1;

  if v_lembrete_id is null then
    perform pg_catalog.set_config('angario.agenda_source', v_origem_agenda, true);
    perform pg_catalog.set_config('angario.agenda_reason', coalesce(p_motivo, 'disponibilidade-confirmada'), true);
    perform pg_catalog.set_config('angario.agenda_action_id', '', true);

    with concluidos as (
      update public.agenda a
         set done = true
       where a.user_id = p_user_id
         and a.imovel_id = p_imovel_id
         and a.is_verificacao_disponibilidade
         and coalesce(a.done, false) = false
      returning a.id
    )
    select count(*) into v_lembretes_concluidos from concluidos;

    insert into public.agenda (
      user_id, title, type, date, hora, imovel_id, notes, done, is_verificacao_disponibilidade
    ) values (
      p_user_id,
      'Verificar disponibilidade — ' || coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
      'Follow-up',
      v_alvo,
      null,
      p_imovel_id,
      'Lembrete automático: confirme novamente com o proprietário se o imóvel segue disponível.',
      false,
      true
    )
    returning id into v_lembrete_id;
    v_lembrete_criado := true;

    perform pg_catalog.set_config('angario.agenda_source', '', true);
    perform pg_catalog.set_config('angario.agenda_reason', '', true);
  end if;

  -- Mensagens: a mais antiga que venceria antes de v_alvo é movida para
  -- v_alvo (mesma hora do dia, no fuso operacional); as demais do mesmo
  -- imóvel nessa condição são canceladas, porque não se pergunta duas vezes.
  select m.id into v_primeira
    from public.mensagens_agendadas m
   where m.user_id = p_user_id
     and m.imovel_id = p_imovel_id
     and m.tipo = 'verificacao-disponibilidade'
     and (
       m.status = 'agendada'
       or (p_mensagem_processando is not null and m.id = p_mensagem_processando and m.status = 'processando')
     )
     and (m.data_envio at time zone 'America/Sao_Paulo')::date < v_alvo
   order by m.data_envio, m.id
   limit 1;

  if v_primeira is not null then
    update public.mensagens_agendadas m
       set status = 'agendada',
           data_envio_original = coalesce(m.data_envio_original, m.data_envio),
           data_envio = ((v_alvo::timestamp + (m.data_envio at time zone 'America/Sao_Paulo')::time) at time zone 'America/Sao_Paulo'),
           reagendada_em = now(),
           reagendamento_motivo = 'disponibilidade-confirmada',
           erro = null,
           updated_at = now()
     where m.id = v_primeira
       and m.user_id = p_user_id;
    v_mensagens_reagendadas := 1;

    with canceladas as (
      update public.mensagens_agendadas m
         set status = 'cancelada',
             cancelamento_motivo = 'disponibilidade-confirmada',
             cancelamento_origem = p_origem,
             cancelada_em = now(),
             updated_at = now()
       where m.user_id = p_user_id
         and m.imovel_id = p_imovel_id
         and m.tipo = 'verificacao-disponibilidade'
         and m.id <> v_primeira
         and (
           m.status = 'agendada'
           or (p_mensagem_processando is not null and m.id = p_mensagem_processando and m.status = 'processando')
         )
         and (m.data_envio at time zone 'America/Sao_Paulo')::date < v_alvo
      returning m.id
    )
    select count(*) into v_mensagens_canceladas from canceladas;
  end if;

  return jsonb_build_object(
    'ok', true, 'acao', 'confirmar',
    'proxima_verificacao', v_alvo,
    'lembrete_id', v_lembrete_id,
    'lembrete_criado', v_lembrete_criado,
    'lembretes_concluidos', v_lembretes_concluidos,
    'mensagens_reagendadas', v_mensagens_reagendadas,
    'mensagens_canceladas', v_mensagens_canceladas
  );
end;
$$;

revoke all on function private.aplicar_transicao_disponibilidade(uuid, uuid, text, date, text, text, uuid)
  from public, anon, authenticated;

-- ------------------------------------------------------------
-- 4. RPCs públicas: só autorização e contexto
-- ------------------------------------------------------------
-- Dono: auth.uid() no browser; sob service_role, o user_id da própria linha
-- do imóvel (padrão de registrar_comparavel_mercado). Origem: 'usuario' com
-- sessão, 'worker' sem ela. `p_mensagem_processando` só vale sob service_role.
create or replace function private.dono_para_transicao_disponibilidade(p_imovel_id uuid)
returns table (user_id uuid, origem text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is not null then
    return query select v_uid, 'usuario'::text;
    return;
  end if;
  -- Em função security definer `current_user` é o dono da função, não o
  -- papel da requisição: o papel vem do JWT, como em proteger_auditoria_agenda.
  if (select auth.role()) = 'service_role' then
    return query
      select i.user_id, 'worker'::text
        from public.imoveis i
       where i.id = p_imovel_id;
    return;
  end if;
  raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
end;
$$;
revoke all on function private.dono_para_transicao_disponibilidade(uuid) from public, anon, authenticated;

create or replace function public.registrar_confirmacao_disponibilidade(
  p_imovel_id uuid,
  p_data_confirmacao date,
  p_motivo text default 'disponibilidade-confirmada',
  p_mensagem_processando uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dono record;
begin
  select * into v_dono from private.dono_para_transicao_disponibilidade(p_imovel_id);
  if v_dono.user_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'imovel-nao-encontrado');
  end if;
  return private.aplicar_transicao_disponibilidade(
    p_imovel_id,
    v_dono.user_id,
    'confirmar',
    p_data_confirmacao,
    v_dono.origem,
    coalesce(p_motivo, 'disponibilidade-confirmada'),
    case when v_dono.origem = 'worker' then p_mensagem_processando else null end
  );
end;
$$;

create or replace function public.encerrar_disponibilidade_imovel(
  p_imovel_id uuid,
  p_motivo text default 'imovel-indisponivel',
  p_mensagem_processando uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_dono record;
begin
  select * into v_dono from private.dono_para_transicao_disponibilidade(p_imovel_id);
  if v_dono.user_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'imovel-nao-encontrado');
  end if;
  if p_motivo is not null and p_motivo not in ('imovel-indisponivel', 'imovel-excluido') then
    raise exception 'Motivo de encerramento inválido.' using errcode = '22023';
  end if;
  return private.aplicar_transicao_disponibilidade(
    p_imovel_id,
    v_dono.user_id,
    'encerrar',
    null,
    v_dono.origem,
    coalesce(p_motivo, 'imovel-indisponivel'),
    case when v_dono.origem = 'worker' then p_mensagem_processando else null end
  );
end;
$$;

revoke all on function public.registrar_confirmacao_disponibilidade(uuid, date, text, uuid) from public, anon;
grant execute on function public.registrar_confirmacao_disponibilidade(uuid, date, text, uuid) to authenticated, service_role;
revoke all on function public.encerrar_disponibilidade_imovel(uuid, text, uuid) from public, anon;
grant execute on function public.encerrar_disponibilidade_imovel(uuid, text, uuid) to authenticated, service_role;

-- ------------------------------------------------------------
-- 5. Trigger: rede final, com NEW.id e NEW.user_id
-- ------------------------------------------------------------
create or replace function public.reagir_transicao_disponibilidade_imovel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_saiu_do_alvo boolean;
begin
  v_saiu_do_alvo :=
    (coalesce(new.retirado, false) and not coalesce(old.retirado, false))
    or (
      new.status is distinct from old.status
      and not (new.status = any (private.disponibilidade_status_alvo()))
    );
  if not v_saiu_do_alvo then
    return new;
  end if;

  begin
    perform private.aplicar_transicao_disponibilidade(
      new.id, new.user_id, 'encerrar', null, 'automacao', 'imovel-indisponivel', null
    );
  exception when others then
    -- Nunca derruba a mudança de status; fica registrado para quem opera.
    insert into public.log_eventos (user_id, categoria, nivel, evento, detalhe)
    values (new.user_id, 'whatsapp', 'erro', 'transicao-disponibilidade-falhou', sqlstate);
  end;
  return new;
end;
$$;
revoke all on function public.reagir_transicao_disponibilidade_imovel() from public, anon, authenticated;

drop trigger if exists trg_transicao_disponibilidade_imovel on public.imoveis;
create trigger trg_transicao_disponibilidade_imovel
  after update of status, retirado on public.imoveis
  for each row execute function public.reagir_transicao_disponibilidade_imovel();

-- ------------------------------------------------------------
-- 6. Efetivação atômica da consolidação (só depois do POST aceito)
-- ------------------------------------------------------------
-- Espelho de supabase/migrations/20260930120000_consolidacao_identidade_conta.sql
-- (Fase 1a-C2.1b.2), que substituiu o corpo original do M3/M4.
--
-- Uma transação só: as reservadas da âncora (`reservada_para_mensagem_id`
-- = âncora, `processando`, mesma conta) viram `cancelada`/`contato-consolidado`
-- apontando para a âncora, com a reserva limpa, e a âncora `processando` →
-- `enviada` com o texto que de fato saiu e `imoveis_consultados`. Esses são os
-- EFEITOS DO ENVIO, exatamente uma vez. O HISTÓRICO (a mesma nota
-- `wa-enviada:<id>` em cada imóvel consultado, formato do TypeScript) entra
-- por `registrar_nota_whatsapp_origem`, com o mesmo advisory lock da
-- identidade por conta: N cópias no conjunto, eco reconciliado, nenhuma cópia
-- fora dele. O histórico roda numa subtransação (bloco `exception`): conflito
-- ou erro o desfazem inteiro e voltam em `historico`/`notas_falhas`, sem
-- desfazer os efeitos, porque o envio já aconteceu e a linha nunca volta à
-- fila. Só service_role, pelo papel do JWT (auth.role()), como nas RPCs acima.
create or replace function public.efetivar_consolidacao_contato(
  p_mensagem_id uuid,
  p_user_id uuid,
  p_texto text,
  p_imoveis_consultados uuid[],
  p_notas jsonb default '[]'::jsonb,
  p_enviado_em timestamptz default now()
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ancora record;
  v_absorvidas uuid[] := array[]::uuid[];
  v_entrada jsonb;
  v_imovel uuid;
  v_conjunto uuid[];
  v_nota jsonb;
  v_notas_incoerentes boolean := false;
  v_historico jsonb;
  v_notas_gravadas integer := 0;
  v_notas_falhas jsonb := '[]'::jsonb;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'Somente o servidor efetiva uma consolidação.' using errcode = '42501';
  end if;
  if p_mensagem_id is null or p_user_id is null or p_texto is null
     or p_imoveis_consultados is null or cardinality(p_imoveis_consultados) = 0 then
    return jsonb_build_object('ok', false, 'motivo', 'parametros-invalidos');
  end if;

  select m.id, m.user_id, m.status, m.imovel_id, m.tipo
    into v_ancora
    from public.mensagens_agendadas m
   where m.id = p_mensagem_id
     and m.user_id = p_user_id
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'ancora-nao-encontrada');
  end if;
  if v_ancora.status <> 'processando' then
    return jsonb_build_object('ok', false, 'motivo', 'ancora-nao-processando', 'status', v_ancora.status);
  end if;
  if v_ancora.tipo <> 'verificacao-disponibilidade' then
    return jsonb_build_object('ok', false, 'motivo', 'ancora-nao-verificacao');
  end if;
  -- A lista diz por quais imóveis se perguntou: começa pelo da âncora e só
  -- contém imóveis desta conta.
  if v_ancora.imovel_id is null or p_imoveis_consultados[1] <> v_ancora.imovel_id then
    return jsonb_build_object('ok', false, 'motivo', 'imoveis-consultados-incoerentes');
  end if;
  if exists (
    select 1 from unnest(p_imoveis_consultados) as c(id)
     where not exists (select 1 from public.imoveis i where i.id = c.id and i.user_id = p_user_id)
  ) then
    return jsonb_build_object('ok', false, 'motivo', 'imovel-de-outra-conta');
  end if;

  with fechadas as (
    update public.mensagens_agendadas m
       set status = 'cancelada',
           cancelamento_motivo = 'contato-consolidado',
           cancelamento_origem = 'worker',
           cancelada_em = p_enviado_em,
           consolidada_em_mensagem_id = p_mensagem_id,
           reservada_para_mensagem_id = null,
           updated_at = p_enviado_em
     where m.user_id = p_user_id
       and m.reservada_para_mensagem_id = p_mensagem_id
       and m.status = 'processando'
       and m.tipo = 'verificacao-disponibilidade'
    returning m.id
  )
  select coalesce(array_agg(id), '{}'::uuid[]) into v_absorvidas from fechadas;

  -- Histórico. S é o conjunto consultado, sem repetição. `p_notas` traz a
  -- nota (o formato pertence ao TypeScript), a mesma para cada imóvel de
  -- S; uma entrada fora de S é devolvida como falha e não grava nada.
  v_conjunto := array(select distinct c.id from unnest(p_imoveis_consultados) as c(id) order by c.id);
  for v_entrada in
    select value from jsonb_array_elements(
      case when jsonb_typeof(p_notas) = 'array' then p_notas else '[]'::jsonb end
    )
  loop
    begin
      v_imovel := nullif(v_entrada->>'imovel_id', '')::uuid;
      if v_imovel is null or not (v_imovel = any (v_conjunto)) then
        raise exception 'Nota fora dos imóveis consultados.' using errcode = '22023';
      end if;
      if v_nota is null then
        v_nota := v_entrada->'nota';
      elsif v_nota is distinct from v_entrada->'nota' then
        v_notas_incoerentes := true;
        raise exception 'Notas diferentes para a mesma mensagem.' using errcode = '22023';
      end if;
    exception when others then
      v_notas_falhas := v_notas_falhas || jsonb_build_object('imovel_id', v_entrada->>'imovel_id', 'erro', sqlstate);
    end;
  end loop;

  if v_notas_incoerentes then
    v_historico := jsonb_build_object('resultado', 'notas-incoerentes', 'imoveis_eco', '[]'::jsonb);
  elsif v_nota is not null then
    -- Uma chamada, na transação desta função, pela MESMA regra e o MESMO
    -- advisory lock da origem conhecida. O bloco com `exception` é a
    -- subtransação: qualquer resultado que não deixe S completo desfaz
    -- todo o histórico, nunca os efeitos acima.
    begin
      v_historico := public.registrar_nota_whatsapp_origem(p_user_id, v_conjunto, v_nota);
      if coalesce(v_historico->>'resultado', '') not in ('gravada', 'duplicada', 'origem-reconciliou-eco') then
        raise exception 'Histórico da consolidação não gravado.' using errcode = 'P0001';
      end if;
      v_notas_gravadas := cardinality(v_conjunto);
    exception when others then
      if v_historico is null then
        v_historico := jsonb_build_object('resultado', 'falha', 'erro', sqlstate, 'imoveis_eco', '[]'::jsonb);
      end if;
      v_notas_falhas := v_notas_falhas || jsonb_build_object('imovel_id', null, 'erro', v_historico->>'resultado');
    end;
  end if;

  update public.mensagens_agendadas m
     set status = 'enviada',
         enviado_em = p_enviado_em,
         mensagem = p_texto,
         imoveis_consultados = p_imoveis_consultados,
         erro = null,
         updated_at = p_enviado_em
   where m.id = p_mensagem_id
     and m.user_id = p_user_id
     and m.status = 'processando';

  return jsonb_build_object(
    'ok', true,
    'absorvidas', to_jsonb(v_absorvidas),
    'absorvidas_total', cardinality(v_absorvidas),
    'notas_gravadas', v_notas_gravadas,
    'notas_falhas', v_notas_falhas,
    'historico', v_historico
  );
end;
$$;

revoke all on function public.efetivar_consolidacao_contato(uuid, uuid, text, uuid[], jsonb, timestamptz)
  from public, anon, authenticated;
grant execute on function public.efetivar_consolidacao_contato(uuid, uuid, text, uuid[], jsonb, timestamptz)
  to service_role;

-- ============================================================
-- CONTATOS — Fase 1a-A (espelho da migration
-- 20260921183930_contatos_fase1a.sql; o teste tests/contatos-schema.test.ts
-- exige que este bloco seja idêntico ao arquivo da migration).
-- ============================================================
-- ============================================================
-- Fase 1a-A (auditoria de modelagem): fundação relacional de CONTATOS.
--
-- O que este arquivo cria (aditivo; nada do legado é removido):
--   1. `contatos`            — a PESSOA. `contatos.id` é a identidade; nome
--                              e telefone nunca identificam ninguém.
--   2. `contatos_telefones`  — o CANAL. Uma pessoa tem 0..N números, com
--                              histórico; só o número ATIVO é único por conta.
--   3. `imoveis_contatos`    — vínculo N:N imóvel ↔ pessoa, com papel
--                              (`proprietario` | `contato`), relação livre e
--                              `principal` = "com quem falar sobre este imóvel".
--                              Vínculo nunca é apagado: é encerrado.
--   4. `contatos_revisoes`   — fila persistente dos casos que o sistema NÃO
--                              decide sozinho (mesma pessoa? outra pessoa?).
--                              "Precisa de revisão" é derivado desta fila.
--   5. Views `imoveis_contato_principal` e `imoveis_proprietario`, que
--      separam "com quem falo" de "quem é o dono".
--   6. Backfill classificado do legado `proprietario_*` (A–G), idempotente,
--      auditável em `log_eventos`, sem tocar nas colunas legadas.
--   7. Compatibilidade: `proprietario_nome`/`proprietario_telefone` continuam
--      existindo e passam a ser PROJEÇÃO do contato principal (trigger, só
--      quando o valor muda; sem candidato inequívoco projeta NULL); INSERT
--      legado cria/resolve a pessoa; UPDATE legado de nome/telefone é
--      ACEITO e vira revisão humana — o modelo novo não é alterado por ele
--      e o legado NUNCA preenche/renomeia `contatos.nome` (decisões de
--      21/09/2026: o modal atual continua funcionando até o bloco Contatos
--      da 1b; telefone não autoriza nome).
--
-- O que NÃO entra aqui: RPCs de gestão de contatos, fusão, tela de revisão,
-- atribuição de mensagens, webhook, Sophia, `mensagens_agendadas.contato_id`,
-- migração dos consumidores de `proprietario_*` (classes A–D do plano).
--
-- Invariantes de disparo (evitam recursão sem GUC mágico):
--   * as três funções de trigger só agem em `pg_trigger_depth() = 1`, isto é,
--     quando disparadas por uma escrita direta (app, RPC, SQL) e não por
--     outra trigger; a projeção escreve em `imoveis` e por isso NÃO reacende
--     a trigger de UPDATE legado, e o INSERT legado NÃO reacende a projeção;
--   * o backfill desliga a projeção pela variável de transação
--     `angario.contatos_backfill`, porque ele DERIVA do legado e jamais
--     poderia escrever de volta nele.
-- ============================================================

create schema if not exists private;

-- ------------------------------------------------------------
-- 0. Normalização de nome só para COMPARAR (acento, caixa, espaços).
--    Nunca é gravada; nunca agrupa pessoas sozinha.
-- ------------------------------------------------------------
create or replace function private.normalizar_nome(p_nome text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(
    lower(
      translate(
        regexp_replace(trim(coalesce(p_nome, '')), '\s+', ' ', 'g'),
        'ÁÀÂÃÄáàâãäÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇçÑñ',
        'AAAAAaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCcNn'
      )
    ),
    ''
  );
$$;
revoke all on function private.normalizar_nome(text) from public, anon, authenticated;

-- ------------------------------------------------------------
-- 1. contatos — a pessoa
-- ------------------------------------------------------------
create table if not exists public.contatos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  nome text
    constraint contatos_nome_check check (
      nome is null or char_length(trim(nome)) between 1 and 200
    ),
  observacoes text
    constraint contatos_observacoes_check check (
      observacoes is null or char_length(observacoes) <= 2000
    ),
  origem text not null
    constraint contatos_origem_check check (
      origem in (
        'cadastro', 'pre-cadastro', 'importacao', 'garimpo', 'indicado',
        'backfill-telefone', 'backfill-imovel'
      )
    ),
  -- Nomes alternativos do backfill, telefone implausível preservado,
  -- sinal de recadastro… nunca decisão.
  metadados jsonb not null default '{}'::jsonb
    constraint contatos_metadados_check check (jsonb_typeof(metadados) = 'object'),
  -- Lápide após fusão humana (padrão do Garimpo): aponta o sobrevivente.
  fundido_em_contato_id uuid,
  arquivado_em timestamptz,
  anonimizado_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint contatos_id_user_id_key unique (id, user_id),
  constraint contatos_fusao_nao_reflexiva_check check (
    fundido_em_contato_id is null or fundido_em_contato_id <> id
  ),
  constraint contatos_lapide_check check (
    fundido_em_contato_id is null or arquivado_em is not null
  )
);

do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_constraint
     where conname = 'contatos_fundido_em_usuario_fkey'
       and conrelid = 'public.contatos'::regclass
  ) then
    alter table public.contatos
      add constraint contatos_fundido_em_usuario_fkey
      foreign key (fundido_em_contato_id, user_id)
      references public.contatos (id, user_id)
      on delete set null (fundido_em_contato_id);
  end if;
end $$;

create index if not exists contatos_user_id_idx on public.contatos (user_id);
create index if not exists contatos_user_nome_idx
  on public.contatos (user_id, nome)
  where arquivado_em is null;

drop trigger if exists trg_contatos_updated_at on public.contatos;
create trigger trg_contatos_updated_at
  before update on public.contatos
  for each row execute function public.set_updated_at();

alter table public.contatos enable row level security;
drop policy if exists "select_own_contatos" on public.contatos;
create policy "select_own_contatos" on public.contatos
  for select to authenticated
  using ((select auth.uid()) = user_id);

-- ------------------------------------------------------------
-- 2. contatos_telefones — o canal (nunca a identidade)
-- ------------------------------------------------------------
create table if not exists public.contatos_telefones (
  id uuid primary key default gen_random_uuid(),
  contato_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  -- Como foi digitado; a forma canônica é derivada pela MESMA função que
  -- `imoveis.proprietario_telefone_canonico` usa. Não existe segunda regra.
  telefone text not null
    constraint contatos_telefones_telefone_check check (
      char_length(trim(telefone)) between 1 and 40
    ),
  telefone_canonico text
    generated always as (public.telefone_canonico(telefone)) stored,
  principal boolean not null default true,
  -- null = ativo. Desativar preserva o histórico (notas `wa:` antigas,
  -- âncora JID/LID) e libera o número para outra pessoa.
  desativado_em timestamptz,
  motivo text
    constraint contatos_telefones_motivo_check check (
      motivo is null or motivo in (
        'cadastro', 'corrigido', 'indicado-por-terceiro', 'numero-errado',
        'backfill', 'desativado-manual'
      )
    ),
  created_at timestamptz not null default now(),
  -- Número que não canoniza não serve para nada (regra da importação).
  constraint contatos_telefones_canonico_check check (
    public.telefone_canonico(telefone) is not null
  ),
  constraint contatos_telefones_contato_usuario_fkey
    foreign key (contato_id, user_id)
    references public.contatos (id, user_id)
    on delete cascade
);

-- Decisão 1: um canal ATIVO resolve para no máximo uma pessoa por conta.
create unique index if not exists contatos_telefones_ativo_unico_idx
  on public.contatos_telefones (user_id, telefone_canonico)
  where desativado_em is null;
-- ≤ 1 número principal ativo por pessoa.
create unique index if not exists contatos_telefones_principal_unico_idx
  on public.contatos_telefones (contato_id)
  where principal and desativado_em is null;
-- Histórico: "este número já foi de quem?"
create index if not exists contatos_telefones_historico_idx
  on public.contatos_telefones (user_id, telefone_canonico);
create index if not exists contatos_telefones_contato_idx
  on public.contatos_telefones (contato_id);

alter table public.contatos_telefones enable row level security;
drop policy if exists "select_own_contatos_telefones" on public.contatos_telefones;
create policy "select_own_contatos_telefones" on public.contatos_telefones
  for select to authenticated
  using ((select auth.uid()) = user_id);

-- ------------------------------------------------------------
-- 3. imoveis_contatos — vínculo N:N (nunca `imoveis.contato_id`)
-- ------------------------------------------------------------
create table if not exists public.imoveis_contatos (
  id uuid primary key default gen_random_uuid(),
  imovel_id uuid not null,
  contato_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  -- Enum mínimo. Coproprietário = segundo vínculo `proprietario`.
  papel text not null
    constraint imoveis_contatos_papel_check check (papel in ('proprietario', 'contato')),
  -- Rótulo livre: "filha", "esposo", "administradora"… sem catálogo.
  relacao text
    constraint imoveis_contatos_relacao_check check (
      relacao is null or char_length(trim(relacao)) between 1 and 60
    ),
  -- "Com quem falar sobre ESTE imóvel". Não exige telefone (Decisão 2) e
  -- não significa proprietário (Decisão 3).
  principal boolean not null default false,
  origem text not null
    constraint imoveis_contatos_origem_check check (
      origem in ('cadastro', 'backfill', 'indicado', 'importacao')
    ),
  vinculado_em timestamptz not null default now(),
  -- null = vigente. Nunca delete: encerra com motivo.
  encerrado_em timestamptz,
  encerramento_motivo text
    constraint imoveis_contatos_encerramento_motivo_check check (
      encerramento_motivo is null or char_length(trim(encerramento_motivo)) between 1 and 200
    ),
  constraint imoveis_contatos_encerramento_check check (
    (encerrado_em is null) = (encerramento_motivo is null)
  ),
  -- FKs compostas por tenant: a Fase 0 criou `imoveis_id_user_id_key` para isto.
  constraint imoveis_contatos_imovel_usuario_fkey
    foreign key (imovel_id, user_id)
    references public.imoveis (id, user_id)
    on delete cascade,
  constraint imoveis_contatos_contato_usuario_fkey
    foreign key (contato_id, user_id)
    references public.contatos (id, user_id)
    on delete cascade
);

create unique index if not exists imoveis_contatos_vigente_unico_idx
  on public.imoveis_contatos (imovel_id, contato_id)
  where encerrado_em is null;
create unique index if not exists imoveis_contatos_principal_unico_idx
  on public.imoveis_contatos (imovel_id)
  where principal and encerrado_em is null;
create index if not exists imoveis_contatos_contato_vigente_idx
  on public.imoveis_contatos (contato_id)
  where encerrado_em is null;
create index if not exists imoveis_contatos_user_id_idx
  on public.imoveis_contatos (user_id);

alter table public.imoveis_contatos enable row level security;
drop policy if exists "select_own_imoveis_contatos" on public.imoveis_contatos;
create policy "select_own_imoveis_contatos" on public.imoveis_contatos
  for select to authenticated
  using ((select auth.uid()) = user_id);

-- ------------------------------------------------------------
-- 4. contatos_revisoes — fila do que só um humano decide
--
-- Escopo é explícito pelo TIPO, nunca inferido de um NULL:
--   escopo de IMÓVEL (sempre com `imovel_id`; morre com o imóvel):
--     nome-divergente-importacao, telefone-alterado-legado, nome-alterado-legado
--   escopo de PESSOA (podem nascer sem `imovel_id`):
--     nome-divergente-backfill (grupo do backfill; dimensão nome),
--     fusao (as duas dimensões), telefone-conflito (dimensão telefone)
--   Os dois últimos são vocabulário reservado para a 1b; nenhum caminho
--   desta migration os cria.
-- ------------------------------------------------------------
create table if not exists public.contatos_revisoes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  tipo text not null
    constraint contatos_revisoes_tipo_check check (
      tipo in (
        'nome-divergente-backfill', 'nome-divergente-importacao',
        'telefone-alterado-legado', 'nome-alterado-legado',
        'telefone-conflito', 'fusao'
      )
    ),
  -- O contato vinculado provisoriamente (o que está em dúvida).
  contato_id uuid not null,
  -- No conflito/fusão: a outra pessoa (tipos de par).
  contato_relacionado_id uuid,
  -- O imóvel que originou o caso; obrigatório nos tipos de escopo de imóvel.
  imovel_id uuid,
  -- Só fatos observados: nomes, telefones, ids de origem. Sem IA.
  evidencia jsonb not null default '{}'::jsonb
    constraint contatos_revisoes_evidencia_check check (jsonb_typeof(evidencia) = 'object'),
  estado text not null default 'pendente'
    constraint contatos_revisoes_estado_check check (estado in ('pendente', 'resolvida')),
  decisao text
    constraint contatos_revisoes_decisao_check check (
      decisao is null or decisao in (
        'mesma-pessoa', 'pessoas-diferentes', 'dado-incorreto', 'fusao-confirmada'
      )
    ),
  resolvido_por uuid,
  resolvido_em timestamptz,
  created_at timestamptz not null default now(),
  constraint contatos_revisoes_resolucao_check check (
    (estado = 'pendente' and decisao is null and resolvido_em is null)
    or (estado = 'resolvida' and decisao is not null and resolvido_em is not null)
  ),
  constraint contatos_revisoes_escopo_imovel_check check (
    tipo not in ('nome-divergente-importacao', 'telefone-alterado-legado', 'nome-alterado-legado')
    or imovel_id is not null
  ),
  constraint contatos_revisoes_contato_usuario_fkey
    foreign key (contato_id, user_id)
    references public.contatos (id, user_id)
    on delete cascade,
  -- Par: se a outra pessoa some (só em limpeza administrativa; o modelo nunca
  -- apaga contato), a revisão fica como histórico com o par nulo.
  constraint contatos_revisoes_relacionado_usuario_fkey
    foreign key (contato_relacionado_id, user_id)
    references public.contatos (id, user_id)
    on delete set null (contato_relacionado_id),
  -- Uma revisão cujo contexto é o imóvel desaparece com ele: nunca pode
  -- impedir a exclusão do imóvel nem sobreviver a ela como dúvida sem objeto.
  constraint contatos_revisoes_imovel_usuario_fkey
    foreign key (imovel_id, user_id)
    references public.imoveis (id, user_id)
    on delete cascade
);

-- Uma pendência por caso, sem que um SET NULL do par transforme duas revisões
-- distintas em "iguais": os tipos de par são únicos enquanto o par existe; os
-- tipos sem par são únicos por (pessoa, imóvel-ou-grupo). Uma linha de par
-- que perdeu o par não entra em nenhum dos dois índices (fica só como histórico).
create unique index if not exists contatos_revisoes_pendente_par_idx
  on public.contatos_revisoes (
    user_id, tipo, contato_id, contato_relacionado_id,
    coalesce(imovel_id, '00000000-0000-0000-0000-000000000000'::uuid)
  )
  where estado = 'pendente' and contato_relacionado_id is not null;
create unique index if not exists contatos_revisoes_pendente_unica_idx
  on public.contatos_revisoes (
    user_id, tipo, contato_id,
    coalesce(imovel_id, '00000000-0000-0000-0000-000000000000'::uuid)
  )
  where estado = 'pendente'
    and tipo in ('nome-divergente-backfill', 'nome-divergente-importacao',
                 'telefone-alterado-legado', 'nome-alterado-legado');
create index if not exists contatos_revisoes_pendentes_idx
  on public.contatos_revisoes (user_id, created_at)
  where estado = 'pendente';
create index if not exists contatos_revisoes_imovel_idx
  on public.contatos_revisoes (imovel_id)
  where estado = 'pendente';

alter table public.contatos_revisoes enable row level security;
drop policy if exists "select_own_contatos_revisoes" on public.contatos_revisoes;
create policy "select_own_contatos_revisoes" on public.contatos_revisoes
  for select to authenticated
  using ((select auth.uid()) = user_id);

-- ------------------------------------------------------------
-- 5. Views: "com quem falo" ≠ "quem é o dono"
-- ------------------------------------------------------------
create or replace view public.imoveis_contato_principal
with (security_invoker = true) as
select
  v.imovel_id,
  v.user_id,
  v.contato_id,
  v.id as vinculo_id,
  c.nome,
  v.papel,
  v.relacao,
  t.id as telefone_id,
  t.telefone,
  t.telefone_canonico
from public.imoveis_contatos v
join public.contatos c on c.id = v.contato_id and c.user_id = v.user_id
left join public.contatos_telefones t
  on t.contato_id = c.id and t.user_id = c.user_id
 and t.principal and t.desativado_em is null
where v.principal and v.encerrado_em is null;

create or replace view public.imoveis_proprietario
with (security_invoker = true) as
select
  v.imovel_id,
  v.user_id,
  v.contato_id,
  v.id as vinculo_id,
  c.nome,
  v.relacao,
  v.principal,
  t.id as telefone_id,
  t.telefone,
  t.telefone_canonico
from public.imoveis_contatos v
join public.contatos c on c.id = v.contato_id and c.user_id = v.user_id
left join public.contatos_telefones t
  on t.contato_id = c.id and t.user_id = c.user_id
 and t.principal and t.desativado_em is null
where v.papel = 'proprietario' and v.encerrado_em is null;

-- ------------------------------------------------------------
-- 6. Privilégios da Data API: o browser só LÊ; toda escrita é por RPC
--    (1b) ou pelas triggers (security definer) deste arquivo.
-- ------------------------------------------------------------
revoke all on table
  public.contatos, public.contatos_telefones, public.imoveis_contatos, public.contatos_revisoes
from public, anon, authenticated, service_role;
grant select on table
  public.contatos, public.contatos_telefones, public.imoveis_contatos, public.contatos_revisoes
to authenticated;
grant select, insert, update, delete on table
  public.contatos, public.contatos_telefones, public.imoveis_contatos, public.contatos_revisoes
to service_role;
revoke all on table public.imoveis_contato_principal, public.imoveis_proprietario
  from public, anon, authenticated, service_role;
grant select on table public.imoveis_contato_principal, public.imoveis_proprietario
  to authenticated, service_role;

-- ------------------------------------------------------------
-- 7. Pendência derivada da fila: "o NOME (ou o TELEFONE) deste imóvel está
--    em dúvida?" Cada dimensão congela só a si mesma, e cada tipo tem
--    escopo explícito:
--      escopo de imóvel — congela só aquele imóvel, seja qual for a pessoa:
--        nome-alterado-legado, nome-divergente-importacao (nome),
--        telefone-alterado-legado (telefone);
--      escopo de pessoa — congela todos os imóveis da pessoa:
--        nome-divergente-backfill (nome), telefone-conflito (telefone),
--        fusao (as duas).
--    Um NULL em `imovel_id` nunca amplia o escopo de um tipo de imóvel.
-- ------------------------------------------------------------
create or replace function private.contato_em_revisao(
  p_user_id uuid, p_contato_id uuid, p_imovel_id uuid, p_dimensao text
)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from public.contatos_revisoes r
     where r.user_id = p_user_id
       and r.estado = 'pendente'
       and (
         (r.imovel_id = p_imovel_id
          and r.tipo = any (case p_dimensao
                when 'nome' then array['nome-alterado-legado', 'nome-divergente-importacao', 'fusao']
                when 'telefone' then array['telefone-alterado-legado', 'fusao']
                else array[]::text[] end))
         or
         (p_contato_id is not null
          and (r.contato_id = p_contato_id or r.contato_relacionado_id = p_contato_id)
          and r.tipo = any (case p_dimensao
                when 'nome' then array['nome-divergente-backfill', 'fusao']
                when 'telefone' then array['telefone-conflito', 'fusao']
                else array[]::text[] end))
       )
  );
$$;
revoke all on function private.contato_em_revisao(uuid, uuid, uuid, text) from public, anon, authenticated;

-- ------------------------------------------------------------
-- 8. Projeção legada (§R2.9 itens 1–3 do plano; decisão de 21/09/2026 para
--    os casos sem candidato)
--    1. principal vigente                → projeta o principal
--    2. sem principal + 1 proprietário   → projeta o proprietário
--    3. sem principal + 0 proprietários  → NULL
--    4. sem principal + ≥2 proprietários → NULL (nunca escolher por
--                                          updated_at, ordem, nome, id…)
--    proprietario_telefone = número ativo principal da pessoa (pode ser NULO
--    com principal definido — Decisão 2). Dimensão em revisão pendente
--    aplicável não é tocada (nem anulada). Só escreve quando muda.
-- ------------------------------------------------------------
create or replace function private.projetar_contato_legado(p_imovel_id uuid, p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_contato_id uuid;
  v_n int;
  v_nome text;
  v_telefone text;
  v_projeta_nome boolean;
  v_projeta_telefone boolean;
begin
  if p_imovel_id is null or p_user_id is null then return; end if;

  select v.contato_id into v_contato_id
    from public.imoveis_contatos v
   where v.imovel_id = p_imovel_id and v.user_id = p_user_id
     and v.principal and v.encerrado_em is null
   limit 1;

  if v_contato_id is null then
    select count(distinct v.contato_id), min(v.contato_id::text)::uuid
      into v_n, v_contato_id
      from public.imoveis_contatos v
     where v.imovel_id = p_imovel_id and v.user_id = p_user_id
       and v.papel = 'proprietario' and v.encerrado_em is null;
    if v_n <> 1 then v_contato_id := null; end if;
  end if;

  v_projeta_nome := not private.contato_em_revisao(p_user_id, v_contato_id, p_imovel_id, 'nome');
  v_projeta_telefone := not private.contato_em_revisao(p_user_id, v_contato_id, p_imovel_id, 'telefone');
  if not v_projeta_nome and not v_projeta_telefone then return; end if;

  if v_contato_id is not null then
    select c.nome into v_nome
      from public.contatos c
     where c.id = v_contato_id and c.user_id = p_user_id;
    select t.telefone into v_telefone
      from public.contatos_telefones t
     where t.contato_id = v_contato_id and t.user_id = p_user_id
       and t.principal and t.desativado_em is null
     limit 1;
  end if;

  update public.imoveis i
     set proprietario_nome = case when v_projeta_nome then v_nome else i.proprietario_nome end,
         proprietario_telefone = case when v_projeta_telefone then v_telefone else i.proprietario_telefone end
   where i.id = p_imovel_id and i.user_id = p_user_id
     and ((v_projeta_nome and i.proprietario_nome is distinct from v_nome)
          or (v_projeta_telefone and i.proprietario_telefone is distinct from v_telefone));
end;
$$;
revoke all on function private.projetar_contato_legado(uuid, uuid) from public, anon, authenticated;

-- Dispara em vínculos (o imóvel do vínculo), telefones e nome do contato
-- (todos os imóveis com vínculo vigente da pessoa).
create or replace function private.projetar_contato_principal()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_imovel record;
  v_contato_novo uuid;
  v_contato_antigo uuid;
begin
  if pg_trigger_depth() > 1 then return null; end if;
  if current_setting('angario.contatos_backfill', true) = '1' then return null; end if;

  if tg_table_name = 'imoveis_contatos' then
    if tg_op in ('INSERT', 'UPDATE') then
      perform private.projetar_contato_legado(new.imovel_id, new.user_id);
    end if;
    if tg_op = 'DELETE' or (tg_op = 'UPDATE' and old.imovel_id <> new.imovel_id) then
      perform private.projetar_contato_legado(old.imovel_id, old.user_id);
    end if;
    return null;
  end if;

  if tg_table_name = 'contatos' then
    v_contato_novo := new.id;
  else
    if tg_op in ('INSERT', 'UPDATE') then v_contato_novo := new.contato_id; end if;
    if tg_op in ('UPDATE', 'DELETE') then v_contato_antigo := old.contato_id; end if;
  end if;

  for v_imovel in
    select distinct v.imovel_id, v.user_id
      from public.imoveis_contatos v
     where v.encerrado_em is null
       and v.contato_id in (v_contato_novo, v_contato_antigo)
  loop
    perform private.projetar_contato_legado(v_imovel.imovel_id, v_imovel.user_id);
  end loop;
  return null;
end;
$$;
revoke all on function private.projetar_contato_principal() from public, anon, authenticated;

drop trigger if exists trg_imoveis_contatos_projecao on public.imoveis_contatos;
create trigger trg_imoveis_contatos_projecao
  after insert or update or delete on public.imoveis_contatos
  for each row execute function private.projetar_contato_principal();

drop trigger if exists trg_contatos_telefones_projecao on public.contatos_telefones;
create trigger trg_contatos_telefones_projecao
  after insert or update or delete on public.contatos_telefones
  for each row execute function private.projetar_contato_principal();

drop trigger if exists trg_contatos_projecao on public.contatos;
create trigger trg_contatos_projecao
  after update of nome on public.contatos
  for each row execute function private.projetar_contato_principal();

-- ------------------------------------------------------------
-- 9. Resolução por canal: número ATIVO → pessoa. Lápide de fusão é seguida
--    até o sobrevivente (a RPC de fusão da 1b deve reparentear/desativar os
--    números do absorvido; isto é só a rede de segurança). Contato arquivado
--    continua resolvendo: arquivar é esconder da lista, não negar a pessoa —
--    a 1b decide o que fazer ao vinculá-lo de novo.
-- ------------------------------------------------------------
create or replace function private.resolver_contato_por_canal(p_user_id uuid, p_canonico text)
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  v_contato_id uuid;
  v_sobrevivente uuid;
  v_saltos int := 0;
begin
  if p_canonico is null then return null; end if;
  select t.contato_id into v_contato_id
    from public.contatos_telefones t
   where t.user_id = p_user_id and t.telefone_canonico = p_canonico
     and t.desativado_em is null
   limit 1;
  loop
    exit when v_contato_id is null or v_saltos >= 8;
    select c.fundido_em_contato_id into v_sobrevivente
      from public.contatos c where c.id = v_contato_id and c.user_id = p_user_id;
    exit when v_sobrevivente is null;
    v_contato_id := v_sobrevivente;
    v_saltos := v_saltos + 1;
  end loop;
  return v_contato_id;
end;
$$;
revoke all on function private.resolver_contato_por_canal(uuid, text) from public, anon, authenticated;

-- Abre (ou acumula) uma revisão pendente. Nos tipos de escopo de imóvel a
-- unicidade é por (pessoa, imóvel); a reincidência guarda o histórico.
create or replace function private.abrir_revisao_contato(
  p_user_id uuid, p_tipo text, p_contato_id uuid, p_imovel_id uuid, p_evidencia jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  select r.id into v_id
    from public.contatos_revisoes r
   where r.user_id = p_user_id and r.tipo = p_tipo and r.contato_id = p_contato_id
     and r.contato_relacionado_id is null and r.estado = 'pendente'
     and r.imovel_id is not distinct from p_imovel_id;
  if v_id is null then
    insert into public.contatos_revisoes (user_id, tipo, contato_id, imovel_id, evidencia)
    values (p_user_id, p_tipo, p_contato_id, p_imovel_id, p_evidencia)
    returning id into v_id;
  else
    update public.contatos_revisoes
       set evidencia = p_evidencia || jsonb_build_object(
             'historico', coalesce(evidencia->'historico', '[]'::jsonb)
                          || jsonb_build_array(evidencia - 'historico'))
     where id = v_id;
  end if;
  return v_id;
end;
$$;
revoke all on function private.abrir_revisao_contato(uuid, text, uuid, uuid, jsonb) from public, anon, authenticated;

-- ------------------------------------------------------------
-- 10. Legado → modelo novo: o "primeiro contato" de um imóvel
--     (INSERT pelo modal/pré-cadastro/importação/promoção do Garimpo, e
--     UPDATE legado num imóvel que ainda não tinha nenhum vínculo).
--     Decisões 7 e 8: número ativo já conhecido → vincula à pessoa (resolução
--     de canal, não prova de identidade) e, se o nome informado não é
--     exatamente o nome confirmado da pessoa — inclusive quando ela ainda não
--     tem nome — abre revisão; NUNCA renomeia nem preenche `contatos.nome`
--     a partir do legado. Sem telefone confiável → pessoa própria; nunca
--     agrupa por nome.
-- ------------------------------------------------------------
create or replace function private.sincronizar_contato_legado(
  p_imovel_id uuid,
  p_user_id uuid,
  p_nome text,
  p_telefone text,
  p_origem_contato text,
  p_origem_vinculo text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nome text := nullif(trim(coalesce(p_nome, '')), '');
  v_telefone text := nullif(trim(coalesce(p_telefone, '')), '');
  v_canonico text := public.telefone_canonico(p_telefone);
  v_contato_id uuid;
  v_nome_existente text;
  v_reutilizado boolean := false;
begin
  -- Já tem vínculo (vigente ou histórico)? Então o modelo já conhece o imóvel.
  if exists (
    select 1 from public.imoveis_contatos v
     where v.imovel_id = p_imovel_id and v.user_id = p_user_id
  ) then
    return null;
  end if;

  -- Classe E: sem nome e sem telefone — nenhuma pessoa a representar.
  if v_nome is null and v_telefone is null then return null; end if;

  if v_canonico is not null then
    v_contato_id := private.resolver_contato_por_canal(p_user_id, v_canonico);
    if v_contato_id is not null then
      v_reutilizado := true;
      select c.nome into v_nome_existente
        from public.contatos c where c.id = v_contato_id and c.user_id = p_user_id;
    else
      insert into public.contatos (user_id, nome, origem)
      values (p_user_id, v_nome, p_origem_contato)
      returning id into v_contato_id;
      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values (v_contato_id, p_user_id, v_telefone, true, 'cadastro');
    end if;
  else
    -- Sem telefone confiável: identidade própria (Decisão 8). Número
    -- implausível fica preservado como fato, não como canal.
    insert into public.contatos (user_id, nome, origem, metadados)
    values (
      p_user_id, v_nome, p_origem_contato,
      case when v_telefone is null then '{}'::jsonb
           else jsonb_build_object('telefone_implausivel', v_telefone) end
    )
    returning id into v_contato_id;
  end if;

  insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal, origem)
  values (p_imovel_id, v_contato_id, p_user_id, 'proprietario', true, p_origem_vinculo);

  -- Decisão 7: mesmo número, nome informado ≠ nome confirmado (ou pessoa
  -- ainda sem nome) → vincula E pergunta ao humano. Nada é preenchido.
  if v_reutilizado and v_nome is not null
     and private.normalizar_nome(v_nome) is distinct from private.normalizar_nome(v_nome_existente) then
    perform private.abrir_revisao_contato(
      p_user_id, 'nome-divergente-importacao', v_contato_id, p_imovel_id,
      jsonb_build_object(
        'nome_informado', v_nome,
        'nome_contato', v_nome_existente,
        'telefone_canonico', v_canonico,
        'origem', 'primeiro-contato',
        'em', now()
      )
    );
  end if;

  return v_contato_id;
end;
$$;
revoke all on function private.sincronizar_contato_legado(uuid, uuid, text, text, text, text)
  from public, anon, authenticated;

create or replace function private.sincronizar_contato_no_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_trigger_depth() > 1 then return null; end if;
  perform private.sincronizar_contato_legado(
    new.id, new.user_id, new.proprietario_nome, new.proprietario_telefone,
    case when new.pre_cadastro then 'pre-cadastro' else 'cadastro' end,
    'cadastro'
  );
  return null;
end;
$$;
revoke all on function private.sincronizar_contato_no_insert() from public, anon, authenticated;

drop trigger if exists trg_imoveis_sincronizar_contato on public.imoveis;
create trigger trg_imoveis_sincronizar_contato
  after insert on public.imoveis
  for each row execute function private.sincronizar_contato_no_insert();

-- ------------------------------------------------------------
-- 11. UPDATE legado de nome/telefone: aceito, registrado, nunca decidido.
--     Uma troca de telefone pode ser "corrigi o número da mesma pessoa" ou
--     "agora falo com outra pessoa"; uma troca (ou introdução) de nome pode
--     ser correção ou outra pessoa. O sistema não sabe e não adivinha: a
--     coluna legada muda como sempre mudou (o modal atual continua
--     funcionando), `contatos`/`contatos_telefones` ficam como estão, e a
--     dúvida vai para a fila — enquanto pendente, a projeção não toca aquela
--     dimensão daquele imóvel. Imóvel sem nenhum vínculo recebe o "primeiro
--     contato" pela mesma regra do INSERT (não há pessoa anterior para
--     confundir e nada de nome é inferido).
-- ------------------------------------------------------------
create or replace function private.registrar_alteracao_legada_contato()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nome_mudou boolean := new.proprietario_nome is distinct from old.proprietario_nome;
  v_tel_mudou boolean := new.proprietario_telefone is distinct from old.proprietario_telefone;
  v_contato_id uuid;
  v_nome_contato text;
  v_outro_contato uuid;
begin
  if pg_trigger_depth() > 1 then return null; end if;
  if not v_nome_mudou and not v_tel_mudou then return null; end if;

  -- Contato de referência: o principal vigente; sem principal, o vínculo
  -- vigente mais antigo (proprietário antes de contato); sem vínculo vigente
  -- nem histórico, é o primeiro contato do imóvel.
  select v.contato_id into v_contato_id
    from public.imoveis_contatos v
   where v.imovel_id = new.id and v.user_id = new.user_id and v.encerrado_em is null
   order by v.principal desc, (v.papel = 'proprietario') desc, v.vinculado_em asc, v.id
   limit 1;

  if v_contato_id is null then
    if not exists (
      select 1 from public.imoveis_contatos v
       where v.imovel_id = new.id and v.user_id = new.user_id
    ) then
      perform private.sincronizar_contato_legado(
        new.id, new.user_id, new.proprietario_nome, new.proprietario_telefone,
        case when new.pre_cadastro then 'pre-cadastro' else 'cadastro' end,
        'cadastro'
      );
    end if;
    -- Só vínculos encerrados: o modelo conhece o imóvel e um humano o
    -- desvinculou; o legado guarda o que foi digitado, sem pessoa a revisar.
    return null;
  end if;

  select c.nome into v_nome_contato
    from public.contatos c where c.id = v_contato_id and c.user_id = new.user_id;

  if v_tel_mudou then
    v_outro_contato := private.resolver_contato_por_canal(new.user_id, new.proprietario_telefone_canonico);
    if v_outro_contato = v_contato_id then v_outro_contato := null; end if;
    perform private.abrir_revisao_contato(
      new.user_id, 'telefone-alterado-legado', v_contato_id, new.id,
      jsonb_build_object(
        'telefone_anterior', old.proprietario_telefone,
        'telefone_novo', new.proprietario_telefone,
        'canonico_anterior', old.proprietario_telefone_canonico,
        'canonico_novo', new.proprietario_telefone_canonico,
        'contato_com_numero_novo', v_outro_contato,
        'origem', 'update-legado',
        'em', now()
      )
    );
  end if;

  if v_nome_mudou then
    perform private.abrir_revisao_contato(
      new.user_id, 'nome-alterado-legado', v_contato_id, new.id,
      jsonb_build_object(
        'nome_anterior', old.proprietario_nome,
        'nome_novo', new.proprietario_nome,
        'nome_contato', v_nome_contato,
        'origem', 'update-legado',
        'em', now()
      )
    );
  end if;

  return null;
end;
$$;
revoke all on function private.registrar_alteracao_legada_contato() from public, anon, authenticated;

drop trigger if exists trg_imoveis_alteracao_legada_contato on public.imoveis;
create trigger trg_imoveis_alteracao_legada_contato
  after update of proprietario_nome, proprietario_telefone on public.imoveis
  for each row execute function private.registrar_alteracao_legada_contato();

-- ------------------------------------------------------------
-- 12. Backfill classificado (§R.11 / §R2.8 do plano), por conta.
--     Idempotente e nunca desfaz decisão humana: imóvel com QUALQUER vínculo
--     (vigente ou encerrado) é pulado — o modelo já conhece o imóvel. Número
--     já ativo em `contatos_telefones` reaproveita a pessoa só como canal:
--     se o nome legado não é o nome confirmado dela, abre revisão por imóvel
--     e nada é sobrescrito. Nunca lê nome para agrupar; nunca escreve em
--     `proprietario_*` (projeção desligada).
--
--     Grupo = (user_id, proprietario_telefone_canonico) entre os imóveis
--     ainda sem vínculo:
--       A  1 imóvel com telefone            → pessoa + número + vínculo
--       B  N imóveis, um só nome            → 1 pessoa, N vínculos
--       C  N imóveis, nomes divergentes     → 1 pessoa (nome mais recente),
--                                             N vínculos, 1 revisão de pessoa
--       G  grupo com 2 linhas no mesmo endereço → como A/B/C + sinal
--       D  nome sem telefone plausível      → 1 pessoa SEM telefone por imóvel
--       F  telefone implausível (canônico nulo) → como D, número em metadados
--       E  sem nome e sem telefone          → nada
-- ------------------------------------------------------------
create or replace function private.backfill_contatos(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  g record;
  r record;
  v_contato_id uuid;
  v_nomes text[];
  v_nomes_norm text[];
  v_nome_recente text;
  v_telefone_recente text;
  v_ids uuid[];
  v_recadastro boolean;
  v_metadados jsonb;
  v_ja_existia boolean;
  v_nome_existente text;
  n_a int := 0; n_b int := 0; n_c int := 0; n_d int := 0; n_e int := 0; n_f int := 0; n_g int := 0;
  n_contatos int := 0; n_telefones int := 0; n_vinculos int := 0; n_revisoes int := 0; n_pulados int := 0;
begin
  perform set_config('angario.contatos_backfill', '1', true);

  select count(*) into n_pulados
    from public.imoveis i
   where i.user_id = p_user_id
     and exists (select 1 from public.imoveis_contatos v
                  where v.imovel_id = i.id and v.user_id = i.user_id);

  -- Grupos com telefone plausível (A, B, C, G).
  for g in
    select i.proprietario_telefone_canonico as canonico,
           count(*) as n,
           array_agg(i.id order by i.updated_at desc, i.id) as ids,
           array_agg(nullif(trim(coalesce(i.proprietario_nome, '')), '') order by i.updated_at desc, i.id) as nomes,
           array_agg(i.proprietario_telefone order by i.updated_at desc, i.id) as telefones,
           count(distinct lower(trim(coalesce(i.endereco, '')))) < count(*) as endereco_repetido
      from public.imoveis i
     where i.user_id = p_user_id
       and i.proprietario_telefone_canonico is not null
       and not exists (select 1 from public.imoveis_contatos v
                        where v.imovel_id = i.id and v.user_id = i.user_id)
     group by i.proprietario_telefone_canonico
  loop
    v_ids := g.ids;
    v_telefone_recente := g.telefones[1];
    select array_agg(distinct x) into v_nomes from unnest(g.nomes) x where x is not null;
    select array_agg(distinct private.normalizar_nome(x)) into v_nomes_norm from unnest(g.nomes) x where x is not null;
    v_nome_recente := (select x from unnest(g.nomes) x where x is not null limit 1);
    v_recadastro := g.endereco_repetido;

    v_contato_id := private.resolver_contato_por_canal(p_user_id, g.canonico);
    v_ja_existia := v_contato_id is not null;

    v_metadados := '{}'::jsonb;
    if v_recadastro then
      v_metadados := v_metadados || jsonb_build_object('possivel_recadastro', true);
      n_g := n_g + 1;
    end if;
    if coalesce(array_length(v_nomes_norm, 1), 0) > 1 then
      v_metadados := v_metadados || jsonb_build_object('nomes_alternativos', to_jsonb(v_nomes));
    end if;

    if not v_ja_existia then
      insert into public.contatos (user_id, nome, origem, metadados)
      values (p_user_id, v_nome_recente, 'backfill-telefone', v_metadados)
      returning id into v_contato_id;
      n_contatos := n_contatos + 1;
      insert into public.contatos_telefones (contato_id, user_id, telefone, principal, motivo)
      values (v_contato_id, p_user_id, v_telefone_recente, true, 'backfill');
      n_telefones := n_telefones + 1;
    else
      select c.nome into v_nome_existente
        from public.contatos c where c.id = v_contato_id and c.user_id = p_user_id;
    end if;

    for r in select unnest(v_ids) as id loop
      insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal, origem)
      values (r.id, v_contato_id, p_user_id, 'proprietario', true, 'backfill');
      n_vinculos := n_vinculos + 1;
    end loop;

    if v_ja_existia then
      -- Pessoa reaproveitada só como canal: cada imóvel cujo nome legado não
      -- é o nome confirmado dela vira revisão daquele imóvel (Decisão 7).
      for r in
        select i.id, nullif(trim(coalesce(i.proprietario_nome, '')), '') as nome
          from public.imoveis i where i.id = any (v_ids)
      loop
        if r.nome is not null
           and private.normalizar_nome(r.nome) is distinct from private.normalizar_nome(v_nome_existente) then
          perform private.abrir_revisao_contato(
            p_user_id, 'nome-divergente-importacao', v_contato_id, r.id,
            jsonb_build_object(
              'nome_informado', r.nome,
              'nome_contato', v_nome_existente,
              'telefone_canonico', g.canonico,
              'origem', 'backfill-reexecucao',
              'em', now()
            )
          );
          n_revisoes := n_revisoes + 1;
        end if;
      end loop;
    end if;

    if g.n = 1 then
      n_a := n_a + 1;
    elsif coalesce(array_length(v_nomes_norm, 1), 0) <= 1 then
      n_b := n_b + 1;
    else
      n_c := n_c + 1;
      if not v_ja_existia then
        insert into public.contatos_revisoes (user_id, tipo, contato_id, evidencia)
        values (
          p_user_id, 'nome-divergente-backfill', v_contato_id,
          jsonb_build_object(
            'nomes', to_jsonb(v_nomes),
            'telefone_canonico', g.canonico,
            'imoveis', to_jsonb(v_ids)
          )
        )
        on conflict do nothing;
        n_revisoes := n_revisoes + 1;
      end if;
    end if;
  end loop;

  -- Sem telefone plausível: uma pessoa por imóvel (D, F) ou nada (E).
  for r in
    select i.id, i.proprietario_nome, i.proprietario_telefone
      from public.imoveis i
     where i.user_id = p_user_id
       and i.proprietario_telefone_canonico is null
       and not exists (select 1 from public.imoveis_contatos v
                        where v.imovel_id = i.id and v.user_id = i.user_id)
  loop
    if nullif(trim(coalesce(r.proprietario_nome, '')), '') is null
       and nullif(trim(coalesce(r.proprietario_telefone, '')), '') is null then
      n_e := n_e + 1;
      continue;
    end if;
    if nullif(trim(coalesce(r.proprietario_telefone, '')), '') is not null then
      n_f := n_f + 1;
      v_metadados := jsonb_build_object('telefone_implausivel', trim(r.proprietario_telefone));
    else
      n_d := n_d + 1;
      v_metadados := '{}'::jsonb;
    end if;
    insert into public.contatos (user_id, nome, origem, metadados)
    values (p_user_id, nullif(trim(coalesce(r.proprietario_nome, '')), ''), 'backfill-imovel', v_metadados)
    returning id into v_contato_id;
    n_contatos := n_contatos + 1;
    insert into public.imoveis_contatos (imovel_id, contato_id, user_id, papel, principal, origem)
    values (r.id, v_contato_id, p_user_id, 'proprietario', true, 'backfill');
    n_vinculos := n_vinculos + 1;
  end loop;

  perform set_config('angario.contatos_backfill', '', true);

  return jsonb_build_object(
    'user_id', p_user_id,
    'classes', jsonb_build_object('a', n_a, 'b', n_b, 'c', n_c, 'd', n_d, 'e', n_e, 'f', n_f, 'g', n_g),
    'contatos_criados', n_contatos,
    'telefones_criados', n_telefones,
    'vinculos_criados', n_vinculos,
    'revisoes_criadas', n_revisoes,
    'imoveis_ja_vinculados', n_pulados
  );
end;
$$;
revoke all on function private.backfill_contatos(uuid) from public, anon, authenticated;

-- Executa uma vez por conta com imóveis e deixa o relatório em `log_eventos`
-- (categoria `admin`, evento `contatos-backfill`). Reexecutar é seguro: só
-- os imóveis ainda sem vínculo entram.
do $$
declare
  u record;
  relatorio jsonb;
begin
  for u in select distinct i.user_id from public.imoveis i loop
    relatorio := private.backfill_contatos(u.user_id);
    if (relatorio->>'contatos_criados')::int > 0 or (relatorio->>'vinculos_criados')::int > 0 then
      insert into public.log_eventos (user_id, categoria, nivel, evento, detalhe)
      values (u.user_id, 'admin', 'info', 'contatos-backfill', relatorio::text);
    end if;
  end loop;
end $$;

notify pgrst, 'reload schema';

-- ============================================================
-- RETIRADOS B2: retomada de imóvel retirado. Espelho de
-- supabase/migrations/20261001210000_retomada_retirado_schema.sql; o teste
-- tests/retirados-b2-schema.test.ts exige que o bloco abaixo seja idêntico
-- ao arquivo da migration.
-- ============================================================
-- ============================================================
-- Retirados, Fase B / B2: o banco reconhece e protege `retomada-retirado`.
--
-- A retomada é a mensagem que o corretor programa para recontatar o
-- proprietário de um imóvel retirado da carteira ("daqui a 6 meses,
-- pergunte se quer voltar"). Este arquivo só prepara o BANCO: nenhum fluxo
-- da aplicação cria o tipo ainda, e o worker em Production (B1) recusa o
-- envio de qualquer `retomada-retirado` (`erro`/`retomada-envio-desabilitado`).
--
-- O que muda:
--   1. o check de `tipo` ganha `retomada-retirado`;
--   2. o check de `cancelamento_motivo` ganha `imovel-reativado`;
--   3. no máximo uma retomada ativa (`agendada`/`processando`) por imóvel;
--   4. a identidade da retomada é fixa: nenhuma linha entra nem sai do tipo
--      depois de criada, e o imóvel dela não é trocado por outro;
--   5. uma retomada `agendada` só existe para imóvel do mesmo dono,
--      retirado, no status-alvo, com data futura, sem agenda e sem
--      `imoveis_consultados`;
--   6. reativar o imóvel, ou tirá-lo do status-alvo, cancela as retomadas
--      `agendada` dele, sem nunca impedir a mudança no imóvel.
--
-- O que NÃO muda: claim, `aplicar_transicao_disponibilidade` (M3/M4),
-- `efetivar_consolidacao_contato`, o trigger do destinatário, a RLS e os
-- tipos `livre`/`verificacao-disponibilidade` entre si. Sem backfill: nenhuma
-- linha existente é tocada.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Tipos e motivos
-- ------------------------------------------------------------
alter table public.mensagens_agendadas
  drop constraint if exists mensagens_agendadas_tipo_check;
alter table public.mensagens_agendadas
  add constraint mensagens_agendadas_tipo_check
  check (tipo in ('livre', 'verificacao-disponibilidade', 'retomada-retirado'));

alter table public.mensagens_agendadas
  drop constraint if exists mensagens_agendadas_cancelamento_motivo_check;
alter table public.mensagens_agendadas
  add constraint mensagens_agendadas_cancelamento_motivo_check
  check (
    cancelamento_motivo is null
    or cancelamento_motivo in (
      'usuario',
      'imovel-indisponivel',
      'disponibilidade-confirmada',
      'imovel-excluido',
      'contato-consolidado',
      'imovel-reativado'
    )
  );

-- ------------------------------------------------------------
-- 2. Uma retomada ativa por imóvel
-- ------------------------------------------------------------
-- `processando` conta como ativa: a linha que o worker reclamou ainda pode
-- sair. Cancelada, enviada ou em erro libera o imóvel para outra.
create unique index if not exists mensagens_agendadas_retomada_ativa_idx
  on public.mensagens_agendadas (imovel_id)
  where tipo = 'retomada-retirado' and status in ('agendada', 'processando');

-- ------------------------------------------------------------
-- 3. Identidade da retomada
-- ------------------------------------------------------------
-- Só protege a retomada: livre ↔ verificação continua sendo assunto do
-- modelo antigo, sem regra nova aqui. Vale também para o service role.
-- O imóvel é fixo; a única troca aceita é para nulo, que é o que a FK
-- `on delete set null` faz quando o imóvel é excluído (o trigger de
-- validação abaixo decide o que acontece com a linha nesse caso).
create or replace function private.proteger_identidade_retomada_retirado()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (old.tipo = 'retomada-retirado') is distinct from (new.tipo = 'retomada-retirado') then
    raise exception 'Uma mensagem existente não entra nem sai do tipo retomada-retirado.'
      using errcode = '23514';
  end if;
  if new.tipo = 'retomada-retirado'
     and new.imovel_id is not null
     and new.imovel_id is distinct from old.imovel_id then
    raise exception 'O imóvel de uma retomada não pode ser trocado.'
      using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function private.proteger_identidade_retomada_retirado() from public, anon, authenticated;

drop trigger if exists trg_retomada_identidade_mensagem on public.mensagens_agendadas;
create trigger trg_retomada_identidade_mensagem
  before update of tipo, imovel_id on public.mensagens_agendadas
  for each row execute function private.proteger_identidade_retomada_retirado();

-- ------------------------------------------------------------
-- 4. Invariantes de uma retomada agendada
-- ------------------------------------------------------------
-- Só a linha que RESULTA `agendada` é validada. O claim reserva o lote num
-- UPDATE só (`agendada` → `processando`), e a expiração, o worker e os
-- cancelamentos também atualizam em lote: uma exceção ali abortaria o lote
-- de todas as contas. Por isso `processando`, `enviada`, `erro` e
-- `cancelada` passam direto. O INSERT é a exceção: uma retomada nasce
-- `agendada`, sempre.
--
-- Exclusão do imóvel: a FK `on delete set null` atualiza a linha depois de
-- o imóvel sumir. Uma retomada `agendada` que perde o imóvel desse jeito é
-- cancelada (`imovel-excluido`), em vez de impedir a exclusão. Um
-- `imovel_id` nulo com o imóvel ainda existindo, ou num INSERT, continua
-- inválido.
create or replace function private.validar_retomada_retirado()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_imovel record;
begin
  if new.tipo is distinct from 'retomada-retirado' then
    return new;
  end if;
  if tg_op = 'INSERT' and new.status is distinct from 'agendada' then
    raise exception 'Uma retomada nasce agendada.' using errcode = '23514';
  end if;
  if new.status is distinct from 'agendada' then
    return new;
  end if;

  if tg_op = 'UPDATE'
     and new.imovel_id is null
     and old.imovel_id is not null
     and not exists (select 1 from public.imoveis i where i.id = old.imovel_id) then
    new.status := 'cancelada';
    new.cancelamento_motivo := 'imovel-excluido';
    new.cancelamento_origem := 'automacao';
    new.cancelada_em := now();
    new.updated_at := now();
    return new;
  end if;

  if new.imovel_id is null then
    raise exception 'Uma retomada exige o imóvel.' using errcode = '23514';
  end if;
  if new.agenda_id is not null then
    raise exception 'Uma retomada não se vincula à Agenda.' using errcode = '23514';
  end if;
  if new.imoveis_consultados is not null then
    raise exception 'Uma retomada pergunta só pelo próprio imóvel.' using errcode = '23514';
  end if;
  if new.data_envio is null or new.data_envio <= now() then
    raise exception 'Uma retomada precisa de data futura.' using errcode = '23514';
  end if;

  select i.retirado, i.status
    into v_imovel
    from public.imoveis i
   where i.id = new.imovel_id
     and i.user_id = new.user_id;
  if not found then
    raise exception 'Imóvel não pertence ao usuário.' using errcode = '23514';
  end if;
  if v_imovel.retirado is not true then
    raise exception 'Retomada só para imóvel retirado da carteira.' using errcode = '23514';
  end if;
  if not (v_imovel.status = any (private.disponibilidade_status_alvo())) then
    raise exception 'Retomada só para imóvel no status-alvo.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function private.validar_retomada_retirado() from public, anon, authenticated;

drop trigger if exists trg_retomada_validacao_mensagem on public.mensagens_agendadas;
create trigger trg_retomada_validacao_mensagem
  before insert or update on public.mensagens_agendadas
  for each row execute function private.validar_retomada_retirado();

-- ------------------------------------------------------------
-- 5. O imóvel muda: reativação e saída do status-alvo
-- ------------------------------------------------------------
-- Separado do trigger M3/M4 (`trg_transicao_disponibilidade_imovel`), que
-- só cuida de verificações e não reage à reativação. Cancela apenas
-- retomadas `agendada` do imóvel e do dono dele; `processando` é do worker,
-- e o resto é histórico.
--
-- Se a mesma atualização reativa E tira do status-alvo, o motivo é
-- `imovel-indisponivel`: ele descreve o estado final do imóvel.
--
-- Fail-open: uma falha aqui nunca impede a mudança no imóvel. Ela tenta ir
-- para `log_eventos`; se nem o log puder ser gravado, segue mesmo assim. O
-- worker continua sendo a barreira do envio (B1 hoje recusa toda retomada).
create or replace function private.reagir_retomada_retirado_imovel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_motivo text;
begin
  if new.status is distinct from old.status
     and not (new.status = any (private.disponibilidade_status_alvo())) then
    v_motivo := 'imovel-indisponivel';
  elsif old.retirado is true and new.retirado is not true then
    v_motivo := 'imovel-reativado';
  else
    return new;
  end if;

  begin
    update public.mensagens_agendadas m
       set status = 'cancelada',
           cancelamento_motivo = v_motivo,
           cancelamento_origem = 'automacao',
           cancelada_em = now(),
           updated_at = now()
     where m.user_id = new.user_id
       and m.imovel_id = new.id
       and m.tipo = 'retomada-retirado'
       and m.status = 'agendada';
  exception when others then
    begin
      insert into public.log_eventos (user_id, categoria, nivel, evento, detalhe)
      values (new.user_id, 'whatsapp', 'erro', 'retomada-cancelamento-falhou', v_motivo || ':' || sqlstate);
    exception when others then
      null;
    end;
  end;
  return new;
end;
$$;
revoke all on function private.reagir_retomada_retirado_imovel() from public, anon, authenticated;

drop trigger if exists trg_retomada_retirado_imovel on public.imoveis;
create trigger trg_retomada_retirado_imovel
  after update of retirado, status on public.imoveis
  for each row execute function private.reagir_retomada_retirado_imovel();

-- ============================================================
-- RETIRADOS C1: data e motivo da retirada. Espelho de
-- supabase/migrations/20261002210000_retirada_data_motivo.sql; o teste
-- tests/retirados-c1-retirada-dados.test.ts exige que o bloco abaixo seja
-- idêntico ao arquivo da migration.
-- ============================================================
-- Retirados, Fase C / C1: quando e por que o imóvel saiu da carteira.
--
-- `imoveis.retirado` era só uma marca: retirar não gravava data, motivo,
-- nota nem evento, e o relatório não tinha como contar a retirada no mês em
-- que ela aconteceu. Daqui em diante, imóvel captado que sai (locado pelo
-- proprietário, por outra imobiliária, reservado...) vira retirado em vez de
-- Perdido, e estas três colunas guardam o que aconteceu:
--
--   retirado_em          dia civil da retirada (horário de Brasília);
--                        null = não se sabe (retiradas anteriores);
--   retirado_motivo      um valor da lista fechada, ou null = não informado;
--   retirado_observacao  texto livre, obrigatório quando o motivo é 'outro'.
--
-- Regras (valem para qualquer papel, inclusive o service role):
--   1. imóvel fora de Retirados não tem data, motivo nem observação;
--   2. 'outro' exige observação preenchida;
--   3. a retirada que chega sem data recebe o dia de hoje; reativar apaga os
--      três campos (a próxima retirada começa do zero).
--
-- Compatível com o que já está no ar: o botão "Retirar da carteira" grava só
-- `retirado = true` e continua funcionando (data de hoje, motivo null). O
-- upsert do cadastro não manda estas colunas, então não as apaga.
--
-- Sem backfill: nenhuma linha existente é tocada (o `updated_at` dos
-- imóveis retirados de hoje fica como está; o casamento legado do webhook
-- usa essa data para escolher entre imóveis do mesmo telefone). Os dados
-- reais das retiradas antigas entram num checkpoint próprio (C5).
--
-- O que NÃO muda: RLS, `status_history`, o trigger de disponibilidade
-- (M3/M4) e o da retomada (B2), que continuam reagindo a `retirado`.
-- ============================================================

-- ------------------------------------------------------------
-- 1. Colunas
-- ------------------------------------------------------------
alter table public.imoveis add column if not exists retirado_em date;
alter table public.imoveis add column if not exists retirado_motivo text;
alter table public.imoveis add column if not exists retirado_observacao text;

-- ------------------------------------------------------------
-- 2. Lista fechada e coerência
-- ------------------------------------------------------------
-- A lista espelha `MOTIVOS_RETIRADA` (web/lib/constantes.ts).
alter table public.imoveis drop constraint if exists imoveis_retirado_motivo_check;
alter table public.imoveis
  add constraint imoveis_retirado_motivo_check
  check (
    retirado_motivo is null
    or retirado_motivo in (
      'locado-proprietario',
      'locado-outra-imobiliaria',
      'reservado-outra-imobiliaria',
      'vendido',
      'desistiu',
      'nao-e-mais-proprietario',
      'outro'
    )
  );

alter table public.imoveis drop constraint if exists imoveis_retirada_coerente_check;
alter table public.imoveis
  add constraint imoveis_retirada_coerente_check
  check (
    retirado
    or (retirado_em is null and retirado_motivo is null and retirado_observacao is null)
  );

alter table public.imoveis drop constraint if exists imoveis_retirada_outro_check;
alter table public.imoveis
  add constraint imoveis_retirada_outro_check
  check (
    retirado_motivo is distinct from 'outro'
    or nullif(btrim(retirado_observacao), '') is not null
  );

alter table public.imoveis drop constraint if exists imoveis_retirado_observacao_tamanho_check;
alter table public.imoveis
  add constraint imoveis_retirado_observacao_tamanho_check
  check (retirado_observacao is null or char_length(retirado_observacao) <= 1000);

-- ------------------------------------------------------------
-- 3. Data na retirada, limpeza na reativação
-- ------------------------------------------------------------
-- Só UPDATE carimba a data: um INSERT com `retirado = true` é a linha
-- proposta pelo upsert do cadastro (que, havendo conflito, vira UPDATE sem
-- tocar estas colunas) ou uma carga de dados antigos, cuja data não se sabe.
-- Reativar limpa em vez de recusar: o botão "Reativar" grava só
-- `retirado = false`, e a retirada encerrada não descreve mais o imóvel.
-- Fora dessas duas transições nada é corrigido em silêncio: um valor
-- incoerente cai nos checks acima.
create or replace function private.preencher_dados_retirada_imovel()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.retirado and not new.retirado then
    new.retirado_em := null;
    new.retirado_motivo := null;
    new.retirado_observacao := null;
    return new;
  end if;

  if tg_op = 'UPDATE' and new.retirado and not old.retirado and new.retirado_em is null then
    new.retirado_em := (now() at time zone 'America/Sao_Paulo')::date;
  end if;

  new.retirado_observacao := nullif(btrim(new.retirado_observacao), '');
  return new;
end;
$$;
revoke all on function private.preencher_dados_retirada_imovel() from public, anon, authenticated;

drop trigger if exists trg_retirada_dados_imovel on public.imoveis;
create trigger trg_retirada_dados_imovel
  before insert or update of retirado, retirado_em, retirado_motivo, retirado_observacao
  on public.imoveis
  for each row execute function private.preencher_dados_retirada_imovel();

-- ============================================================
-- IMÓVEL DE VENDA IV-1: finalidade, valor de venda e data da venda. Espelho de
-- supabase/migrations/20261006200215_imoveis_finalidade_venda.sql; o teste
-- tests/imovel-venda-iv1-schema.test.ts exige que o bloco entre os marcadores
-- seja idêntico ao arquivo da migration.
-- ============================================================
-- BEGIN IMOVEL VENDA IV-1
-- ============================================================
-- Imóvel de venda no Pipeline, IV-1: finalidade, valor de venda e data da
-- venda em `imoveis`. Schema INERTE: nenhuma tela, rotina ou integração lê ou
-- grava estas colunas nesta etapa.
--
--   finalidade   'locacao' | 'venda' | 'locacao_venda'; null = não informado.
--                Mesmo vocabulário de avaliacoes_imoveis, mercados_monitorados
--                e comparaveis_mercado. Sem default: um default classificaria
--                em silêncio a carteira inteira (e todo cadastro novo) como
--                locação, inclusive o que ninguém confirmou.
--   valor_venda  preço pedido na venda; null = não informado, diferente de
--                R$ 0,00. Independente de `valor_aluguel`. Mesmo limite dos
--                valores de Vendas: nem negativo, nem NaN, nem Infinity.
--   vendido_em   dia civil da venda; null = não vendido ou não se sabe. Quem
--                vai gravá-la é a ação própria de Vendido (IV-5), nunca o
--                upsert genérico do cadastro.
--
-- Sem backfill: nenhuma linha existente é tocada; todas ficam com null nas
-- três colunas. O upsert do cadastro (`toDbImovel`) não manda estas colunas,
-- então não as apaga.
--
-- O que NÃO muda: RLS e policies de `imoveis`, índices, triggers,
-- `status_history`, `status`, Locado, locação/repasse, Sophia, Retirados,
-- Vendas. Nenhuma função, policy, índice ou trigger novo.
-- ============================================================
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Um único ALTER TABLE: um lock só. Colunas nulas sem default são mudança de
-- catálogo; os dois checks validam a tabela atual, que nelas é toda null.
alter table public.imoveis
  add column if not exists finalidade text,
  add column if not exists valor_venda numeric,
  add column if not exists vendido_em date,
  drop constraint if exists imoveis_finalidade_check,
  add constraint imoveis_finalidade_check
    check (finalidade is null or finalidade in ('locacao', 'venda', 'locacao_venda')),
  drop constraint if exists imoveis_valor_venda_check,
  add constraint imoveis_valor_venda_check
    check (valor_venda is null or (valor_venda >= 0 and valor_venda < 'Infinity'::numeric));

commit;
-- END IMOVEL VENDA IV-1

-- BEGIN VENDAS V1-B1
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- private já é protegido pelo baseline. Não altera grants/exposição globais.
create schema if not exists private;

-- Mesma definição de texto útil do trim do V1-A; somente primitiva estrutural.
create function private.vendas_texto_util(p_texto text)
returns boolean language sql immutable set search_path = ''
as $$
  select nullif(btrim(p_texto, chr(9) || chr(10) || chr(11) || chr(12) || chr(13) || chr(32) || chr(160) || chr(5760) || chr(8192) || chr(8193) || chr(8194) || chr(8195) || chr(8196) || chr(8197) || chr(8198) || chr(8199) || chr(8200) || chr(8201) || chr(8202) || chr(8232) || chr(8233) || chr(8239) || chr(8287) || chr(12288) || chr(65279)), '') is not null;
$$;
revoke all on function private.vendas_texto_util(text) from public, anon, authenticated, service_role;

create table public.vendas_imoveis_referencias (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_id uuid,
  imovel_id_original uuid not null,
  codigo text,
  referencia text,
  endereco text,
  unidade text,
  bloco text,
  capturado_em timestamptz(3) not null,
  constraint vendas_referencias_id_usuario_key unique (id, user_id),
  constraint vendas_referencias_identidade_check check (
    imovel_id is null or imovel_id = imovel_id_original
  ),
  constraint vendas_referencias_instante_check check (
    capturado_em > '-infinity'::timestamptz and capturado_em < 'infinity'::timestamptz
  ),
  constraint vendas_referencias_imovel_usuario_fkey
    foreign key (imovel_id, user_id) references public.imoveis (id, user_id)
    on delete set null (imovel_id)
);

create table public.vendas_oportunidades (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  contato_id uuid not null,
  estado text not null,
  versao bigint not null,
  imovel_modo text,
  imovel_referencia_id uuid,
  manual_endereco text,
  manual_referencia text,
  manual_unidade text,
  manual_bloco text,
  manual_descricao_curta text,
  origem_tipo text,
  origem_descricao text,
  valor_negocio_previsto numeric,
  valor_negocio_fechado numeric,
  receita_prevista numeric,
  criado_por uuid not null,
  responsavel_usuario_id uuid not null,
  encerramento_tipo text,
  data_fato date,
  confirmacao_explicita boolean,
  registro_formalizacao text,
  motivo_perda text,
  justificativa_perda text,
  encerrado_em timestamptz(3),
  created_at timestamptz(3) not null,
  updated_at timestamptz(3) not null,
  arquivado_em timestamptz(3),
  constraint vendas_oportunidades_id_usuario_key unique (id, user_id),
  constraint vendas_oportunidades_contato_usuario_fkey
    foreign key (contato_id, user_id) references public.contatos (id, user_id)
    on delete no action,
  constraint vendas_oportunidades_referencia_usuario_fkey
    foreign key (imovel_referencia_id, user_id)
    references public.vendas_imoveis_referencias (id, user_id) on delete no action,
  constraint vendas_oportunidades_estado_check check (
    estado in ('nova', 'em_atendimento', 'em_negociacao', 'ganha', 'perdida')
  ),
  constraint vendas_oportunidades_versao_check check (versao between 1 and 9007199254740991),
  -- Regra do V1, sem antecipar organização/equipe/transferência.
  constraint vendas_oportunidades_responsabilidade_check check (
    criado_por = user_id and responsavel_usuario_id = user_id
  ),
  -- CASE impede que UNKNOWN (NULL) deixe passar uma combinação inválida.
  constraint vendas_oportunidades_imovel_check check (case
    when imovel_modo is null then
      imovel_referencia_id is null and manual_endereco is null and manual_referencia is null
      and manual_unidade is null and manual_bloco is null and manual_descricao_curta is null
    when imovel_modo = 'referencia' then
      imovel_referencia_id is not null and manual_endereco is null and manual_referencia is null
      and manual_unidade is null and manual_bloco is null and manual_descricao_curta is null
    when imovel_modo = 'manual' then
      imovel_referencia_id is null
      and  (private.vendas_texto_util(manual_endereco) or private.vendas_texto_util(manual_referencia))
    else false end
  ),
  constraint vendas_oportunidades_imovel_obrigatorio_check check (
    estado not in ('em_negociacao', 'ganha') or imovel_modo is not null
  ),
  constraint vendas_oportunidades_origem_check check (case
    when origem_tipo is null then origem_descricao is null
    else origem_tipo in ('indicacao', 'portal', 'whatsapp', 'telefone', 'formulario',
                        'atendimento_presencial', 'outro') end
  ),
  -- NaN ordena acima de Infinity no PostgreSQL; o limite estrito recusa ambos.
  -- Sem escala/teto monetário: não arredonda nem restringe números finitos do V1-A.
  constraint vendas_oportunidades_previsto_check check (
    valor_negocio_previsto is null or
    (valor_negocio_previsto >= 0 and valor_negocio_previsto < 'Infinity'::numeric)
  ),
  constraint vendas_oportunidades_fechado_check check (
    valor_negocio_fechado is null or
    (valor_negocio_fechado >= 0 and valor_negocio_fechado < 'Infinity'::numeric)
  ),
  constraint vendas_oportunidades_receita_check check (
    receita_prevista is null or (receita_prevista >= 0 and receita_prevista < 'Infinity'::numeric)
  ),
  constraint vendas_oportunidades_fechado_estado_check check (
    estado = 'ganha' or valor_negocio_fechado is null
  ),
  constraint vendas_oportunidades_motivo_check check (
    motivo_perda is null or motivo_perda in ('desistencia_interessado', 'condicoes_incompativeis',
      'imovel_indisponivel', 'compra_outro_canal', 'outro')
  ),
  constraint vendas_oportunidades_encerramento_check check ((case
    when estado = 'ganha' then
      encerramento_tipo = 'ganho' and data_fato is not null and encerrado_em is not null
      and confirmacao_explicita is true
      and private.vendas_texto_util(registro_formalizacao)
      and motivo_perda is null and justificativa_perda is null
    when estado = 'perdida' then
      encerramento_tipo = 'perda' and data_fato is not null and encerrado_em is not null
      and motivo_perda is not null and confirmacao_explicita is null and registro_formalizacao is null
      and (motivo_perda <> 'outro' or private.vendas_texto_util(justificativa_perda))
    else
      encerramento_tipo is null and data_fato is null and encerrado_em is null
      and confirmacao_explicita is null and registro_formalizacao is null
      and motivo_perda is null and justificativa_perda is null
    end) is true
  ),
  constraint vendas_oportunidades_data_fato_check check (
    data_fato is null or data_fato between date '0100-01-01' and date '9999-12-31'
  ),
  constraint vendas_oportunidades_instantes_check check (
    created_at > '-infinity'::timestamptz and updated_at < 'infinity'::timestamptz
    and updated_at >= created_at
    and (encerrado_em is null or encerrado_em between created_at and updated_at)
  ),
  constraint vendas_oportunidades_arquivamento_check check (
    arquivado_em is null or (estado in ('ganha', 'perdida') and arquivado_em between created_at and updated_at)
  )
);

create table public.vendas_oportunidades_eventos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  oportunidade_id uuid not null,
  tipo text not null,
  ator_usuario_id uuid not null,
  registrado_em timestamptz(3) not null,
  data_fato date,
  versao bigint not null,
  payload jsonb not null,
  chave_idempotencia text not null,
  constraint vendas_eventos_oportunidade_usuario_fkey
    foreign key (oportunidade_id, user_id) references public.vendas_oportunidades (id, user_id)
    on delete no action,
  constraint vendas_eventos_oportunidade_versao_key unique (oportunidade_id, versao),
  -- Alvo composto do recibo: evento precisa pertencer à oportunidade E à conta.
  constraint vendas_eventos_identidade_key unique (id, oportunidade_id, user_id),
  constraint vendas_eventos_tipo_check check (tipo in (
    'oportunidade_criada', 'etapa_alterada', 'imovel_alterado', 'valor_alterado',
    'oportunidade_ganha', 'oportunidade_perdida', 'oportunidade_arquivada'
  )),
  constraint vendas_eventos_autoria_check check (ator_usuario_id = user_id),
  constraint vendas_eventos_versao_check check (versao between 1 and 9007199254740991),
  -- B2 construirá/validará o payload fechado por tipo; B1 não oferece construtor.
  constraint vendas_eventos_payload_check check (jsonb_typeof(payload) = 'object'),
  constraint vendas_eventos_chave_check check (private.vendas_texto_util(chave_idempotencia)),
  constraint vendas_eventos_instante_check check (
    registrado_em > '-infinity'::timestamptz and registrado_em < 'infinity'::timestamptz
  ),
  constraint vendas_eventos_data_fato_check check (
    (case when tipo in ('oportunidade_ganha', 'oportunidade_perdida') then data_fato is not null
      else data_fato is null end)
    and (data_fato is null or data_fato between date '0100-01-01' and date '9999-12-31')
  )
);

create table private.vendas_comandos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  chave_idempotencia text not null,
  operacao text not null,
  fingerprint text not null,
  oportunidade_id uuid not null,
  evento_id uuid,
  resposta jsonb not null,
  created_at timestamptz(3) not null,
  concluido_em timestamptz(3) not null,
  constraint vendas_comandos_usuario_chave_key unique (user_id, chave_idempotencia),
  constraint vendas_comandos_oportunidade_usuario_fkey
    foreign key (oportunidade_id, user_id) references public.vendas_oportunidades (id, user_id)
    on delete no action,
  constraint vendas_comandos_evento_oportunidade_usuario_fkey
    foreign key (evento_id, oportunidade_id, user_id)
    references public.vendas_oportunidades_eventos (id, oportunidade_id, user_id) on delete no action,
  constraint vendas_comandos_operacao_check check (
    operacao in ('criar', 'transicionar', 'alterar_imovel', 'alterar_valores', 'arquivar')
  ),
  constraint vendas_comandos_chave_check check (private.vendas_texto_util(chave_idempotencia)),
  constraint vendas_comandos_fingerprint_check check (fingerprint ~ '^[0-9a-f]{64}$'),
  constraint vendas_comandos_resposta_check check (jsonb_typeof(resposta) = 'object'),
  constraint vendas_comandos_instantes_check check (
    created_at > '-infinity'::timestamptz and concluido_em < 'infinity'::timestamptz
    and concluido_em >= created_at
  )
);

create index vendas_oportunidades_estado_idx on public.vendas_oportunidades (user_id, estado, created_at, id);
create index vendas_oportunidades_criacao_idx on public.vendas_oportunidades (user_id, created_at, id);
create index vendas_oportunidades_encerramento_idx on public.vendas_oportunidades (user_id, encerrado_em, id);
create index vendas_oportunidades_contato_idx on public.vendas_oportunidades (user_id, contato_id);
create index vendas_oportunidades_referencia_idx on public.vendas_oportunidades (user_id, imovel_referencia_id);
create index vendas_referencias_vivo_idx on public.vendas_imoveis_referencias (user_id, imovel_id);
create index vendas_referencias_original_idx on public.vendas_imoveis_referencias (user_id, imovel_id_original);
create index vendas_eventos_historico_idx on public.vendas_oportunidades_eventos (user_id, oportunidade_id, registrado_em, id);
-- A unicidade conta/chave cobre a leitura dos recibos; FKs também precisam de índice na filha.
create index vendas_comandos_oportunidade_idx on private.vendas_comandos (user_id, oportunidade_id);
create index vendas_comandos_evento_idx on private.vendas_comandos (evento_id, oportunidade_id, user_id);

alter table public.vendas_imoveis_referencias enable row level security;
alter table public.vendas_oportunidades enable row level security;
alter table public.vendas_oportunidades_eventos enable row level security;
alter table private.vendas_comandos enable row level security;

create policy select_own_vendas_referencias on public.vendas_imoveis_referencias
  for select to authenticated using ((select auth.uid()) = user_id);
create policy select_own_vendas_oportunidades on public.vendas_oportunidades
  for select to authenticated using ((select auth.uid()) = user_id);
create policy select_own_vendas_eventos on public.vendas_oportunidades_eventos
  for select to authenticated using ((select auth.uid()) = user_id);

-- Revoga inclusive defaults herdados; nenhuma escrita de service role é necessária no B1.
-- O owner de migração conserva seu poder administrativo. Isto não é auditoria criptográfica.
revoke all on table public.vendas_imoveis_referencias, public.vendas_oportunidades,
  public.vendas_oportunidades_eventos, private.vendas_comandos
  from public, anon, authenticated, service_role;
grant select on table public.vendas_imoveis_referencias, public.vendas_oportunidades,
  public.vendas_oportunidades_eventos to authenticated;

commit;
-- END VENDAS V1-B1

-- BEGIN VENDAS V1-B2
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create function private.vendas_b2_erro(p_codigo text, p_motivo text default null)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_estado text; v_mensagem text;
begin
  v_estado := case p_codigo
    when 'nao-autenticado' then 'PT401' when 'nao-encontrado' then 'PT404'
    when 'versao-conflitante' then 'PT409' when 'chave-idempotencia-conflitante' then 'PT409'
    when 'conflito-transitorio' then 'PT503'
    when 'falha-interna' then 'PT500' when 'dado-persistido-invalido' then 'PT500'
    else 'PT422' end;
  v_mensagem := case p_codigo
    when 'nao-autenticado' then 'Sessão necessária.'
    when 'nao-encontrado' then 'Oportunidade não encontrada.'
    when 'versao-conflitante' then 'A oportunidade mudou desde a leitura.'
    when 'chave-idempotencia-conflitante' then 'Esta chave pertence a outro pedido.'
    when 'estrutura-invalida' then 'Comando fora do contrato.'
    when 'versao-invalida' then 'Versão esperada inválida.'
    when 'transicao-invalida' then 'Transição não permitida.'
    when 'estado-terminal' then 'A oportunidade está encerrada.'
    when 'oportunidade-arquivada' then 'A oportunidade está arquivada.'
    when 'contato-invalido' then 'Contato não disponível para esta operação.'
    when 'imovel-invalido' then 'Imóvel não disponível para esta operação.'
    when 'modo-imovel-invalido' then 'Identificação do imóvel inválida.'
    when 'imovel-obrigatorio' then 'Informe o imóvel tratado.'
    when 'origem-invalida' then 'Origem comercial inválida.'
    when 'valor-invalido' then 'Valor fora do contrato numérico.'
    when 'valor-fechado-incompativel' then 'Valor fechado permitido somente no ganho.'
    when 'data-invalida' then 'Data ou instante inválido.'
    when 'data-futura' then 'A data do fato não pode ser futura em Brasília.'
    when 'ganho-invalido' then 'Requisitos do ganho não atendidos.'
    when 'perda-invalida' then 'Requisitos da perda não atendidos.'
    when 'arquivamento-invalido' then 'Somente oportunidade terminal pode ser arquivada.'
    when 'limite-versao' then 'Limite de versão atingido.'
    when 'conflito-transitorio' then 'Operação interrompida; repita o mesmo comando.'
    when 'dado-persistido-invalido' then 'Registro incompatível com o contrato.'
    when 'falha-interna' then 'A operação não foi concluída.'
    else null end;
  if v_mensagem is null then
    v_estado := 'PT500'; p_codigo := 'falha-interna'; p_motivo := null;
    v_mensagem := 'A operação não foi concluída.';
  end if;
  raise exception using errcode = v_estado, message = v_mensagem,
    detail = pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','codigo',p_codigo,'motivo',p_motivo)::text;
end;
$$;

-- Conversão decimal curta: nunca usa float8::text como oráculo ECMAScript.
-- Reconstrói o binary64 exato pelos bits. Inteiros numeric mantêm todos os dígitos.
-- Para cada precisão 1..17, examina floor/ceil e escolhe o decimal roundtrip mais
-- próximo; empate escolhe coeficiente par, conforme Number::toString decimal.
create function private.vendas_b2_numero_js(p_numero double precision)
returns text language plpgsql immutable security invoker set search_path = '' as $$
declare
  b bytea; expo integer; e integer; mant numeric; coef numeric; base integer;
  ordem integer; precisao integer; q integer; den numeric; inferior numeric; resto numeric;
  candidato numeric; escolhido numeric; distancia numeric; melhor numeric; f double precision; i integer;
begin
  if p_numero = 0 then return '0e0'; end if;
  if not (p_numero > 0 and p_numero < 'Infinity'::double precision) then
    perform private.vendas_b2_erro('valor-invalido');
  end if;
  b := pg_catalog.float8send(p_numero);
  expo := ((pg_catalog.get_byte(b,0) & 127) << 4) + (pg_catalog.get_byte(b,1) >> 4);
  mant := pg_catalog.get_byte(b,1) & 15;
  for i in 2..7 loop mant := mant * 256 + pg_catalog.get_byte(b,i); end loop;
  if expo = 0 then e := -1074;
  else mant := mant + 4503599627370496; e := expo - 1023 - 52; end if;
  if e < 0 then coef := mant * pg_catalog.power(5::numeric,-e); base := e;
  else coef := mant * pg_catalog.power(2::numeric,e); base := 0; end if;
  -- power(numeric, 0) pode conservar escala textual; o coeficiente é inteiro.
  coef := pg_catalog.trunc(coef);
  ordem := pg_catalog.length(coef::text) + base - 1;
  for precisao in 1..17 loop
    q := ordem - precisao + 1;
    if base >= q then
      inferior := coef * pg_catalog.power(10::numeric,base-q); den := 1; resto := 0;
    else
      den := pg_catalog.power(10::numeric,q-base);
      inferior := pg_catalog.div(coef,den); resto := pg_catalog.mod(coef,den);
    end if;
    escolhido := null; melhor := null;
    for i in 0..1 loop
      candidato := inferior + i;
      if candidato = 0 then continue; end if;
      begin
        f := (candidato::text || 'e' || q::text)::double precision;
      exception when numeric_value_out_of_range then continue;
      end;
      if f = p_numero then
        distancia := case when i = 0 then resto else den-resto end;
        if melhor is null or distancia < melhor
          or (distancia = melhor and pg_catalog.mod(candidato,2) = 0) then
          escolhido := candidato; melhor := distancia;
        end if;
      end if;
    end loop;
    if escolhido is not null then
      while pg_catalog.mod(escolhido,10) = 0 loop escolhido := escolhido/10; q := q+1; end loop;
      return pg_catalog.trunc(escolhido)::text || 'e' || q::text;
    end if;
  end loop;
  perform private.vendas_b2_erro('valor-invalido');
  return null;
end;
$$;

create function private.vendas_b2_numeric(p_valor jsonb)
returns text language plpgsql immutable security invoker set search_path = '' as $$
declare t text; n numeric; f double precision; canonico text;
begin
  if p_valor is null or p_valor = 'null'::jsonb then return null; end if;
  if pg_catalog.jsonb_typeof(p_valor) <> 'string' then perform private.vendas_b2_erro('valor-invalido'); end if;
  t := p_valor #>> '{}';
  if t !~ '^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$' then
    perform private.vendas_b2_erro('valor-invalido');
  end if;
  begin n := t::numeric; f := t::double precision;
  exception when numeric_value_out_of_range or invalid_text_representation then
    perform private.vendas_b2_erro('valor-invalido');
  end;
  if not (n >= 0 and n < 'Infinity'::numeric) or (n <> 0 and f = 0)
    or not (f >= 0 and f < 'Infinity'::double precision) then
    perform private.vendas_b2_erro('valor-invalido');
  end if;
  canonico := private.vendas_b2_numero_js(f);
  if canonico::numeric <> n then perform private.vendas_b2_erro('valor-invalido'); end if;
  return canonico;
end;
$$;

create function private.vendas_b2_trim(p_texto text)
returns text language sql immutable security invoker set search_path = '' as $$
  select nullif(pg_catalog.btrim(p_texto, pg_catalog.chr(9)||pg_catalog.chr(10)||pg_catalog.chr(11)||pg_catalog.chr(12)||pg_catalog.chr(13)||pg_catalog.chr(32)||pg_catalog.chr(160)||pg_catalog.chr(5760)||pg_catalog.chr(8192)||pg_catalog.chr(8193)||pg_catalog.chr(8194)||pg_catalog.chr(8195)||pg_catalog.chr(8196)||pg_catalog.chr(8197)||pg_catalog.chr(8198)||pg_catalog.chr(8199)||pg_catalog.chr(8200)||pg_catalog.chr(8201)||pg_catalog.chr(8202)||pg_catalog.chr(8232)||pg_catalog.chr(8233)||pg_catalog.chr(8239)||pg_catalog.chr(8287)||pg_catalog.chr(12288)||pg_catalog.chr(65279)), '');
$$;

create function private.vendas_b2_objeto(p_valor jsonb, p_permitidos text[], p_obrigatorios text[], p_erro text default 'estrutura-invalida')
returns void language plpgsql immutable security invoker set search_path = '' as $$
begin
  if pg_catalog.jsonb_typeof(p_valor) is distinct from 'object' then perform private.vendas_b2_erro(p_erro); end if;
  if not (p_valor ?& p_obrigatorios) or exists (
    select 1 from pg_catalog.jsonb_object_keys(p_valor) k where not (k = any(p_permitidos))
  ) then perform private.vendas_b2_erro(p_erro); end if;
end;
$$;

create function private.vendas_b2_texto(p_valor jsonb, p_opcional boolean default false)
returns text language plpgsql immutable security invoker set search_path = '' as $$
begin
  if p_opcional and (p_valor is null or p_valor = 'null'::jsonb) then return null; end if;
  if pg_catalog.jsonb_typeof(p_valor) is distinct from 'string' then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  return p_valor #>> '{}';
end;
$$;

create function private.vendas_b2_uuid(p_valor jsonb)
returns text language plpgsql immutable security invoker set search_path = '' as $$
declare t text := private.vendas_b2_texto(p_valor);
begin
  if t !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    perform private.vendas_b2_erro('estrutura-invalida');
  end if;
  return t::uuid::text;
end;
$$;

create function private.vendas_b2_data(p_texto text)
returns date language plpgsql immutable security invoker set search_path = '' as $$
declare ano integer; mes integer; dia integer; resultado date;
begin
  if p_texto is null or p_texto !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform private.vendas_b2_erro('data-invalida'); end if;
  ano := pg_catalog.substring(p_texto,1,4)::integer;
  mes := pg_catalog.substring(p_texto,6,2)::integer;
  dia := pg_catalog.substring(p_texto,9,2)::integer;
  if ano < 100 or ano > 9999 then perform private.vendas_b2_erro('data-invalida'); end if;
  begin resultado := pg_catalog.make_date(ano,mes,dia);
  exception when datetime_field_overflow then perform private.vendas_b2_erro('data-invalida'); end;
  return resultado;
end;
$$;

create function private.vendas_b2_instante(p_instante timestamptz)
returns text language plpgsql immutable strict security invoker set search_path = '' as $$
begin
  if not pg_catalog.isfinite(p_instante) or extract(year from p_instante at time zone 'UTC') not between 1 and 9999
    or pg_catalog.date_trunc('milliseconds',p_instante,'UTC') <> p_instante then
    perform private.vendas_b2_erro('data-invalida');
  end if;
  return pg_catalog.to_char(p_instante at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
end;
$$;

-- Tipos + comprimentos em bytes + contagem: composição prefix-free, sem objetos.
create function private.vendas_b2_codificar(p_arvore jsonb)
returns bytea language plpgsql immutable security invoker set search_path = '' as $$
declare tipo text := pg_catalog.jsonb_typeof(p_arvore); valor text; bytes bytea; resultado bytea; item jsonb;
begin
  if p_arvore is null or tipo = 'null' then return pg_catalog.convert_to('N','UTF8'); end if;
  if tipo = 'boolean' then return pg_catalog.convert_to(case when p_arvore = 'true'::jsonb then 'T' else 'F' end,'UTF8'); end if;
  if tipo in ('string','number') then
    valor := p_arvore #>> '{}'; bytes := pg_catalog.convert_to(valor,'UTF8');
    return pg_catalog.convert_to(case when tipo = 'string' then 'S' else 'D' end || pg_catalog.octet_length(bytes)::text || ':','UTF8') || bytes;
  end if;
  if tipo = 'array' then
    resultado := pg_catalog.convert_to('A'||pg_catalog.jsonb_array_length(p_arvore)::text||':','UTF8');
    for item in select value from pg_catalog.jsonb_array_elements(p_arvore) loop
      resultado := resultado || private.vendas_b2_codificar(item);
    end loop;
    return resultado;
  end if;
  perform private.vendas_b2_erro('estrutura-invalida'); return null;
end;
$$;

create function private.vendas_b2_normalizar(p_porta text, p_comando jsonb)
returns jsonb language plpgsql immutable security invoker set search_path = '' as $$
declare
  obrigatorios text[]; permitidos text[]; c jsonb; imovel jsonb; origem jsonb; modo text; campo text;
  versao numeric; argumentos jsonb; ti jsonb := 'null'::jsonb; to_ jsonb := 'null'::jsonb;
  previsto jsonb; receita jsonb; fechado jsonb;
begin
  obrigatorios := array['chaveIdempotencia'];
  if p_porta <> 'criar' then obrigatorios := obrigatorios || array['oportunidadeId','versaoEsperada']; end if;
  permitidos := obrigatorios;
  case p_porta
    when 'criar' then obrigatorios := obrigatorios || array['contatoId']; permitidos := permitidos || array['contatoId','imovelTratado','origem','valorNegocioPrevisto','receitaPrevista'];
    when 'transicionar' then obrigatorios := obrigatorios || array['destino']; permitidos := permitidos || array['destino'];
    when 'alterar_imovel' then obrigatorios := obrigatorios || array['imovelTratado']; permitidos := permitidos || array['imovelTratado'];
    when 'alterar_valores' then obrigatorios := obrigatorios || array['valorNegocioPrevisto','receitaPrevista']; permitidos := permitidos || array['valorNegocioPrevisto','receitaPrevista'];
    when 'ganhar' then obrigatorios := obrigatorios || array['confirmacaoExplicita','dataFato','registroFormalizacao']; permitidos := permitidos || array['confirmacaoExplicita','dataFato','registroFormalizacao','valorNegocioFechado'];
    when 'perder' then obrigatorios := obrigatorios || array['dataFato','motivo']; permitidos := permitidos || array['dataFato','motivo','justificativa'];
    when 'arquivar' then null;
    else perform private.vendas_b2_erro('estrutura-invalida');
  end case;
  if p_porta in ('criar','alterar_valores') and p_comando ? 'valorNegocioFechado' then perform private.vendas_b2_erro('valor-fechado-incompativel'); end if;
  perform private.vendas_b2_objeto(p_comando,permitidos,obrigatorios);
  c := pg_catalog.jsonb_build_object('chaveIdempotencia',private.vendas_b2_texto(p_comando->'chaveIdempotencia'));
  if p_porta <> 'criar' then
    if pg_catalog.jsonb_typeof(p_comando->'versaoEsperada') is distinct from 'number' then perform private.vendas_b2_erro('versao-invalida'); end if;
    versao := (p_comando->>'versaoEsperada')::numeric;
    if versao < 1 or versao > 9007199254740991 or versao <> pg_catalog.trunc(versao) then perform private.vendas_b2_erro('versao-invalida'); end if;
    c := c || pg_catalog.jsonb_build_object('oportunidadeId',private.vendas_b2_uuid(p_comando->'oportunidadeId'),'versaoEsperada',versao::bigint);
  end if;
  if p_porta = 'criar' then c := c || pg_catalog.jsonb_build_object('contatoId',private.vendas_b2_uuid(p_comando->'contatoId')); end if;
  if p_porta in ('criar','alterar_imovel') then
    imovel := p_comando->'imovelTratado';
    if imovel is null or imovel = 'null'::jsonb then imovel := 'null'::jsonb;
    else
      if pg_catalog.jsonb_typeof(imovel) is distinct from 'object' then perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
      modo := imovel->>'modo';
      if modo = 'referencia' then
        perform private.vendas_b2_objeto(imovel,array['modo','imovelId'],array['modo','imovelId'],'modo-imovel-invalido');
        imovel := pg_catalog.jsonb_build_object('modo','referencia','imovelId',private.vendas_b2_uuid(imovel->'imovelId'));
        ti := pg_catalog.jsonb_build_array('referencia',imovel->'imovelId');
      elsif modo = 'manual' then
        perform private.vendas_b2_objeto(imovel,array['modo','endereco','referencia','unidade','bloco','descricaoCurta'],array['modo'],'modo-imovel-invalido');
        imovel := pg_catalog.jsonb_build_object('modo','manual',
          'endereco',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'endereco',true)),
          'referencia',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'referencia',true)),
          'unidade',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'unidade',true)),
          'bloco',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'bloco',true)),
          'descricaoCurta',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'descricaoCurta',true)));
        ti := pg_catalog.jsonb_build_array('manual',imovel->'endereco',imovel->'referencia',imovel->'unidade',imovel->'bloco',imovel->'descricaoCurta');
      else perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
    end if;
    c := c || pg_catalog.jsonb_build_object('imovelTratado',imovel);
  end if;
  if p_porta = 'criar' then
    origem := p_comando->'origem';
    if origem is null or origem = 'null'::jsonb then origem := 'null'::jsonb;
    else
      perform private.vendas_b2_objeto(origem,array['tipo','descricao'],array['tipo'],'origem-invalida');
      if pg_catalog.jsonb_typeof(origem->'tipo') is distinct from 'string' or not (origem->>'tipo' = any(array['indicacao','portal','whatsapp','telefone','formulario','atendimento_presencial','outro'])) then perform private.vendas_b2_erro('origem-invalida'); end if;
      origem := pg_catalog.jsonb_build_object('tipo',origem->>'tipo','descricao',private.vendas_b2_trim(private.vendas_b2_texto(origem->'descricao',true)));
      to_ := pg_catalog.jsonb_build_array(origem->'tipo',origem->'descricao');
    end if;
    c := c || pg_catalog.jsonb_build_object('origem',origem);
  end if;
  if p_porta in ('criar','alterar_valores') then
    c := c || pg_catalog.jsonb_build_object('valorNegocioPrevisto',private.vendas_b2_numeric(p_comando->'valorNegocioPrevisto'),'receitaPrevista',private.vendas_b2_numeric(p_comando->'receitaPrevista'));
  end if;
  if p_porta = 'transicionar' then c := c || pg_catalog.jsonb_build_object('destino',private.vendas_b2_texto(p_comando->'destino')); end if;
  if p_porta in ('ganhar','perder') then
    campo := private.vendas_b2_texto(p_comando->'dataFato'); perform private.vendas_b2_data(campo);
    c := c || pg_catalog.jsonb_build_object('dataFato',campo);
  end if;
  if p_porta = 'ganhar' then
    if pg_catalog.jsonb_typeof(p_comando->'confirmacaoExplicita') is distinct from 'boolean' then perform private.vendas_b2_erro('ganho-invalido','confirmacao-obrigatoria'); end if;
    c := c || pg_catalog.jsonb_build_object('confirmacaoExplicita',p_comando->'confirmacaoExplicita',
      'registroFormalizacao',private.vendas_b2_trim(private.vendas_b2_texto(p_comando->'registroFormalizacao')),
      'valorNegocioFechado',private.vendas_b2_numeric(p_comando->'valorNegocioFechado'));
  elsif p_porta = 'perder' then
    c := c || pg_catalog.jsonb_build_object('motivo',private.vendas_b2_texto(p_comando->'motivo'),
      'justificativa',private.vendas_b2_trim(private.vendas_b2_texto(p_comando->'justificativa',true)));
  end if;
  -- Valores tipados dentro das tuplas: decimal textual não vira string comercial.
  previsto := case when c->>'valorNegocioPrevisto' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'valorNegocioPrevisto') end;
  receita := case when c->>'receitaPrevista' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'receitaPrevista') end;
  fechado := case when c->>'valorNegocioFechado' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'valorNegocioFechado') end;
  argumentos := case p_porta
    when 'criar' then pg_catalog.jsonb_build_array(c->'contatoId',ti,to_,previsto,receita)
    when 'transicionar' then pg_catalog.jsonb_build_array(c->'destino')
    when 'alterar_imovel' then pg_catalog.jsonb_build_array(ti)
    when 'alterar_valores' then pg_catalog.jsonb_build_array(previsto,receita)
    when 'ganhar' then pg_catalog.jsonb_build_array(c->'confirmacaoExplicita',c->'dataFato',c->'registroFormalizacao',fechado)
    when 'perder' then pg_catalog.jsonb_build_array(c->'dataFato',c->'motivo',c->'justificativa')
    else '[]'::jsonb end;
  return pg_catalog.jsonb_build_object('comando',c,'argumentos',argumentos);
end;
$$;

create function private.vendas_b2_fingerprint(p_usuario uuid, p_porta text, p_normalizado jsonb)
returns text language sql immutable security invoker set search_path = '' as $$
  select pg_catalog.encode(pg_catalog.sha256(private.vendas_b2_codificar(pg_catalog.jsonb_build_array(
    'vendas-b2-fingerprint-1',p_usuario::text,p_normalizado->'comando'->'chaveIdempotencia',p_porta,
    p_normalizado->'comando'->'oportunidadeId',p_normalizado->'comando'->'versaoEsperada',p_normalizado->'argumentos'
  ))),'hex');
$$;

create function private.vendas_b2_snapshot(p_linha public.vendas_oportunidades)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare imovel jsonb := 'null'::jsonb; encerramento jsonb := 'null'::jsonb; original uuid;
begin
  if p_linha.imovel_modo = 'referencia' then
    select r.imovel_id_original into original from public.vendas_imoveis_referencias r
      where r.id = p_linha.imovel_referencia_id and r.user_id = p_linha.user_id;
    if not found then perform private.vendas_b2_erro('dado-persistido-invalido'); end if;
    imovel := pg_catalog.jsonb_build_object('modo','referencia','imovelId',original::text);
  elsif p_linha.imovel_modo = 'manual' then
    imovel := pg_catalog.jsonb_build_object('modo','manual','endereco',private.vendas_b2_trim(p_linha.manual_endereco),
      'referencia',private.vendas_b2_trim(p_linha.manual_referencia),'unidade',private.vendas_b2_trim(p_linha.manual_unidade),
      'bloco',private.vendas_b2_trim(p_linha.manual_bloco),'descricaoCurta',private.vendas_b2_trim(p_linha.manual_descricao_curta));
  end if;
  if p_linha.data_fato > (p_linha.updated_at at time zone 'America/Sao_Paulo')::date then
    perform private.vendas_b2_erro('dado-persistido-invalido');
  end if;
  if p_linha.estado = 'ganha' then
    encerramento := pg_catalog.jsonb_build_object('tipo','ganho','confirmacaoExplicita',true,
      'dataFato',pg_catalog.to_char(p_linha.data_fato,'YYYY-MM-DD'),'registroFormalizacao',private.vendas_b2_trim(p_linha.registro_formalizacao));
  elsif p_linha.estado = 'perdida' then
    encerramento := pg_catalog.jsonb_build_object('tipo','perda','dataFato',pg_catalog.to_char(p_linha.data_fato,'YYYY-MM-DD'),
      'motivo',p_linha.motivo_perda,'justificativa',private.vendas_b2_trim(p_linha.justificativa_perda));
  end if;
  return pg_catalog.jsonb_build_object(
    'id',p_linha.id::text,'userId',p_linha.user_id::text,'contatoId',p_linha.contato_id::text,
    'criadoPor',p_linha.criado_por::text,'responsavelUsuarioId',p_linha.responsavel_usuario_id::text,
    'estado',p_linha.estado,'versao',p_linha.versao::text,'imovelTratado',imovel,
    'origem',case when p_linha.origem_tipo is null then 'null'::jsonb else pg_catalog.jsonb_build_object('tipo',p_linha.origem_tipo,'descricao',private.vendas_b2_trim(p_linha.origem_descricao)) end,
    'valores',pg_catalog.jsonb_build_object(
      'valorNegocioPrevisto',private.vendas_b2_numeric(pg_catalog.to_jsonb(p_linha.valor_negocio_previsto::text)),
      'valorNegocioFechado',private.vendas_b2_numeric(pg_catalog.to_jsonb(p_linha.valor_negocio_fechado::text)),
      'receitaPrevista',private.vendas_b2_numeric(pg_catalog.to_jsonb(p_linha.receita_prevista::text))),
    'encerramento',encerramento,'encerradoEm',private.vendas_b2_instante(p_linha.encerrado_em),
    'criadoEm',private.vendas_b2_instante(p_linha.created_at),'atualizadoEm',private.vendas_b2_instante(p_linha.updated_at),
    'arquivadaEm',private.vendas_b2_instante(p_linha.arquivado_em));
exception when sqlstate 'PT422' then perform private.vendas_b2_erro('dado-persistido-invalido'); return null;
end;
$$;

-- Único executor interno. Não tem autoridade administrativa genérica nem ACL de cliente.
create function private.vendas_b2_executar(p_porta text, p_comando jsonb)
returns jsonb language plpgsql volatile security invoker set search_path = '' as $$
declare
  usuario uuid := (select auth.uid()); chave text; normalizado jsonb; c jsonb; hash text;
  recibo private.vendas_comandos%rowtype; anterior public.vendas_oportunidades%rowtype;
  atual public.vendas_oportunidades%rowtype; retrato_anterior jsonb; retrato jsonb;
  imovel jsonb; vivo record; capturar boolean := false; instante timestamptz; sem_mudanca boolean := false;
  evento_id uuid; tipo_evento text; dados jsonb; evento jsonb := 'null'::jsonb; resposta jsonb;
  linhas integer; fato date; operacao text; referencia uuid;
begin
  if usuario is null then perform private.vendas_b2_erro('nao-autenticado'); end if;
  perform 1 from auth.users u where u.id = usuario for key share;
  if not found then perform private.vendas_b2_erro('nao-autenticado'); end if;
  if pg_catalog.jsonb_typeof(p_comando) is distinct from 'object' then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  chave := private.vendas_b2_texto(p_comando->'chaveIdempotencia');
  if not private.vendas_texto_util(chave) then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(pg_catalog.encode(
    private.vendas_b2_codificar(pg_catalog.jsonb_build_array('vendas-b2-lock-1',usuario::text,chave)),'hex'),0));
  select * into recibo from private.vendas_comandos r where r.user_id = usuario and r.chave_idempotencia = chave;
  begin
    normalizado := private.vendas_b2_normalizar(p_porta,p_comando);
    hash := private.vendas_b2_fingerprint(usuario,p_porta,normalizado);
  exception when sqlstate 'PT422' then
    if recibo.id is not null then perform private.vendas_b2_erro('chave-idempotencia-conflitante'); end if;
    raise;
  end;
  if recibo.id is not null then
    if recibo.fingerprint <> hash then perform private.vendas_b2_erro('chave-idempotencia-conflitante'); end if;
    return recibo.resposta;
  end if;
  c := normalizado->'comando';
  if p_porta = 'criar' then
    perform 1 from public.contatos t where t.id = (c->>'contatoId')::uuid and t.user_id = usuario for key share;
    if not found then perform private.vendas_b2_erro('contato-invalido'); end if;
    atual.id := pg_catalog.gen_random_uuid(); atual.user_id := usuario; atual.contato_id := (c->>'contatoId')::uuid;
    atual.criado_por := usuario; atual.responsavel_usuario_id := usuario; atual.estado := 'nova'; atual.versao := 1;
    atual.origem_tipo := c->'origem'->>'tipo'; atual.origem_descricao := c->'origem'->>'descricao';
    atual.valor_negocio_previsto := (c->>'valorNegocioPrevisto')::numeric;
    atual.receita_prevista := (c->>'receitaPrevista')::numeric;
    tipo_evento := 'oportunidade_criada'; operacao := 'criar';
  else
    select * into anterior from public.vendas_oportunidades o
      where o.id = (c->>'oportunidadeId')::uuid and o.user_id = usuario for update;
    if not found then perform private.vendas_b2_erro('nao-encontrado'); end if;
    retrato_anterior := private.vendas_b2_snapshot(anterior);
    if anterior.versao = 9007199254740991 then perform private.vendas_b2_erro('limite-versao'); end if;
    if anterior.versao <> (c->>'versaoEsperada')::bigint then perform private.vendas_b2_erro('versao-conflitante'); end if;
    atual := anterior;
    if p_porta <> 'arquivar' then
      if anterior.arquivado_em is not null then perform private.vendas_b2_erro('oportunidade-arquivada'); end if;
      if anterior.estado in ('ganha','perdida') then
        if p_porta = 'transicionar' or p_porta in ('ganhar','perder') then perform private.vendas_b2_erro('transicao-invalida'); end if;
        perform private.vendas_b2_erro('estado-terminal');
      end if;
    end if;
    case p_porta
      when 'transicionar' then
        if not ((anterior.estado = 'nova' and c->>'destino' = 'em_atendimento')
          or (anterior.estado = 'em_atendimento' and c->>'destino' = 'em_negociacao')) then perform private.vendas_b2_erro('transicao-invalida'); end if;
        if c->>'destino' = 'em_negociacao' and atual.imovel_modo is null then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        atual.estado := c->>'destino'; tipo_evento := 'etapa_alterada'; operacao := 'transicionar';
      when 'alterar_imovel' then
        tipo_evento := 'imovel_alterado'; operacao := 'alterar_imovel';
        if anterior.estado = 'em_negociacao' and c->'imovelTratado' = 'null'::jsonb then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        sem_mudanca := retrato_anterior->'imovelTratado' = c->'imovelTratado';
      when 'alterar_valores' then
        atual.valor_negocio_previsto := (c->>'valorNegocioPrevisto')::numeric; atual.receita_prevista := (c->>'receitaPrevista')::numeric;
        sem_mudanca := atual.valor_negocio_previsto is not distinct from anterior.valor_negocio_previsto
          and atual.receita_prevista is not distinct from anterior.receita_prevista;
        tipo_evento := 'valor_alterado'; operacao := 'alterar_valores';
      when 'ganhar' then
        if anterior.estado <> 'em_negociacao' then perform private.vendas_b2_erro('transicao-invalida'); end if;
        if atual.imovel_modo is null then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        if c->'confirmacaoExplicita' <> 'true'::jsonb then perform private.vendas_b2_erro('ganho-invalido','confirmacao-obrigatoria'); end if;
        if c->>'registroFormalizacao' is null then perform private.vendas_b2_erro('ganho-invalido','formalizacao-obrigatoria'); end if;
        atual.estado := 'ganha'; atual.encerramento_tipo := 'ganho'; atual.confirmacao_explicita := true;
        atual.registro_formalizacao := c->>'registroFormalizacao'; atual.valor_negocio_fechado := (c->>'valorNegocioFechado')::numeric;
        atual.motivo_perda := null; atual.justificativa_perda := null;
        tipo_evento := 'oportunidade_ganha'; operacao := 'transicionar';
      when 'perder' then
        if not (c->>'motivo' = any(array['desistencia_interessado','condicoes_incompativeis','imovel_indisponivel','compra_outro_canal','outro'])) then perform private.vendas_b2_erro('perda-invalida','motivo-perda-invalido'); end if;
        if c->>'motivo' = 'outro' and c->>'justificativa' is null then perform private.vendas_b2_erro('perda-invalida','justificativa-obrigatoria'); end if;
        atual.estado := 'perdida'; atual.encerramento_tipo := 'perda'; atual.motivo_perda := c->>'motivo'; atual.justificativa_perda := c->>'justificativa';
        atual.confirmacao_explicita := null; atual.registro_formalizacao := null; atual.valor_negocio_fechado := null;
        tipo_evento := 'oportunidade_perdida'; operacao := 'transicionar';
      when 'arquivar' then
        if anterior.estado not in ('ganha','perdida') then perform private.vendas_b2_erro('arquivamento-invalido'); end if;
        sem_mudanca := anterior.arquivado_em is not null; tipo_evento := 'oportunidade_arquivada'; operacao := 'arquivar';
      else perform private.vendas_b2_erro('estrutura-invalida');
    end case;
  end if;
  -- Captura somente em uma seleção efetiva; igualdade histórica não exige ponteiro vivo.
  if p_porta in ('criar','alterar_imovel') then
    imovel := c->'imovelTratado';
    if imovel->>'modo' = 'manual' and imovel->>'endereco' is null and imovel->>'referencia' is null then perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
    if not sem_mudanca and imovel->>'modo' = 'referencia' then
      select i.id,i.codigo,i.referencia_crm,i.endereco,i.unidade,i.bloco into vivo
        from public.imoveis i where i.id = (imovel->>'imovelId')::uuid and i.user_id = usuario for share;
      if not found then perform private.vendas_b2_erro('imovel-invalido'); end if;
      capturar := true;
    end if;
  end if;
  instante := pg_catalog.date_trunc('milliseconds',pg_catalog.clock_timestamp(),'UTC');
  perform private.vendas_b2_instante(instante);
  if anterior.id is not null and instante < anterior.updated_at then perform private.vendas_b2_erro('data-invalida'); end if;
  if p_porta in ('ganhar','perder') then
    fato := private.vendas_b2_data(c->>'dataFato');
    if fato > (instante at time zone 'America/Sao_Paulo')::date then perform private.vendas_b2_erro('data-futura'); end if;
    atual.data_fato := fato; atual.encerrado_em := instante;
  end if;
  if capturar then
    referencia := pg_catalog.gen_random_uuid();
    insert into public.vendas_imoveis_referencias(id,user_id,imovel_id,imovel_id_original,codigo,referencia,endereco,unidade,bloco,capturado_em)
      values(referencia,usuario,vivo.id,vivo.id,vivo.codigo,vivo.referencia_crm,vivo.endereco,vivo.unidade,vivo.bloco,instante);
  end if;
  if p_porta in ('criar','alterar_imovel') and not sem_mudanca then
    atual.imovel_modo := imovel->>'modo'; atual.imovel_referencia_id := referencia;
    atual.manual_endereco := imovel->>'endereco'; atual.manual_referencia := imovel->>'referencia';
    atual.manual_unidade := imovel->>'unidade'; atual.manual_bloco := imovel->>'bloco'; atual.manual_descricao_curta := imovel->>'descricaoCurta';
  end if;
  if not sem_mudanca then
    atual.updated_at := instante;
    if p_porta = 'criar' then
      atual.created_at := instante;
      insert into public.vendas_oportunidades select (atual).* returning * into atual;
    else
      atual.versao := anterior.versao + 1;
      if p_porta = 'arquivar' then atual.arquivado_em := instante; end if;
      update public.vendas_oportunidades o set
        estado=atual.estado,versao=atual.versao,imovel_modo=atual.imovel_modo,imovel_referencia_id=atual.imovel_referencia_id,
        manual_endereco=atual.manual_endereco,manual_referencia=atual.manual_referencia,manual_unidade=atual.manual_unidade,
        manual_bloco=atual.manual_bloco,manual_descricao_curta=atual.manual_descricao_curta,
        valor_negocio_previsto=atual.valor_negocio_previsto,valor_negocio_fechado=atual.valor_negocio_fechado,receita_prevista=atual.receita_prevista,
        encerramento_tipo=atual.encerramento_tipo,data_fato=atual.data_fato,confirmacao_explicita=atual.confirmacao_explicita,
        registro_formalizacao=atual.registro_formalizacao,motivo_perda=atual.motivo_perda,justificativa_perda=atual.justificativa_perda,
        encerrado_em=atual.encerrado_em,arquivado_em=atual.arquivado_em,updated_at=atual.updated_at
        where o.id=anterior.id and o.user_id=usuario and o.versao=anterior.versao returning o.* into atual;
      get diagnostics linhas = row_count;
      if linhas <> 1 then perform private.vendas_b2_erro('versao-conflitante'); end if;
    end if;
    retrato := private.vendas_b2_snapshot(atual);
    dados := case tipo_evento
      when 'oportunidade_criada' then pg_catalog.jsonb_build_object('contatoId',retrato->'contatoId','imovelTratado',retrato->'imovelTratado','origem',retrato->'origem','valores',retrato->'valores')
      when 'etapa_alterada' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'atual',atual.estado)
      when 'imovel_alterado' then pg_catalog.jsonb_build_object('anterior',retrato_anterior->'imovelTratado','atual',retrato->'imovelTratado')
      when 'valor_alterado' then pg_catalog.jsonb_build_object('anterior',retrato_anterior->'valores','atual',retrato->'valores')
      when 'oportunidade_ganha' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'encerramento',retrato->'encerramento','valorNegocioFechado',retrato->'valores'->'valorNegocioFechado')
      when 'oportunidade_perdida' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'encerramento',retrato->'encerramento')
      else pg_catalog.jsonb_build_object('estado',anterior.estado) end;
    evento_id := pg_catalog.gen_random_uuid();
    insert into public.vendas_oportunidades_eventos(id,user_id,oportunidade_id,tipo,ator_usuario_id,registrado_em,data_fato,versao,payload,chave_idempotencia)
      values(evento_id,usuario,atual.id,tipo_evento,usuario,instante,fato,atual.versao,
        pg_catalog.jsonb_build_object('versaoContrato',1,'dados',dados),chave);
    evento := pg_catalog.jsonb_build_object('id',evento_id::text,'userId',usuario::text,'oportunidadeId',atual.id::text,
      'tipo',tipo_evento,'atorUsuarioId',usuario::text,'registradoEm',private.vendas_b2_instante(instante),
      'dataFato',case when fato is null then null else pg_catalog.to_char(fato,'YYYY-MM-DD') end,
      'versao',atual.versao::text,'chaveIdempotencia',chave,'versaoContrato',1,'dados',dados);
  else retrato := retrato_anterior; end if;
  resposta := pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','ok',true,'oportunidade',retrato,'evento',evento,'noOp',sem_mudanca);
  insert into private.vendas_comandos(id,user_id,chave_idempotencia,operacao,fingerprint,oportunidade_id,evento_id,resposta,created_at,concluido_em)
    values(pg_catalog.gen_random_uuid(),usuario,chave,operacao,hash,atual.id,evento_id,resposta,instante,instante);
  return resposta;
exception
  when deadlock_detected or serialization_failure or lock_not_available then perform private.vendas_b2_erro('conflito-transitorio'); return null;
  when others then
    if sqlstate in ('PT401','PT404','PT409','PT422','PT500','PT503') then raise; end if;
    perform private.vendas_b2_erro('falha-interna'); return null;
end;
$$;

create function public.vendas_criar_oportunidade(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('criar',p_comando); $$;
create function public.vendas_transicionar_oportunidade(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('transicionar',p_comando); $$;
create function public.vendas_alterar_imovel(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('alterar_imovel',p_comando); $$;
create function public.vendas_alterar_valores(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('alterar_valores',p_comando); $$;
create function public.vendas_ganhar_oportunidade(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('ganhar',p_comando); $$;
create function public.vendas_perder_oportunidade(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('perder',p_comando); $$;
create function public.vendas_arquivar_oportunidade(p_comando jsonb)
returns jsonb language sql volatile security definer set search_path = '' as $$ select private.vendas_b2_executar('arquivar',p_comando); $$;

alter function private.vendas_b2_trim(text) owner to postgres;
alter function private.vendas_b2_objeto(jsonb,text[],text[],text) owner to postgres;
alter function private.vendas_b2_texto(jsonb,boolean) owner to postgres;
alter function private.vendas_b2_uuid(jsonb) owner to postgres;
alter function private.vendas_b2_data(text) owner to postgres;
alter function private.vendas_b2_instante(timestamptz) owner to postgres;
alter function private.vendas_b2_codificar(jsonb) owner to postgres;
alter function private.vendas_b2_normalizar(text,jsonb) owner to postgres;
alter function private.vendas_b2_fingerprint(uuid,text,jsonb) owner to postgres;
alter function private.vendas_b2_snapshot(public.vendas_oportunidades) owner to postgres;
alter function private.vendas_b2_executar(text,jsonb) owner to postgres;
revoke all on function private.vendas_b2_trim(text), private.vendas_b2_objeto(jsonb,text[],text[],text),
  private.vendas_b2_texto(jsonb,boolean),private.vendas_b2_uuid(jsonb),private.vendas_b2_data(text),
  private.vendas_b2_instante(timestamptz),private.vendas_b2_codificar(jsonb),private.vendas_b2_normalizar(text,jsonb),
  private.vendas_b2_fingerprint(uuid,text,jsonb),private.vendas_b2_snapshot(public.vendas_oportunidades),private.vendas_b2_executar(text,jsonb)
  from public,anon,authenticated,service_role;

alter function public.vendas_criar_oportunidade(jsonb) owner to postgres;
alter function public.vendas_transicionar_oportunidade(jsonb) owner to postgres;
alter function public.vendas_alterar_imovel(jsonb) owner to postgres;
alter function public.vendas_alterar_valores(jsonb) owner to postgres;
alter function public.vendas_ganhar_oportunidade(jsonb) owner to postgres;
alter function public.vendas_perder_oportunidade(jsonb) owner to postgres;
alter function public.vendas_arquivar_oportunidade(jsonb) owner to postgres;
revoke all on function public.vendas_criar_oportunidade(jsonb),public.vendas_transicionar_oportunidade(jsonb),
  public.vendas_alterar_imovel(jsonb),public.vendas_alterar_valores(jsonb),public.vendas_ganhar_oportunidade(jsonb),
  public.vendas_perder_oportunidade(jsonb),public.vendas_arquivar_oportunidade(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.vendas_criar_oportunidade(jsonb),public.vendas_transicionar_oportunidade(jsonb),
  public.vendas_alterar_imovel(jsonb),public.vendas_alterar_valores(jsonb),public.vendas_ganhar_oportunidade(jsonb),
  public.vendas_perder_oportunidade(jsonb),public.vendas_arquivar_oportunidade(jsonb) to authenticated;

alter function private.vendas_b2_erro(text,text) owner to postgres;
alter function private.vendas_b2_numero_js(double precision) owner to postgres;
alter function private.vendas_b2_numeric(jsonb) owner to postgres;
revoke all on function private.vendas_b2_erro(text,text), private.vendas_b2_numero_js(double precision),
  private.vendas_b2_numeric(jsonb) from public, anon, authenticated, service_role;
commit;
-- END VENDAS V1-B2

-- BEGIN VENDAS V1-B3.2
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- Catálogo B2 preservado; acrescenta só os códigos do B3.1.
create or replace function private.vendas_b2_erro(p_codigo text, p_motivo text default null)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_estado text; v_mensagem text;
begin
  v_estado := case p_codigo
    when 'nao-autenticado' then 'PT401' when 'nao-encontrado' then 'PT404'
    when 'versao-conflitante' then 'PT409' when 'chave-idempotencia-conflitante' then 'PT409'
    when 'telefone-ja-cadastrado' then 'PT409' when 'telefone-em-revisao' then 'PT409'
    when 'interessado-ambiguo' then 'PT409' when 'interessado-indisponivel' then 'PT409'
    when 'conflito-transitorio' then 'PT503'
    when 'falha-interna' then 'PT500' when 'dado-persistido-invalido' then 'PT500'
    else 'PT422' end;
  v_mensagem := case p_codigo
    when 'nao-autenticado' then 'Sessão necessária.'
    when 'nao-encontrado' then 'Oportunidade não encontrada.'
    when 'versao-conflitante' then 'A oportunidade mudou desde a leitura.'
    when 'chave-idempotencia-conflitante' then 'Esta chave pertence a outro pedido.'
    when 'estrutura-invalida' then 'Comando fora do contrato.'
    when 'versao-invalida' then 'Versão esperada inválida.'
    when 'transicao-invalida' then 'Transição não permitida.'
    when 'estado-terminal' then 'A oportunidade está encerrada.'
    when 'oportunidade-arquivada' then 'A oportunidade está arquivada.'
    when 'contato-invalido' then 'Contato não disponível para esta operação.'
    when 'imovel-invalido' then 'Imóvel não disponível para esta operação.'
    when 'modo-imovel-invalido' then 'Identificação do imóvel inválida.'
    when 'imovel-obrigatorio' then 'Informe o imóvel tratado.'
    when 'origem-invalida' then 'Origem comercial inválida.'
    when 'valor-invalido' then 'Valor fora do contrato numérico.'
    when 'valor-fechado-incompativel' then 'Valor fechado permitido somente no ganho.'
    when 'data-invalida' then 'Data ou instante inválido.'
    when 'data-futura' then 'A data do fato não pode ser futura em Brasília.'
    when 'ganho-invalido' then 'Requisitos do ganho não atendidos.'
    when 'perda-invalida' then 'Requisitos da perda não atendidos.'
    when 'arquivamento-invalido' then 'Somente oportunidade terminal pode ser arquivada.'
    when 'limite-versao' then 'Limite de versão atingido.'
    when 'conflito-transitorio' then 'Operação interrompida; repita o mesmo comando.'
    when 'dado-persistido-invalido' then 'Registro incompatível com o contrato.'
    when 'falha-interna' then 'A operação não foi concluída.'
    when 'nome-invalido' then 'Informe o nome do interessado.'
    when 'telefone-invalido' then 'Telefone inválido.'
    when 'contato-fundido' then 'Este contato foi unificado a outro.'
    when 'contato-anonimizado' then 'Este contato não pode mais ser usado.'
    when 'telefone-ja-cadastrado' then 'Este telefone já pertence a um contato seu.'
    when 'telefone-em-revisao' then 'Este telefone está em revisão em Contatos.'
    when 'interessado-ambiguo' then 'Mais de um contato corresponde; escolha um.'
    when 'interessado-indisponivel' then 'O contato deste telefone não pode ser usado.'
    else null end;
  if v_mensagem is null then
    v_estado := 'PT500'; p_codigo := 'falha-interna'; p_motivo := null;
    v_mensagem := 'A operação não foi concluída.';
  end if;
  raise exception using errcode = v_estado, message = v_mensagem,
    detail = pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','codigo',p_codigo,'motivo',p_motivo)::text;
end;
$$;

-- Única implementação da resolução. INVOKER: no navegador vale a RLS de contatos; dentro do
-- executor (owner) vale o filtro explícito por auth.uid(). Não lê auth.users nem private.
create function public.vendas_resolver_interessado(p_consulta jsonb)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare
  usuario uuid := (select auth.uid()); digitado text; canonico text; candidatos jsonb;
  atual uuid; proximo uuid; arquivado timestamptz; anonimizado timestamptz;
  visitados uuid[] := '{}'; saltos integer := 0; avisos jsonb := '[]'::jsonb;
begin
  if usuario is null then
    raise exception using errcode = 'PT401', message = 'Sessão necessária.',
      detail = pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','codigo','nao-autenticado','motivo',null)::text;
  end if;
  if pg_catalog.jsonb_typeof(p_consulta) is distinct from 'object'
    or (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(p_consulta)) <> 1
    or pg_catalog.jsonb_typeof(p_consulta->'telefone') is distinct from 'string' then
    raise exception using errcode = 'PT422', message = 'Comando fora do contrato.',
      detail = pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','codigo','estrutura-invalida','motivo',null)::text;
  end if;
  -- Mesmo conjunto de brancos de private.vendas_b2_trim e do String.trim do JavaScript.
  digitado := nullif(pg_catalog.btrim(p_consulta->>'telefone', pg_catalog.chr(9)||pg_catalog.chr(10)||pg_catalog.chr(11)||pg_catalog.chr(12)||pg_catalog.chr(13)||pg_catalog.chr(32)||pg_catalog.chr(160)||pg_catalog.chr(5760)||pg_catalog.chr(8192)||pg_catalog.chr(8193)||pg_catalog.chr(8194)||pg_catalog.chr(8195)||pg_catalog.chr(8196)||pg_catalog.chr(8197)||pg_catalog.chr(8198)||pg_catalog.chr(8199)||pg_catalog.chr(8200)||pg_catalog.chr(8201)||pg_catalog.chr(8202)||pg_catalog.chr(8232)||pg_catalog.chr(8233)||pg_catalog.chr(8239)||pg_catalog.chr(8287)||pg_catalog.chr(12288)||pg_catalog.chr(65279)), '');
  if digitado is not null and pg_catalog.char_length(digitado) <= 40 then canonico := public.telefone_canonico(digitado); end if;
  if canonico is null then return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','telefone-invalido'); end if;

  select pg_catalog.jsonb_agg(x.id order by x.id collate "C") into candidatos
    from (select distinct r.contato_id::text id from public.contatos_revisoes r
           where r.user_id = usuario and r.estado = 'pendente' and r.tipo = 'telefone-alterado-legado'
             and r.evidencia->>'canonico_novo' = canonico) x;
  if candidatos is not null then
    return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','em-revisao','candidatos',candidatos);
  end if;

  select pg_catalog.jsonb_agg(x.id order by x.id collate "C") into candidatos
    from (select distinct t.contato_id::text id from public.contatos_telefones t
           where t.user_id = usuario and t.telefone_canonico = canonico and t.desativado_em is null) x;
  if candidatos is null then return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','nao-encontrado'); end if;
  if pg_catalog.jsonb_array_length(candidatos) > 1 then
    return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','ambiguo','candidatos',candidatos);
  end if;

  -- Lápide com falha fechada: faltante, ciclo ou mais de 8 saltos não resolvem ninguém.
  atual := (candidatos->>0)::uuid;
  loop
    select c.fundido_em_contato_id, c.arquivado_em, c.anonimizado_em into proximo, arquivado, anonimizado
      from public.contatos c where c.id = atual and c.user_id = usuario;
    if not found or atual = any(visitados) then
      return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','indisponivel','motivo','fusao-invalida');
    end if;
    visitados := visitados || atual;
    exit when proximo is null;
    if saltos >= 8 then
      return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','indisponivel','motivo','fusao-invalida');
    end if;
    atual := proximo; saltos := saltos + 1;
  end loop;
  if anonimizado is not null then
    return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','indisponivel','motivo','contato-anonimizado');
  end if;
  if arquivado is not null then avisos := avisos || '["contato-arquivado"]'::jsonb; end if;
  if exists (select 1 from public.contatos_revisoes r where r.user_id = usuario and r.estado = 'pendente'
               and (r.contato_id = atual or r.contato_relacionado_id = atual)) then
    avisos := avisos || '["revisao-pendente"]'::jsonb;
  end if;
  return pg_catalog.jsonb_build_object('contrato','vendas-b3-resolucao-v1','status','encontrado',
    'contatoId',atual::text,'seguiuFusao',saltos > 0,'avisos',avisos);
end;
$$;

-- B2 preservado; em criar aceita exatamente um entre contatoId (legado, mesmo fingerprint) e interessado.
create or replace function private.vendas_b2_normalizar(p_porta text, p_comando jsonb)
returns jsonb language plpgsql immutable security invoker set search_path = '' as $$
declare
  obrigatorios text[]; permitidos text[]; c jsonb; imovel jsonb; origem jsonb; modo text; campo text;
  versao numeric; argumentos jsonb; ti jsonb := 'null'::jsonb; to_ jsonb := 'null'::jsonb;
  previsto jsonb; receita jsonb; fechado jsonb;
  interessado jsonb; identificacao jsonb; nome text; telefone text; canonico text;
begin
  obrigatorios := array['chaveIdempotencia'];
  if p_porta <> 'criar' then obrigatorios := obrigatorios || array['oportunidadeId','versaoEsperada']; end if;
  permitidos := obrigatorios;
  case p_porta
    when 'criar' then permitidos := permitidos || array['contatoId','interessado','imovelTratado','origem','valorNegocioPrevisto','receitaPrevista'];
    when 'transicionar' then obrigatorios := obrigatorios || array['destino']; permitidos := permitidos || array['destino'];
    when 'alterar_imovel' then obrigatorios := obrigatorios || array['imovelTratado']; permitidos := permitidos || array['imovelTratado'];
    when 'alterar_valores' then obrigatorios := obrigatorios || array['valorNegocioPrevisto','receitaPrevista']; permitidos := permitidos || array['valorNegocioPrevisto','receitaPrevista'];
    when 'ganhar' then obrigatorios := obrigatorios || array['confirmacaoExplicita','dataFato','registroFormalizacao']; permitidos := permitidos || array['confirmacaoExplicita','dataFato','registroFormalizacao','valorNegocioFechado'];
    when 'perder' then obrigatorios := obrigatorios || array['dataFato','motivo']; permitidos := permitidos || array['dataFato','motivo','justificativa'];
    when 'arquivar' then null;
    else perform private.vendas_b2_erro('estrutura-invalida');
  end case;
  if p_porta in ('criar','alterar_valores') and p_comando ? 'valorNegocioFechado' then perform private.vendas_b2_erro('valor-fechado-incompativel'); end if;
  perform private.vendas_b2_objeto(p_comando,permitidos,obrigatorios);
  if p_porta = 'criar' and (p_comando ? 'contatoId') = (p_comando ? 'interessado') then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  c := pg_catalog.jsonb_build_object('chaveIdempotencia',private.vendas_b2_texto(p_comando->'chaveIdempotencia'));
  if p_porta <> 'criar' then
    if pg_catalog.jsonb_typeof(p_comando->'versaoEsperada') is distinct from 'number' then perform private.vendas_b2_erro('versao-invalida'); end if;
    versao := (p_comando->>'versaoEsperada')::numeric;
    if versao < 1 or versao > 9007199254740991 or versao <> pg_catalog.trunc(versao) then perform private.vendas_b2_erro('versao-invalida'); end if;
    c := c || pg_catalog.jsonb_build_object('oportunidadeId',private.vendas_b2_uuid(p_comando->'oportunidadeId'),'versaoEsperada',versao::bigint);
  end if;
  if p_porta = 'criar' and p_comando ? 'contatoId' then
    c := c || pg_catalog.jsonb_build_object('contatoId',private.vendas_b2_uuid(p_comando->'contatoId'));
    identificacao := c->'contatoId';
  elsif p_porta = 'criar' then
    -- Ordem fixa do B3.1: estrutura, depois nome, depois telefone.
    interessado := p_comando->'interessado';
    if pg_catalog.jsonb_typeof(interessado) is distinct from 'object' or pg_catalog.jsonb_typeof(interessado->'modo') is distinct from 'string' then
      perform private.vendas_b2_erro('estrutura-invalida');
    end if;
    if interessado->>'modo' = 'existente' then
      perform private.vendas_b2_objeto(interessado,array['modo','contatoId'],array['modo','contatoId']);
      interessado := pg_catalog.jsonb_build_object('modo','existente','contatoId',private.vendas_b2_uuid(interessado->'contatoId'));
      identificacao := pg_catalog.jsonb_build_array('existente',interessado->'contatoId');
    elsif interessado->>'modo' = 'novo' then
      perform private.vendas_b2_objeto(interessado,array['modo','nome','telefone'],array['modo','nome','telefone']);
      if pg_catalog.jsonb_typeof(interessado->'nome') is distinct from 'string'
        or pg_catalog.jsonb_typeof(interessado->'telefone') not in ('string','null') then
        perform private.vendas_b2_erro('estrutura-invalida');
      end if;
      nome := private.vendas_b2_trim(interessado->>'nome');
      if nome is null or pg_catalog.char_length(nome) > 200 then perform private.vendas_b2_erro('nome-invalido'); end if;
      if interessado->'telefone' = 'null'::jsonb then
        interessado := pg_catalog.jsonb_build_object('modo','novo','nome',nome,'telefone',null);
      else
        telefone := private.vendas_b2_trim(interessado->>'telefone');
        if telefone is not null and pg_catalog.char_length(telefone) <= 40 then canonico := public.telefone_canonico(telefone); end if;
        if canonico is null then perform private.vendas_b2_erro('telefone-invalido'); end if;
        interessado := pg_catalog.jsonb_build_object('modo','novo','nome',nome,'telefone',
          pg_catalog.jsonb_build_object('digitado',telefone,'canonico',canonico));
      end if;
      identificacao := pg_catalog.jsonb_build_array('novo',nome,canonico);
    else perform private.vendas_b2_erro('estrutura-invalida'); end if;
    c := c || pg_catalog.jsonb_build_object('interessado',interessado);
  end if;
  if p_porta in ('criar','alterar_imovel') then
    imovel := p_comando->'imovelTratado';
    if imovel is null or imovel = 'null'::jsonb then imovel := 'null'::jsonb;
    else
      if pg_catalog.jsonb_typeof(imovel) is distinct from 'object' then perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
      modo := imovel->>'modo';
      if modo = 'referencia' then
        perform private.vendas_b2_objeto(imovel,array['modo','imovelId'],array['modo','imovelId'],'modo-imovel-invalido');
        imovel := pg_catalog.jsonb_build_object('modo','referencia','imovelId',private.vendas_b2_uuid(imovel->'imovelId'));
        ti := pg_catalog.jsonb_build_array('referencia',imovel->'imovelId');
      elsif modo = 'manual' then
        perform private.vendas_b2_objeto(imovel,array['modo','endereco','referencia','unidade','bloco','descricaoCurta'],array['modo'],'modo-imovel-invalido');
        imovel := pg_catalog.jsonb_build_object('modo','manual',
          'endereco',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'endereco',true)),
          'referencia',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'referencia',true)),
          'unidade',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'unidade',true)),
          'bloco',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'bloco',true)),
          'descricaoCurta',private.vendas_b2_trim(private.vendas_b2_texto(imovel->'descricaoCurta',true)));
        ti := pg_catalog.jsonb_build_array('manual',imovel->'endereco',imovel->'referencia',imovel->'unidade',imovel->'bloco',imovel->'descricaoCurta');
      else perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
    end if;
    c := c || pg_catalog.jsonb_build_object('imovelTratado',imovel);
  end if;
  if p_porta = 'criar' then
    origem := p_comando->'origem';
    if origem is null or origem = 'null'::jsonb then origem := 'null'::jsonb;
    else
      perform private.vendas_b2_objeto(origem,array['tipo','descricao'],array['tipo'],'origem-invalida');
      if pg_catalog.jsonb_typeof(origem->'tipo') is distinct from 'string' or not (origem->>'tipo' = any(array['indicacao','portal','whatsapp','telefone','formulario','atendimento_presencial','outro'])) then perform private.vendas_b2_erro('origem-invalida'); end if;
      origem := pg_catalog.jsonb_build_object('tipo',origem->>'tipo','descricao',private.vendas_b2_trim(private.vendas_b2_texto(origem->'descricao',true)));
      to_ := pg_catalog.jsonb_build_array(origem->'tipo',origem->'descricao');
    end if;
    c := c || pg_catalog.jsonb_build_object('origem',origem);
  end if;
  if p_porta in ('criar','alterar_valores') then
    c := c || pg_catalog.jsonb_build_object('valorNegocioPrevisto',private.vendas_b2_numeric(p_comando->'valorNegocioPrevisto'),'receitaPrevista',private.vendas_b2_numeric(p_comando->'receitaPrevista'));
  end if;
  if p_porta = 'transicionar' then c := c || pg_catalog.jsonb_build_object('destino',private.vendas_b2_texto(p_comando->'destino')); end if;
  if p_porta in ('ganhar','perder') then
    campo := private.vendas_b2_texto(p_comando->'dataFato'); perform private.vendas_b2_data(campo);
    c := c || pg_catalog.jsonb_build_object('dataFato',campo);
  end if;
  if p_porta = 'ganhar' then
    if pg_catalog.jsonb_typeof(p_comando->'confirmacaoExplicita') is distinct from 'boolean' then perform private.vendas_b2_erro('ganho-invalido','confirmacao-obrigatoria'); end if;
    c := c || pg_catalog.jsonb_build_object('confirmacaoExplicita',p_comando->'confirmacaoExplicita',
      'registroFormalizacao',private.vendas_b2_trim(private.vendas_b2_texto(p_comando->'registroFormalizacao')),
      'valorNegocioFechado',private.vendas_b2_numeric(p_comando->'valorNegocioFechado'));
  elsif p_porta = 'perder' then
    c := c || pg_catalog.jsonb_build_object('motivo',private.vendas_b2_texto(p_comando->'motivo'),
      'justificativa',private.vendas_b2_trim(private.vendas_b2_texto(p_comando->'justificativa',true)));
  end if;
  -- Valores tipados dentro das tuplas: decimal textual não vira string comercial.
  previsto := case when c->>'valorNegocioPrevisto' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'valorNegocioPrevisto') end;
  receita := case when c->>'receitaPrevista' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'receitaPrevista') end;
  fechado := case when c->>'valorNegocioFechado' is null then 'null'::jsonb else pg_catalog.jsonb_build_array('numeric',c->'valorNegocioFechado') end;
  argumentos := case p_porta
    when 'criar' then pg_catalog.jsonb_build_array(identificacao,ti,to_,previsto,receita)
    when 'transicionar' then pg_catalog.jsonb_build_array(c->'destino')
    when 'alterar_imovel' then pg_catalog.jsonb_build_array(ti)
    when 'alterar_valores' then pg_catalog.jsonb_build_array(previsto,receita)
    when 'ganhar' then pg_catalog.jsonb_build_array(c->'confirmacaoExplicita',c->'dataFato',c->'registroFormalizacao',fechado)
    when 'perder' then pg_catalog.jsonb_build_array(c->'dataFato',c->'motivo',c->'justificativa')
    else '[]'::jsonb end;
  return pg_catalog.jsonb_build_object('comando',c,'argumentos',argumentos);
end;
$$;

-- B2 preservado; só a identificação do contato em criar muda.
create or replace function private.vendas_b2_executar(p_porta text, p_comando jsonb)
returns jsonb language plpgsql volatile security invoker set search_path = '' as $$
declare
  usuario uuid := (select auth.uid()); chave text; normalizado jsonb; c jsonb; hash text;
  recibo private.vendas_comandos%rowtype; anterior public.vendas_oportunidades%rowtype;
  atual public.vendas_oportunidades%rowtype; retrato_anterior jsonb; retrato jsonb;
  imovel jsonb; vivo record; capturar boolean := false; instante timestamptz; sem_mudanca boolean := false;
  evento_id uuid; tipo_evento text; dados jsonb; evento jsonb := 'null'::jsonb; resposta jsonb;
  linhas integer; fato date; operacao text; referencia uuid;
  contato uuid; lapide uuid; anonimizado timestamptz; interessado jsonb; resolucao jsonb; restricao text;
begin
  if usuario is null then perform private.vendas_b2_erro('nao-autenticado'); end if;
  perform 1 from auth.users u where u.id = usuario for key share;
  if not found then perform private.vendas_b2_erro('nao-autenticado'); end if;
  if pg_catalog.jsonb_typeof(p_comando) is distinct from 'object' then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  chave := private.vendas_b2_texto(p_comando->'chaveIdempotencia');
  if not private.vendas_texto_util(chave) then perform private.vendas_b2_erro('estrutura-invalida'); end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(pg_catalog.encode(
    private.vendas_b2_codificar(pg_catalog.jsonb_build_array('vendas-b2-lock-1',usuario::text,chave)),'hex'),0));
  select * into recibo from private.vendas_comandos r where r.user_id = usuario and r.chave_idempotencia = chave;
  begin
    normalizado := private.vendas_b2_normalizar(p_porta,p_comando);
    hash := private.vendas_b2_fingerprint(usuario,p_porta,normalizado);
  exception when sqlstate 'PT422' then
    if recibo.id is not null then perform private.vendas_b2_erro('chave-idempotencia-conflitante'); end if;
    raise;
  end;
  if recibo.id is not null then
    if recibo.fingerprint <> hash then perform private.vendas_b2_erro('chave-idempotencia-conflitante'); end if;
    return recibo.resposta;
  end if;
  c := normalizado->'comando';
  if p_porta = 'criar' then
    if c ? 'contatoId' or c->'interessado'->>'modo' = 'existente' then
      -- FOR SHARE: uma fusão concorrente não transforma o contato em lápide antes do commit.
      contato := coalesce(c->>'contatoId',c->'interessado'->>'contatoId')::uuid;
      select t.fundido_em_contato_id, t.anonimizado_em into lapide, anonimizado
        from public.contatos t where t.id = contato and t.user_id = usuario for share;
      if not found then perform private.vendas_b2_erro('contato-invalido'); end if;
      if lapide is not null then perform private.vendas_b2_erro('contato-fundido'); end if;
      if anonimizado is not null then perform private.vendas_b2_erro('contato-anonimizado'); end if;
    else
      interessado := c->'interessado';
      if interessado->'telefone' <> 'null'::jsonb then
        -- Depois da trava da chave. A resolução é refeita sob a trava e nunca reaproveita no modo novo.
        perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(pg_catalog.encode(
          private.vendas_b2_codificar(pg_catalog.jsonb_build_array('vendas-b3-telefone-1',usuario::text,interessado->'telefone'->>'canonico')),'hex'),0));
        resolucao := public.vendas_resolver_interessado(pg_catalog.jsonb_build_object('telefone',interessado->'telefone'->>'digitado'));
        case resolucao->>'status'
          when 'nao-encontrado' then null;
          when 'encontrado' then perform private.vendas_b2_erro('telefone-ja-cadastrado');
          when 'em-revisao' then perform private.vendas_b2_erro('telefone-em-revisao');
          when 'ambiguo' then perform private.vendas_b2_erro('interessado-ambiguo');
          when 'indisponivel' then perform private.vendas_b2_erro('interessado-indisponivel');
          when 'telefone-invalido' then perform private.vendas_b2_erro('telefone-invalido');
          else perform private.vendas_b2_erro('falha-interna');
        end case;
      end if;
      begin
        insert into public.contatos(user_id,nome,origem) values(usuario,interessado->>'nome','vendas') returning id into contato;
        if interessado->'telefone' <> 'null'::jsonb then
          insert into public.contatos_telefones(contato_id,user_id,telefone,principal,motivo)
            values(contato,usuario,interessado->'telefone'->>'digitado',true,'cadastro');
        end if;
      exception when unique_violation then
        -- Só a corrida pelo mesmo número ativo (cadastro de imóvel não usa a trava de Vendas).
        get stacked diagnostics restricao = constraint_name;
        if restricao = 'contatos_telefones_ativo_unico_idx' then perform private.vendas_b2_erro('conflito-transitorio'); end if;
        raise;
      end;
    end if;
    atual.id := pg_catalog.gen_random_uuid(); atual.user_id := usuario; atual.contato_id := contato;
    atual.criado_por := usuario; atual.responsavel_usuario_id := usuario; atual.estado := 'nova'; atual.versao := 1;
    atual.origem_tipo := c->'origem'->>'tipo'; atual.origem_descricao := c->'origem'->>'descricao';
    atual.valor_negocio_previsto := (c->>'valorNegocioPrevisto')::numeric;
    atual.receita_prevista := (c->>'receitaPrevista')::numeric;
    tipo_evento := 'oportunidade_criada'; operacao := 'criar';
  else
    select * into anterior from public.vendas_oportunidades o
      where o.id = (c->>'oportunidadeId')::uuid and o.user_id = usuario for update;
    if not found then perform private.vendas_b2_erro('nao-encontrado'); end if;
    retrato_anterior := private.vendas_b2_snapshot(anterior);
    if anterior.versao = 9007199254740991 then perform private.vendas_b2_erro('limite-versao'); end if;
    if anterior.versao <> (c->>'versaoEsperada')::bigint then perform private.vendas_b2_erro('versao-conflitante'); end if;
    atual := anterior;
    if p_porta <> 'arquivar' then
      if anterior.arquivado_em is not null then perform private.vendas_b2_erro('oportunidade-arquivada'); end if;
      if anterior.estado in ('ganha','perdida') then
        if p_porta = 'transicionar' or p_porta in ('ganhar','perder') then perform private.vendas_b2_erro('transicao-invalida'); end if;
        perform private.vendas_b2_erro('estado-terminal');
      end if;
    end if;
    case p_porta
      when 'transicionar' then
        if not ((anterior.estado = 'nova' and c->>'destino' = 'em_atendimento')
          or (anterior.estado = 'em_atendimento' and c->>'destino' = 'em_negociacao')) then perform private.vendas_b2_erro('transicao-invalida'); end if;
        if c->>'destino' = 'em_negociacao' and atual.imovel_modo is null then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        atual.estado := c->>'destino'; tipo_evento := 'etapa_alterada'; operacao := 'transicionar';
      when 'alterar_imovel' then
        tipo_evento := 'imovel_alterado'; operacao := 'alterar_imovel';
        if anterior.estado = 'em_negociacao' and c->'imovelTratado' = 'null'::jsonb then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        sem_mudanca := retrato_anterior->'imovelTratado' = c->'imovelTratado';
      when 'alterar_valores' then
        atual.valor_negocio_previsto := (c->>'valorNegocioPrevisto')::numeric; atual.receita_prevista := (c->>'receitaPrevista')::numeric;
        sem_mudanca := atual.valor_negocio_previsto is not distinct from anterior.valor_negocio_previsto
          and atual.receita_prevista is not distinct from anterior.receita_prevista;
        tipo_evento := 'valor_alterado'; operacao := 'alterar_valores';
      when 'ganhar' then
        if anterior.estado <> 'em_negociacao' then perform private.vendas_b2_erro('transicao-invalida'); end if;
        if atual.imovel_modo is null then perform private.vendas_b2_erro('imovel-obrigatorio'); end if;
        if c->'confirmacaoExplicita' <> 'true'::jsonb then perform private.vendas_b2_erro('ganho-invalido','confirmacao-obrigatoria'); end if;
        if c->>'registroFormalizacao' is null then perform private.vendas_b2_erro('ganho-invalido','formalizacao-obrigatoria'); end if;
        atual.estado := 'ganha'; atual.encerramento_tipo := 'ganho'; atual.confirmacao_explicita := true;
        atual.registro_formalizacao := c->>'registroFormalizacao'; atual.valor_negocio_fechado := (c->>'valorNegocioFechado')::numeric;
        atual.motivo_perda := null; atual.justificativa_perda := null;
        tipo_evento := 'oportunidade_ganha'; operacao := 'transicionar';
      when 'perder' then
        if not (c->>'motivo' = any(array['desistencia_interessado','condicoes_incompativeis','imovel_indisponivel','compra_outro_canal','outro'])) then perform private.vendas_b2_erro('perda-invalida','motivo-perda-invalido'); end if;
        if c->>'motivo' = 'outro' and c->>'justificativa' is null then perform private.vendas_b2_erro('perda-invalida','justificativa-obrigatoria'); end if;
        atual.estado := 'perdida'; atual.encerramento_tipo := 'perda'; atual.motivo_perda := c->>'motivo'; atual.justificativa_perda := c->>'justificativa';
        atual.confirmacao_explicita := null; atual.registro_formalizacao := null; atual.valor_negocio_fechado := null;
        tipo_evento := 'oportunidade_perdida'; operacao := 'transicionar';
      when 'arquivar' then
        if anterior.estado not in ('ganha','perdida') then perform private.vendas_b2_erro('arquivamento-invalido'); end if;
        sem_mudanca := anterior.arquivado_em is not null; tipo_evento := 'oportunidade_arquivada'; operacao := 'arquivar';
      else perform private.vendas_b2_erro('estrutura-invalida');
    end case;
  end if;
  -- Captura somente em uma seleção efetiva; igualdade histórica não exige ponteiro vivo.
  if p_porta in ('criar','alterar_imovel') then
    imovel := c->'imovelTratado';
    if imovel->>'modo' = 'manual' and imovel->>'endereco' is null and imovel->>'referencia' is null then perform private.vendas_b2_erro('modo-imovel-invalido'); end if;
    if not sem_mudanca and imovel->>'modo' = 'referencia' then
      select i.id,i.codigo,i.referencia_crm,i.endereco,i.unidade,i.bloco into vivo
        from public.imoveis i where i.id = (imovel->>'imovelId')::uuid and i.user_id = usuario for share;
      if not found then perform private.vendas_b2_erro('imovel-invalido'); end if;
      capturar := true;
    end if;
  end if;
  instante := pg_catalog.date_trunc('milliseconds',pg_catalog.clock_timestamp(),'UTC');
  perform private.vendas_b2_instante(instante);
  if anterior.id is not null and instante < anterior.updated_at then perform private.vendas_b2_erro('data-invalida'); end if;
  if p_porta in ('ganhar','perder') then
    fato := private.vendas_b2_data(c->>'dataFato');
    if fato > (instante at time zone 'America/Sao_Paulo')::date then perform private.vendas_b2_erro('data-futura'); end if;
    atual.data_fato := fato; atual.encerrado_em := instante;
  end if;
  if capturar then
    referencia := pg_catalog.gen_random_uuid();
    insert into public.vendas_imoveis_referencias(id,user_id,imovel_id,imovel_id_original,codigo,referencia,endereco,unidade,bloco,capturado_em)
      values(referencia,usuario,vivo.id,vivo.id,vivo.codigo,vivo.referencia_crm,vivo.endereco,vivo.unidade,vivo.bloco,instante);
  end if;
  if p_porta in ('criar','alterar_imovel') and not sem_mudanca then
    atual.imovel_modo := imovel->>'modo'; atual.imovel_referencia_id := referencia;
    atual.manual_endereco := imovel->>'endereco'; atual.manual_referencia := imovel->>'referencia';
    atual.manual_unidade := imovel->>'unidade'; atual.manual_bloco := imovel->>'bloco'; atual.manual_descricao_curta := imovel->>'descricaoCurta';
  end if;
  if not sem_mudanca then
    atual.updated_at := instante;
    if p_porta = 'criar' then
      atual.created_at := instante;
      insert into public.vendas_oportunidades select (atual).* returning * into atual;
    else
      atual.versao := anterior.versao + 1;
      if p_porta = 'arquivar' then atual.arquivado_em := instante; end if;
      update public.vendas_oportunidades o set
        estado=atual.estado,versao=atual.versao,imovel_modo=atual.imovel_modo,imovel_referencia_id=atual.imovel_referencia_id,
        manual_endereco=atual.manual_endereco,manual_referencia=atual.manual_referencia,manual_unidade=atual.manual_unidade,
        manual_bloco=atual.manual_bloco,manual_descricao_curta=atual.manual_descricao_curta,
        valor_negocio_previsto=atual.valor_negocio_previsto,valor_negocio_fechado=atual.valor_negocio_fechado,receita_prevista=atual.receita_prevista,
        encerramento_tipo=atual.encerramento_tipo,data_fato=atual.data_fato,confirmacao_explicita=atual.confirmacao_explicita,
        registro_formalizacao=atual.registro_formalizacao,motivo_perda=atual.motivo_perda,justificativa_perda=atual.justificativa_perda,
        encerrado_em=atual.encerrado_em,arquivado_em=atual.arquivado_em,updated_at=atual.updated_at
        where o.id=anterior.id and o.user_id=usuario and o.versao=anterior.versao returning o.* into atual;
      get diagnostics linhas = row_count;
      if linhas <> 1 then perform private.vendas_b2_erro('versao-conflitante'); end if;
    end if;
    retrato := private.vendas_b2_snapshot(atual);
    dados := case tipo_evento
      when 'oportunidade_criada' then pg_catalog.jsonb_build_object('contatoId',retrato->'contatoId','imovelTratado',retrato->'imovelTratado','origem',retrato->'origem','valores',retrato->'valores')
      when 'etapa_alterada' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'atual',atual.estado)
      when 'imovel_alterado' then pg_catalog.jsonb_build_object('anterior',retrato_anterior->'imovelTratado','atual',retrato->'imovelTratado')
      when 'valor_alterado' then pg_catalog.jsonb_build_object('anterior',retrato_anterior->'valores','atual',retrato->'valores')
      when 'oportunidade_ganha' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'encerramento',retrato->'encerramento','valorNegocioFechado',retrato->'valores'->'valorNegocioFechado')
      when 'oportunidade_perdida' then pg_catalog.jsonb_build_object('anterior',anterior.estado,'encerramento',retrato->'encerramento')
      else pg_catalog.jsonb_build_object('estado',anterior.estado) end;
    evento_id := pg_catalog.gen_random_uuid();
    insert into public.vendas_oportunidades_eventos(id,user_id,oportunidade_id,tipo,ator_usuario_id,registrado_em,data_fato,versao,payload,chave_idempotencia)
      values(evento_id,usuario,atual.id,tipo_evento,usuario,instante,fato,atual.versao,
        pg_catalog.jsonb_build_object('versaoContrato',1,'dados',dados),chave);
    evento := pg_catalog.jsonb_build_object('id',evento_id::text,'userId',usuario::text,'oportunidadeId',atual.id::text,
      'tipo',tipo_evento,'atorUsuarioId',usuario::text,'registradoEm',private.vendas_b2_instante(instante),
      'dataFato',case when fato is null then null else pg_catalog.to_char(fato,'YYYY-MM-DD') end,
      'versao',atual.versao::text,'chaveIdempotencia',chave,'versaoContrato',1,'dados',dados);
  else retrato := retrato_anterior; end if;
  resposta := pg_catalog.jsonb_build_object('contrato','vendas-b2-v1','ok',true,'oportunidade',retrato,'evento',evento,'noOp',sem_mudanca);
  insert into private.vendas_comandos(id,user_id,chave_idempotencia,operacao,fingerprint,oportunidade_id,evento_id,resposta,created_at,concluido_em)
    values(pg_catalog.gen_random_uuid(),usuario,chave,operacao,hash,atual.id,evento_id,resposta,instante,instante);
  return resposta;
exception
  when deadlock_detected or serialization_failure or lock_not_available then perform private.vendas_b2_erro('conflito-transitorio'); return null;
  when others then
    if sqlstate in ('PT401','PT404','PT409','PT422','PT500','PT503') then raise; end if;
    perform private.vendas_b2_erro('falha-interna'); return null;
end;
$$;

alter function private.vendas_b2_erro(text,text) owner to postgres;
alter function private.vendas_b2_normalizar(text,jsonb) owner to postgres;
alter function private.vendas_b2_executar(text,jsonb) owner to postgres;
alter function public.vendas_resolver_interessado(jsonb) owner to postgres;
revoke all on function private.vendas_b2_erro(text,text), private.vendas_b2_normalizar(text,jsonb),
  private.vendas_b2_executar(text,jsonb) from public, anon, authenticated, service_role;
revoke all on function public.vendas_resolver_interessado(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.vendas_resolver_interessado(jsonb) to authenticated;

-- Por último: o lock exclusivo de contatos dura só até o commit logo abaixo. Só amplia a lista.
alter table public.contatos
  drop constraint contatos_origem_check,
  add constraint contatos_origem_check check (
    origem in (
      'cadastro', 'pre-cadastro', 'importacao', 'garimpo', 'indicado',
      'backfill-telefone', 'backfill-imovel', 'vendas'
    )
  );
commit;
-- END VENDAS V1-B3.2

-- ============================================================
-- IMÓVEL DE VENDA IV-4A: guarda do ledger de locação. Espelho de
-- supabase/migrations/20261008150000_imoveis_finalidade_guarda_locacao.sql; o
-- teste tests/imovel-venda-iv4a-schema.test.ts exige que o bloco entre os
-- marcadores seja idêntico ao arquivo da migration. Esta definição de
-- private.prever_locacoes substitui a do bloco de repasses configuráveis.
-- ============================================================
-- BEGIN IMOVEL VENDA IV-4A
-- ============================================================
-- Imóvel de venda, IV-4A: guarda do ledger de locação.
--
-- `private.prever_locacoes` é o ponto único por onde passam a prévia
-- (`prever_repasses_locacao`) e a confirmação (`locar_imoveis_em_lote`, que a
-- chama de novo depois de travar as linhas e só grava quando ela volta ok).
-- Recusar o item aqui impede, numa chamada direta à RPC, a locação, o
-- repasse, o status Locado, o `locado_em` e a limpeza dos lembretes de
-- disponibilidade que a confirmação faz.
--
--   locacao        passa (como hoje)
--   locacao_venda  passa (como hoje)
--   null           passa (como hoje; não informado, sem inferir locação)
--   venda          recusado com `finalidade_venda`, pelo erro por item que a
--                  função já usa; o lote continua tudo-ou-nada.
--
-- O corpo é o da 20260908132609 com um único bloco novo, depois do de
-- retirado. CREATE OR REPLACE mantém assinatura, retorno, owner, SECURITY
-- DEFINER, search_path e ACL; o revoke repete o da migration original.
-- Sem coluna, tabela, enum, trigger, policy, índice ou DML.
-- ============================================================
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create or replace function private.prever_locacoes(
  p_user_id uuid,
  p_politica_id uuid,
  p_itens jsonb,
  p_validar_status boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_politica public.politicas_repasse;
  v_item jsonb;
  v_imovel public.imoveis;
  v_id uuid;
  v_data date;
  v_dia integer;
  v_primeiro_manual date;
  v_prevista_manual date;
  v_datas record;
  v_itens jsonb := '[]'::jsonb;
  v_erros jsonb := '[]'::jsonb;
  v_vistos uuid[] := '{}'::uuid[];
begin
  select * into v_politica
    from public.politicas_repasse p
   where p.id = p_politica_id and p.user_id = p_user_id and p.ativo;
  if not found then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'politica_indisponivel', 'mensagem', 'A política de repasse não foi encontrada ou está inativa.'
    )));
  end if;
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then
    return jsonb_build_object('ok', false, 'erros', jsonb_build_array(jsonb_build_object(
      'codigo', 'lote_vazio', 'mensagem', 'Selecione ao menos um imóvel.'
    )));
  end if;

  for v_item in select value from jsonb_array_elements(p_itens) loop
    begin
      v_id := nullif(v_item->>'imovel_id', '')::uuid;
    exception when others then
      v_id := null;
    end;
    if v_id is null then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'codigo', 'imovel_invalido', 'mensagem', 'Um item do lote possui imóvel inválido.'
      ));
      continue;
    end if;
    if v_id = any(v_vistos) then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'codigo', 'imovel_repetido', 'mensagem', 'O mesmo imóvel aparece mais de uma vez no lote.'
      ));
      continue;
    end if;
    v_vistos := array_append(v_vistos, v_id);

    select * into v_imovel from public.imoveis i
     where i.id = v_id and i.user_id = p_user_id;
    if not found then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'codigo', 'imovel_indisponivel', 'mensagem', 'Imóvel não encontrado nesta imobiliária.'
      ));
      continue;
    end if;
    if p_validar_status and v_imovel.status = 'Locado' then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'locacao_ativa', 'mensagem', 'Já possui uma locação ativa.'
      ));
      continue;
    end if;
    if p_validar_status and v_imovel.retirado then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'imovel_retirado',
        'mensagem', 'O imóvel foi retirado da carteira e não pode gerar uma locação da imobiliária.'
      ));
      continue;
    end if;
    -- IV-4A: imóvel só de venda não entra no ledger de locação. Comparação
    -- explícita com 'venda': `locacao`, `locacao_venda` e null (não informado,
    -- compatibilidade com o legado, sem classificar) seguem como antes.
    if v_imovel.finalidade = 'venda' then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'finalidade_venda',
        'mensagem', 'Imóvel com finalidade Venda não pode ser marcado como locado.'
      ));
      continue;
    end if;

    v_data := private.ler_data_iso(v_item->>'data_locacao');
    v_primeiro_manual := private.ler_data_iso(v_item->>'primeiro_vencimento');
    v_prevista_manual := private.ler_data_iso(v_item->>'data_prevista');
    begin
      v_dia := nullif(v_item->>'dia_vencimento', '')::integer;
    exception when others then
      v_dia := null;
    end;
    if v_data is null then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'data_locacao_invalida', 'mensagem', 'Informe uma data de locação válida.'
      ));
      continue;
    end if;

    begin
      select * into v_datas from private.calcular_datas_repasse(
        v_data, v_politica, v_dia, v_primeiro_manual, v_prevista_manual
      );
      v_itens := v_itens || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_imovel.id,
        'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), nullif(trim(v_imovel.referencia_crm), ''), v_imovel.endereco),
        'endereco', v_imovel.endereco,
        'data_locacao', v_data,
        'dia_vencimento', v_dia,
        'primeiro_vencimento', v_datas.primeiro_vencimento,
        'data_prevista', v_datas.data_prevista
      ));
    exception when others then
      v_erros := v_erros || jsonb_build_array(jsonb_build_object(
        'imovel_id', v_id, 'rotulo', coalesce(nullif(trim(v_imovel.codigo), ''), v_imovel.endereco),
        'codigo', 'dados_invalidos', 'mensagem', sqlerrm
      ));
    end;
  end loop;

  return jsonb_build_object(
    'ok', jsonb_array_length(v_erros) = 0,
    'politica', jsonb_build_object('id', v_politica.id, 'nome', v_politica.nome),
    'itens', v_itens,
    'erros', v_erros
  );
end;
$$;

revoke all on function private.prever_locacoes(uuid, uuid, jsonb, boolean) from public, anon, authenticated;

commit;
-- END IMOVEL VENDA IV-4A

-- Garimpo em Campo — C13: memória de identidade do imóvel (V7, Fase 3 reduzida).
--
-- Duas tabelas aditivas, ligadas ao mesmo `imoveis_identificados.id`:
--   investigacoes  = UMA execução concluída do Investigador para UM imóvel
--                    identificado; evento histórico, nunca sobrescrito.
--   atributos      = afirmações estruturadas descobertas externamente, uma linha
--                    por afirmação COM a sua procedência (fonte, data, faixa);
--                    append-only; a única mutação é a confirmação humana.
--
-- O que já está estruturado (passagens, fotos, classificações, etiquetas,
-- tipo, promoção) NÃO é copiado para cá: a memória compõe tudo na leitura.
-- "Vigente" é derivado em código; não há coluna de vigência nem snapshot.
-- Ausência não gera afirmação; hipótese só vira confirmada por RPC humana.
--
-- Divisão de papéis herdada do C2: grant = autorização; CHECK = invariante de
-- linha; RPC = porta nomeada. Sem trigger novo. Sem dado pessoal: as colunas
-- de valor são numéricas ou texto curto de catálogo, e a RPC de servidor só
-- aceita atributos do catálogo fechado. A consulta digitada pela pessoa é texto
-- livre (pode carregar nome, telefone, e-mail) e por isso NÃO é gravada.

-- ============================================================
-- TABELAS
-- ============================================================
create table if not exists public.imoveis_identificados_investigacoes (
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  origem text not null default 'investigador-web'
    constraint imoveis_identificados_investigacoes_origem_check check (
      origem in ('investigador-web')
    ),
  resultados_total integer not null default 0
    constraint imoveis_identificados_investigacoes_resultados_check check (resultados_total >= 0),
  atributos_total integer not null default 0
    constraint imoveis_identificados_investigacoes_atributos_check check (atributos_total >= 0),
  recusados_total integer not null default 0
    constraint imoveis_identificados_investigacoes_recusados_check check (recusados_total >= 0),
  concluida_em timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create index if not exists idx_identificados_investigacoes_imovel_concluida
  on public.imoveis_identificados_investigacoes (imovel_identificado_id, concluida_em desc);
create index if not exists idx_identificados_investigacoes_user
  on public.imoveis_identificados_investigacoes (user_id);

alter table public.imoveis_identificados_investigacoes enable row level security;

create table if not exists public.imoveis_identificados_atributos (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  imovel_identificado_id uuid not null
    references public.imoveis_identificados(id) on delete cascade,
  investigacao_id uuid not null
    references public.imoveis_identificados_investigacoes(id) on delete cascade,
  atributo text not null
    constraint imoveis_identificados_atributos_catalogo_check check (
      atributo in ('area_m2', 'quartos', 'vagas', 'valor_anunciado', 'condominio', 'referencia_anuncio')
    ),
  valor_texto text
    constraint imoveis_identificados_atributos_valor_texto_check check (
      valor_texto is null or char_length(valor_texto) between 1 and 200
    ),
  valor_num numeric
    constraint imoveis_identificados_atributos_valor_num_check check (
      valor_num is null or valor_num >= 0
    ),
  origem text not null default 'investigador-web'
    constraint imoveis_identificados_atributos_origem_check check (
      origem in ('investigador-web')
    ),
  estado text not null default 'hipotese'
    constraint imoveis_identificados_atributos_estado_check check (
      estado in ('hipotese', 'confirmada')
    ),
  confianca text
    constraint imoveis_identificados_atributos_confianca_check check (
      confianca is null or confianca in ('muito-forte', 'forte', 'possivel', 'indicio')
    ),
  fonte_url text not null
    constraint imoveis_identificados_atributos_fonte_url_check check (
      char_length(fonte_url) between 8 and 2048 and fonte_url ~* '^https?://'
    ),
  fonte_dominio text not null
    constraint imoveis_identificados_atributos_fonte_dominio_check check (
      char_length(fonte_dominio) between 1 and 255
    ),
  observado_em timestamptz not null,
  confirmado_por uuid references auth.users(id) on delete cascade,
  confirmado_em timestamptz,
  created_at timestamptz not null default now(),
  -- Exatamente um tipo de valor, e o tipo certo para o atributo.
  constraint imoveis_identificados_atributos_um_valor_check check (
    (valor_texto is null) <> (valor_num is null)
  ),
  constraint imoveis_identificados_atributos_tipo_valor_check check (
    case atributo
      when 'area_m2' then valor_num is not null
      when 'quartos' then valor_num is not null
      when 'vagas' then valor_num is not null
      when 'valor_anunciado' then valor_num is not null
      when 'condominio' then valor_texto is not null
      when 'referencia_anuncio' then valor_texto is not null
      else false
    end
  ),
  -- Hipótese não tem confirmação nenhuma; confirmada tem autor e instante.
  constraint imoveis_identificados_atributos_confirmacao_check check (
    (estado = 'confirmada' and confirmado_por is not null and confirmado_em is not null)
    or (estado = 'hipotese' and confirmado_por is null and confirmado_em is null)
  )
);

create index if not exists idx_identificados_atributos_imovel_atributo_observado
  on public.imoveis_identificados_atributos (imovel_identificado_id, atributo, observado_em desc);
create index if not exists idx_identificados_atributos_investigacao
  on public.imoveis_identificados_atributos (investigacao_id);
create index if not exists idx_identificados_atributos_user
  on public.imoveis_identificados_atributos (user_id);

alter table public.imoveis_identificados_atributos enable row level security;

-- ============================================================
-- RLS: cada usuário lê só a própria memória. Nenhuma policy de escrita para
-- o navegador: inserir é do servidor (RPC), confirmar é RPC nomeada.
-- ============================================================
drop policy if exists "select_own_imoveis_identificados_investigacoes"
  on public.imoveis_identificados_investigacoes;
create policy "select_own_imoveis_identificados_investigacoes"
  on public.imoveis_identificados_investigacoes
  for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "select_own_imoveis_identificados_atributos"
  on public.imoveis_identificados_atributos;
create policy "select_own_imoveis_identificados_atributos"
  on public.imoveis_identificados_atributos
  for select to authenticated
  using ((select auth.uid()) = user_id);

-- ============================================================
-- GRANTS: autorização é grant, não trigger (D9).
-- ============================================================
revoke all on table
  public.imoveis_identificados_investigacoes,
  public.imoveis_identificados_atributos
from public, anon, authenticated, service_role;

grant select on table
  public.imoveis_identificados_investigacoes,
  public.imoveis_identificados_atributos
to authenticated;

grant select, insert, update, delete on table
  public.imoveis_identificados_investigacoes,
  public.imoveis_identificados_atributos
to service_role;

revoke all on sequence public.imoveis_identificados_atributos_id_seq
  from public, anon, authenticated, service_role;
grant usage, select on sequence public.imoveis_identificados_atributos_id_seq
  to service_role;

-- ============================================================
-- RPC DE SERVIDOR: registra UMA execução concluída e as afirmações que ela
-- produziu, na mesma transação, e marca `ultima_investigacao_em`.
--
-- Modelo Servidor (D11): `p_user_id` vem de `auth.getUser()` na rota, nunca
-- do corpo; com JWT presente, ele tem de coincidir. Idempotente POR
-- EXECUÇÃO: o `id` da investigação é o id da execução; repetir a mesma
-- execução devolve `repetida` e não duplica nada; outra execução, mesmo com
-- os mesmos valores, é evidência temporal nova e grava de novo.
--
-- Cada item de `p_atributos`: {"atributo","valor_texto"|"valor_num",
-- "confianca","fonte_url","fonte_dominio"}. Fora do catálogo é recusado e
-- contado, não gravado. Nenhum campo livre é aceito.
-- ============================================================
create or replace function public.registrar_investigacao_identificado(
  p_user_id uuid,
  p_investigacao_id uuid,
  p_imovel_identificado_id uuid,
  p_resultados_total integer,
  p_recusados_total integer,
  p_atributos jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt uuid := (select auth.uid());
  v_identidade public.imoveis_identificados;
  v_existente public.imoveis_identificados_investigacoes;
  v_item jsonb;
  v_atributo text;
  v_valor_texto text;
  v_valor_num numeric;
  v_confianca text;
  v_fonte_url text;
  v_fonte_dominio text;
  v_inseridos integer := 0;
  v_recusados integer := greatest(coalesce(p_recusados_total, 0), 0);
  v_agora timestamptz := now();
begin
  if p_user_id is null then
    raise exception 'Usuário obrigatório.' using errcode = '42501';
  end if;
  if v_jwt is not null and v_jwt <> p_user_id then
    raise exception 'Usuário incompatível com a sessão.' using errcode = '42501';
  end if;
  if p_investigacao_id is null or p_imovel_identificado_id is null then
    raise exception 'Investigação e imóvel identificado são obrigatórios.' using errcode = '22023';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = p_imovel_identificado_id
     and i.user_id = p_user_id
   for update;
  if v_identidade.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;
  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;
  if v_identidade.situacao = 'fundido' then
    return jsonb_build_object('ok', false, 'codigo', 'situacao_incompativel');
  end if;

  -- Idempotência por execução: a mesma execução, gravada de novo, não muda nada.
  select x.* into v_existente
    from public.imoveis_identificados_investigacoes x
   where x.id = p_investigacao_id;
  if v_existente.id is not null then
    if v_existente.user_id <> p_user_id
       or v_existente.imovel_identificado_id <> p_imovel_identificado_id then
      raise exception 'Investigação pertence a outro registro.' using errcode = '42501';
    end if;
    return jsonb_build_object(
      'ok', true, 'repetida', true,
      'investigacao_id', p_investigacao_id,
      'atributos_salvos', v_existente.atributos_total,
      'atributos_recusados', v_existente.recusados_total
    );
  end if;

  insert into public.imoveis_identificados_investigacoes (
    id, user_id, imovel_identificado_id, origem, resultados_total,
    atributos_total, recusados_total, concluida_em
  ) values (
    p_investigacao_id, p_user_id, p_imovel_identificado_id, 'investigador-web',
    greatest(coalesce(p_resultados_total, 0), 0), 0, 0, v_agora
  );

  for v_item in select value from jsonb_array_elements(coalesce(p_atributos, '[]'::jsonb)) loop
    v_atributo := v_item->>'atributo';
    v_valor_texto := nullif(btrim(coalesce(v_item->>'valor_texto', '')), '');
    v_valor_num := case
      when jsonb_typeof(v_item->'valor_num') = 'number' then (v_item->>'valor_num')::numeric
      else null
    end;
    v_confianca := nullif(v_item->>'confianca', '');
    v_fonte_url := nullif(btrim(coalesce(v_item->>'fonte_url', '')), '');
    v_fonte_dominio := nullif(btrim(coalesce(v_item->>'fonte_dominio', '')), '');

    -- Catálogo fechado e forma válida; o resto é recusado e contado.
    if v_atributo is null
       or v_atributo not in ('area_m2', 'quartos', 'vagas', 'valor_anunciado', 'condominio', 'referencia_anuncio')
       or (v_atributo in ('area_m2', 'quartos', 'vagas', 'valor_anunciado') and (v_valor_num is null or v_valor_num < 0))
       or (v_atributo in ('condominio', 'referencia_anuncio') and (v_valor_texto is null or char_length(v_valor_texto) > 200))
       or v_fonte_url is null or v_fonte_url !~* '^https?://' or char_length(v_fonte_url) > 2048
       or v_fonte_dominio is null or char_length(v_fonte_dominio) > 255
       or (v_confianca is not null and v_confianca not in ('muito-forte', 'forte', 'possivel', 'indicio')) then
      v_recusados := v_recusados + 1;
      continue;
    end if;

    insert into public.imoveis_identificados_atributos (
      user_id, imovel_identificado_id, investigacao_id, atributo,
      valor_texto, valor_num, origem, estado, confianca,
      fonte_url, fonte_dominio, observado_em
    ) values (
      p_user_id, p_imovel_identificado_id, p_investigacao_id, v_atributo,
      case when v_atributo in ('condominio', 'referencia_anuncio') then v_valor_texto else null end,
      case when v_atributo in ('area_m2', 'quartos', 'vagas', 'valor_anunciado') then v_valor_num else null end,
      'investigador-web', 'hipotese', v_confianca,
      v_fonte_url, v_fonte_dominio, v_agora
    );
    v_inseridos := v_inseridos + 1;
  end loop;

  update public.imoveis_identificados_investigacoes
     set atributos_total = v_inseridos,
         recusados_total = v_recusados
   where id = p_investigacao_id;

  -- A mesma transação marca a data da investigação (o gatilho da identidade
  -- normaliza para now(); é o mesmo instante).
  update public.imoveis_identificados
     set ultima_investigacao_em = v_agora
   where id = p_imovel_identificado_id;

  return jsonb_build_object(
    'ok', true, 'repetida', false,
    'investigacao_id', p_investigacao_id,
    'atributos_salvos', v_inseridos,
    'atributos_recusados', v_recusados
  );
end;
$$;

-- ============================================================
-- RPC DO NAVEGADOR: confirmação humana de uma hipótese. Não muda atributo,
-- valor, origem, fonte nem observado_em — só diz que um humano validou.
-- ============================================================
create or replace function public.confirmar_atributo_identificado(p_atributo_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_atributo public.imoveis_identificados_atributos;
  v_identidade public.imoveis_identificados;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_atributo_id is null then
    raise exception 'Atributo obrigatório.' using errcode = '22023';
  end if;

  select a.* into v_atributo
    from public.imoveis_identificados_atributos a
   where a.id = p_atributo_id
     and a.user_id = v_user
   for update;
  if v_atributo.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_atributo.imovel_identificado_id
     and i.user_id = v_user;
  if v_identidade.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;
  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  if v_atributo.estado = 'confirmada' then
    return jsonb_build_object('ok', true, 'repetida', true,
      'atributo_id', p_atributo_id, 'confirmado_em', v_atributo.confirmado_em);
  end if;

  update public.imoveis_identificados_atributos a
     set estado = 'confirmada',
         confirmado_por = v_user,
         confirmado_em = now()
   where a.id = p_atributo_id;

  return jsonb_build_object('ok', true, 'repetida', false,
    'atributo_id', p_atributo_id, 'confirmado_em', now());
end;
$$;

-- ------------------------------------------------------------
-- Permissões das RPCs: servidor só para service_role; confirmação só para
-- authenticated. Ninguém mais.
-- ------------------------------------------------------------
revoke all on function public.registrar_investigacao_identificado(uuid, uuid, uuid, integer, integer, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.registrar_investigacao_identificado(uuid, uuid, uuid, integer, integer, jsonb)
  to service_role;

revoke all on function public.confirmar_atributo_identificado(bigint)
  from public, anon, authenticated, service_role;
grant execute on function public.confirmar_atributo_identificado(bigint)
  to authenticated;

-- ============================================================
-- MERGE: a memória do absorvido acompanha o sobrevivente. Mesma função do
-- C7b (ordem, lock, lápide, recusas e recálculo intactos); só entram dois
-- reparenteamentos no passo 4, preservando id, timestamps, fontes,
-- confirmações e histórico. `ultima_investigacao_em` do sobrevivente não é
-- tocada: a data de cada investigação vive na própria linha do evento.
-- ============================================================
create or replace function public.fundir_imoveis_identificados(
  p_sobrevivente_id uuid,
  p_absorvido_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_sobrevivente public.imoveis_identificados;
  v_absorvido public.imoveis_identificados;
  v_movidos integer := 0;
  v_lapides integer := 0;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_sobrevivente_id is null or p_absorvido_id is null then
    raise exception 'Os dois registros da fusão são obrigatórios.' using errcode = '22023';
  end if;
  -- Par canônico da V7: A/B e B/A disputam o mesmo lock transacional.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      v_user::text || '|' || least(p_sobrevivente_id::text, p_absorvido_id::text)
        || '|' || greatest(p_sobrevivente_id::text, p_absorvido_id::text),
      0
    )
  );

  select i.* into v_sobrevivente
    from public.imoveis_identificados i
   where i.id = p_sobrevivente_id and i.user_id = v_user
   for update;
  select i.* into v_absorvido
    from public.imoveis_identificados i
   where i.id = p_absorvido_id and i.user_id = v_user
   for update;

  if v_sobrevivente.id is null or v_absorvido.id is null then
    raise exception 'Imóvel identificado não encontrado.' using errcode = 'P0002';
  end if;

  if p_sobrevivente_id = p_absorvido_id then
    return jsonb_build_object('ok', false, 'codigo', 'fusao_em_si_mesmo');
  end if;

  -- Exclusão bloqueia os dois lados, inclusive uma repetição já concluída.
  if v_sobrevivente.exclusao_solicitada_em is not null
     or v_absorvido.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  -- Já fundido NESTE sobrevivente e sem exclusão pendente: idempotente.
  if v_absorvido.situacao = 'fundido'
     and v_absorvido.fundido_em_imovel_id = p_sobrevivente_id then
    return jsonb_build_object('ok', true, 'repetida', true,
      'sobrevivente_id', p_sobrevivente_id, 'absorvido_id', p_absorvido_id);
  end if;

  -- Lápide nem absorve nem é absorvida de novo; promovido/promovendo ficariam
  -- com o vínculo do Pipeline órfão. É o que torna cadeia e loop impossíveis.
  if v_sobrevivente.situacao in ('fundido', 'promovido', 'promovendo')
     or v_absorvido.situacao in ('fundido', 'promovido', 'promovendo') then
    return jsonb_build_object('ok', false, 'codigo', 'situacao_incompativel',
      'sobrevivente', v_sobrevivente.situacao, 'absorvido', v_absorvido.situacao);
  end if;

  -- 1. A lápide primeiro: é ela que autoriza o reparenteamento no gatilho.
  update public.imoveis_identificados i
     set situacao = 'fundido',
         fundido_em = now(),
         fundido_em_imovel_id = p_sobrevivente_id
   where i.id = p_absorvido_id;

  -- 2. Ponteiro canônico: quem apontava para o absorvido passa a apontar o
  --    sobrevivente. Nunca se forma cadeia A→B→C.
  update public.imoveis_identificados i
     set fundido_em_imovel_id = p_sobrevivente_id
   where i.user_id = v_user
     and i.fundido_em_imovel_id = p_absorvido_id
     and i.id <> p_absorvido_id;
  get diagnostics v_lapides = row_count;

  -- 3. Histórico muda de pai preservando `id`, `observado_em` e revisão. O
  --    gatilho do C2c recalcula os dois lados a cada linha movida.
  update public.imoveis_identificados_avistamentos a
     set imovel_identificado_id = p_sobrevivente_id
   where a.imovel_identificado_id = p_absorvido_id;
  get diagnostics v_movidos = row_count;

  -- 4. O denormalizado acompanha. Caminho de Storage NÃO muda.
  update public.imoveis_identificados_fotos f
     set imovel_identificado_id = p_sobrevivente_id
   where f.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_classificacoes c
     set imovel_identificado_id = p_sobrevivente_id
   where c.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_etiquetas e
     set imovel_identificado_id = p_sobrevivente_id
   where e.imovel_identificado_id = p_absorvido_id;

  -- 4b. C13: a memória de identidade (investigações e afirmações) muda de
  --     pai do mesmo jeito: mesmas linhas, mesmos ids, mesmas datas, mesmas
  --     fontes e confirmações. Nada é recriado, reavaliado ou reinvestigado.
  update public.imoveis_identificados_investigacoes x
     set imovel_identificado_id = p_sobrevivente_id
   where x.imovel_identificado_id = p_absorvido_id;

  update public.imoveis_identificados_atributos t
     set imovel_identificado_id = p_sobrevivente_id
   where t.imovel_identificado_id = p_absorvido_id;

  -- 5. Recálculo explícito dos DOIS lados: determinístico mesmo quando zero
  --    avistamentos se moveram. É total, logo idempotente.
  perform private.recalcular_agregados_identificado(p_absorvido_id);
  perform private.recalcular_agregados_identificado(p_sobrevivente_id);

  -- 6. Tipo NÃO é reinferido: é decisão, não derivação. Só herda quando o
  --    sobrevivente não tinha nenhum, e aí a proveniência vem inteira.
  if v_sobrevivente.tipo is null and v_absorvido.tipo is not null then
    update public.imoveis_identificados i
       set tipo = v_absorvido.tipo,
           tipo_origem = v_absorvido.tipo_origem,
           tipo_confianca = v_absorvido.tipo_confianca,
           tipo_estado = v_absorvido.tipo_estado,
           tipo_definido_em = v_absorvido.tipo_definido_em,
           tipo_classificacao_id = v_absorvido.tipo_classificacao_id,
           tipo_avistamento_id = v_absorvido.tipo_avistamento_id,
           tipo_confirmado_por = v_absorvido.tipo_confirmado_por,
           tipo_confirmado_em = v_absorvido.tipo_confirmado_em
     where i.id = p_sobrevivente_id;
  end if;

  return jsonb_build_object(
    'ok', true, 'repetida', false,
    'sobrevivente_id', p_sobrevivente_id,
    'absorvido_id', p_absorvido_id,
    'avistamentos_movidos', v_movidos,
    'lapides_repontuadas', v_lapides
  );
end;
$$;

-- Garimpo em Campo — B3-M3: marcar uma informação da memória como incorreta.
--
-- Terceiro estado de uma afirmação: `rejeitada`. É decisão humana final, como
-- `confirmada`: nesta versão nenhuma das duas volta a hipótese nem vira a
-- outra. A linha continua no banco (append-only): valor, fonte, investigação,
-- `observado_em` e `created_at` não mudam; só a decisão é registrada.
--
-- Aditiva: duas colunas nulas, os CHECKs de estado/decisão trocados por
-- versões de três estados, a RPC nova de rejeição e a RPC de confirmação
-- recriada para recusar, com código, uma linha já rejeitada. Nenhuma linha
-- existente é reclassificada; não há backfill (todas são `hipotese` ou
-- `confirmada` e já satisfazem os CHECKs novos).
--
-- FK de `rejeitado_por`: ON DELETE NO ACTION, de propósito. Quem rejeita é
-- sempre o dono da linha (a RPC exige `user_id = auth.uid()`), e a linha já
-- some com a conta pelo `user_id ... on delete cascade`; NO ACTION é checado
-- no fim do comando, depois dessa cascata, então excluir a conta continua
-- funcionando. Se um dia outro ator puder decidir, excluir esse ator é
-- RECUSADO em vez de apagar (CASCADE) ou violar o CHECK (SET NULL) em
-- silêncio: o histórico de uma rejeição nunca some por acidente.
-- `confirmado_por` (C13) fica como está.

-- ============================================================
-- COLUNAS
-- ============================================================
alter table public.imoveis_identificados_atributos
  add column if not exists rejeitado_por uuid references auth.users(id) on delete no action,
  add column if not exists rejeitado_em timestamptz;

-- ============================================================
-- CHECKS: três estados, e cada um com exatamente a sua decisão.
-- ============================================================
alter table public.imoveis_identificados_atributos
  drop constraint if exists imoveis_identificados_atributos_estado_check,
  drop constraint if exists imoveis_identificados_atributos_confirmacao_check,
  drop constraint if exists imoveis_identificados_atributos_decisao_check;

alter table public.imoveis_identificados_atributos
  add constraint imoveis_identificados_atributos_estado_check check (
    estado in ('hipotese', 'confirmada', 'rejeitada')
  ),
  -- Hipótese não tem decisão nenhuma; confirmada e rejeitada têm autor e
  -- instante da própria decisão, e nada da outra.
  add constraint imoveis_identificados_atributos_decisao_check check (
    (estado = 'hipotese'
      and confirmado_por is null and confirmado_em is null
      and rejeitado_por is null and rejeitado_em is null)
    or (estado = 'confirmada'
      and confirmado_por is not null and confirmado_em is not null
      and rejeitado_por is null and rejeitado_em is null)
    or (estado = 'rejeitada'
      and rejeitado_por is not null and rejeitado_em is not null
      and confirmado_por is null and confirmado_em is null)
  );

-- ============================================================
-- RPC DO NAVEGADOR: confirmação humana (C13A), recriada. Mesmo contrato;
-- a única novidade é recusar, com código, uma linha que já tem outra
-- decisão, em vez de cair no CHECK.
-- ============================================================
create or replace function public.confirmar_atributo_identificado(p_atributo_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_atributo public.imoveis_identificados_atributos;
  v_identidade public.imoveis_identificados;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_atributo_id is null then
    raise exception 'Atributo obrigatório.' using errcode = '22023';
  end if;

  select a.* into v_atributo
    from public.imoveis_identificados_atributos a
   where a.id = p_atributo_id
     and a.user_id = v_user
   for update;
  if v_atributo.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_atributo.imovel_identificado_id
     and i.user_id = v_user;
  if v_identidade.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;
  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  if v_atributo.estado = 'confirmada' then
    return jsonb_build_object('ok', true, 'repetida', true,
      'atributo_id', p_atributo_id, 'confirmado_em', v_atributo.confirmado_em);
  end if;
  -- B3-M3: rejeitada é decisão final; confirmar não a desfaz.
  if v_atributo.estado <> 'hipotese' then
    return jsonb_build_object('ok', false, 'codigo', 'decisao_existente');
  end if;

  update public.imoveis_identificados_atributos a
     set estado = 'confirmada',
         confirmado_por = v_user,
         confirmado_em = now()
   where a.id = p_atributo_id;

  return jsonb_build_object('ok', true, 'repetida', false,
    'atributo_id', p_atributo_id, 'confirmado_em', now());
end;
$$;

-- ============================================================
-- RPC DO NAVEGADOR: rejeição humana de uma hipótese (B3-M3). Espelha a
-- confirmação: só o dono, sem revelar linha de outra conta, respeitando
-- exclusão pendente, idempotente. Não muda atributo, valor, fonte,
-- investigação, observado_em nem created_at — só registra que um humano
-- disse "está incorreta".
-- ============================================================
create or replace function public.rejeitar_atributo_identificado(p_atributo_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_atributo public.imoveis_identificados_atributos;
  v_identidade public.imoveis_identificados;
begin
  if v_user is null then
    raise exception 'Sessão autenticada obrigatória.' using errcode = '42501';
  end if;
  if p_atributo_id is null then
    raise exception 'Atributo obrigatório.' using errcode = '22023';
  end if;

  select a.* into v_atributo
    from public.imoveis_identificados_atributos a
   where a.id = p_atributo_id
     and a.user_id = v_user
   for update;
  if v_atributo.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;

  select i.* into v_identidade
    from public.imoveis_identificados i
   where i.id = v_atributo.imovel_identificado_id
     and i.user_id = v_user;
  if v_identidade.id is null then
    raise exception 'Atributo não encontrado.' using errcode = 'P0002';
  end if;
  if v_identidade.exclusao_solicitada_em is not null then
    return jsonb_build_object('ok', false, 'codigo', 'exclusao_em_andamento');
  end if;

  if v_atributo.estado = 'rejeitada' then
    return jsonb_build_object('ok', true, 'repetida', true,
      'atributo_id', p_atributo_id, 'rejeitado_em', v_atributo.rejeitado_em);
  end if;
  -- Confirmada é decisão final; rejeitar não a desfaz.
  if v_atributo.estado <> 'hipotese' then
    return jsonb_build_object('ok', false, 'codigo', 'decisao_existente');
  end if;

  update public.imoveis_identificados_atributos a
     set estado = 'rejeitada',
         rejeitado_por = v_user,
         rejeitado_em = now()
   where a.id = p_atributo_id;

  return jsonb_build_object('ok', true, 'repetida', false,
    'atributo_id', p_atributo_id, 'rejeitado_em', now());
end;
$$;

-- ------------------------------------------------------------
-- Permissões: decisões humanas só para authenticated. Ninguém mais.
-- ------------------------------------------------------------
revoke all on function public.confirmar_atributo_identificado(bigint)
  from public, anon, authenticated, service_role;
grant execute on function public.confirmar_atributo_identificado(bigint)
  to authenticated;

revoke all on function public.rejeitar_atributo_identificado(bigint)
  from public, anon, authenticated, service_role;
grant execute on function public.rejeitar_atributo_identificado(bigint)
  to authenticated;


-- BEGIN RADAR R6.1-A
-- Radar R6.1-A: fundação global inerte, sem writer, coleta, seed ou backfill.
-- Baseline observacional não comprova publicação recente nem cobertura integral do portal.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create table public.radar_universos (
  id uuid primary key default gen_random_uuid(),
  portal text not null check (portal in ('zap', 'viva-real', 'chaves-na-mao', 'olx', 'wimoveis')),
  finalidade text not null check (finalidade in ('locacao', 'venda')),
  uf text not null check (uf in (
    'AC', 'AL', 'AP', 'AM', 'BA', 'CE', 'DF', 'ES', 'GO', 'MA', 'MT', 'MS', 'MG',
    'PA', 'PB', 'PR', 'PE', 'PI', 'RJ', 'RN', 'RS', 'RO', 'RR', 'SC', 'SP', 'SE', 'TO'
  )),
  cidade text not null check (char_length(btrim(cidade)) > 0),
  tipo_recorte text not null check (tipo_recorte in ('casa', 'apartamento')),
  anunciante_recorte text not null check (anunciante_recorte = 'todos'),
  versao_semantica integer not null check (versao_semantica > 0),
  baseline_varredura_id uuid,
  baseline_concluido_em timestamptz,
  criado_em timestamptz not null default now(),
  constraint radar_universos_identidade_key unique (
    portal, finalidade, uf, cidade, tipo_recorte, anunciante_recorte, versao_semantica
  ),
  constraint radar_universos_baseline_par_check check (
    (baseline_varredura_id is null) = (baseline_concluido_em is null)
  )
);

create table public.radar_varreduras (
  id uuid primary key default gen_random_uuid(),
  universo_id uuid not null references public.radar_universos(id) on delete restrict,
  chave_idempotencia text not null check (char_length(btrim(chave_idempotencia)) > 0),
  iniciada_em timestamptz not null,
  concluida_em timestamptz,
  status text not null check (status in ('running', 'success', 'partial', 'failed')),
  expira_em timestamptz,
  iniciador text not null check (char_length(btrim(iniciador)) > 0),
  aquisicao_id text check (aquisicao_id is null or char_length(btrim(aquisicao_id)) > 0),
  aquisicao_em timestamptz,
  origem_aquisicao text check (origem_aquisicao is null or char_length(btrim(origem_aquisicao)) > 0),
  versao_aquisicao text check (versao_aquisicao is null or char_length(btrim(versao_aquisicao)) > 0),
  cobertura text not null check (cobertura in ('amostra', 'universo_comprovado', 'desconhecida')),
  codigo_resultado text check (codigo_resultado is null or char_length(btrim(codigo_resultado)) > 0),
  contagem_bruta integer check (contagem_bruta >= 0),
  contagem_admitida integer check (contagem_admitida >= 0),
  paginas_lidas integer check (paginas_lidas >= 0),
  paginas_planejadas integer check (paginas_planejadas >= 0),
  criado_em timestamptz not null default now(),
  constraint radar_varreduras_idempotencia_key unique (universo_id, chave_idempotencia),
  -- Chave referenciada pelo baseline composto; não cria outro conceito de identidade.
  constraint radar_varreduras_id_universo_key unique (id, universo_id),
  constraint radar_varreduras_conclusao_check check (
    (status = 'running' and concluida_em is null)
    or (status in ('success', 'partial', 'failed') and concluida_em is not null)
  ),
  constraint radar_varreduras_tempo_check check (concluida_em >= iniciada_em),
  constraint radar_varreduras_expiracao_check check (expira_em >= iniciada_em),
  constraint radar_varreduras_contagem_check check (contagem_admitida <= contagem_bruta),
  constraint radar_varreduras_paginas_check check (paginas_lidas <= paginas_planejadas)
);

-- O ciclo de referências é criado depois das tabelas, sem trigger nem dados.
-- MATCH SIMPLE permite universo ainda sem baseline; quando existe, deve ser do próprio universo.
alter table public.radar_universos
  add constraint radar_universos_baseline_varredura_fkey
  foreign key (baseline_varredura_id, id)
  references public.radar_varreduras (id, universo_id) on delete restrict;

create table public.radar_anuncios_globais (
  id uuid primary key default gen_random_uuid(),
  portal text not null check (portal in ('zap', 'viva-real', 'chaves-na-mao', 'olx', 'wimoveis')),
  finalidade text not null check (finalidade in ('locacao', 'venda')),
  id_externo text not null check (char_length(btrim(id_externo)) > 0),
  url_canonica text not null check (char_length(btrim(url_canonica)) > 0),
  primeira_varredura_id uuid not null references public.radar_varreduras(id) on delete restrict,
  primeiro_visto_em timestamptz not null,
  ultimo_visto_em timestamptz not null,
  dados_objetivos jsonb not null default '{}'::jsonb check (jsonb_typeof(dados_objetivos) = 'object'),
  criado_em timestamptz not null default now(),
  constraint radar_anuncios_globais_oferta_key unique (portal, finalidade, id_externo),
  constraint radar_anuncios_globais_observacao_check check (ultimo_visto_em >= primeiro_visto_em)
);

create table public.radar_presencas (
  varredura_id uuid not null references public.radar_varreduras(id) on delete restrict,
  anuncio_global_id uuid not null references public.radar_anuncios_globais(id) on delete restrict,
  observado_em timestamptz not null,
  preco_observado numeric check (preco_observado > 0),
  tipo_observado text check (tipo_observado in ('casa', 'apartamento')),
  uf_observada text check (uf_observada in (
    'AC', 'AL', 'AP', 'AM', 'BA', 'CE', 'DF', 'ES', 'GO', 'MA', 'MT', 'MS', 'MG',
    'PA', 'PB', 'PR', 'PE', 'PI', 'RJ', 'RN', 'RS', 'RO', 'RR', 'SC', 'SP', 'SE', 'TO'
  )),
  cidade_observada text check (cidade_observada is null or char_length(btrim(cidade_observada)) > 0),
  url_observada text check (url_observada is null or char_length(btrim(url_observada)) > 0),
  dados_objetivos jsonb not null default '{}'::jsonb check (jsonb_typeof(dados_objetivos) = 'object'),
  primary key (varredura_id, anuncio_global_id)
);

create unique index idx_radar_varreduras_universo_running
  on public.radar_varreduras (universo_id) where status = 'running';
create index idx_radar_varreduras_universo_inicio
  on public.radar_varreduras (universo_id, iniciada_em desc);
create index idx_radar_anuncios_globais_primeira_varredura
  on public.radar_anuncios_globais (primeira_varredura_id);
create index idx_radar_universos_baseline_varredura
  on public.radar_universos (baseline_varredura_id, id) where baseline_varredura_id is not null;
create index idx_radar_presencas_anuncio_observacao
  on public.radar_presencas (anuncio_global_id, observado_em desc);

comment on table public.radar_universos is
  'Universo global de aquisição, independente de usuário e filtros pessoais. R6.1-A inerte, sem callers.';
comment on column public.radar_universos.cidade is
  'Chave canônica produzida pela fronteira futura com chaveNormalizada e validação de cidade/UF; não é label nem slug do portal. A UNIQUE compara chaves já canonicalizadas.';
comment on column public.radar_universos.anunciante_recorte is
  'Somente todos nesta fase. Filtro particular não comprova autoria individual.';
comment on column public.radar_universos.versao_semantica is
  'Versão positiva do contrato de aquisição/admissão e alcance; não é commit, deploy nem cada revisão equivalente de parser. Nova versão exige baseline próprio, preservando conhecidos globais.';
comment on column public.radar_universos.baseline_varredura_id is
  'Varredura do próprio universo que fundamentará o baseline OBSERVACIONAL do alcance comprovado. Não significa cobertura completa do portal, snapshot integral do mercado nem recência/publicação. Sucesso/qualidade e formação transacional serão protegidos no R6.1-B/R6.2/R6.3.';
comment on column public.radar_universos.baseline_concluido_em is
  'Instante de formação do baseline OBSERVACIONAL, em par com baseline_varredura_id. Não comprova publicação recente ou entrada cronológica no portal. Coerência com conclusão/status pertence ao R6.1-B.';
comment on table public.radar_anuncios_globais is
  'Uma oferta individual qualificada por portal + finalidade + ID nativo. Novo no Radar será primeira observação global confirmada após baseline observacional confiável; não é booleano mutável nem publicação recente comprovada. R6.1-A não classifica novidade.';
comment on column public.radar_anuncios_globais.id_externo is
  'ID nativo previamente qualificado pelo writer futuro. Sem ID confiável, R6.2 recusa ingresso. Não promover fallback posicional de idDoAnuncio, URL, fingerprint, título, hash ou endereço a identidade automática.';
comment on column public.radar_anuncios_globais.finalidade is
  'Parte da identidade da oferta: Locação e Venda do mesmo portal/ID coexistem sem sobrescrever histórico. Sem inferência de finalidade nesta fundação.';
comment on column public.radar_anuncios_globais.primeira_varredura_id is
  'Proveniência da primeira admissão global confirmada. Concordância de portal/finalidade com o universo e proteções cross-table serão endurecidas no R6.1-B.';
comment on column public.radar_anuncios_globais.primeiro_visto_em is
  'Primeira observação confirmada pela plataforma; não é data de publicação. Sem atualização automática por trigger.';
comment on column public.radar_anuncios_globais.ultimo_visto_em is
  'Última observação positiva confirmada; não afirma disponibilidade atual, retirada, recência ou ausência. R6.2 controlará a proveniência.';
comment on column public.radar_anuncios_globais.dados_objetivos is
  'Objeto mínimo de fatos objetivos sanitizados; allowlist será definida pelo writer. Proibido telefone, e-mail, proprietário, contato, HTML bruto, cookie, token ou dado privado de usuário. Não copiar JSON legado automaticamente.';
comment on table public.radar_varreduras is
  'Execução de um universo global. UNIQUE de execução lógica e uma running por universo. Sem scheduler, claim, writer ou recuperação automática no R6.1-A.';
comment on column public.radar_varreduras.chave_idempotencia is
  'Chave estável da execução lógica no universo; retry futuro deve reutilizá-la. Não substitui idempotência operacional ou validação de payload.';
comment on column public.radar_varreduras.status is
  'running, success, partial ou failed. CHECKs validam o formato da linha; transições terminais, execução expirada e baseline válido pertencem ao R6.1-B.';
comment on column public.radar_varreduras.expira_em is
  'Prazo opcional para futura recuperação de running abandonada. Expiração não libera sozinha o índice running; recuperação/fencing são posteriores.';
comment on column public.radar_varreduras.aquisicao_id is
  'Identificador da aquisição de origem, preservado na reutilização futura de cache/single-flight. R6.1-A não cria nem preenche proveniência.';
comment on column public.radar_varreduras.aquisicao_em is
  'Instante da aquisição de origem, não o instante de reler cache antigo. Proveniência operacional pertence ao R6.2.';
comment on column public.radar_varreduras.origem_aquisicao is
  'Transporte/fonte observado, definido pelo backend futuro; não recebe URL, token ou identificador privado de usuário.';
comment on column public.radar_varreduras.versao_aquisicao is
  'Versão técnica da aquisição/interpretação, separada da versão semântica do universo.';
comment on column public.radar_varreduras.cobertura is
  'amostra, universo_comprovado ou desconhecida. Sucesso não implica completude. Primeira página por relevância é amostra; universo_comprovado exige evidência adicional. Nenhum valor comprova publicação recente.';
comment on table public.radar_presencas is
  'Fato positivo por varredura/oferta, orientado a inserção. Universo deriva da varredura. Sem ausência, remoção, ranking ou estado individual. Concordância de contexto, inserção em execução aberta e payload divergente pertencem ao R6.1-B.';
comment on column public.radar_presencas.tipo_observado is
  'Recorte observacional casa/apartamento, comprovado pelo anúncio, nunca fabricado pelo filtro. Subtipo declarado, como Sobrado no caminho aprovado do ZAP, pode ser preservado no objeto sanitizado futuro.';
comment on column public.radar_presencas.dados_objetivos is
  'Objeto mínimo de fatos objetivos sanitizados; allowlist futura. Proibido telefone, e-mail, proprietário, contato, HTML bruto, cookie, token ou dado privado de usuário. Não copiar JSON legado automaticamente.';

alter table public.radar_universos enable row level security;
alter table public.radar_anuncios_globais enable row level security;
alter table public.radar_varreduras enable row level security;
alter table public.radar_presencas enable row level security;

-- Fecha defaults efetivos na mesma transação; nenhuma policy de cliente.
revoke all on table public.radar_universos, public.radar_anuncios_globais,
  public.radar_varreduras, public.radar_presencas
  from public, anon, authenticated, service_role;

grant select, insert on table public.radar_universos, public.radar_anuncios_globais,
  public.radar_varreduras, public.radar_presencas to service_role;
grant update (baseline_varredura_id, baseline_concluido_em)
  on public.radar_universos to service_role;
grant update (url_canonica, ultimo_visto_em, dados_objetivos)
  on public.radar_anuncios_globais to service_role;
grant update (concluida_em, status, expira_em, aquisicao_id, aquisicao_em,
  origem_aquisicao, versao_aquisicao, cobertura, codigo_resultado,
  contagem_bruta, contagem_admitida, paginas_lidas, paginas_planejadas)
  on public.radar_varreduras to service_role;
-- Presenças sem UPDATE; nenhuma tabela recebe DELETE/TRUNCATE.
-- Grants por coluna não implementam a máquina de estados ou toda integridade cross-table.
commit;
-- END RADAR R6.1-A


-- BEGIN RADAR R6.1-B
-- Radar R6.1-B: integridade local sobre A imutável, sem caller ou migração remota.
-- Primitivas internas; Novo continua derivado e não é implementado aqui.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create schema radar_integridade authorization postgres;
revoke all on schema radar_integridade from public, anon, authenticated, service_role;
grant usage on schema radar_integridade to service_role;

-- Ordem de locks: universo -> varredura no baseline; varredura antes de oferta/presença.
-- Nenhuma operação que segura varredura tenta atualizar/lockar o universo.
create function radar_integridade.exigir_running(p_id uuid)
returns public.radar_varreduras
language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype;
begin
  select * into v from public.radar_varreduras where id = p_id for update;
  if not found then raise exception 'Varredura inexistente'; end if;
  if v.status <> 'running' then raise exception 'Varredura encerrada'; end if;
  if v.expira_em is not null and v.expira_em <= pg_catalog.clock_timestamp() then
    raise exception 'Varredura expirada; fechamento explícito obrigatório';
  end if;
  return v;
end;
$$;

create function radar_integridade.validar_baseline(p_universo uuid, p_varredura uuid)
returns public.radar_varreduras
language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype;
begin
  select * into v from public.radar_varreduras where id = p_varredura for share;
  if not found or v.universo_id <> p_universo then raise exception 'Baseline de outro universo ou inexistente'; end if;
  if v.status <> 'success' or v.concluida_em is null then raise exception 'Baseline exige success terminal'; end if;
  if v.cobertura not in ('amostra', 'universo_comprovado') then raise exception 'Cobertura inadequada para baseline'; end if;
  if v.aquisicao_id is null or v.aquisicao_em is null or v.origem_aquisicao is null or v.versao_aquisicao is null
    or v.aquisicao_em > v.concluida_em then raise exception 'Proveniência insuficiente para baseline'; end if;
  -- Fail closed: vazio legítimo depende de contrato explícito futuro R6.2/R6.3.
  if v.contagem_admitida is null or v.contagem_admitida <= 0 then raise exception 'Baseline vazio não autorizado'; end if;
  return v;
end;
$$;

create function radar_integridade.proteger_universo()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype;
begin
  if not pg_catalog.isfinite(new.criado_em) then raise exception 'Instante de criação inválido'; end if;
  if tg_op = 'INSERT' then
    if new.baseline_varredura_id is not null or new.baseline_concluido_em is not null then
      raise exception 'Universo deve nascer sem baseline';
    end if;
    return new;
  end if;
  if row(new.id,new.portal,new.finalidade,new.uf,new.cidade,new.tipo_recorte,new.anunciante_recorte,new.versao_semantica,new.criado_em)
    is distinct from row(old.id,old.portal,old.finalidade,old.uf,old.cidade,old.tipo_recorte,old.anunciante_recorte,old.versao_semantica,old.criado_em)
    then raise exception 'Identidade do universo imutável'; end if;
  if old.baseline_varredura_id is not null and row(new.baseline_varredura_id,new.baseline_concluido_em)
    is distinct from row(old.baseline_varredura_id,old.baseline_concluido_em)
    then raise exception 'Baseline não pode ser substituído ou apagado'; end if;
  if new.baseline_varredura_id is distinct from old.baseline_varredura_id then
    v := radar_integridade.validar_baseline(new.id,new.baseline_varredura_id);
    if new.baseline_concluido_em is null or not pg_catalog.isfinite(new.baseline_concluido_em)
      or new.baseline_concluido_em < v.concluida_em or new.baseline_concluido_em > pg_catalog.clock_timestamp()
      then raise exception 'Instante de formação do baseline inválido'; end if;
  end if;
  return new;
end;
$$;

create function radar_integridade.proteger_varredura()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not pg_catalog.isfinite(new.iniciada_em) or not pg_catalog.isfinite(new.criado_em)
    or (new.expira_em is not null and not pg_catalog.isfinite(new.expira_em))
    or (new.aquisicao_em is not null and not pg_catalog.isfinite(new.aquisicao_em))
    then raise exception 'Instante de execução ou aquisição inválido'; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'running' or new.concluida_em is not null then raise exception 'Varredura deve nascer running'; end if;
    return new;
  end if;
  if row(new.id,new.universo_id,new.chave_idempotencia,new.iniciada_em,new.criado_em,new.iniciador,new.expira_em)
    is distinct from row(old.id,old.universo_id,old.chave_idempotencia,old.iniciada_em,old.criado_em,old.iniciador,old.expira_em)
    then raise exception 'Identidade ou prazo da varredura imutável'; end if;
  if old.status <> 'running' then
    if new is distinct from old then raise exception 'Varredura terminal imutável'; end if;
    return new;
  end if;
  if (old.aquisicao_id is not null and new.aquisicao_id is distinct from old.aquisicao_id)
    or (old.aquisicao_em is not null and new.aquisicao_em is distinct from old.aquisicao_em)
    or (old.origem_aquisicao is not null and new.origem_aquisicao is distinct from old.origem_aquisicao)
    or (old.versao_aquisicao is not null and new.versao_aquisicao is distinct from old.versao_aquisicao)
    then raise exception 'Proveniência de aquisição imutável depois de definida'; end if;
  if new.status <> 'running' then
    if new.concluida_em is null or not pg_catalog.isfinite(new.concluida_em) or new.concluida_em < new.iniciada_em
      then raise exception 'Conclusão inválida'; end if;
    if new.codigo_resultado = 'execucao_expirada' then
      if new.status <> 'failed' or old.expira_em is null or old.expira_em > new.concluida_em
        or new.concluida_em > pg_catalog.clock_timestamp() then raise exception 'Expiração inválida'; end if;
    elsif old.expira_em is not null and old.expira_em <= pg_catalog.clock_timestamp() then
      raise exception 'Worker expirado não pode finalizar';
    end if;
    if new.status in ('success','partial') then
      if new.aquisicao_id is null or new.aquisicao_em is null or new.origem_aquisicao is null or new.versao_aquisicao is null
        then raise exception 'Success/partial exigem proveniência completa'; end if;
      if new.contagem_bruta is null or new.contagem_admitida is null
        or new.contagem_admitida <> (select count(*) from public.radar_presencas p where p.varredura_id=new.id)
        then raise exception 'Contagens finais incompatíveis com presenças'; end if;
    end if;
    if new.aquisicao_em > new.concluida_em then raise exception 'Aquisição posterior à conclusão'; end if;
    if exists(select 1 from public.radar_presencas p where p.varredura_id=new.id and p.observado_em>new.concluida_em)
      or exists(select 1 from public.radar_anuncios_globais a where a.primeira_varredura_id=new.id and a.primeiro_visto_em>new.concluida_em)
      then raise exception 'Conclusão anterior aos fatos observados'; end if;
  end if;
  return new;
end;
$$;

create function radar_integridade.proteger_oferta()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype; u public.radar_universos%rowtype;
begin
  if not pg_catalog.isfinite(new.primeiro_visto_em) or not pg_catalog.isfinite(new.ultimo_visto_em)
    or not pg_catalog.isfinite(new.criado_em) then raise exception 'Instante da oferta inválido'; end if;
  if tg_op = 'UPDATE' then
    if row(new.id,new.portal,new.finalidade,new.id_externo,new.primeira_varredura_id,new.primeiro_visto_em,new.criado_em)
      is distinct from row(old.id,old.portal,old.finalidade,old.id_externo,old.primeira_varredura_id,old.primeiro_visto_em,old.criado_em)
      then raise exception 'Identidade e primeira proveniência da oferta imutáveis'; end if;
    if new.ultimo_visto_em < old.ultimo_visto_em then raise exception 'Última observação não pode regredir'; end if;
  else
    v := radar_integridade.exigir_running(new.primeira_varredura_id);
    select * into strict u from public.radar_universos where id=v.universo_id;
    if new.portal <> u.portal or new.finalidade <> u.finalidade then raise exception 'Oferta incompatível com portal/finalidade do universo'; end if;
    if new.primeiro_visto_em < v.iniciada_em then raise exception 'Primeira observação anterior à execução'; end if;
  end if;
  return new;
end;
$$;

create function radar_integridade.proteger_presenca()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype; u public.radar_universos%rowtype; a public.radar_anuncios_globais%rowtype;
begin
  if tg_op <> 'INSERT' then raise exception 'Presença imutável'; end if;
  v := radar_integridade.exigir_running(new.varredura_id);
  select * into strict u from public.radar_universos where id=v.universo_id;
  select * into a from public.radar_anuncios_globais where id=new.anuncio_global_id;
  if not found then raise exception 'Oferta inexistente'; end if;
  if a.portal <> u.portal or a.finalidade <> u.finalidade then raise exception 'Presença incompatível com portal/finalidade'; end if;
  if new.observado_em < v.iniciada_em or not pg_catalog.isfinite(new.observado_em)
    then raise exception 'Instante de presença inválido'; end if;
  return new;
end;
$$;

create function radar_integridade.impedir_exclusao()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  raise exception 'Fato histórico do Radar não pode ser excluído';
end;
$$;

-- Baseline explícito: lock do universo, validação da execução pelo trigger e gravação do par.
-- Retry do mesmo ID retorna o universo existente sem reescrever o instante de formação.
create function radar_integridade.formar_baseline(p_universo uuid,p_varredura uuid)
returns public.radar_universos
language plpgsql security definer set search_path = '' as $$
declare u public.radar_universos%rowtype;
begin
  select * into u from public.radar_universos where id=p_universo for update;
  if not found then raise exception 'Universo inexistente'; end if;
  if p_varredura is null then raise exception 'Baseline exige varredura'; end if;
  if u.baseline_varredura_id is not null then
    if u.baseline_varredura_id=p_varredura then return u; end if;
    raise exception 'Baseline não pode ser substituído';
  end if;
  perform radar_integridade.validar_baseline(p_universo,p_varredura);
  update public.radar_universos set baseline_varredura_id=p_varredura,baseline_concluido_em=pg_catalog.clock_timestamp()
    where id=p_universo returning * into u;
  return u;
end;
$$;

-- Payload final tipado: todos os fatos terminais participam da igualdade do retry.
create function radar_integridade.finalizar_varredura(
  p_id uuid,p_status text,p_concluida_em timestamptz,p_aquisicao_id text,p_aquisicao_em timestamptz,
  p_origem_aquisicao text,p_versao_aquisicao text,p_cobertura text,p_codigo_resultado text,
  p_contagem_bruta integer,p_contagem_admitida integer,p_paginas_lidas integer,p_paginas_planejadas integer
) returns public.radar_varreduras
language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype; nova public.radar_varreduras%rowtype;
begin
  select * into v from public.radar_varreduras where id=p_id for update;
  if not found then raise exception 'Varredura inexistente'; end if;
  if p_status is null or p_status not in ('success','partial','failed') then raise exception 'Estado final inválido'; end if;
  if p_codigo_resultado='execucao_expirada' then raise exception 'Use a primitiva de expiração'; end if;
  nova := v;
  nova.status:=p_status; nova.concluida_em:=p_concluida_em;
  nova.aquisicao_id:=p_aquisicao_id; nova.aquisicao_em:=p_aquisicao_em;
  nova.origem_aquisicao:=p_origem_aquisicao; nova.versao_aquisicao:=p_versao_aquisicao;
  nova.cobertura:=p_cobertura; nova.codigo_resultado:=p_codigo_resultado;
  nova.contagem_bruta:=p_contagem_bruta; nova.contagem_admitida:=p_contagem_admitida;
  nova.paginas_lidas:=p_paginas_lidas; nova.paginas_planejadas:=p_paginas_planejadas;
  if v.codigo_resultado='execucao_expirada' then raise exception 'Worker expirado não pode finalizar'; end if;
  if v.status <> 'running' then
    if v is not distinct from nova then return v; end if;
    raise exception 'Payload final divergente ou varredura encerrada';
  end if;
  update public.radar_varreduras set status=nova.status,concluida_em=nova.concluida_em,
    aquisicao_id=nova.aquisicao_id,aquisicao_em=nova.aquisicao_em,origem_aquisicao=nova.origem_aquisicao,
    versao_aquisicao=nova.versao_aquisicao,cobertura=nova.cobertura,codigo_resultado=nova.codigo_resultado,
    contagem_bruta=nova.contagem_bruta,contagem_admitida=nova.contagem_admitida,
    paginas_lidas=nova.paginas_lidas,paginas_planejadas=nova.paginas_planejadas
    where id=p_id returning * into nova;
  return nova;
end;
$$;

-- Referência explícita e estável para retry; nunca pode antecipar o relógio do banco.
create function radar_integridade.expirar_varredura(p_id uuid,p_referencia timestamptz)
returns public.radar_varreduras
language plpgsql security definer set search_path = '' as $$
declare v public.radar_varreduras%rowtype;
begin
  select * into v from public.radar_varreduras where id=p_id for update;
  if not found then raise exception 'Varredura inexistente'; end if;
  if p_referencia is null or not pg_catalog.isfinite(p_referencia) or p_referencia>pg_catalog.clock_timestamp()
    then raise exception 'Referência de expiração inválida'; end if;
  if v.status='failed' and v.codigo_resultado='execucao_expirada' and v.concluida_em=p_referencia then return v; end if;
  if v.status <> 'running' or v.expira_em is null or v.expira_em>p_referencia then raise exception 'Varredura não pode expirar'; end if;
  update public.radar_varreduras set status='failed',concluida_em=p_referencia,codigo_resultado='execucao_expirada'
    where id=p_id returning * into v;
  return v;
end;
$$;

-- Igualdade material: TODOS os campos observacionais da presença, inclusive JSONB.
-- Retry idêntico é leitura idempotente somente enquanto running e dentro do prazo.
create function radar_integridade.registrar_presenca(
  p_varredura uuid,p_anuncio uuid,p_observado_em timestamptz,p_preco numeric default null,
  p_tipo text default null,p_uf text default null,p_cidade text default null,p_url text default null,
  p_dados jsonb default '{}'::jsonb
) returns public.radar_presencas
language plpgsql security definer set search_path = '' as $$
declare existente public.radar_presencas%rowtype;
begin
  perform radar_integridade.exigir_running(p_varredura);
  select * into existente from public.radar_presencas where varredura_id=p_varredura and anuncio_global_id=p_anuncio;
  if found then
    if row(existente.observado_em,existente.preco_observado,existente.tipo_observado,existente.uf_observada,
      existente.cidade_observada,existente.url_observada,existente.dados_objetivos)
      is distinct from row(p_observado_em,p_preco,p_tipo,p_uf,p_cidade,p_url,p_dados)
      then raise exception 'Payload divergente da presença'; end if;
    return existente;
  end if;
  insert into public.radar_presencas(varredura_id,anuncio_global_id,observado_em,preco_observado,tipo_observado,
    uf_observada,cidade_observada,url_observada,dados_objetivos)
    values(p_varredura,p_anuncio,p_observado_em,p_preco,p_tipo,p_uf,p_cidade,p_url,p_dados) returning * into existente;
  return existente;
end;
$$;

create trigger radar_universos_integridade before insert or update on public.radar_universos
  for each row execute function radar_integridade.proteger_universo();
create trigger radar_varreduras_integridade before insert or update on public.radar_varreduras
  for each row execute function radar_integridade.proteger_varredura();
create trigger radar_anuncios_globais_integridade before insert or update on public.radar_anuncios_globais
  for each row execute function radar_integridade.proteger_oferta();
create trigger radar_presencas_integridade before insert or update on public.radar_presencas
  for each row execute function radar_integridade.proteger_presenca();
create trigger radar_universos_sem_exclusao before delete on public.radar_universos
  for each row execute function radar_integridade.impedir_exclusao();
create trigger radar_varreduras_sem_exclusao before delete on public.radar_varreduras
  for each row execute function radar_integridade.impedir_exclusao();
create trigger radar_anuncios_globais_sem_exclusao before delete on public.radar_anuncios_globais
  for each row execute function radar_integridade.impedir_exclusao();
create trigger radar_presencas_sem_exclusao before delete on public.radar_presencas
  for each row execute function radar_integridade.impedir_exclusao();

-- Fecha DML que poderia evitar as primitivas. REVOKE de tabela não remove grants por coluna.
revoke update (baseline_varredura_id,baseline_concluido_em) on public.radar_universos from service_role;
revoke update (concluida_em,status,expira_em,aquisicao_id,aquisicao_em,origem_aquisicao,versao_aquisicao,
  cobertura,codigo_resultado,contagem_bruta,contagem_admitida,paginas_lidas,paginas_planejadas)
  on public.radar_varreduras from service_role;
revoke insert on public.radar_presencas from service_role;
-- Oferta mantém apenas os três UPDATEs evolutivos de A, protegidos pelo trigger.
-- Nenhuma policy, permissão de cliente ou acesso a dados legados é criado.

alter function radar_integridade.exigir_running(uuid) owner to postgres;
alter function radar_integridade.validar_baseline(uuid,uuid) owner to postgres;
alter function radar_integridade.proteger_universo() owner to postgres;
alter function radar_integridade.proteger_varredura() owner to postgres;
alter function radar_integridade.proteger_oferta() owner to postgres;
alter function radar_integridade.proteger_presenca() owner to postgres;
alter function radar_integridade.impedir_exclusao() owner to postgres;
alter function radar_integridade.formar_baseline(uuid,uuid) owner to postgres;
alter function radar_integridade.finalizar_varredura(uuid,text,timestamptz,text,timestamptz,text,text,text,text,integer,integer,integer,integer) owner to postgres;
alter function radar_integridade.expirar_varredura(uuid,timestamptz) owner to postgres;
alter function radar_integridade.registrar_presenca(uuid,uuid,timestamptz,numeric,text,text,text,text,jsonb) owner to postgres;
revoke all on all functions in schema radar_integridade from public, anon, authenticated, service_role;
grant execute on function radar_integridade.formar_baseline(uuid,uuid) to service_role;
grant execute on function radar_integridade.finalizar_varredura(uuid,text,timestamptz,text,timestamptz,text,text,text,text,integer,integer,integer,integer) to service_role;
grant execute on function radar_integridade.expirar_varredura(uuid,timestamptz) to service_role;
grant execute on function radar_integridade.registrar_presenca(uuid,uuid,timestamptz,numeric,text,text,text,text,jsonb) to service_role;

comment on schema radar_integridade is 'Primitivas internas R6.1-B sem caller, endpoint ou exposição de produto. Validação real de ACL/RLS/locks/PostgREST permanece no R6.1-C.';
comment on column public.radar_universos.baseline_concluido_em is 'Instante de formação explícita e única do baseline OBSERVACIONAL. Amostra não implica universo completo. Zero admitidos é recusado até contrato explícito de vazio legítimo em R6.2/R6.3.';
comment on column public.radar_varreduras.contagem_admitida is 'Contagem final de presenças distintas da execução em success/partial. Baseline não é preenchido automaticamente. Partial/failed não formam baseline, novidade ou ausência.';
comment on column public.radar_varreduras.expira_em is 'Prazo imutável de execução. Expiração exige primitiva explícita; não há scheduler. Uma running expirada continua bloqueando nova execução até ser fechada.';
comment on column public.radar_varreduras.aquisicao_em is 'Instante original imutável depois de definido, inclusive cache antigo. R6.2 deverá decidir admissão temporal de aquisição reutilizada sem reescrever a origem como nova.';
comment on table public.radar_presencas is 'Fatos positivos imutáveis, inseridos somente durante running válida. Retry exato aceita igualdade de todos os campos observacionais. Presenças de partial/failed são preservadas sem promoção retroativa a Novo por execução posterior; contrato do writer R6.2.';
commit;
-- END RADAR R6.1-B

-- BEGIN RADAR BASELINE COBERTURA NOVOS
-- Radar: ponte aditiva de ingestão global e distribuição privada, sem backfill.
-- A/B permanecem imutáveis. Somente o servidor pode certificar novidade.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

alter table public.radar_buscas
  add column universo_id uuid references public.radar_universos(id),
  add column comparacao_desde_varredura_id uuid references public.radar_varreduras(id),
  add column comparacao_desde_em timestamptz;
alter table public.radar_buscas add constraint radar_buscas_comparacao_par check (
  (comparacao_desde_varredura_id is null) = (comparacao_desde_em is null));
alter table public.radar_anuncios
  add column anuncio_global_id uuid references public.radar_anuncios_globais(id),
  add column novidade_varredura_id uuid references public.radar_varreduras(id),
  add column cobertura_coleta text check (cobertura_coleta in ('completa','parcial','desconhecida','truncada'));
alter table public.radar_anuncios add constraint radar_anuncios_novidade_global check (
  novidade_varredura_id is null or anuncio_global_id is not null);
create index idx_radar_buscas_universo on public.radar_buscas(universo_id);
create index idx_radar_anuncios_global on public.radar_anuncios(anuncio_global_id);

create function radar_integridade.chave(p_texto text) returns text
language sql immutable strict set search_path = '' as $$
  select pg_catalog.regexp_replace(pg_catalog.lower(pg_catalog.translate(pg_catalog.btrim(p_texto),
    'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
    'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')), '[[:space:]]+', ' ', 'g');
$$;

-- Bairro é dimensão opcional do universo, não da identidade forte da oferta.
create function radar_integridade.chave_bairro(p_texto text) returns text
language sql immutable strict set search_path = '' as $$
  select nullif(pg_catalog.regexp_replace(radar_integridade.chave(pg_catalog.replace(p_texto,'-',' ')),
    '[̀-ͯ]', '', 'g'),'');
$$;
alter table public.radar_universos add column bairro text;
alter table public.radar_universos add constraint radar_universos_bairro_canonico check (
  bairro is null or (radar_integridade.chave_bairro(bairro) is not null
    and bairro=radar_integridade.chave_bairro(bairro) and bairro<>'' and char_length(bairro)<=120));
alter table public.radar_universos drop constraint radar_universos_identidade_key;
-- NULL significa cidade inteira; dois NULL também representam o mesmo universo.
create unique index radar_universos_identidade_key on public.radar_universos (
  portal,finalidade,uf,cidade,tipo_recorte,anunciante_recorte,versao_semantica,coalesce(bairro,''));

-- Complementa a proteção B sem substituir sua função nem enfraquecer seus invariantes.
create function radar_integridade.proteger_bairro_universo() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if new.bairro is distinct from old.bairro then raise exception 'Bairro do universo imutável'; end if;
  return new;
end;
$$;
create trigger radar_universos_bairro_imutavel before update on public.radar_universos
  for each row execute function radar_integridade.proteger_bairro_universo();

create function radar_integridade.busca_no_contexto(p_filtros jsonb,p_contexto jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_filtros->>'portal'=p_contexto->>'portal'
    and p_filtros->>'finalidade'=p_contexto->>'finalidade'
    and p_filtros->>'tipoRecorte'=p_contexto->>'tipo_recorte'
    and pg_catalog.upper(p_filtros->>'estado')=p_contexto->>'uf'
    and radar_integridade.chave(p_filtros->>'cidade')=p_contexto->>'cidade'
    and radar_integridade.chave_bairro(p_filtros->>'bairro') is not distinct from radar_integridade.chave_bairro(p_contexto->>'bairro'),false);
$$;

-- SECURITY INVOKER: a função pública definer escreve como postgres; o cliente não certifica fatos.
create function radar_integridade.proteger_ponte_privada() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_table_name='radar_buscas' then
    if current_user='authenticated' then
      if tg_op='INSERT' then
        if new.universo_id is not null or new.comparacao_desde_varredura_id is not null or new.comparacao_desde_em is not null then
          raise exception 'Comparação do Radar reservada ao servidor' using errcode='42501';
        end if;
      elsif row(new.universo_id,new.comparacao_desde_varredura_id,new.comparacao_desde_em)
        is distinct from row(old.universo_id,old.comparacao_desde_varredura_id,old.comparacao_desde_em)
        or (old.universo_id is not null and row(new.filtros,new.user_id) is distinct from row(old.filtros,old.user_id)) then
        raise exception 'Contexto do Radar reservado ao servidor' using errcode='42501';
      end if;
    end if;
  else
    if not exists(select 1 from public.radar_buscas b where b.id=new.busca_id and b.user_id=new.user_id) then
      raise exception 'Busca de outra conta' using errcode='42501';
    end if;
    if current_user='authenticated' then
      if tg_op='INSERT' then
        if new.anuncio_global_id is not null or new.novidade_varredura_id is not null or new.cobertura_coleta is not null then
          raise exception 'Novidade do Radar reservada ao servidor' using errcode='42501';
        end if;
      elsif row(new.anuncio_global_id,new.novidade_varredura_id,new.busca_id,new.portal,new.id_externo,new.cobertura_coleta)
        is distinct from row(old.anuncio_global_id,old.novidade_varredura_id,old.busca_id,old.portal,old.id_externo,old.cobertura_coleta)
        or (old.anuncio_global_id is not null and row(new.dados,new.url) is distinct from row(old.dados,old.url)) then
        raise exception 'Identidade do Radar reservada ao servidor' using errcode='42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;
create trigger radar_buscas_ponte before insert or update on public.radar_buscas
  for each row execute function radar_integridade.proteger_ponte_privada();
create trigger radar_anuncios_ponte before insert or update on public.radar_anuncios
  for each row execute function radar_integridade.proteger_ponte_privada();

create function radar_integridade.atende_busca(p_dados jsonb,p_filtros jsonb,p_observada timestamptz) returns boolean
language plpgsql immutable set search_path = '' as $$
begin
  if nullif(pg_catalog.btrim(p_filtros->>'bairro'),'') is not null
    and radar_integridade.chave_bairro(p_dados->>'bairro') is distinct from radar_integridade.chave_bairro(p_filtros->>'bairro') then return false; end if;
  if nullif(pg_catalog.btrim(p_filtros->>'regiao'),'') is not null and radar_integridade.chave(p_dados->>'regiao') is distinct from radar_integridade.chave(p_filtros->>'regiao') then return false; end if;
  if p_filtros->>'somenteProprietario'='true' and p_dados->>'anunciante' is distinct from 'proprietario' then return false; end if;
  if jsonb_typeof(p_filtros->'valorMin')='number' and (p_dados->>'preco' is null or (p_dados->>'preco')::numeric < (p_filtros->>'valorMin')::numeric) then return false; end if;
  if jsonb_typeof(p_filtros->'valorMax')='number' and (p_dados->>'preco' is null or (p_dados->>'preco')::numeric > (p_filtros->>'valorMax')::numeric) then return false; end if;
  if jsonb_typeof(p_filtros->'dormitorios')='number' and (p_dados->>'quartos' is null or (p_dados->>'quartos')::numeric < (p_filtros->>'dormitorios')::numeric) then return false; end if;
  -- Sem publicação comprovada, um filtro de período não é satisfeito por inferência.
  if jsonb_typeof(p_filtros->'diasPublicacao')='number' then
    if p_filtros->>'diasPublicacao' not in ('1','7','30') or p_dados->>'publicadoEm' is null then return false; end if;
    if (p_dados->>'publicadoEm')::timestamptz>p_observada or (p_dados->>'publicadoEm')::timestamptz<
      p_observada-pg_catalog.make_interval(days=>(p_filtros->>'diasPublicacao')::integer) then return false; end if;
  end if;
  return true;
end;
$$;

alter table public.radar_varreduras add column payload_coleta jsonb;

-- A prova paginada é fechada: sequência contígua, total estável, fim e IDs sem lacunas/duplicação.
create function radar_integridade.cobertura_paginada_valida(p jsonb, anuncios jsonb)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare
  pagina jsonb; i integer:=0; ids jsonb:='[]'::jsonb; total integer; observada timestamptz;
  primeira timestamptz; ultima timestamptz; n integer;
begin
  if jsonb_typeof(p->'paginas') is distinct from 'array' or p->>'motivo_termino' is distinct from 'fim_comprovado' then return false; end if;
  n:=jsonb_array_length(p->'paginas'); total:=(p->>'total')::integer;
  if n<1 or n>100 or p->>'paginas_lidas' is distinct from n::text or p->>'paginas_planejadas' is distinct from n::text then return false; end if;
  for pagina in select value from jsonb_array_elements(p->'paginas') loop
    i:=i+1;
    if pagina->>'numero' is distinct from i::text or pagina->>'total' is distinct from total::text
      or pagina->>'confiavel' is distinct from 'true' or nullif(pagina->>'aquisicao_id','') is null
      or pagina->>'proxima' is distinct from (i<n)::text or jsonb_typeof(pagina->'ids') is distinct from 'array'
      then return false; end if;
    if jsonb_array_length(pagina->'ids')<1 or jsonb_array_length(pagina->'ids')>50 then return false; end if;
    observada:=(pagina->>'em')::timestamptz;
    if observada is null or not pg_catalog.isfinite(observada) or observada>pg_catalog.clock_timestamp() then return false; end if;
    primeira:=least(primeira,observada); ultima:=greatest(ultima,observada);
    ids:=ids || (pagina->'ids');
  end loop;
  if ultima-primeira>interval '20 minutes' or primeira is distinct from (p->>'em')::timestamptz then return false; end if;
  if jsonb_array_length(ids)<>total or (select count(distinct x) from jsonb_array_elements_text(ids) x)<>total
    or (select jsonb_agg(x order by x) from jsonb_array_elements_text(ids) x)
      is distinct from (select jsonb_agg(x->>'idExterno' order by x->>'idExterno') from jsonb_array_elements(anuncios) x) then return false; end if;
  return true;
end;
$$;

create function public.registrar_coleta_radar(
  p_user_id uuid,p_busca_id uuid,p_contexto jsonb,p_aquisicao jsonb,p_anuncios jsonb,p_origem text,
  p_anuncios_base jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  u public.radar_universos%rowtype; v public.radar_varreduras%rowtype;
  b public.radar_buscas%rowtype; a public.radar_anuncios_globais%rowtype;
  item jsonb; dados jsonb; payload jsonb; lista jsonb; retorno jsonb := '[]'::jsonb;
  agora timestamptz := pg_catalog.clock_timestamp(); observada timestamptz; observada_oferta timestamptz;
  id_inserido uuid; cobertura text; valida boolean; anterior boolean; repetida boolean := false;
  novo boolean; n integer; bruta integer; total integer; inseridos integer := 0;
begin
  if p_origem not in ('manual','navegador','cron') or p_origem is null then raise exception 'Origem inválida'; end if;
  if jsonb_typeof(p_contexto) is distinct from 'object' or jsonb_typeof(p_aquisicao) is distinct from 'object'
    or jsonb_typeof(p_anuncios_base) is distinct from 'array' or jsonb_array_length(p_anuncios_base)>5000
    or jsonb_typeof(p_anuncios) is distinct from 'array' or jsonb_array_length(p_anuncios)>5000 then raise exception 'Coleta inválida'; end if;
  if p_contexto ? 'bairro' and jsonb_typeof(p_contexto->'bairro') not in ('string','null') then raise exception 'Bairro inválido'; end if;
  if radar_integridade.chave_bairro(p_contexto->>'bairro') is null then
    p_contexto:=p_contexto-'bairro';
  else
    p_contexto:=jsonb_set(p_contexto,'{bairro}',to_jsonb(radar_integridade.chave_bairro(p_contexto->>'bairro')));
  end if;
  if p_contexto->>'cidade' is distinct from radar_integridade.chave(p_contexto->>'cidade')
    or nullif(p_contexto->>'cidade','') is null or p_contexto->>'versao_semantica' is distinct from '2'
    or p_contexto->>'portal' is null or p_contexto->>'finalidade' is null or p_contexto->>'tipo_recorte' is null
    or p_contexto->>'uf' is null then raise exception 'Contexto inválido'; end if;
  select * into b from public.radar_buscas where id=p_busca_id and user_id=p_user_id;
  if not found or not b.ativo or not radar_integridade.busca_no_contexto(b.filtros,p_contexto) then
    raise exception 'Busca incompatível ou indisponível' using errcode='42501';
  end if;
  observada := (p_aquisicao->>'em')::timestamptz;
  if observada is null or not pg_catalog.isfinite(observada) or observada>agora
    or nullif(p_aquisicao->>'id','') is null or nullif(p_aquisicao->>'origem','') is null then raise exception 'Proveniência inválida'; end if;
  select coalesce(jsonb_agg(x order by x->>'idExterno'),'[]'::jsonb) into lista from
    (select distinct value as x from jsonb_array_elements(p_anuncios)) s;
  n:=jsonb_array_length(lista);
  if (select count(distinct x->>'idExterno') from jsonb_array_elements(lista) x)<>n then raise exception 'Identidade com payload divergente'; end if;
  bruta:=(p_aquisicao->>'contagem_bruta')::integer;
  total:=(p_aquisicao->>'total')::integer;
  if bruta is null or bruta<n or bruta<0 then raise exception 'Contagem inválida'; end if;
  cobertura:=coalesce(p_aquisicao->>'cobertura','desconhecida');
  valida:=coalesce(cobertura='completa' and p_aquisicao->>'confiavel'='true' and total=n and n>0 and bruta=n
    and ((p_aquisicao->>'evidencia'='itemlist_total_integral_v1' and n<=50
      and p_aquisicao->>'paginas_lidas'='1' and p_aquisicao->>'paginas_planejadas'='1' and not p_aquisicao ? 'paginas')
    or (p_aquisicao->>'evidencia'='itemlist_paginado_integral_v1'
      and radar_integridade.cobertura_paginada_valida(p_aquisicao,lista))),false);
  -- O servidor atesta a rota publicada; o SQL confere sua compatibilidade com o contexto.
  -- Esta comparação não gera URL de aquisição: o coletor usa somente rotas qualificadas.
  if p_contexto->>'bairro' is not null and not coalesce(
    p_aquisicao->>'bairro_rota_comprovada'='true'
    and p_contexto->>'portal'='chaves-na-mao'
    and p_aquisicao->>'url_universo' = ('https://www.chavesnamao.com.br/'
      || case p_contexto->>'tipo_recorte' when 'casa' then 'casas' else 'apartamentos' end
      || case p_contexto->>'finalidade' when 'locacao' then '-para-alugar/' else '-a-venda/' end
      || pg_catalog.lower(p_contexto->>'uf') || '-' || pg_catalog.replace(p_contexto->>'cidade',' ','-')
      || '/' || pg_catalog.replace(p_contexto->>'bairro',' ','-') || '/'),false) then
    valida:=false;
    if cobertura='completa' then cobertura:='desconhecida'; end if;
  end if;
  if cobertura='completa' and not valida then cobertura:='parcial'; end if;
  payload:=jsonb_build_object('contexto',p_contexto,'aquisicao',p_aquisicao,'anuncios',lista,'base_digest',pg_catalog.md5(p_anuncios_base::text));
  insert into public.radar_universos(portal,finalidade,uf,cidade,tipo_recorte,anunciante_recorte,versao_semantica,bairro)
    values(p_contexto->>'portal',p_contexto->>'finalidade',p_contexto->>'uf',p_contexto->>'cidade',p_contexto->>'tipo_recorte','todos',2,p_contexto->>'bairro')
    on conflict do nothing;
  select * into strict u from public.radar_universos where portal=p_contexto->>'portal' and finalidade=p_contexto->>'finalidade'
    and uf=p_contexto->>'uf' and cidade=p_contexto->>'cidade' and tipo_recorte=p_contexto->>'tipo_recorte'
    and anunciante_recorte='todos' and versao_semantica=2
    and bairro is not distinct from (p_contexto->>'bairro') for update;
  -- Novo contrato de cobertura não reutiliza baseline amostral das primitivas A/B.
  anterior:=exists(select 1 from public.radar_varreduras base where base.id=u.baseline_varredura_id
    and base.status='success' and base.cobertura='universo_comprovado' and base.codigo_resultado='cobertura_integral'
    and base.payload_coleta->'contexto'=p_contexto);
  if u.baseline_varredura_id is not null and not anterior then raise exception 'Baseline incompatível com o contrato de cobertura'; end if;
  select * into v from public.radar_varreduras where universo_id=u.id and chave_idempotencia=p_aquisicao->>'id';
  if found then
    if v.payload_coleta is distinct from payload or v.status='running' then raise exception 'Retry divergente ou execução incompleta'; end if;
    repetida:=true;
  else
    insert into public.radar_varreduras(universo_id,chave_idempotencia,iniciada_em,status,iniciador,cobertura,payload_coleta)
      values(u.id,p_aquisicao->>'id',observada,'running',p_origem,'desconhecida',payload) returning * into v;
    for item in select value from jsonb_array_elements(lista) loop
      if item->>'idExterno' is null or item->>'idExterno' !~ '^[0-9]{6,}$'
        or item->>'portal' is distinct from u.portal or item->>'finalidade' is distinct from u.finalidade
        or item->>'tipoDeclarado' is distinct from u.tipo_recorte
        or item->>'estado' is distinct from u.uf or radar_integridade.chave(item->>'cidade') is distinct from u.cidade
        or item->>'url' !~ '^https://' then raise exception 'Oferta não qualificada'; end if;
      observada_oferta:=observada;
      if jsonb_typeof(p_aquisicao->'paginas')='array' then
        select coalesce(min((pagina->>'em')::timestamptz),observada) into observada_oferta
          from jsonb_array_elements(p_aquisicao->'paginas') pagina
          where pagina->>'confiavel'='true' and (pagina->'ids') ? (item->>'idExterno');
        if not pg_catalog.isfinite(observada_oferta) or observada_oferta<observada or observada_oferta>agora then
          raise exception 'Instante da página inválido';
        end if;
      end if;
      -- Allowlist de fatos objetivos. Nunca copiar payload privado ou HTML para o global.
      select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into dados from jsonb_each(item)
        where key=any(array['idExterno','portal','finalidade','tipo','tipoDeclarado','titulo','preco','cidade','estado','bairro','regiao','endereco','publicadoEm','imagem','url','areaM2','quartos','banheiros','vagas','anunciante']);
      insert into public.radar_anuncios_globais(portal,finalidade,id_externo,url_canonica,primeira_varredura_id,primeiro_visto_em,ultimo_visto_em,dados_objetivos)
        values(u.portal,u.finalidade,item->>'idExterno',item->>'url',v.id,observada_oferta,observada_oferta,dados)
        on conflict on constraint radar_anuncios_globais_oferta_key do update set
          url_canonica=case when excluded.ultimo_visto_em>=radar_anuncios_globais.ultimo_visto_em then excluded.url_canonica else radar_anuncios_globais.url_canonica end,
          dados_objetivos=case when excluded.ultimo_visto_em>=radar_anuncios_globais.ultimo_visto_em then excluded.dados_objetivos else radar_anuncios_globais.dados_objetivos end,
          ultimo_visto_em=greatest(radar_anuncios_globais.ultimo_visto_em,excluded.ultimo_visto_em)
        returning * into a;
      perform radar_integridade.registrar_presenca(v.id,a.id,observada_oferta,(dados->>'preco')::numeric,u.tipo_recorte,u.uf,u.cidade,item->>'url',dados);
    end loop;
    perform radar_integridade.finalizar_varredura(v.id,case when valida then 'success' else 'partial' end,agora,
      p_aquisicao->>'id',observada,p_aquisicao->>'origem','radar-cobertura-v1',case when valida then 'universo_comprovado' else 'desconhecida' end,
      case when valida then 'cobertura_integral' else 'cobertura_insuficiente' end,bruta,n,(p_aquisicao->>'paginas_lidas')::integer,(p_aquisicao->>'paginas_planejadas')::integer);
    if valida and not anterior then perform radar_integridade.formar_baseline(u.id,v.id); end if;
  end if;
  -- Ordem de locks: universo, ofertas por ID, assinaturas por UUID. Nenhuma ação privada é lida de outra assinatura.
  for b in select * from public.radar_buscas where ativo and radar_integridade.busca_no_contexto(filtros,p_contexto) order by id for update loop
    if b.universo_id is not null and b.universo_id<>u.id then
      -- Uma mudança servidora de contexto não transporta certificados privados do universo anterior.
      update public.radar_anuncios set novidade_varredura_id=null where busca_id=b.id and user_id=b.user_id;
    end if;
    for item in select value from jsonb_array_elements(lista) loop
      select * into strict a from public.radar_anuncios_globais where portal=u.portal and finalidade=u.finalidade and id_externo=item->>'idExterno';
      -- Distribui o snapshot desta aquisição, mesmo se o global já recebeu observação posterior.
      select dados_objetivos,observado_em into strict dados,observada_oferta from public.radar_presencas where varredura_id=v.id and anuncio_global_id=a.id;
      if not radar_integridade.atende_busca(item,b.filtros,observada_oferta) then continue; end if;
      novo:=not repetida and valida and anterior and a.primeira_varredura_id=v.id
        and b.universo_id=u.id and b.comparacao_desde_varredura_id is not null
        and observada_oferta>b.comparacao_desde_em and observada_oferta>u.baseline_concluido_em;
      id_inserido:=null;
      insert into public.radar_anuncios(user_id,busca_id,portal,id_externo,url,dados,visto,anuncio_global_id,novidade_varredura_id,cobertura_coleta)
        values(b.user_id,b.id,u.portal,a.id_externo,item->>'url',dados,false,a.id,case when novo then v.id else null end,cobertura)
        on conflict(busca_id,portal,id_externo) do nothing returning id into id_inserido;
      if id_inserido is null then
        -- Associa apenas uma observação atual; não importa nem promove o histórico legado.
        update public.radar_anuncios set anuncio_global_id=a.id where busca_id=b.id and user_id=b.user_id
          and portal=u.portal and id_externo=a.id_externo and anuncio_global_id is null;
      elsif novo and b.id=p_busca_id and b.user_id=p_user_id then
        inseridos:=inseridos+1;
        retorno:=retorno || (select jsonb_agg(to_jsonb(r)) from public.radar_anuncios r where r.id=id_inserido and r.user_id=p_user_id);
      end if;
    end loop;
    update public.radar_buscas set universo_id=u.id,
      comparacao_desde_varredura_id=case when universo_id is distinct from u.id then case when valida then v.id end
        when valida and comparacao_desde_varredura_id is null then v.id else comparacao_desde_varredura_id end,
      comparacao_desde_em=case when universo_id is distinct from u.id then case when valida then agora end
        when valida and comparacao_desde_em is null then agora else comparacao_desde_em end
      where id=b.id and user_id=b.user_id;
  end loop;
  select * into strict b from public.radar_buscas where id=p_busca_id and user_id=p_user_id;
  for item in select value from jsonb_array_elements(p_anuncios_base) loop
    if item->>'portal' is distinct from u.portal or item->>'finalidade' is distinct from u.finalidade
      or radar_integridade.chave(item->>'cidade') is distinct from u.cidade or pg_catalog.upper(item->>'estado') is distinct from u.uf
      or nullif(item->>'idExterno','') is null or item->>'url' is null or item->>'url' !~ '^https://'
      then raise exception 'Anúncio privado incompatível'; end if;
    if not radar_integridade.atende_busca(item,b.filtros,observada) then continue; end if;
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into dados from jsonb_each(item)
      where key=any(array['idExterno','portal','finalidade','tipo','tipoDeclarado','titulo','preco','cidade','estado','bairro','regiao','endereco','publicadoEm','imagem','url','areaM2','quartos','banheiros','vagas','anunciante']);
    insert into public.radar_anuncios(user_id,busca_id,portal,id_externo,url,dados,visto,cobertura_coleta)
      values(p_user_id,p_busca_id,u.portal,item->>'idExterno',item->>'url',dados,false,
        case when exists(select 1 from jsonb_array_elements(lista) x where x->>'idExterno'=item->>'idExterno') then cobertura else 'desconhecida' end)
      on conflict(busca_id,portal,id_externo) do nothing;
  end loop;
  update public.radar_buscas set ultimo_check=agora,ultimo_check_origem=p_origem,
    ultimo_check_automatico=case when p_origem='cron' then agora else ultimo_check_automatico end
    where id=p_busca_id and user_id=p_user_id;
  return jsonb_build_object('novos',inseridos,'anuncios',retorno,'varreduraId',v.id,
    'cobertura',case when valida then 'completa' else cobertura end,'baselineFormada',valida and not anterior,
    'anunciosColetados',(select coalesce(jsonb_agg(to_jsonb(r) order by r.id),'[]'::jsonb) from public.radar_anuncios r
      where r.busca_id=p_busca_id and r.user_id=p_user_id and r.portal=u.portal and (exists(select 1 from jsonb_array_elements(lista) x where x->>'idExterno'=r.id_externo)
        or exists(select 1 from jsonb_array_elements(p_anuncios_base) x where x->>'idExterno'=r.id_externo))));
end;
$$;


create or replace function public.candidatos_pendentes_radar()
returns table(id uuid,busca_id uuid,portal text,id_externo text,url text,titulo text,descricao text,endereco text,cidade text,estado text)
language sql stable security invoker set search_path = '' as $$
  select r.id,r.busca_id,r.portal,r.id_externo,r.url,r.dados->>'titulo',r.dados->>'descricao',r.dados->>'endereco',r.dados->>'cidade',r.dados->>'estado'
  from public.radar_anuncios r where r.user_id=(select auth.uid()) and not r.visto and r.novidade_varredura_id is not null
    -- Visualização legada não tem finalidade: ofertas globais usam visto por identidade qualificada.
  order by r.encontrado_em desc,r.id;
$$;
alter function public.registrar_coleta_radar(uuid,uuid,jsonb,jsonb,jsonb,text,jsonb) owner to postgres;
revoke all on function public.registrar_coleta_radar(uuid,uuid,jsonb,jsonb,jsonb,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.registrar_coleta_radar(uuid,uuid,jsonb,jsonb,jsonb,text,jsonb) to service_role;
revoke all on function radar_integridade.chave_bairro(text),radar_integridade.proteger_bairro_universo(),radar_integridade.chave(text),radar_integridade.busca_no_contexto(jsonb,jsonb),
  radar_integridade.cobertura_paginada_valida(jsonb,jsonb),radar_integridade.atende_busca(jsonb,jsonb,timestamptz),radar_integridade.proteger_ponte_privada() from public,anon,authenticated,service_role;
revoke all on function public.candidatos_pendentes_radar() from public,anon,authenticated,service_role;
grant execute on function public.candidatos_pendentes_radar() to authenticated;
comment on column public.radar_universos.bairro is 'Dimensão canônica opcional do universo. NULL: cidade inteira. Baselines nunca atravessam bairros/cidade.';
comment on column public.radar_anuncios.novidade_varredura_id is 'Novidade certificada pelo servidor. NULL: Base não revisada; visto continua privado. Legado não é backfill global.';
comment on function public.registrar_coleta_radar(uuid,uuid,jsonb,jsonb,jsonb,text,jsonb) is 'Ponte transacional exclusiva do servidor; coleta parcial nunca forma baseline ou Novo. Sem efeitos externos.';
commit;
-- END RADAR BASELINE COBERTURA NOVOS

-- BEGIN RADAR CHAVES POPULACAO QUALIFICADA
-- Chaves: o total da busca reconcilia a população qualificada; IDs brutos provam progresso.
-- Não altera tabelas, RLS, marcos históricos ou as primitivas A/B. Sem backfill.
create function radar_integridade.cobertura_populacao_chaves_valida(p jsonb, anuncios jsonb, contexto jsonb)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare
  pagina jsonb; item jsonb; i integer:=0; n integer; total integer; ids jsonb:='[]'::jsonb;
  qualificados jsonb:='[]'::jsonb; fora jsonb:='[]'::jsonb; esperados jsonb; restantes jsonb;
  observada timestamptz; primeira timestamptz; ultima timestamptz;
begin
  if contexto->>'portal' is distinct from 'chaves-na-mao' or p->>'motivo_termino' is distinct from 'fim_comprovado'
    or jsonb_typeof(p->'paginas') is distinct from 'array' or jsonb_typeof(p->'populacao') is distinct from 'object' then return false; end if;
  total:=(p->>'total')::integer; n:=jsonb_array_length(p->'paginas');
  if total<=0 or n<1 or n>100 or p->>'paginas_lidas' is distinct from n::text
    or p->>'paginas_planejadas' is distinct from n::text then return false; end if;
  -- Todo ID bruto precisa estar representado na ingestão global apropriada.
  -- Campo ausente nunca é tratado como extra fora do universo.
  if contexto->>'bairro' is not null and exists(select 1 from jsonb_array_elements(anuncios) x
    where radar_integridade.chave_bairro(x->>'bairro') is null) then return false; end if;
  for pagina in select value from jsonb_array_elements(p->'paginas') loop
    i:=i+1;
    if pagina->>'numero' is distinct from i::text or pagina->>'total' is distinct from total::text
      or pagina->>'confiavel' is distinct from 'true' or nullif(pagina->>'aquisicao_id','') is null
      or pagina->>'proxima' is distinct from (i<n)::text or jsonb_typeof(pagina->'ids') is distinct from 'array'
      or jsonb_typeof(pagina->'ids_qualificados') is distinct from 'array'
      or jsonb_typeof(pagina->'ids_fora_universo') is distinct from 'array'
      or pagina->'ids_indeterminados' is distinct from '[]'::jsonb then return false; end if;
    if jsonb_array_length(pagina->'ids')<1 or jsonb_array_length(pagina->'ids')>50 then return false; end if;
    observada:=(pagina->>'em')::timestamptz;
    if observada is null or not pg_catalog.isfinite(observada) or observada>pg_catalog.clock_timestamp() then return false; end if;
    primeira:=least(primeira,observada); ultima:=greatest(ultima,observada);
    select coalesce(jsonb_agg(x->>'idExterno' order by x->>'idExterno'),'[]'::jsonb) into esperados
      from jsonb_array_elements(anuncios) x where (pagina->'ids') ? (x->>'idExterno')
        and (contexto->>'bairro' is null or radar_integridade.chave_bairro(x->>'bairro')=contexto->>'bairro');
    select coalesce(jsonb_agg(x order by x),'[]'::jsonb) into restantes
      from jsonb_array_elements_text(pagina->'ids') x where not esperados ? x;
    if esperados is distinct from (select coalesce(jsonb_agg(x order by x),'[]'::jsonb) from jsonb_array_elements_text(pagina->'ids_qualificados') x)
      or restantes is distinct from (select coalesce(jsonb_agg(x order by x),'[]'::jsonb) from jsonb_array_elements_text(pagina->'ids_fora_universo') x) then return false; end if;
    ids:=ids || (pagina->'ids'); qualificados:=qualificados || esperados; fora:=fora || restantes;
  end loop;
  if ultima-primeira>interval '20 minutes' or primeira is distinct from (p->>'em')::timestamptz then return false; end if;
  if jsonb_array_length(ids)<>(select count(distinct x) from jsonb_array_elements_text(ids) x)
    or (select jsonb_agg(x order by x) from jsonb_array_elements_text(ids) x)
      is distinct from (select jsonb_agg(x->>'idExterno' order by x->>'idExterno') from jsonb_array_elements(anuncios) x)
    or jsonb_array_length(qualificados)<>total then return false; end if;
  if p->'populacao'->>'raw_count' is distinct from jsonb_array_length(ids)::text
    or p->'populacao'->>'qualified_count' is distinct from total::text
    or p->'populacao'->>'declared_total' is distinct from total::text
    or p->'populacao'->>'out_of_scope_count' is distinct from jsonb_array_length(fora)::text
    or p->'populacao'->>'indeterminate_count' is distinct from '0' then return false; end if;
  return true;
exception when others then return false;
end;
$$;
revoke all on function radar_integridade.cobertura_populacao_chaves_valida(jsonb,jsonb,jsonb) from public,anon,authenticated;
grant execute on function radar_integridade.cobertura_populacao_chaves_valida(jsonb,jsonb,jsonb) to service_role;

create or replace function public.registrar_coleta_radar(
  p_user_id uuid,p_busca_id uuid,p_contexto jsonb,p_aquisicao jsonb,p_anuncios jsonb,p_origem text,
  p_anuncios_base jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  u public.radar_universos%rowtype; v public.radar_varreduras%rowtype;
  b public.radar_buscas%rowtype; a public.radar_anuncios_globais%rowtype;
  item jsonb; dados jsonb; payload jsonb; lista jsonb; retorno jsonb := '[]'::jsonb;
  agora timestamptz := pg_catalog.clock_timestamp(); observada timestamptz; observada_oferta timestamptz;
  id_inserido uuid; cobertura text; valida boolean; anterior boolean; repetida boolean := false;
  novo boolean; n integer; bruta integer; total integer; inseridos integer := 0;
begin
  if p_origem not in ('manual','navegador','cron') or p_origem is null then raise exception 'Origem inválida'; end if;
  if jsonb_typeof(p_contexto) is distinct from 'object' or jsonb_typeof(p_aquisicao) is distinct from 'object'
    or jsonb_typeof(p_anuncios_base) is distinct from 'array' or jsonb_array_length(p_anuncios_base)>5000
    or jsonb_typeof(p_anuncios) is distinct from 'array' or jsonb_array_length(p_anuncios)>5000 then raise exception 'Coleta inválida'; end if;
  if p_contexto ? 'bairro' and jsonb_typeof(p_contexto->'bairro') not in ('string','null') then raise exception 'Bairro inválido'; end if;
  if radar_integridade.chave_bairro(p_contexto->>'bairro') is null then
    p_contexto:=p_contexto-'bairro';
  else
    p_contexto:=jsonb_set(p_contexto,'{bairro}',to_jsonb(radar_integridade.chave_bairro(p_contexto->>'bairro')));
  end if;
  if p_contexto->>'cidade' is distinct from radar_integridade.chave(p_contexto->>'cidade')
    or nullif(p_contexto->>'cidade','') is null or p_contexto->>'versao_semantica' is distinct from '2'
    or p_contexto->>'portal' is null or p_contexto->>'finalidade' is null or p_contexto->>'tipo_recorte' is null
    or p_contexto->>'uf' is null then raise exception 'Contexto inválido'; end if;
  select * into b from public.radar_buscas where id=p_busca_id and user_id=p_user_id;
  if not found or not b.ativo or not radar_integridade.busca_no_contexto(b.filtros,p_contexto) then
    raise exception 'Busca incompatível ou indisponível' using errcode='42501';
  end if;
  observada := (p_aquisicao->>'em')::timestamptz;
  if observada is null or not pg_catalog.isfinite(observada) or observada>agora
    or nullif(p_aquisicao->>'id','') is null or nullif(p_aquisicao->>'origem','') is null then raise exception 'Proveniência inválida'; end if;
  select coalesce(jsonb_agg(x order by x->>'idExterno'),'[]'::jsonb) into lista from
    (select distinct value as x from jsonb_array_elements(p_anuncios)) s;
  n:=jsonb_array_length(lista);
  if (select count(distinct x->>'idExterno') from jsonb_array_elements(lista) x)<>n then raise exception 'Identidade com payload divergente'; end if;
  bruta:=(p_aquisicao->>'contagem_bruta')::integer;
  total:=(p_aquisicao->>'total')::integer;
  if bruta is null or bruta<n or bruta<0 then raise exception 'Contagem inválida'; end if;
  cobertura:=coalesce(p_aquisicao->>'cobertura','desconhecida');
  valida:=coalesce(cobertura='completa' and p_aquisicao->>'confiavel'='true' and total=n and n>0 and bruta=n
    and ((p_aquisicao->>'evidencia'='itemlist_total_integral_v1' and n<=50
      and p_aquisicao->>'paginas_lidas'='1' and p_aquisicao->>'paginas_planejadas'='1' and not p_aquisicao ? 'paginas')
    or (p_aquisicao->>'evidencia'='itemlist_paginado_integral_v1'
      and radar_integridade.cobertura_paginada_valida(p_aquisicao,lista))),false);
  if p_contexto->>'portal'='chaves-na-mao' and p_aquisicao->>'evidencia'='itemlist_paginado_qualificado_v1' then
    valida:=coalesce(cobertura='completa' and p_aquisicao->>'confiavel'='true' and bruta=n and n>0
      and radar_integridade.cobertura_populacao_chaves_valida(p_aquisicao,lista,p_contexto),false);
  end if;
  -- O servidor atesta a rota publicada; o SQL confere sua compatibilidade com o contexto.
  -- Esta comparação não gera URL de aquisição: o coletor usa somente rotas qualificadas.
  if p_contexto->>'bairro' is not null and not coalesce(
    p_aquisicao->>'bairro_rota_comprovada'='true'
    and p_contexto->>'portal'='chaves-na-mao'
    and p_aquisicao->>'url_universo' = ('https://www.chavesnamao.com.br/'
      || case p_contexto->>'tipo_recorte' when 'casa' then 'casas' else 'apartamentos' end
      || case p_contexto->>'finalidade' when 'locacao' then '-para-alugar/' else '-a-venda/' end
      || pg_catalog.lower(p_contexto->>'uf') || '-' || pg_catalog.replace(p_contexto->>'cidade',' ','-')
      || '/' || pg_catalog.replace(p_contexto->>'bairro',' ','-') || '/'),false) then
    valida:=false;
    if cobertura='completa' then cobertura:='desconhecida'; end if;
  end if;
  if cobertura='completa' and not valida then cobertura:='parcial'; end if;
  payload:=jsonb_build_object('contexto',p_contexto,'aquisicao',p_aquisicao,'anuncios',lista,'base_digest',pg_catalog.md5(p_anuncios_base::text));
  insert into public.radar_universos(portal,finalidade,uf,cidade,tipo_recorte,anunciante_recorte,versao_semantica,bairro)
    values(p_contexto->>'portal',p_contexto->>'finalidade',p_contexto->>'uf',p_contexto->>'cidade',p_contexto->>'tipo_recorte','todos',2,p_contexto->>'bairro')
    on conflict do nothing;
  select * into strict u from public.radar_universos where portal=p_contexto->>'portal' and finalidade=p_contexto->>'finalidade'
    and uf=p_contexto->>'uf' and cidade=p_contexto->>'cidade' and tipo_recorte=p_contexto->>'tipo_recorte'
    and anunciante_recorte='todos' and versao_semantica=2
    and bairro is not distinct from (p_contexto->>'bairro') for update;
  -- Novo contrato de cobertura não reutiliza baseline amostral das primitivas A/B.
  anterior:=exists(select 1 from public.radar_varreduras base where base.id=u.baseline_varredura_id
    and base.status='success' and base.cobertura='universo_comprovado' and base.codigo_resultado='cobertura_integral'
    and base.payload_coleta->'contexto'=p_contexto);
  if u.baseline_varredura_id is not null and not anterior then raise exception 'Baseline incompatível com o contrato de cobertura'; end if;
  select * into v from public.radar_varreduras where universo_id=u.id and chave_idempotencia=p_aquisicao->>'id';
  if found then
    if v.payload_coleta is distinct from payload or v.status='running' then raise exception 'Retry divergente ou execução incompleta'; end if;
    repetida:=true;
  else
    insert into public.radar_varreduras(universo_id,chave_idempotencia,iniciada_em,status,iniciador,cobertura,payload_coleta)
      values(u.id,p_aquisicao->>'id',observada,'running',p_origem,'desconhecida',payload) returning * into v;
    for item in select value from jsonb_array_elements(lista) loop
      if item->>'idExterno' is null or item->>'idExterno' !~ '^[0-9]{6,}$'
        or item->>'portal' is distinct from u.portal or item->>'finalidade' is distinct from u.finalidade
        or (case when radar_integridade.chave(item->>'tipoDeclarado')='sobrado' then 'casa' else item->>'tipoDeclarado' end) is distinct from u.tipo_recorte
        or item->>'estado' is distinct from u.uf or radar_integridade.chave(item->>'cidade') is distinct from u.cidade
        or item->>'url' !~ '^https://' then raise exception 'Oferta não qualificada'; end if;
      observada_oferta:=observada;
      if jsonb_typeof(p_aquisicao->'paginas')='array' then
        select coalesce(min((pagina->>'em')::timestamptz),observada) into observada_oferta
          from jsonb_array_elements(p_aquisicao->'paginas') pagina
          where pagina->>'confiavel'='true' and (pagina->'ids') ? (item->>'idExterno');
        if not pg_catalog.isfinite(observada_oferta) or observada_oferta<observada or observada_oferta>agora then
          raise exception 'Instante da página inválido';
        end if;
      end if;
      -- Allowlist de fatos objetivos. Nunca copiar payload privado ou HTML para o global.
      select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into dados from jsonb_each(item)
        where key=any(array['idExterno','portal','finalidade','tipo','tipoDeclarado','titulo','preco','cidade','estado','bairro','regiao','endereco','publicadoEm','imagem','url','areaM2','quartos','banheiros','vagas','anunciante']);
      insert into public.radar_anuncios_globais(portal,finalidade,id_externo,url_canonica,primeira_varredura_id,primeiro_visto_em,ultimo_visto_em,dados_objetivos)
        values(u.portal,u.finalidade,item->>'idExterno',item->>'url',v.id,observada_oferta,observada_oferta,dados)
        on conflict on constraint radar_anuncios_globais_oferta_key do update set
          url_canonica=case when excluded.ultimo_visto_em>=radar_anuncios_globais.ultimo_visto_em then excluded.url_canonica else radar_anuncios_globais.url_canonica end,
          dados_objetivos=case when excluded.ultimo_visto_em>=radar_anuncios_globais.ultimo_visto_em then excluded.dados_objetivos else radar_anuncios_globais.dados_objetivos end,
          ultimo_visto_em=greatest(radar_anuncios_globais.ultimo_visto_em,excluded.ultimo_visto_em)
        returning * into a;
      perform radar_integridade.registrar_presenca(v.id,a.id,observada_oferta,(dados->>'preco')::numeric,u.tipo_recorte,u.uf,u.cidade,item->>'url',dados);
    end loop;
    perform radar_integridade.finalizar_varredura(v.id,case when valida then 'success' else 'partial' end,agora,
      p_aquisicao->>'id',observada,p_aquisicao->>'origem','radar-cobertura-v1',case when valida then 'universo_comprovado' else 'desconhecida' end,
      case when valida then 'cobertura_integral' else 'cobertura_insuficiente' end,bruta,n,(p_aquisicao->>'paginas_lidas')::integer,(p_aquisicao->>'paginas_planejadas')::integer);
    if valida and not anterior then perform radar_integridade.formar_baseline(u.id,v.id); end if;
  end if;
  -- Ordem de locks: universo, ofertas por ID, assinaturas por UUID. Nenhuma ação privada é lida de outra assinatura.
  for b in select * from public.radar_buscas where ativo and radar_integridade.busca_no_contexto(filtros,p_contexto) order by id for update loop
    if b.universo_id is not null and b.universo_id<>u.id then
      -- Uma mudança servidora de contexto não transporta certificados privados do universo anterior.
      update public.radar_anuncios set novidade_varredura_id=null where busca_id=b.id and user_id=b.user_id;
    end if;
    for item in select value from jsonb_array_elements(lista) loop
      select * into strict a from public.radar_anuncios_globais where portal=u.portal and finalidade=u.finalidade and id_externo=item->>'idExterno';
      -- Distribui o snapshot desta aquisição, mesmo se o global já recebeu observação posterior.
      select dados_objetivos,observado_em into strict dados,observada_oferta from public.radar_presencas where varredura_id=v.id and anuncio_global_id=a.id;
      if not radar_integridade.atende_busca(item,b.filtros,observada_oferta) then continue; end if;
      novo:=not repetida and valida and anterior and a.primeira_varredura_id=v.id
        and b.universo_id=u.id and b.comparacao_desde_varredura_id is not null
        and observada_oferta>b.comparacao_desde_em and observada_oferta>u.baseline_concluido_em;
      id_inserido:=null;
      insert into public.radar_anuncios(user_id,busca_id,portal,id_externo,url,dados,visto,anuncio_global_id,novidade_varredura_id,cobertura_coleta)
        values(b.user_id,b.id,u.portal,a.id_externo,item->>'url',dados,false,a.id,case when novo then v.id else null end,cobertura)
        on conflict(busca_id,portal,id_externo) do nothing returning id into id_inserido;
      if id_inserido is null then
        -- Associa apenas uma observação atual; não importa nem promove o histórico legado.
        update public.radar_anuncios set anuncio_global_id=a.id where busca_id=b.id and user_id=b.user_id
          and portal=u.portal and id_externo=a.id_externo and anuncio_global_id is null;
      elsif novo and b.id=p_busca_id and b.user_id=p_user_id then
        inseridos:=inseridos+1;
        retorno:=retorno || (select jsonb_agg(to_jsonb(r)) from public.radar_anuncios r where r.id=id_inserido and r.user_id=p_user_id);
      end if;
    end loop;
    update public.radar_buscas set universo_id=u.id,
      comparacao_desde_varredura_id=case when universo_id is distinct from u.id then case when valida then v.id end
        when valida and comparacao_desde_varredura_id is null then v.id else comparacao_desde_varredura_id end,
      comparacao_desde_em=case when universo_id is distinct from u.id then case when valida then agora end
        when valida and comparacao_desde_em is null then agora else comparacao_desde_em end
      where id=b.id and user_id=b.user_id;
  end loop;
  select * into strict b from public.radar_buscas where id=p_busca_id and user_id=p_user_id;
  for item in select value from jsonb_array_elements(p_anuncios_base) loop
    if item->>'portal' is distinct from u.portal or item->>'finalidade' is distinct from u.finalidade
      or radar_integridade.chave(item->>'cidade') is distinct from u.cidade or pg_catalog.upper(item->>'estado') is distinct from u.uf
      or nullif(item->>'idExterno','') is null or item->>'url' is null or item->>'url' !~ '^https://'
      then raise exception 'Anúncio privado incompatível'; end if;
    if not radar_integridade.atende_busca(item,b.filtros,observada) then continue; end if;
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into dados from jsonb_each(item)
      where key=any(array['idExterno','portal','finalidade','tipo','tipoDeclarado','titulo','preco','cidade','estado','bairro','regiao','endereco','publicadoEm','imagem','url','areaM2','quartos','banheiros','vagas','anunciante']);
    insert into public.radar_anuncios(user_id,busca_id,portal,id_externo,url,dados,visto,cobertura_coleta)
      values(p_user_id,p_busca_id,u.portal,item->>'idExterno',item->>'url',dados,false,
        case when exists(select 1 from jsonb_array_elements(lista) x where x->>'idExterno'=item->>'idExterno') then cobertura else 'desconhecida' end)
      on conflict(busca_id,portal,id_externo) do nothing;
  end loop;
  update public.radar_buscas set ultimo_check=agora,ultimo_check_origem=p_origem,
    ultimo_check_automatico=case when p_origem='cron' then agora else ultimo_check_automatico end
    where id=p_busca_id and user_id=p_user_id;
  return jsonb_build_object('novos',inseridos,'anuncios',retorno,'varreduraId',v.id,
    'cobertura',case when valida then 'completa' else cobertura end,'baselineFormada',valida and not anterior,
    'anunciosColetados',(select coalesce(jsonb_agg(to_jsonb(r) order by r.id),'[]'::jsonb) from public.radar_anuncios r
      where r.busca_id=p_busca_id and r.user_id=p_user_id and r.portal=u.portal and (exists(select 1 from jsonb_array_elements(lista) x where x->>'idExterno'=r.id_externo)
        or exists(select 1 from jsonb_array_elements(p_anuncios_base) x where x->>'idExterno'=r.id_externo))));
end;
$$;
-- END RADAR CHAVES POPULACAO QUALIFICADA

-- ============================================================
-- IMÓVEIS — POSSÍVEIS NÚMEROS NA PROSPECÇÃO (20261128134820)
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

  select v.contato_id into v_contato_id
    from public.imoveis_contatos v
   where v.imovel_id = p_imovel_id
     and v.user_id = v_user_id
     and v.encerrado_em is null
   order by v.principal desc, (v.papel = 'proprietario') desc, v.vinculado_em asc, v.id
   limit 1;

  select t.contato_id into v_outro_contato
    from public.contatos_telefones t
   where t.user_id = v_user_id
     and t.telefone_canonico = v_novo_canonico
     and t.desativado_em is null
   limit 1;

  if v_contato_id is null then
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


-- ============================================================
-- ARQUIVAMENTO DE LEADS NÃO ANGARIADOS (`imoveis.arquivado`)
-- Espelho de supabase/migrations/20261130120000_imoveis_arquivado.sql.
-- ============================================================
alter table public.imoveis add column if not exists arquivado boolean not null default false;
alter table public.imoveis add column if not exists arquivado_em date;

alter table public.imoveis drop constraint if exists imoveis_arquivado_coerente_check;
alter table public.imoveis
  add constraint imoveis_arquivado_coerente_check
  check (arquivado or arquivado_em is null);

alter table public.imoveis drop constraint if exists imoveis_retirado_arquivado_exclusivos_check;
alter table public.imoveis
  add constraint imoveis_retirado_arquivado_exclusivos_check
  check (not (coalesce(retirado, false) and arquivado));

create index if not exists idx_imoveis_user_arquivado
  on public.imoveis (user_id)
  where arquivado = true;

create or replace function private.preencher_dados_arquivamento_imovel()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.arquivado and not new.arquivado then
    new.arquivado_em := null;
    return new;
  end if;

  if tg_op = 'UPDATE' and new.arquivado and not old.arquivado and new.arquivado_em is null then
    new.arquivado_em := (now() at time zone 'America/Sao_Paulo')::date;
  end if;

  return new;
end;
$$;
revoke all on function private.preencher_dados_arquivamento_imovel() from public, anon, authenticated;

drop trigger if exists trg_arquivamento_imovel on public.imoveis;
create trigger trg_arquivamento_imovel
  before insert or update of arquivado, arquivado_em
  on public.imoveis
  for each row execute function private.preencher_dados_arquivamento_imovel();

do $$
begin
  if exists (
    select 1
      from pg_catalog.pg_constraint
     where conname = 'assistente_acoes_action_type_check'
       and conrelid = 'public.assistente_acoes'::regclass
       and pg_catalog.pg_get_constraintdef(oid) not like '%arquivar_leads_em_lote%'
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
        'arquivar_leads_em_lote',
        'registrar_tentativa', 'criar_followup', 'reagendar_followup',
        'concluir_followup', 'concluir_followups_por_resposta'
      ));
  end if;
end $$;

create or replace function private.imovel_elegivel_status_sem_resposta(p_imovel public.imoveis)
returns boolean
language sql
stable
set search_path = ''
as $$
  select
    p_imovel.status = 'Novo contato'
    and not coalesce(p_imovel.retirado, false)
    and not coalesce(p_imovel.arquivado, false)
    and not coalesce(p_imovel.pre_cadastro, false)
    and jsonb_typeof(coalesce(p_imovel.tentativas, '[]'::jsonb)) = 'array'
    and jsonb_array_length(coalesce(p_imovel.tentativas, '[]'::jsonb)) >= 3
    and not exists (
      select 1
        from jsonb_array_elements(coalesce(p_imovel.tentativas, '[]'::jsonb)) tentativa
       where tentativa->>'resultado' in ('respondeu', 'vai-retornar', 'agendou', 'recusou', 'outro-contato')
    )
    and not exists (
      select 1
        from jsonb_array_elements(coalesce(p_imovel.notas, '[]'::jsonb)) nota
       where (
         coalesce(nota->>'id', '') like 'wa:%'
         and coalesce(nota->>'id', '') not like '%:encerrado'
         and regexp_replace(lower(coalesce(nota->>'tipo', '')), '[[:space:]_.-]', '', 'g')
             not in ('reaction', 'reactionmessage')
       ) or (
         nota->>'origem' = 'importacao-evolution'
         and nota->>'direcao' = 'recebida'
         and coalesce(nota->>'id', '') like 'wa-contexto-recebida:%'
       )
    );
$$;
revoke all on function private.imovel_elegivel_status_sem_resposta(public.imoveis) from public, anon, authenticated;

create or replace function private.imovel_elegivel_arquivamento(p_imovel public.imoveis)
returns boolean
language sql
stable
set search_path = ''
as $$
  select
    not coalesce(p_imovel.arquivado, false)
    and not coalesce(p_imovel.retirado, false)
    and p_imovel.status not in ('Angariado', 'Autorização assinada', 'Publicado', 'Locado')
    and not exists (
      select 1
        from jsonb_array_elements(coalesce(p_imovel.status_history, '[]'::jsonb)) h
       where h->>'status' in ('Angariado', 'Autorização assinada', 'Publicado', 'Locado')
    );
$$;
revoke all on function private.imovel_elegivel_arquivamento(public.imoveis) from public, anon, authenticated;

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
      when 'registrar_tentativa' then 'Uma tentativa real será adicionada ao histórico do imóvel após confirmação.'
      when 'criar_followup' then 'Um follow-up interno será criado automaticamente na agenda.'
      when 'reagendar_followup' then 'A data do follow-up interno será atualizada automaticamente.'
      when 'concluir_followup' then 'O follow-up interno será marcado como concluído automaticamente.'
      when 'concluir_followups_por_resposta' then 'Follow-ups automáticos que aguardavam resposta serão concluídos.'
      else 'Será criado um compromisso real na agenda.'
    end,
    'entidade', case p_acao.action_type
      when 'alterar_status_sem_resposta_em_lote' then jsonb_build_object(
        'imoveis', p_acao.payload->'imoveis'
      )
      when 'arquivar_leads_em_lote' then jsonb_build_object(
        'imoveis', p_acao.payload->'imoveis'
      )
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
      when p_acao.action_type = 'alterar_status_sem_resposta_em_lote' then p_acao.result
      when p_acao.action_type = 'arquivar_leads_em_lote' then p_acao.result
      when p_acao.action_type = 'registrar_tentativa' then p_acao.result
      when p_acao.action_type = 'concluir_followups_por_resposta' then p_acao.result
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

create or replace function preparar_acao_assistente_arquivar_leads(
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
     and private.imovel_elegivel_arquivamento(i)
     and (
       p_imovel_ids is null
       or array_length(p_imovel_ids, 1) is null
       or i.id = any(p_imovel_ids)
     );

  if v_quantidade = 0 then
    return jsonb_build_object(
      'ok', false,
      'codigo', 'sem_elegiveis',
      'erro', 'Não encontrei leads não angariados elegíveis para arquivamento. Imóveis angariados, publicados, locados ou retirados permanecem intactos.'
    );
  end if;

  insert into public.assistente_acoes (
    user_id, sessao_id, action_type, status, payload, origin,
    autonomy_level, confirmation_required, reason_code, expires_at
  ) values (
    v_user,
    p_sessao_id,
    'arquivar_leads_em_lote',
    'ready_for_confirmation',
    jsonb_build_object(
      'quantidade', v_quantidade,
      'imoveis', v_imoveis
    ), 'assistente', 'high', true, 'arquivamento_leads_solicitado_usuario',
    now() + interval '15 minutes'
  ) returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function preparar_acao_assistente_arquivar_leads(uuid, uuid[]) from public, anon;
grant execute on function preparar_acao_assistente_arquivar_leads(uuid, uuid[]) to authenticated;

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
      select value
        from jsonb_array_elements(v_acao.payload->'imoveis')
       order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');

      select * into v_imovel
        from public.imoveis i
       where i.id = v_imovel_id and i.user_id = v_user
       for update;

      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel_id,
          'codigo', v_codigo,
          'motivo', 'imovel_indisponivel'
        ));
      elsif v_imovel.status is distinct from v_item->>'statusPreparado' then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo),
          'motivo', 'status_alterado'
        ));
      elsif not private.imovel_elegivel_status_sem_resposta(v_imovel) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo),
          'motivo', 'nao_elegivel'
        ));
      else
        update public.imoveis
           set status = 'Sem resposta'
         where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)
        ));
      end if;
    end loop;
    perform pg_catalog.set_config('angario.status_history_source', '', true);

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object(
             'alterados', v_alterados,
             'ignorados', v_ignorados,
             'totalAlterados', jsonb_array_length(v_alterados),
             'totalIgnorados', jsonb_array_length(v_ignorados)
           ),
           error_code = null,
           executed_at = now(),
           confirmed_by = v_user,
           confirmed_at = now(),
           updated_at = now()
     where id = v_acao.id
     returning * into v_acao;

    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  if v_acao.action_type = 'arquivar_leads_em_lote' then
    if jsonb_typeof(v_acao.payload->'imoveis') is distinct from 'array' then
      update public.assistente_acoes
         set status = 'failed', error_code = 'payload_invalido', updated_at = now()
       where id = v_acao.id
       returning * into v_acao;
      return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
    end if;

    for v_item in
      select value
        from jsonb_array_elements(v_acao.payload->'imoveis')
       order by value->>'id'
    loop
      v_imovel_id := (v_item->>'id')::uuid;
      v_codigo := coalesce(nullif(v_item->>'codigo', ''), 'Sem código');

      select * into v_imovel
        from public.imoveis i
       where i.id = v_imovel_id and i.user_id = v_user
       for update;

      if not found then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel_id,
          'codigo', v_codigo,
          'motivo', 'imovel_indisponivel'
        ));
      elsif not private.imovel_elegivel_arquivamento(v_imovel) then
        v_ignorados := v_ignorados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo),
          'motivo', 'nao_elegivel'
        ));
      else
        update public.imoveis
           set arquivado = true
         where id = v_imovel.id and user_id = v_user;
        v_alterados := v_alterados || jsonb_build_array(jsonb_build_object(
          'id', v_imovel.id,
          'codigo', coalesce(nullif(trim(v_imovel.codigo), ''), v_codigo)
        ));
      end if;
    end loop;

    update public.assistente_acoes
       set status = 'succeeded',
           result = jsonb_build_object(
             'arquivados', v_alterados,
             'ignorados', v_ignorados,
             'totalArquivados', jsonb_array_length(v_alterados),
             'totalIgnorados', jsonb_array_length(v_ignorados)
           ),
           error_code = null,
           executed_at = now(),
           confirmed_by = v_user,
           confirmed_at = now(),
           updated_at = now()
     where id = v_acao.id
     returning * into v_acao;

    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  v_imovel_id := nullif(v_acao.payload->>'imovelId', '')::uuid;
  v_agenda_id := (v_acao.payload->>'agendaId')::uuid;
  if v_imovel_id is not null and not exists (
    select 1 from public.imoveis i
     where i.id = v_imovel_id and i.user_id = v_user
  ) then
    update public.assistente_acoes
       set status = 'failed', error_code = 'imovel_indisponivel', updated_at = now()
     where id = v_acao.id
     returning * into v_acao;
    return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
  end if;

  perform pg_catalog.set_config('angario.agenda_source', 'assistente', true);
  perform pg_catalog.set_config('angario.agenda_reason', v_acao.reason_code, true);
  perform pg_catalog.set_config('angario.agenda_action_id', v_acao.id::text, true);
  insert into public.agenda (
    id, user_id, title, type, date, hora, imovel_id, notes, done,
    is_verificacao_disponibilidade
  ) values (
    v_agenda_id,
    v_user,
    v_acao.payload->>'title',
    v_acao.payload->>'type',
    (v_acao.payload->>'date')::date,
    v_acao.payload->>'hora',
    v_imovel_id,
    v_acao.payload->>'notes',
    false,
    false
  );
  perform pg_catalog.set_config('angario.agenda_source', '', true);
  perform pg_catalog.set_config('angario.agenda_reason', '', true);
  perform pg_catalog.set_config('angario.agenda_action_id', '', true);

  update public.assistente_acoes
     set status = 'succeeded',
         result = jsonb_build_object('agendaId', v_agenda_id),
         error_code = null,
         executed_at = now(),
         confirmed_by = v_user,
         confirmed_at = now(),
         updated_at = now()
   where id = v_acao.id
   returning * into v_acao;

  return jsonb_build_object('ok', true, 'acao', private.assistente_acao_json(v_acao));
end;
$$;
revoke all on function confirmar_acao_assistente(uuid, uuid) from public, anon;
grant execute on function confirmar_acao_assistente(uuid, uuid) to authenticated;


-- ============================================================
-- ENCERRAMENTO AUTOMÁTICO DE COMPROMISSOS NA AGENDA AO SAIR IMÓVEL
-- Espelho de supabase/migrations/20261201120000_agenda_encerrar_ao_sair_imovel.sql.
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
