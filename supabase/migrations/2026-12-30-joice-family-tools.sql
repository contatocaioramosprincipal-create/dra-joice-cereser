-- Ferramentas da família no app Joice Care — 30/12/2026
-- Ordem do Caio: montar as 5 ferramentas (vacinas, diário do bebê,
-- guia de urgência, lembretes por idade, introdução alimentar).
-- Pré-requisito: a própria família adiciona o filho (nome + nascimento),
-- senão as ferramentas não servem pras famílias do auto-cadastro (funil).
-- Mesmo padrão das joice_family_*: SECURITY DEFINER, sessão via
-- joice._fauth(p_ftoken), dono conferido em joice.children.lead_id.
-- Tabelas novas (só dados lançados pela própria família):
--   joice.child_vaccines  — doses marcadas como aplicadas
--   joice.baby_log        — diário: mamada, sono, fralda, temperatura
--   joice.child_foods     — alimentos oferecidos + reação observada

create table if not exists joice.child_vaccines (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references joice.children(id) on delete cascade,
  vaccine_key text not null,
  dose_no int not null,
  applied_on date not null,
  created_at timestamptz not null default now(),
  unique (child_id, vaccine_key, dose_no)
);

create table if not exists joice.baby_log (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references joice.children(id) on delete cascade,
  kind text not null check (kind in ('mamada','sono','fralda','temperatura')),
  detail jsonb not null default '{}'::jsonb,
  happened_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists baby_log_child_time on joice.baby_log(child_id, happened_at desc);

create table if not exists joice.child_foods (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references joice.children(id) on delete cascade,
  food text not null,
  offered_on date not null default current_date,
  reaction text,
  created_at timestamptz not null default now()
);
create index if not exists child_foods_child on joice.child_foods(child_id, offered_on desc);

-- ---------- adicionar filho (a própria família) ----------
create or replace function public.joice_family_add_child(p_ftoken text, p_name text, p_birth_date date, p_sex text)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid; cid uuid; n int;
begin
  lid := joice._fauth(p_ftoken);
  if length(trim(coalesce(p_name,''))) < 2 then raise exception 'nome_invalido'; end if;
  if p_birth_date is null or p_birth_date > current_date or p_birth_date < current_date - interval '19 years' then
    raise exception 'nascimento_invalido';
  end if;
  if p_sex is not null and p_sex not in ('F','M') then raise exception 'sexo_invalido'; end if;
  select count(*) into n from joice.children where lead_id = lid;
  if n >= 8 then raise exception 'muitos_filhos'; end if;
  insert into joice.children(lead_id, name, birth_date, sex)
  values (lid, left(trim(p_name), 80), p_birth_date, p_sex)
  returning id into cid;
  return json_build_object('id', cid);
end $function$;

-- ---------- dados das ferramentas de um filho ----------
create or replace function public.joice_family_child_data(p_ftoken text, p_child uuid)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid;
begin
  lid := joice._fauth(p_ftoken);
  if not exists(select 1 from joice.children where id = p_child and lead_id = lid) then
    raise exception 'invalido';
  end if;
  return json_build_object(
    'vaccines', (select coalesce(json_agg(v order by v.applied_on), '[]')
                   from (select vaccine_key, dose_no, applied_on from joice.child_vaccines where child_id = p_child) v),
    'log', (select coalesce(json_agg(l order by l.happened_at desc), '[]')
              from (select id, kind, detail, happened_at from joice.baby_log where child_id = p_child order by happened_at desc limit 300) l),
    'foods', (select coalesce(json_agg(f order by f.offered_on desc), '[]')
                from (select id, food, offered_on, reaction from joice.child_foods where child_id = p_child order by offered_on desc limit 200) f)
  );
end $function$;

-- ---------- vacinas: marcar / desmarcar dose ----------
create or replace function public.joice_family_vaccine_set(p_ftoken text, p_child uuid, p_vaccine_key text, p_dose_no int, p_applied_on date)
 returns void
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid;
begin
  lid := joice._fauth(p_ftoken);
  if not exists(select 1 from joice.children where id = p_child and lead_id = lid) then
    raise exception 'invalido';
  end if;
  if p_applied_on is null then
    delete from joice.child_vaccines where child_id = p_child and vaccine_key = p_vaccine_key and dose_no = p_dose_no;
  else
    if p_applied_on > current_date then raise exception 'data_futura'; end if;
    insert into joice.child_vaccines(child_id, vaccine_key, dose_no, applied_on)
    values (p_child, left(p_vaccine_key, 40), p_dose_no, p_applied_on)
    on conflict (child_id, vaccine_key, dose_no) do update set applied_on = excluded.applied_on;
  end if;
end $function$;

-- ---------- diário do bebê: lançar / apagar ----------
create or replace function public.joice_family_log_add(p_ftoken text, p_child uuid, p_kind text, p_detail jsonb, p_at timestamptz)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid; nid uuid;
begin
  lid := joice._fauth(p_ftoken);
  if not exists(select 1 from joice.children where id = p_child and lead_id = lid) then
    raise exception 'invalido';
  end if;
  if p_kind not in ('mamada','sono','fralda','temperatura') then raise exception 'tipo_invalido'; end if;
  insert into joice.baby_log(child_id, kind, detail, happened_at)
  values (p_child, p_kind, coalesce(p_detail, '{}'::jsonb), coalesce(p_at, now()))
  returning id into nid;
  return json_build_object('id', nid);
end $function$;

create or replace function public.joice_family_log_del(p_ftoken text, p_log_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid;
begin
  lid := joice._fauth(p_ftoken);
  delete from joice.baby_log b using joice.children c
   where b.id = p_log_id and b.child_id = c.id and c.lead_id = lid;
end $function$;

-- ---------- introdução alimentar: registrar / apagar ----------
create or replace function public.joice_family_food_add(p_ftoken text, p_child uuid, p_food text, p_reaction text, p_on date)
 returns json
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid; nid uuid;
begin
  lid := joice._fauth(p_ftoken);
  if not exists(select 1 from joice.children where id = p_child and lead_id = lid) then
    raise exception 'invalido';
  end if;
  if length(trim(coalesce(p_food,''))) < 2 then raise exception 'alimento_invalido'; end if;
  insert into joice.child_foods(child_id, food, offered_on, reaction)
  values (p_child, left(trim(p_food), 60), coalesce(p_on, current_date), nullif(left(trim(coalesce(p_reaction,'')), 200), ''))
  returning id into nid;
  return json_build_object('id', nid);
end $function$;

create or replace function public.joice_family_food_del(p_ftoken text, p_food_id uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'joice', 'public'
as $function$
declare lid uuid;
begin
  lid := joice._fauth(p_ftoken);
  delete from joice.child_foods f using joice.children c
   where f.id = p_food_id and f.child_id = c.id and c.lead_id = lid;
end $function$;
