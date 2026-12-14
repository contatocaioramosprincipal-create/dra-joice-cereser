-- =============================================================================
-- Axis — Espelho WhatsApp -> CRM da Dra. Joice (lado receptor, schema joice)
-- Data: 2026-12-14 | Projeto Supabase: phjhedoavxicpsvuxmls
-- Aditiva: nao altera tabelas/RPCs existentes. Padroes reaproveitados:
--   - autenticacao de robo: joice.robot_keys (sha256 hex da chave), como em
--     public.joice_ext_sync — a linha 'axis-whatsapp-mirror' e inserida na
--     APLICACAO (hash gerado a partir do cofre, nunca versionado neste arquivo;
--     substitua __MIRROR_KEY_HASH__ ao aplicar manualmente).
--   - autenticacao do painel: joice._auth(p_token), como nas demais RPCs.
-- Contrato: axis/evolution-clientes/bridge/ESPELHO-CRM.md (schemaVersion 1)
-- =============================================================================

create table if not exists joice.wa_conversations (
  id                 uuid primary key default gen_random_uuid(),
  instance           text not null,
  remote_jid         text not null,
  phone              text not null,
  lead_id            uuid references joice.leads(id),
  push_name          text,
  status             text not null default 'open',
  summary            text,
  needs_human        boolean not null default false,
  human_reason       text,
  appointment_request jsonb,
  first_seen_at      timestamptz not null default now(),
  last_message_at    timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (instance, remote_jid)
);

create table if not exists joice.wa_messages (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references joice.wa_conversations(id) on delete cascade,
  idempotency_key text not null unique,
  message_id      text,
  direction       text not null check (direction in ('in','out')),
  body            text,
  ts              timestamptz not null default now(),
  created_at      timestamptz not null default now()
);
create index if not exists wa_messages_conv_ts on joice.wa_messages (conversation_id, ts);

alter table joice.wa_conversations enable row level security;
alter table joice.wa_messages enable row level security;
-- Sem policies: anon/authenticated nao leem direto. Acesso so via RPCs
-- SECURITY DEFINER abaixo (padrao das demais tabelas do schema joice).

-- -----------------------------------------------------------------------------
-- Ingestao (server-to-server). Valida a chave contra joice.robot_keys
-- restrita ao nome 'axis-whatsapp-mirror'.
-- -----------------------------------------------------------------------------
create or replace function public.joice_wa_mirror_ingest(p_key text, p jsonb)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare
  v_phone text;
  v_conv joice.wa_conversations;
  v_lead joice.leads;
  v_appt jsonb;
  v_inserted int := 0;
  v_human_reason text;
  v_summary text;
  v_event text;
  t text;
