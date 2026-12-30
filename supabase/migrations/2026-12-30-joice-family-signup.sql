-- Auto-cadastro da família no app (funil de captação) — 30/12/2026
-- Ordem do Caio: "é pra ser o acesso normal, com opção de criar login...
-- esse aplicativo qualquer família com link deve conseguir baixar...
-- faz parte do funil de captação".
-- Segue o mesmo padrão das RPCs joice_family_* existentes:
-- SECURITY DEFINER, search_path joice/public/extensions, código com
-- hash bcrypt (pgcrypto), sessão de 180 dias em family_sessions.
-- Regras:
--  - exige consentimento (mesma trava do joice_lead_create);
--  - se o WhatsApp já tem acesso (family_access), recusa: acesso_ja_existe
--    (ninguém sobrescreve o código de uma família existente pelo link);
--  - se já existe lead com o WhatsApp (sem acesso), vincula o acesso a
--    esse lead — sem duplicar lead;
--  - se não existe lead, cria um novo (kind='app', source='app',
--    status='novo') com evento no histórico — é o lead do funil;
--  - limites anti-abuso espelhando o joice_lead_create (20/min global).
CREATE OR REPLACE FUNCTION public.joice_family_signup(p_name text, p_phone text, p_code text, p_consent boolean)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'joice', 'public', 'extensions'
AS $function$
declare ph text; lid uuid; l joice.leads; t text; recent int; novo_lead boolean := false;
begin
  if coalesce(p_consent, false) is not true then raise exception 'consentimento'; end if;
  ph := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if length(ph) > 11 and left(ph, 2) = '55' then ph := substr(ph, 3); end if;
  if length(ph) < 10 or length(ph) > 11 then raise exception 'telefone_invalido'; end if;
  if length(trim(coalesce(p_name, ''))) < 5
     or (select count(*) from regexp_split_to_table(trim(p_name), '\s+')) < 2 then
    raise exception 'nome_invalido';
  end if;
  if coalesce(p_code, '') !~ '^\d{6}$' then raise exception 'codigo_invalido'; end if;

  -- já tem acesso com este WhatsApp? não sobrescreve nunca
  select fa2.lead_id into lid
    from joice.family_access fa2
    join joice.leads l2 on l2.id = fa2.lead_id
   where regexp_replace(l2.phone, '^55(?=\d{10,11}$)', '') = ph
   limit 1;
  if lid is not null then raise exception 'acesso_ja_existe'; end if;

  -- lead existente com este WhatsApp (o mais recente, não arquivado)
  select id into lid
    from joice.leads
   where regexp_replace(phone, '^55(?=\d{10,11}$)', '') = ph
     and not archived
   order by created_at desc
   limit 1;

  if lid is null then
    select count(*) into recent from joice.leads where created_at > now() - interval '1 minute';
    if recent >= 20 then raise exception 'muitos_pedidos'; end if;
    insert into joice.leads(kind, parent_name, phone, source, consent, status)
    values ('app', left(trim(p_name), 80), ph, 'app', true, 'novo')
    returning id into lid;
    novo_lead := true;
    insert into joice.lead_events(lead_id, kind, text, by_name)
    values (lid, 'criado', 'Criou conta no app da família pelo link (auto-cadastro)', 'App da família');
  else
    insert into joice.lead_events(lead_id, kind, text, by_name)
    values (lid, 'app', 'Ativou o acesso ao app da família pelo link (auto-cadastro)', 'App da família');
  end if;

  insert into joice.family_access(lead_id, code_hash, invited_by)
  values (lid, extensions.crypt(p_code, extensions.gen_salt('bf', 8)), 'auto-cadastro');

  t := encode(extensions.gen_random_bytes(32), 'hex');
  insert into joice.family_sessions(token, lead_id, expires_at)
  values (t, lid, now() + interval '180 days');

  select * into l from joice.leads where id = lid;
  return json_build_object('token', t, 'name', l.parent_name, 'novo_lead', novo_lead);
end $function$;
