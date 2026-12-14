-- =============================================================================
-- Axis — Central de Atendimento (v2 do espelho WhatsApp -> CRM da Dra. Joice)
-- Data: 2026-12-14 | Projeto Supabase: phjhedoavxicpsvuxmls (schema joice)
-- Aditiva: nova RPC de leitura para a tela "Atendimento" do CRM (lista de
-- conversas estilo Central de Atendimento). Nao altera tabelas nem as RPCs
-- da v1 (joice_wa_mirror_ingest / joice_wa_conversation / joice_wa_board_flags).
-- Padrao de autenticacao do painel: joice._auth(p_token), como nas demais.
-- =============================================================================

-- Lista de conversas do WhatsApp para a Central de Atendimento:
-- lead vinculado (nome/telefone/etapa), previa + direcao da ultima mensagem,
-- total de mensagens, status, intervencao humana e pedido de agendamento.
-- Ordenada pela ultima mensagem (mais recente primeiro).
create or replace function public.joice_wa_inbox(p_token text)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare u joice.users;
begin u := joice._auth(p_token);
  return (select coalesce(json_agg(x order by x.last_message_at desc nulls last), '[]')
    from (
      select c.id as conversation_id,
             c.lead_id,
             c.phone,
             c.push_name,
             l.parent_name as lead_name,
             l.status as lead_status,
             c.status,
             c.needs_human,
             c.human_reason,
             c.summary,
             (c.appointment_request is not null) as has_appointment_request,
             c.appointment_request,
             c.first_seen_at,
             c.last_message_at,
             (select count(*) from joice.wa_messages m
               where m.conversation_id = c.id) as msg_count,
             (select m.body from joice.wa_messages m
               where m.conversation_id = c.id
               order by m.ts desc limit 1) as last_body,
             (select m.direction from joice.wa_messages m
               where m.conversation_id = c.id
               order by m.ts desc limit 1) as last_direction
        from joice.wa_conversations c
        left join joice.leads l on l.id = c.lead_id
    ) x);
end $function$;