begin
  if not exists(select 1 from joice.robot_keys
                where active and name = 'axis-whatsapp-mirror'
                  and key_hash = encode(sha256(convert_to(coalesce(p_key,''),'UTF8')),'hex')) then
    raise exception 'chave_invalida';
  end if;
  if p is null or coalesce(p->>'eventType','') not in ('conversation.upsert','message.received','message.sent') then
    raise exception 'invalido';
  end if;
  v_phone := regexp_replace(coalesce(p->>'phone',''), '\D', '', 'g');
  if length(v_phone) < 10 or length(v_phone) > 15 then raise exception 'telefone_invalido'; end if;
  v_appt := case when jsonb_typeof(p->'appointmentRequest') = 'object' then p->'appointmentRequest' else null end;

  -- Conversa: upsert por (instance, remoteJid)
  insert into joice.wa_conversations(instance, remote_jid, phone, push_name, status, appointment_request, last_message_at)
  values (coalesce(nullif(p->>'instance',''), 'axis-joice'),
          coalesce(nullif(p->>'remoteJid',''), v_phone || '@s.whatsapp.net'),
          v_phone,
          left(nullif(p->>'pushName',''), 120),
          coalesce(nullif(p->>'conversationStatus',''), 'open'),
          v_appt,
          (p->>'timestamp')::timestamptz)
  on conflict (instance, remote_jid) do update
    set phone = excluded.phone,
        push_name = coalesce(excluded.push_name, joice.wa_conversations.push_name),
        status = excluded.status,
        appointment_request = coalesce(excluded.appointment_request, joice.wa_conversations.appointment_request),
        last_message_at = greatest(coalesce(joice.wa_conversations.last_message_at, excluded.last_message_at), excluded.last_message_at),
        updated_at = now()
  returning * into v_conv;

  -- Lead: reaproveita por telefone; cria se nao existir (contato iniciado
  -- pelo responsavel no WhatsApp da clinica).
  select * into v_lead from joice.leads
   where phone = v_phone and not archived order by created_at desc limit 1;
  if v_lead.id is null then
    insert into joice.leads(kind, parent_name, phone, child_name, child_age, reason, prefer, source, consent, status)
    values ('agendamento',
            left(coalesce(v_appt->>'guardianName', p->>'pushName', 'Contato WhatsApp'), 80),
            v_phone,
            left(nullif(v_appt->>'childName',''), 80),
            left(nullif(v_appt->>'childAge',''), 40),
            left(nullif(v_appt->>'reason',''), 120),
            left(nullif(v_appt->>'preferredPeriod',''), 160),
            'whatsapp', true, 'novo')
    returning * into v_lead;
    insert into joice.lead_events(lead_id, kind, text, by_name)
    values (v_lead.id, 'criado', 'Chegou pelo WhatsApp da clínica', 'WhatsApp');
  else
    update joice.leads set
      parent_name = case when (parent_name is null or parent_name = '') and v_appt->>'guardianName' is not null
                         then left(v_appt->>'guardianName', 80) else parent_name end,
      child_name  = coalesce(nullif(child_name,''),  left(nullif(v_appt->>'childName',''), 80)),
      child_age   = coalesce(nullif(child_age,''),   left(nullif(v_appt->>'childAge',''), 40)),
      reason      = coalesce(nullif(reason,''),      left(nullif(v_appt->>'reason',''), 120)),
      prefer      = coalesce(nullif(prefer,''),      left(nullif(v_appt->>'preferredPeriod',''), 160)),
      status      = case when coalesce(p->>'conversationStatus','') = 'appointment_requested' and status = 'novo'
                         then 'contatado' else status end,
      updated_at  = now()
    where id = v_lead.id;
  end if;
  if v_conv.lead_id is distinct from v_lead.id then
    update joice.wa_conversations set lead_id = v_lead.id, updated_at = now() where id = v_conv.id;
  end if;

  -- Mensagem: append idempotente
  if (p->>'eventType') in ('message.received','message.sent') then
    insert into joice.wa_messages(conversation_id, idempotency_key, message_id, direction, body, ts)
    values (v_conv.id,
            left(coalesce(nullif(p->>'idempotencyKey',''),
                   (p->>'instance') || ':' || coalesce(p->>'messageId','')), 200),
            nullif(p->>'messageId',''),
            case when (p->>'direction') = 'out' then 'out' else 'in' end,
            left(p->>'text', 4000),
            coalesce((p->>'timestamp')::timestamptz, now()))
    on conflict (idempotency_key) do nothing;
    get diagnostics v_inserted = row_count;
  end if;

  -- Intervencao humana: regras deterministicas sobre mensagens de entrada
  if (p->>'direction') = 'in' and nullif(p->>'text','') is not null then
    t := ' ' || lower(p->>'text') || ' ';
    v_human_reason := case
      when t ~ '(falar|conversar) com (um |uma )?(humano|atendente|pessoa|secretaria|secretária)|atendente|humano' then 'Pediu falar com uma pessoa'
      when t ~ 'reclama|absurdo|péssimo|pessimo|horrível|horrivel|processo|advogado' then 'Reclamação'
      when t ~ 'pronto-socorro|pronto socorro|emergência|emergencia|urgência|urgencia|convuls|desmaio|falta de ar|sangrando' then 'Possível urgência relatada'
      when t ~ 'pix|boleto|pagamento|pagar|preço|preco|valor da consulta|quanto custa|quanto é|quanto e ' then 'Tema financeiro'
      else null end;
    if v_human_reason is not null and not v_conv.needs_human then
      update joice.wa_conversations set needs_human = true, human_reason = v_human_reason, updated_at = now()
       where id = v_conv.id;
      insert into joice.lead_events(lead_id, kind, text, by_name)
      values (v_lead.id, 'whatsapp', 'Precisa de intervenção humana: ' || v_human_reason, 'WhatsApp');
    end if;
  end if;

  -- Resumo deterministico + eventos de marco (agendamento)
  select 'WhatsApp: ' ||
         coalesce('motivo ' || (appointment_request->>'reason'), 'conversa em andamento') ||
         coalesce(' · criança ' || (appointment_request->>'childName'), '') ||
         coalesce(' (' || (appointment_request->>'childAge') || ')', '') ||
         coalesce(' · prefere ' || (appointment_request->>'preferredPeriod'), '') ||
         ' · ' || (select count(*) from joice.wa_messages m where m.conversation_id = joice.wa_conversations.id) || ' mensagens'
    into v_summary
    from joice.wa_conversations where id = v_conv.id;
  update joice.wa_conversations set summary = v_summary, updated_at = now() where id = v_conv.id;

  if v_appt is not null and (p->>'conversationStatus') = 'appointment_requested'
     and not exists (select 1 from joice.lead_events e where e.lead_id = v_lead.id
                     and e.kind = 'whatsapp' and e.text like 'Solicitou agendamento pelo WhatsApp%') then
    v_event := 'Solicitou agendamento pelo WhatsApp' ||
               coalesce(': ' || (v_appt->>'reason'), '') ||
               coalesce(' · prefere ' || (v_appt->>'preferredPeriod'), '');
    insert into joice.lead_events(lead_id, kind, text, by_name) values (v_lead.id, 'whatsapp', v_event, 'WhatsApp');
  end if;

  return json_build_object('ok', true,
    'conversation_id', v_conv.id,
    'lead_id', v_lead.id,
    'inserted', v_inserted,
    'deduplicated', ((p->>'eventType') in ('message.received','message.sent') and v_inserted = 0));
end $function$;

-- -----------------------------------------------------------------------------
-- Leitura para o painel (gaveta do lead): conversa + mensagens
-- -----------------------------------------------------------------------------
create or replace function public.joice_wa_conversation(p_token text, p_lead_id uuid)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare u joice.users;
begin u := joice._auth(p_token);
  return (select json_build_object(
    'conversation', json_build_object(
      'id', c.id, 'phone', c.phone, 'push_name', c.push_name, 'status', c.status,
      'summary', c.summary, 'needs_human', c.needs_human, 'human_reason', c.human_reason,
      'appointment_request', c.appointment_request,
      'first_seen_at', c.first_seen_at, 'last_message_at', c.last_message_at),
    'messages', (select coalesce(json_agg(m order by m.ts asc), '[]')
                   from (select direction, body, ts from joice.wa_messages
                          where conversation_id = c.id order by ts asc limit 500) m))
    from joice.wa_conversations c where c.lead_id = p_lead_id
    order by c.last_message_at desc nulls last limit 1);
end $function$;

-- Flags para os cards do board (badge de WhatsApp / intervencao)
create or replace function public.joice_wa_board_flags(p_token text)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare u joice.users;
begin u := joice._auth(p_token);
  return (select coalesce(json_agg(x), '[]') from (
    select lead_id, status, needs_human, human_reason, last_message_at
      from joice.wa_conversations where lead_id is not null) x);
end $function$;

-- Chave do espelho (hash sha256; o valor bruto fica so no cofre do emissor).
-- Ao aplicar manualmente, substitua __MIRROR_KEY_HASH__ pelo hash real.
insert into joice.robot_keys(key_hash, name, active)
values ('__MIRROR_KEY_HASH__', 'axis-whatsapp-mirror', true)
on conflict (key_hash) do nothing;
