-- CERBÈRE EVENT Bêta 1 : installation complète sur une base Supabase VIDE (une seule fois).
-- Si ta base contient déjà des tables Cerbère, NE PAS lancer ce fichier.

-- ===== schema =====
-- Cerbère Event : schéma Supabase multi-sociétés (RLS). Jamais de clé service_role dans le navigateur.
create table companies(id uuid primary key default gen_random_uuid(), name text not null, tva numeric default 20,
  cgl text, accent text, plan text default 'trial', plan_status text default 'trial', created_at timestamptz default now());
create table members(company_id uuid references companies on delete cascade, user_id uuid not null,
  role text check (role in ('admin','benevole')) not null, primary key(company_id,user_id));
create function my_role(c uuid) returns text language sql stable security definer set search_path=public as
 $$ select role from members where company_id=c and user_id=auth.uid() $$;

create table items(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  ref text, name text not null, cat text, qty int default 1 check(qty>=0), maint int default 0, price numeric default 0, value numeric,
  etat text, lieu text, brand text, model text, specs text, note text, photo_url text, public boolean default true);
-- le stock "sorti" se déduit des mouvements (append-only)
create table moves(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  item_id uuid not null references items, type text check(type in ('sortie','retour','panne','repare')), qty int not null check(qty>0),
  who text, note text, by uuid default auth.uid(), ts timestamptz default now());
create view item_stock with (security_invoker=true) as
 select i.id, i.company_id, i.qty,
  coalesce(sum(case m.type when 'sortie' then m.qty when 'retour' then -m.qty end),0) as out
 from items i left join moves m on m.item_id=i.id group by i.id;

create table clients(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  name text not null, contact text, phone text, email text, address text, notes text, ts timestamptz default now());
create table quotes(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  number text, client_id uuid references clients, client text, event text, start date, "end" date, valid_until date,
  lines jsonb default '[]', discount numeric default 0, tva boolean default true,
  status text default 'brouillon' check(status in ('brouillon','envoye','attente','accepte','refuse','expire')), ts timestamptz default now(),
  unique(company_id,number));
create table payments(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  quote_id uuid not null references quotes on delete cascade, amount numeric not null check(amount>0), method text, label text,
  date date default current_date, by uuid default auth.uid());
create table packs(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  name text, audience text, price numeric, includes text[], photo_url text);
create table events(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  title text, date date, time text, place text, ticket numeric default 0, ticket_url text, capacity int default 0, lineup text, budget numeric default 0, note text);
create table expenses(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  event_id uuid references events on delete set null, label text, kind text, amount numeric not null, date date default current_date);
create table shifts(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  event_id uuid references events on delete cascade, role text, start text, "end" text, needed int default 1);
create table signups(shift_id uuid references shifts on delete cascade, user_id uuid not null default auth.uid(), present boolean default false,
  company_id uuid not null references companies on delete cascade, primary key(shift_id,user_id));
-- entrées et ventes : une ligne par opération, identifiant unique (rejeu hors-ligne sans doublon)
create table counts(op_id uuid primary key, company_id uuid not null references companies on delete cascade,
  event_id uuid references events on delete cascade, d int, reset boolean default false, user_id uuid not null default auth.uid(), ts timestamptz default now());
create table bar_products(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  name text, cat text, price numeric, stock int default 0);
create table bar_sales(op_id uuid primary key, company_id uuid not null references companies on delete cascade,
  day date, product_id uuid references bar_products, price numeric, method text check(method in ('especes','carte')), cat text,
  void boolean default false, void_by uuid, user_id uuid not null default auth.uid(), reset boolean default false, ts timestamptz default now());
create table cash_sessions(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  day date, opening numeric, closing_counted numeric, opened_by uuid default auth.uid(), ts timestamptz default now());
create table messages(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  channel text, user_id uuid not null default auth.uid(), text text, ts timestamptz default now());
create table requests(id uuid primary key default gen_random_uuid(), company_id uuid not null references companies on delete cascade,
  name text, contact text, payload jsonb, ts timestamptz default now());
create table audit_log(id bigserial primary key, company_id uuid not null, user_id uuid default auth.uid(), action text, detail jsonb, ts timestamptz default now());

do $$ declare t text; begin
 foreach t in array array['companies','members','items','moves','clients','quotes','payments','packs','events','expenses','shifts','signups','counts','bar_products','bar_sales','cash_sessions','messages','requests','audit_log'] loop
  execute format('alter table %I enable row level security',t); end loop; end $$;

-- admin : tout dans sa société
do $$ declare t text; begin
 foreach t in array array['items','moves','clients','quotes','payments','packs','events','expenses','shifts','signups','counts','bar_products','bar_sales','cash_sessions','messages','requests','audit_log'] loop
  execute format('create policy admin_all on %I for all using (my_role(company_id)=''admin'') with check (my_role(company_id)=''admin'')',t); end loop; end $$;
-- bénévole : lecture agenda/bar/chat, écriture de ses propres lignes uniquement
create policy b_events on events for select using (my_role(company_id) in ('admin','benevole'));
create policy b_shifts on shifts for select using (my_role(company_id) in ('admin','benevole'));
create policy b_bar on bar_products for select using (my_role(company_id) in ('admin','benevole'));
create policy b_msg_r on messages for select using (my_role(company_id) in ('admin','benevole'));
create policy b_msg_w on messages for insert with check (my_role(company_id) in ('admin','benevole') and user_id=auth.uid());
create policy b_sign_r on signups for select using (my_role(company_id) in ('admin','benevole'));
create policy b_sign_w on signups for insert with check (my_role(company_id)='benevole' and user_id=auth.uid() and present=false);
create policy b_sign_d on signups for delete using (my_role(company_id)='benevole' and user_id=auth.uid());
create policy b_count_r on counts for select using (my_role(company_id) in ('admin','benevole'));
create policy b_count_w on counts for insert with check (my_role(company_id)='benevole' and user_id=auth.uid() and reset=false);
create policy b_sale_r on bar_sales for select using (my_role(company_id) in ('admin','benevole'));
create policy b_sale_w on bar_sales for insert with check (my_role(company_id)='benevole' and user_id=auth.uid() and void=false and reset=false);
-- client anonyme : catalogue public, packs, événements, dépôt d'une demande
create policy pub_items on items for select using (public);
create policy pub_packs on packs for select using (true);
create policy pub_events on events for select using (true);
create policy pub_req on requests for insert with check (true);  -- à limiter (rate limit / captcha) côté Edge Function
create policy m_self on members for select using (user_id=auth.uid() or my_role(company_id)='admin');
create policy c_member on companies for select using (my_role(id) is not null);
create policy c_admin on companies for update using (my_role(id)='admin');

-- audit : trace les écritures sensibles, lisible par l'admin seulement
create function log_change() returns trigger language plpgsql security definer set search_path=public as $$
begin insert into audit_log(company_id,action,detail) values (coalesce(new.company_id,old.company_id), tg_table_name||':'||tg_op, to_jsonb(coalesce(new,old))); return coalesce(new,old); end $$;
create trigger a_quotes after insert or update or delete on quotes for each row execute function log_change();
create trigger a_payments after insert or update or delete on payments for each row execute function log_change();
create trigger a_items after update or delete on items for each row execute function log_change();
create trigger a_sales after update on bar_sales for each row execute function log_change();

-- ===== 02_functions =====
-- À exécuter après schema.sql. Création d'une entreprise : l'utilisateur devient admin.
create or replace function create_company(p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  insert into companies(name) values (p_name) returning id into c;
  insert into members(company_id,user_id,role) values (c,auth.uid(),'admin');
  return c;
end $$;
revoke all on function create_company(text) from public, anon;
grant execute on function create_company(text) to authenticated;

-- Invitation : l'admin ajoute un compte existant (par e-mail) comme bénévole ou admin.
create or replace function add_member(p_company uuid, p_email text, p_role text) returns void language plpgsql security definer set search_path=public,auth as $$
declare u uuid;
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_role not in ('admin','benevole') then raise exception 'rôle invalide'; end if;
  select id into u from auth.users where lower(email)=lower(p_email);
  if u is null then raise exception 'aucun compte avec cet e-mail : la personne doit d''abord créer son compte'; end if;
  insert into members(company_id,user_id,role) values (p_company,u,p_role) on conflict (company_id,user_id) do update set role=excluded.role;
end $$;
revoke all on function add_member(uuid,text,text) from public, anon;
grant execute on function add_member(uuid,text,text) to authenticated;

-- ===== 03_events =====
-- Fonctions pour l'équipe (admin). À exécuter après 02_functions.sql.
create or replace function list_members(p_company uuid) returns table(user_id uuid, email text, role text)
language plpgsql security definer set search_path=public,auth as $$
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  return query select m.user_id, u.email::text, m.role from members m join auth.users u on u.id=m.user_id where m.company_id=p_company order by u.email;
end $$;
revoke all on function list_members(uuid) from public, anon;
grant execute on function list_members(uuid) to authenticated;

create or replace function remove_member(p_company uuid, p_user uuid) returns void
language plpgsql security definer set search_path=public as $$
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_user = auth.uid() then raise exception 'tu ne peux pas te retirer toi-même'; end if;
  delete from members where company_id=p_company and user_id=p_user;
end $$;
revoke all on function remove_member(uuid,uuid) from public, anon;
grant execute on function remove_member(uuid,uuid) to authenticated;

notify pgrst, 'reload schema';

-- ===== 04_securite_chat =====
-- Rôle "securite" + chat par canaux. À exécuter après 03_events.sql.
alter table members drop constraint if exists members_role_check;
alter table members add constraint members_role_check check (role in ('admin','benevole','securite'));

create or replace function add_member(p_company uuid, p_email text, p_role text) returns void language plpgsql security definer set search_path=public,auth as $$
declare u uuid;
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_role not in ('admin','benevole','securite') then raise exception 'rôle invalide'; end if;
  select id into u from auth.users where lower(email)=lower(p_email);
  if u is null then raise exception 'aucun compte avec cet e-mail : la personne doit d''abord créer son compte'; end if;
  insert into members(company_id,user_id,role) values (p_company,u,p_role) on conflict (company_id,user_id) do update set role=excluded.role;
end $$;

-- noms affichables (début de l'e-mail) pour tous les membres : sert au chat
create or replace function team_names(p_company uuid) returns table(user_id uuid, label text, role text)
language plpgsql security definer set search_path=public,auth as $$
begin
  if my_role(p_company) is null then raise exception 'non membre'; end if;
  return query select m.user_id, split_part(u.email::text,'@',1), m.role from members m join auth.users u on u.id=m.user_id where m.company_id=p_company;
end $$;
revoke all on function team_names(uuid) from public, anon;
grant execute on function team_names(uuid) to authenticated;

-- lecture de l'agenda et des créneaux : tous les membres
drop policy if exists b_events on events;
create policy b_events on events for select using (my_role(company_id) in ('admin','benevole','securite'));
drop policy if exists b_shifts on shifts;
create policy b_shifts on shifts for select using (my_role(company_id) in ('admin','benevole','securite'));

-- chat : chaque rôle ne voit que ses canaux
drop policy if exists b_msg_r on messages;
drop policy if exists b_msg_w on messages;
create policy m_read on messages for select using (
  case my_role(company_id) when 'admin' then true when 'benevole' then channel in ('general','bar')
       when 'securite' then channel in ('general','securite') else false end);
create policy m_write on messages for insert with check (user_id=auth.uid() and
  case my_role(company_id) when 'admin' then true when 'benevole' then channel in ('general','bar')
       when 'securite' then channel in ('general','securite') else false end);

notify pgrst, 'reload schema';

-- ===== 05_profiles =====
-- Noms choisis par chaque personne. À exécuter après 04_securite_chat.sql.
create table if not exists profiles(user_id uuid primary key, display_name text not null check (char_length(display_name) between 1 and 40), updated_at timestamptz default now());
alter table profiles enable row level security;

create or replace function shares_company(p_user uuid) returns boolean language sql stable security definer set search_path=public as $$
  select exists (select 1 from members a join members b on a.company_id=b.company_id where a.user_id=auth.uid() and b.user_id=p_user) $$;

drop policy if exists p_read on profiles; drop policy if exists p_ins on profiles; drop policy if exists p_upd on profiles;
create policy p_read on profiles for select using (user_id=auth.uid() or shares_company(user_id));
create policy p_ins on profiles for insert with check (user_id=auth.uid());
create policy p_upd on profiles for update using (user_id=auth.uid()) with check (user_id=auth.uid());
grant select, insert, update on profiles to authenticated;

drop function if exists list_members(uuid);
create function list_members(p_company uuid) returns table(user_id uuid, email text, role text, name text)
language plpgsql security definer set search_path=public,auth as $$
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  return query select m.user_id, u.email::text, m.role, coalesce(p.display_name, split_part(u.email::text,'@',1))
    from members m join auth.users u on u.id=m.user_id left join profiles p on p.user_id=m.user_id where m.company_id=p_company order by 4;
end $$;
revoke all on function list_members(uuid) from public, anon;
grant execute on function list_members(uuid) to authenticated;

drop function if exists team_names(uuid);
create function team_names(p_company uuid) returns table(user_id uuid, label text, role text)
language plpgsql security definer set search_path=public,auth as $$
begin
  if my_role(p_company) is null then raise exception 'non membre'; end if;
  return query select m.user_id, coalesce(p.display_name, split_part(u.email::text,'@',1)), m.role
    from members m join auth.users u on u.id=m.user_id left join profiles p on p.user_id=m.user_id where m.company_id=p_company;
end $$;
revoke all on function team_names(uuid) from public, anon;
grant execute on function team_names(uuid) to authenticated;

notify pgrst, 'reload schema';

-- ===== 06_invitations =====
-- Invitations par e-mail : la personne rejoint l'entreprise automatiquement à sa première connexion.
-- À exécuter après 05_profiles.sql.
create table if not exists invites(company_id uuid not null references companies on delete cascade, email text not null,
  role text not null check (role in ('admin','benevole','securite')), created_by uuid default auth.uid(), ts timestamptz default now(),
  primary key (company_id, email));
alter table invites enable row level security;
drop policy if exists admin_all on invites;
create policy admin_all on invites for all using (my_role(company_id)='admin') with check (my_role(company_id)='admin');
grant select, insert, update, delete on invites to authenticated;

-- ajouter quelqu'un : compte existant = ajout direct, sinon invitation en attente
drop function if exists add_member(uuid,text,text);
create function add_member(p_company uuid, p_email text, p_role text) returns text language plpgsql security definer set search_path=public,auth as $$
declare u uuid; e text := lower(trim(p_email));
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_role not in ('admin','benevole','securite') then raise exception 'rôle invalide'; end if;
  if e is null or position('@' in e) < 2 then raise exception 'e-mail invalide'; end if;
  select id into u from auth.users where lower(email)=e;
  if u is not null then
    insert into members(company_id,user_id,role) values (p_company,u,p_role) on conflict (company_id,user_id) do update set role=excluded.role;
    return 'ajouté';
  end if;
  insert into invites(company_id,email,role) values (p_company,e,p_role) on conflict (company_id,email) do update set role=excluded.role;
  return 'invitation';
end $$;
revoke all on function add_member(uuid,text,text) from public, anon;
grant execute on function add_member(uuid,text,text) to authenticated;

-- à la connexion : rejoint les entreprises qui ont invité cet e-mail
create or replace function claim_invites() returns int language plpgsql security definer set search_path=public,auth as $$
declare n int; e text;
begin
  if auth.uid() is null then return 0; end if;
  select lower(email) into e from auth.users where id=auth.uid();
  insert into members(company_id,user_id,role) select company_id, auth.uid(), role from invites where lower(email)=e on conflict (company_id,user_id) do nothing;
  get diagnostics n = row_count;
  delete from invites where lower(email)=e;
  return n;
end $$;
revoke all on function claim_invites() from public, anon;
grant execute on function claim_invites() to authenticated;

create or replace function list_invites(p_company uuid) returns table(email text, role text) language plpgsql security definer set search_path=public as $$
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  return query select i.email, i.role from invites i where i.company_id=p_company order by i.email;
end $$;
revoke all on function list_invites(uuid) from public, anon;
grant execute on function list_invites(uuid) to authenticated;

notify pgrst, 'reload schema';

-- ===== 07_creators =====
-- 07 : la création d'entreprise est réservée (futur abonnement).
-- Un nouveau compte n'a PAS le droit de créer une entreprise ; il est invité (06) par un admin.
create table if not exists creators(user_id uuid primary key references auth.users(id) on delete cascade, created_at timestamptz default now());
alter table creators enable row level security;
-- aucune policy : personne ne lit/écrit depuis l'application ; géré par SQL uniquement.

-- Les admins existants gardent le droit de créer une entreprise.
insert into creators(user_id) select distinct user_id from members where role='admin' on conflict do nothing;

create or replace function create_company(p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  if not exists(select 1 from creators where user_id=auth.uid()) then raise exception 'La création d''entreprise sera disponible avec l''abonnement.'; end if;
  insert into companies(name) values (p_name) returning id into c;
  insert into members(company_id,user_id,role) values (c,auth.uid(),'admin');
  return c;
end $$;
revoke all on function create_company(text) from public, anon;
grant execute on function create_company(text) to authenticated;
notify pgrst, 'reload schema';

-- ===== 08_vitrine =====
-- 08 : vitrine publique sécurisée.
-- Le public (anon) ne lit plus AUCUNE table directement : il passe par des fonctions qui ne renvoient que les champs publics.
alter table companies add column if not exists vitrine boolean not null default false;
alter table events add column if not exists is_public boolean not null default true;

drop policy if exists pub_items on items;
drop policy if exists pub_packs on packs;
drop policy if exists pub_events on events;
drop policy if exists pub_req on requests;

create or replace function vitrine_open(p uuid) returns boolean language sql stable security definer set search_path=public as $$ select coalesce((select vitrine from companies where id=p),false) $$;

drop function if exists public_company(uuid);
create or replace function public_company(p_company uuid) returns table(name text) language sql stable security definer set search_path=public as $$
  select c.name from companies c where c.id=p_company and vitrine_open(c.id) $$;

create or replace function public_catalog(p_company uuid) returns table(id uuid,name text,cat text,brand text,model text,price numeric,dispo boolean) language sql stable security definer set search_path=public as $$
  select i.id,i.name,i.cat,i.brand,i.model,i.price,(i.qty-coalesce(i.maint,0))>0
  from items i join companies c on c.id=i.company_id
  where i.company_id=p_company and vitrine_open(c.id) and i.public order by i.cat,i.name $$;

create or replace function public_packs(p_company uuid) returns table(id uuid,name text,audience text,price numeric,includes text[]) language sql stable security definer set search_path=public as $$
  select p.id,p.name,p.audience,p.price,p.includes from packs p join companies c on c.id=p.company_id
  where p.company_id=p_company and vitrine_open(c.id) order by p.price $$;

create or replace function public_events(p_company uuid) returns table(id uuid,title text,"date" date,"time" text,place text,ticket numeric,ticket_url text,lineup text) language sql stable security definer set search_path=public as $$
  select e.id,e.title,e.date,e.time,e.place,e.ticket,e.ticket_url,e.lineup from events e join companies c on c.id=e.company_id
  where e.company_id=p_company and vitrine_open(c.id) and e.is_public and e.date>=current_date order by e.date $$;

-- Dépôt de demande : validation + limitation (anti-abus)
create or replace function submit_request(p_company uuid,p_name text,p_contact text,p_message text,p_wanted text,p_website text default '') returns text language plpgsql security definer set search_path=public as $$
declare n int; m int;
begin
  if coalesce(p_website,'')<>'' then return 'ok'; end if;  -- champ piège pour les robots : on fait semblant
  if not vitrine_open(p_company) then raise exception 'vitrine indisponible'; end if;
  p_name:=btrim(coalesce(p_name,'')); p_contact:=btrim(coalesce(p_contact,'')); p_message:=btrim(coalesce(p_message,'')); p_wanted:=btrim(coalesce(p_wanted,''));
  if length(p_name) not between 2 and 80 then raise exception 'nom invalide'; end if;
  if length(p_contact) not between 5 and 120 or (position('@' in p_contact)=0 and p_contact !~ '[0-9]{6,}') then raise exception 'contact invalide : e-mail ou téléphone'; end if;
  if length(p_message)>1500 or length(p_wanted)>1500 then raise exception 'texte trop long'; end if;
  if p_message='' and p_wanted='' then raise exception 'décris ta demande'; end if;
  select count(*) into n from requests where company_id=p_company and ts>now()-interval '1 hour';
  select count(*) into m from requests where company_id=p_company and ts>now()-interval '1 hour' and lower(payload->>'contact')=lower(p_contact);
  if n>=20 or m>=3 then raise exception 'trop de demandes, réessaie plus tard'; end if;
  insert into requests(company_id,name,contact,payload) values (p_company,p_name,p_contact,jsonb_build_object('contact',p_contact,'message',p_message,'wanted',p_wanted));
  return 'ok';
end $$;

revoke all on function vitrine_open(uuid) from public, anon, authenticated;
revoke all on function public_company(uuid),public_catalog(uuid),public_packs(uuid),public_events(uuid),submit_request(uuid,text,text,text,text,text) from public;
grant execute on function public_company(uuid),public_catalog(uuid),public_packs(uuid),public_events(uuid),submit_request(uuid,text,text,text,text,text) to anon, authenticated;
notify pgrst, 'reload schema';

-- ===== 09_abonnement =====
-- 09 : accès réservé aux entreprises abonnées (activation manuelle par l'administrateur de la plateforme).
-- Aucun paiement en ligne ici : le paiement se fait hors appli (virement, facture), puis tu actives l'entreprise.
create table if not exists platform_admins(user_id uuid primary key references auth.users(id) on delete cascade);
alter table platform_admins enable row level security;   -- aucune policy : illisible depuis l'appli
create table if not exists access_requests(id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade,
  email text, company_name text not null, contact text, status text not null default 'attente' check(status in ('attente','accepte','refuse')), ts timestamptz default now());
alter table access_requests enable row level security;   -- aucune policy : tout passe par les fonctions

alter table companies add column if not exists plan_until date;
alter table companies drop constraint if exists companies_plan_status_chk;
update companies set plan_status='active' where plan_status in ('trial') ;   -- entreprises existantes : actives
alter table companies add constraint companies_plan_status_chk check(plan_status in ('active','trial','suspended'));

-- Cœur du verrou : si l'abonnement n'est pas actif, my_role renvoie NULL => toutes les règles RLS refusent l'accès.
create or replace function my_role(c uuid) returns text language sql stable security definer set search_path=public as $$
  select m.role from members m join companies co on co.id=m.company_id
  where m.company_id=c and m.user_id=auth.uid() and co.plan_status in ('active','trial') and (co.plan_until is null or co.plan_until>=current_date) $$;

create or replace function am_platform_admin() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from platform_admins where user_id=auth.uid()) $$;
create or replace function am_creator() returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from creators where user_id=auth.uid()) $$;
create or replace function my_plan(p_company uuid) returns text language sql stable security definer set search_path=public as $$
  select case when co.plan_status in ('active','trial') and (co.plan_until is null or co.plan_until>=current_date) then 'active' else 'inactive' end
  from members m join companies co on co.id=m.company_id where m.company_id=p_company and m.user_id=auth.uid() $$;

create or replace function request_access(p_company_name text,p_contact text) returns text language plpgsql security definer set search_path=public,auth as $$
declare em text;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  p_company_name:=btrim(coalesce(p_company_name,'')); p_contact:=btrim(coalesce(p_contact,''));
  if length(p_company_name) not between 2 and 80 then raise exception 'nom d''entreprise invalide'; end if;
  if length(p_contact) not between 5 and 120 then raise exception 'contact invalide'; end if;
  if exists(select 1 from access_requests where user_id=auth.uid() and status='attente') then raise exception 'une demande est déjà en attente'; end if;
  if (select count(*) from access_requests where user_id=auth.uid() and ts>now()-interval '1 day')>=3 then raise exception 'trop de demandes aujourd''hui'; end if;
  select email into em from auth.users where id=auth.uid();
  insert into access_requests(user_id,email,company_name,contact) values (auth.uid(),em,p_company_name,p_contact);
  return 'ok';
end $$;

drop function if exists platform_requests();
create or replace function platform_requests() returns table(id uuid,user_id uuid,email text,company_name text,contact text,status text,ts timestamptz) language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return query select r.id,r.user_id,r.email,r.company_name,r.contact,r.status,r.ts from access_requests r order by (r.status='attente') desc, r.ts desc; end $$;
drop function if exists platform_companies();
create or replace function platform_companies() returns table(id uuid,name text,plan_status text,plan_until date,created_at timestamptz,members bigint) language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return query select c.id,c.name,c.plan_status,c.plan_until,c.created_at,(select count(*) from members m where m.company_id=c.id) from companies c order by c.created_at desc; end $$;
create or replace function platform_decide(p_request uuid,p_accept boolean) returns void language plpgsql security definer set search_path=public as $$
declare u uuid;
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  select user_id into u from access_requests where id=p_request and status='attente'; if u is null then raise exception 'demande introuvable'; end if;
  if p_accept then insert into creators(user_id) values (u) on conflict do nothing; end if;
  update access_requests set status=case when p_accept then 'accepte' else 'refuse' end where id=p_request; end $$;
create or replace function platform_set_plan(p_company uuid,p_status text,p_until date) returns void language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  if p_status not in ('active','trial','suspended') then raise exception 'statut invalide'; end if;
  update companies set plan_status=p_status,plan_until=p_until where id=p_company; end $$;

-- une entreprise créée par un abonné est active tout de suite
create or replace function create_company(p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  if not exists(select 1 from creators where user_id=auth.uid()) then raise exception 'La création d''entreprise est réservée aux abonnés.'; end if;
  insert into companies(name,plan_status) values (p_name,'active') returning id into c;
  insert into members(company_id,user_id,role) values (c,auth.uid(),'admin');
  return c;
end $$;

-- la vitrine d'une entreprise non abonnée disparaît aussi
create or replace function vitrine_open(p uuid) returns boolean language sql stable security definer set search_path=public as $$
  select coalesce((select vitrine and plan_status in ('active','trial') and (plan_until is null or plan_until>=current_date) from companies where id=p),false) $$;
revoke all on function vitrine_open(uuid) from public, anon, authenticated;

revoke all on function am_platform_admin(),am_creator(),my_plan(uuid),request_access(text,text),platform_requests(),platform_companies(),platform_decide(uuid,boolean),platform_set_plan(uuid,text,date) from public, anon;
grant execute on function am_platform_admin(),am_creator(),my_plan(uuid),request_access(text,text),platform_requests(),platform_companies(),platform_decide(uuid,boolean),platform_set_plan(uuid,text,date) to authenticated;
notify pgrst, 'reload schema';


-- ===== 10_packs =====
-- 10 : packs d'abonnement selon le nombre de comptes (les admins ne comptent pas).
-- Prix et limites = exemples à ajuster : update plans set price=..., max_members=... where id='...';
create table if not exists plans(id text primary key, name text not null, price numeric not null, max_members int, position int default 0);
alter table plans enable row level security;
drop policy if exists plans_read on plans; create policy plans_read on plans for select to authenticated using (true);
insert into plans(id,name,price,max_members,position) values
 ('starter','Petit',15,6,1),('pro','Moyen',40,20,2),('illimite','Illimité',100,null,3) on conflict (id) do nothing;
update companies set plan='illimite' where plan not in ('starter','pro','illimite');   -- entreprises existantes : illimité
alter table companies drop constraint if exists companies_plan_fk;
alter table companies add constraint companies_plan_fk foreign key (plan) references plans(id);
alter table companies alter column plan set default 'starter';
alter table access_requests add column if not exists plan text default 'starter';

-- Limite appliquée côté serveur, quel que soit le chemin (invitation, ajout, changement de rôle)
create or replace function check_member_limit() returns trigger language plpgsql security definer set search_path=public as $$
declare lim int; used int; pend int;
begin
  if new.role='admin' then return new; end if;
  select p.max_members into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
  if lim is null then return new; end if;
  select count(*) into used from members where company_id=new.company_id and role<>'admin' and not (tg_op='UPDATE' and user_id=new.user_id);
  if used>=lim then raise exception 'Limite de % comptes atteinte pour ton pack. Passe au pack supérieur.',lim; end if;
  return new; end $$;
drop trigger if exists t_member_limit on members;
create trigger t_member_limit before insert or update of role on members for each row execute function check_member_limit();

create or replace function check_invite_limit() returns trigger language plpgsql security definer set search_path=public as $$
declare lim int; used int; pend int;
begin
  if new.role='admin' then return new; end if;
  select p.max_members into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
  if lim is null then return new; end if;
  select count(*) into used from members where company_id=new.company_id and role<>'admin';
  select count(*) into pend from invites where company_id=new.company_id and role<>'admin' and lower(email)<>lower(new.email);
  if used+pend>=lim then raise exception 'Limite de % comptes atteinte pour ton pack. Passe au pack supérieur.',lim; end if;
  return new; end $$;
drop trigger if exists t_invite_limit on invites;
create trigger t_invite_limit before insert on invites for each row execute function check_invite_limit();

drop function if exists list_plans();
create or replace function list_plans() returns table(id text,name text,price numeric,max_members int) language sql stable security definer set search_path=public as $$
  select id,name,price,max_members from plans order by position $$;
drop function if exists plan_usage(uuid);
create or replace function plan_usage(p_company uuid) returns table(plan_id text,plan_name text,price numeric,max_members int,used bigint) language sql stable security definer set search_path=public as $$
  select p.id,p.name,p.price,p.max_members,(select count(*) from members m where m.company_id=c.id and m.role<>'admin') + (select count(*) from invites i where i.company_id=c.id and i.role<>'admin')
  from companies c join plans p on p.id=c.plan where c.id=p_company and my_role(c.id) is not null $$;

drop function if exists request_access(text,text);
create or replace function request_access(p_company_name text,p_contact text,p_plan text default 'starter') returns text language plpgsql security definer set search_path=public,auth as $$
declare em text;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  p_company_name:=btrim(coalesce(p_company_name,'')); p_contact:=btrim(coalesce(p_contact,''));
  if length(p_company_name) not between 2 and 80 then raise exception 'nom d''entreprise invalide'; end if;
  if length(p_contact) not between 5 and 120 then raise exception 'contact invalide'; end if;
  if not exists(select 1 from plans where id=p_plan) then raise exception 'pack inconnu'; end if;
  if exists(select 1 from access_requests where user_id=auth.uid() and status='attente') then raise exception 'une demande est déjà en attente'; end if;
  if (select count(*) from access_requests where user_id=auth.uid() and ts>now()-interval '1 day')>=3 then raise exception 'trop de demandes aujourd''hui'; end if;
  select email into em from auth.users where id=auth.uid();
  insert into access_requests(user_id,email,company_name,contact,plan) values (auth.uid(),em,p_company_name,p_contact,p_plan);
  return 'ok';
end $$;

drop function if exists platform_requests();
create or replace function platform_requests() returns table(id uuid,user_id uuid,email text,company_name text,contact text,status text,ts timestamptz,plan text) language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return query select r.id,r.user_id,r.email,r.company_name,r.contact,r.status,r.ts,r.plan from access_requests r order by (r.status='attente') desc, r.ts desc; end $$;
drop function if exists platform_companies();
create or replace function platform_companies() returns table(id uuid,name text,plan_status text,plan_until date,created_at timestamptz,members bigint,plan text) language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return query select c.id,c.name,c.plan_status,c.plan_until,c.created_at,(select count(*) from members m where m.company_id=c.id),c.plan from companies c order by c.created_at desc; end $$;
create or replace function platform_set_tier(p_company uuid,p_plan text) returns void language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  if not exists(select 1 from plans where id=p_plan) then raise exception 'pack inconnu'; end if;
  update companies set plan=p_plan where id=p_company; end $$;

-- l'entreprise créée reprend le pack demandé (accepté par la plateforme)
create or replace function create_company(p_name text) returns uuid language plpgsql security definer set search_path=public as $$
declare c uuid; pl text;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  if not exists(select 1 from creators where user_id=auth.uid()) then raise exception 'La création d''entreprise est réservée aux abonnés.'; end if;
  select plan into pl from access_requests where user_id=auth.uid() and status='accepte' order by ts desc limit 1;
  insert into companies(name,plan_status,plan) values (p_name,'active',coalesce(pl,'starter')) returning id into c;
  insert into members(company_id,user_id,role) values (c,auth.uid(),'admin');
  return c;
end $$;

revoke all on function list_plans(),plan_usage(uuid),request_access(text,text,text),platform_requests(),platform_companies(),platform_set_tier(uuid,text) from public, anon;
grant execute on function list_plans(),plan_usage(uuid),request_access(text,text,text),platform_requests(),platform_companies(),platform_set_tier(uuid,text) to authenticated;
notify pgrst, 'reload schema';

-- ===== 11_admins =====
-- 11 : nombre d'admins limité par pack (Petit 2, Moyen 5, Illimité sans limite). Le propriétaire compte comme admin.
alter table plans add column if not exists max_admins int;
update plans set max_admins=2 where id='starter';
update plans set max_admins=5 where id='pro';
update plans set max_admins=null where id='illimite';

create or replace function check_member_limit() returns trigger language plpgsql security definer set search_path=public as $$
declare lim int; used int;
begin
  if new.role='admin' then
    select p.max_admins into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
    if lim is null then return new; end if;
    select count(*) into used from members where company_id=new.company_id and role='admin' and not (tg_op='UPDATE' and user_id=new.user_id);
    if used>=lim then raise exception 'Limite de % admins atteinte pour ton pack. Passe au pack supérieur.',lim; end if;
    return new;
  end if;
  select p.max_members into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
  if lim is null then return new; end if;
  select count(*) into used from members where company_id=new.company_id and role<>'admin' and not (tg_op='UPDATE' and user_id=new.user_id);
  if used>=lim then raise exception 'Limite de % comptes atteinte pour ton pack. Passe au pack supérieur.',lim; end if;
  return new; end $$;

create or replace function check_invite_limit() returns trigger language plpgsql security definer set search_path=public as $$
declare lim int; used int; pend int;
begin
  if new.role='admin' then
    select p.max_admins into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
    if lim is null then return new; end if;
    select count(*) into used from members where company_id=new.company_id and role='admin';
    select count(*) into pend from invites where company_id=new.company_id and role='admin' and lower(email)<>lower(new.email);
  else
    select p.max_members into lim from companies c join plans p on p.id=c.plan where c.id=new.company_id;
    if lim is null then return new; end if;
    select count(*) into used from members where company_id=new.company_id and role<>'admin';
    select count(*) into pend from invites where company_id=new.company_id and role<>'admin' and lower(email)<>lower(new.email);
  end if;
  if used+pend>=lim then raise exception 'Limite de % %s atteinte pour ton pack. Passe au pack supérieur.',lim,case when new.role='admin' then 'admin' else 'compte' end; end if;
  return new; end $$;

drop function if exists list_plans();
create or replace function list_plans() returns table(id text,name text,price numeric,max_members int,max_admins int) language sql stable security definer set search_path=public as $$
  select id,name,price,max_members,max_admins from plans order by position $$;
drop function if exists plan_usage(uuid);
create or replace function plan_usage(p_company uuid) returns table(plan_id text,plan_name text,price numeric,max_members int,used bigint,max_admins int,admins bigint) language sql stable security definer set search_path=public as $$
  select p.id,p.name,p.price,p.max_members,
   (select count(*) from members m where m.company_id=c.id and m.role<>'admin')+(select count(*) from invites i where i.company_id=c.id and i.role<>'admin'),
   p.max_admins,
   (select count(*) from members m where m.company_id=c.id and m.role='admin')+(select count(*) from invites i where i.company_id=c.id and i.role='admin')
  from companies c join plans p on p.id=c.plan where c.id=p_company and my_role(c.id) is not null $$;
revoke all on function list_plans(),plan_usage(uuid) from public, anon;
grant execute on function list_plans(),plan_usage(uuid) to authenticated;
notify pgrst, 'reload schema';

-- ===== 12_prix =====
-- 12 : prix des packs (par mois)
update plans set price=20 where id='starter';
update plans set price=45.99 where id='pro';
update plans set price=99.99 where id='illimite';

-- ===== 13_paiement =====
-- 13 : lien de paiement par pack (Stripe, SumUp, PayPal…) montré au demandeur tant que sa demande est en attente ou acceptée.
alter table plans add column if not exists pay_url text;
alter table plans drop constraint if exists plans_pay_url_https;
alter table plans add constraint plans_pay_url_https check(pay_url is null or pay_url ~ '^https://');

create or replace function platform_set_pay_url(p_plan text,p_url text) returns void language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  p_url:=nullif(btrim(coalesce(p_url,'')),'');
  if p_url is not null and p_url !~ '^https://' then raise exception 'le lien doit commencer par https://'; end if;
  update plans set pay_url=p_url where id=p_plan; end $$;

create or replace function platform_plans() returns table(id text,name text,price numeric,pay_url text) language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return query select p.id,p.name,p.price,p.pay_url from plans p order by p.position; end $$;

create or replace function my_access() returns table(status text,plan_id text,plan_name text,price numeric,pay_url text,company_name text) language sql stable security definer set search_path=public as $$
  select r.status,r.plan,p.name,p.price,case when r.status in ('attente','accepte') then p.pay_url end,r.company_name
  from access_requests r join plans p on p.id=r.plan where r.user_id=auth.uid() order by r.ts desc limit 1 $$;

revoke all on function platform_set_pay_url(text,text),platform_plans(),my_access() from public, anon;
grant execute on function platform_set_pay_url(text,text),platform_plans(),my_access() to authenticated;
notify pgrst, 'reload schema';

-- ===== 14_presentation =====
-- 14 : page de présentation de l'entreprise (texte modifiable) sur la vitrine publique.
alter table companies add column if not exists tagline text;
alter table companies add column if not exists about text;
alter table companies add column if not exists contact_public text;
alter table companies drop constraint if exists companies_texts_len;
alter table companies add constraint companies_texts_len check(length(coalesce(tagline,''))<=120 and length(coalesce(about,''))<=3000 and length(coalesce(contact_public,''))<=300);

drop function if exists public_company(uuid);
create or replace function public_company(p_company uuid) returns table(name text,tagline text,about text,contact_public text) language sql stable security definer set search_path=public as $$
  select c.name,c.tagline,c.about,c.contact_public from companies c where c.id=p_company and vitrine_open(c.id) $$;
revoke all on function public_company(uuid) from public;
grant execute on function public_company(uuid) to anon, authenticated;
notify pgrst, 'reload schema';

-- ===== 16_suppression =====
-- 16 : suppression définitive d'une entreprise par l'administrateur de la plateforme.
-- Garde-fous : l'entreprise doit être SUSPENDUE, tu ne dois pas en être membre, et tu dois retaper son nom (ou SUPPRIMER si elle n'a pas de nom).
-- Supprime aussi toutes ses données (matériel, devis, clients, événements, messages…). Irréversible : fais un export avant si besoin.
create or replace function platform_delete_company(p_company uuid,p_confirm text) returns void language plpgsql security definer set search_path=public as $$
declare c companies%rowtype; attendu text;
begin
  if not am_platform_admin() then raise exception 'réservé'; end if;
  select * into c from companies where id=p_company; if not found then raise exception 'entreprise introuvable'; end if;
  if c.plan_status<>'suspended' then raise exception 'suspends d''abord l''entreprise'; end if;
  if exists(select 1 from members where company_id=p_company and user_id=auth.uid()) then raise exception 'tu es membre de cette entreprise : impossible de la supprimer'; end if;
  attendu:=case when btrim(coalesce(c.name,''))='' then 'SUPPRIMER' else btrim(c.name) end;
  if btrim(coalesce(p_confirm,''))<>attendu then raise exception 'confirmation incorrecte'; end if;
  insert into audit_log(company_id,action,detail) values (p_company,'platform:delete_company',jsonb_build_object('name',c.name,'by',auth.uid()));
  delete from companies where id=p_company;
end $$;
revoke all on function platform_delete_company(uuid,text) from public, anon;
grant execute on function platform_delete_company(uuid,text) to authenticated;
notify pgrst, 'reload schema';

-- ===== 17_featured =====
-- 17 : « notre vitrine » mise en avant pour les nouveaux inscrits et les visiteurs sans compte.
alter table companies add column if not exists featured boolean not null default false;
create unique index if not exists one_featured on companies((true)) where featured;
-- Cerbère Event est mise en avant par défaut (si elle existe et que sa vitrine est ouverte)
update companies set featured=true where id=(select id from companies where name ilike 'cerbere%' order by created_at limit 1) and not exists(select 1 from companies where featured);

create or replace function featured_company() returns uuid language sql stable security definer set search_path=public as $$
  select id from companies where featured and vitrine_open(id) limit 1 $$;
create or replace function platform_set_featured(p_company uuid) returns void language plpgsql security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  update companies set featured=false where featured;
  update companies set featured=true where id=p_company; end $$;
create or replace function platform_featured() returns uuid language plpgsql stable security definer set search_path=public as $$
begin if not am_platform_admin() then raise exception 'réservé'; end if;
  return (select id from companies where featured limit 1); end $$;
revoke all on function featured_company(),platform_set_featured(uuid),platform_featured() from public, anon;
grant execute on function featured_company() to anon, authenticated;
grant execute on function platform_set_featured(uuid),platform_featured() to authenticated;
notify pgrst, 'reload schema';


-- ===== 18_plans_publics =====
-- 18 : la liste des offres (nom, prix, limites) est publique : elle sert à l'onglet « L'appli » de la vitrine.
grant execute on function list_plans() to anon, authenticated;
notify pgrst, 'reload schema';


-- ===== 19_compteur =====
-- 19 : compteur de personnes pour TOUS les rôles de l'équipe (admin, bénévole, sécurité).
-- Avant : seuls les bénévoles pouvaient compter (l'admin et la sécurité étaient bloqués).
drop policy if exists b_count_r on counts;
drop policy if exists b_count_w on counts;
create policy b_count_r on counts for select using (my_role(company_id) in ('admin','benevole','securite'));
create policy b_count_w on counts for insert with check (my_role(company_id) in ('admin','benevole','securite') and user_id=auth.uid() and (reset=false or my_role(company_id)='admin'));

-- Total fiable (pas limité à 1000 lignes) : somme depuis la dernière remise à zéro.
drop function if exists count_total(uuid,uuid);
create function count_total(p_company uuid,p_event uuid default null) returns int language sql stable security definer set search_path=public as $$
  select case when my_role(p_company) in ('admin','benevole','securite') then
    coalesce((select sum(d)::int from counts c where c.company_id=p_company
      and ((p_event is not null and c.event_id=p_event) or (p_event is null and c.event_id is null and c.ts>=date_trunc('day',now())))
      and not c.reset
      and c.ts>coalesce((select max(r.ts) from counts r where r.company_id=p_company and r.reset
        and ((p_event is not null and r.event_id=p_event) or (p_event is null and r.event_id is null))),'-infinity')),0)
  else null end $$;
revoke all on function count_total(uuid,uuid) from public, anon;
grant execute on function count_total(uuid,uuid) to authenticated;
notify pgrst, 'reload schema';


-- ===== 20_inge =====
-- 20 : rôle « inge » (ingénieur son) : accède à l'agenda, au chat général et à ses calculettes. Rien d'autre.
alter table members drop constraint if exists members_role_check;
alter table members add constraint members_role_check check (role in ('admin','benevole','securite','inge'));
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid='invites'::regclass and contype='c' and pg_get_constraintdef(oid) like '%securite%' loop
    execute format('alter table invites drop constraint %I',c); end loop;
  alter table invites add constraint invites_role_check check (role in ('admin','benevole','securite','inge'));
end $$;
-- fonctions qui valident le rôle : on remplace la liste autorisée
do $$ declare f record; d text; begin
  for f in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.prokind='f' and pg_get_functiondef(p.oid) like '%not in (''admin'',''benevole'',''securite'')%' loop
    d:=replace(pg_get_functiondef(f.oid),'not in (''admin'',''benevole'',''securite'')','not in (''admin'',''benevole'',''securite'',''inge'')');
    execute d; end loop;
end $$;
drop policy if exists b_events on events;
create policy b_events on events for select using (my_role(company_id) in ('admin','benevole','securite','inge'));
drop policy if exists b_shifts on shifts;
create policy b_shifts on shifts for select using (my_role(company_id) in ('admin','benevole','securite','inge'));
drop policy if exists m_read on messages;
drop policy if exists m_write on messages;
create policy m_read on messages for select using (
  case my_role(company_id) when 'admin' then true when 'benevole' then channel in ('general','bar')
       when 'securite' then channel in ('general','securite') when 'inge' then channel='general' else false end);
create policy m_write on messages for insert with check (user_id=auth.uid() and
  case my_role(company_id) when 'admin' then true when 'benevole' then channel in ('general','bar')
       when 'securite' then channel in ('general','securite') when 'inge' then channel='general' else false end);
notify pgrst, 'reload schema';


-- ===== 21_permissions =====
-- 21 : permissions en plus du rôle + changement de rôle. Appliqué côté serveur (RLS), pas seulement dans l'écran.
-- Un droit s'AJOUTE au rôle de base (les règles RLS s'additionnent). Jamais donnés : équipe, réglages, plateforme, vitrine, historique des actions.
alter table members add column if not exists perms text[] not null default '{}';

create or replace function has_perm(c uuid, p text) returns boolean language sql stable security definer set search_path=public as $$
  select my_role(c) is not null and exists (select 1 from members where company_id=c and user_id=auth.uid() and p=any(perms)) $$;

do $$ declare r record; begin
 for r in select * from (values
   ('items','materiel'),('moves','materiel'),('clients','clients'),('quotes','devis'),('payments','devis'),('requests','devis'),
   ('events','evenements'),('shifts','evenements'),('signups','evenements'),('bar_products','bar'),('bar_sales','bar'),('cash_sessions','bar')
 ) as t(tbl,perm) loop
  execute format('drop policy if exists perm_%1$s on %1$I',r.tbl);
  execute format('create policy perm_%1$s on %1$I for all using (has_perm(company_id,%2$L)) with check (has_perm(company_id,%2$L))',r.tbl,r.perm);
 end loop; end $$;
-- le droit « devis » lit aussi les clients (nécessaire pour faire un devis)
drop policy if exists perm_clients_devis on clients;
create policy perm_clients_devis on clients for select using (has_perm(company_id,'devis'));

drop function if exists member_perms(uuid);
create function member_perms(p_company uuid) returns table(user_id uuid, perms text[]) language plpgsql stable security definer set search_path=public as $$
begin if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  return query select m.user_id, m.perms from members m where m.company_id=p_company; end $$;

create or replace function set_member_perms(p_company uuid, p_user uuid, p_perms text[]) returns void language plpgsql security definer set search_path=public as $$
declare ok text[]:=array['materiel','clients','devis','evenements','bar']; x text;
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_user=auth.uid() then raise exception 'tu ne peux pas modifier tes propres droits'; end if;
  p_perms:=coalesce(p_perms,'{}');
  foreach x in array p_perms loop if not (x=any(ok)) then raise exception 'droit inconnu : %',x; end if; end loop;
  update members set perms=(select coalesce(array_agg(distinct v),'{}') from unnest(p_perms) v) where company_id=p_company and user_id=p_user;
  if not found then raise exception 'membre introuvable'; end if;
  insert into audit_log(company_id,action,detail) values (p_company,'members:perms',jsonb_build_object('user',p_user,'perms',p_perms));
end $$;

create or replace function set_member_role(p_company uuid, p_user uuid, p_role text) returns void language plpgsql security definer set search_path=public as $$
begin
  if my_role(p_company) is distinct from 'admin' then raise exception 'réservé aux admins'; end if;
  if p_user=auth.uid() then raise exception 'tu ne peux pas changer ton propre rôle'; end if;
  if p_role not in ('admin','benevole','securite','inge') then raise exception 'rôle invalide'; end if;
  update members set role=p_role where company_id=p_company and user_id=p_user;
  if not found then raise exception 'membre introuvable'; end if;
  insert into audit_log(company_id,action,detail) values (p_company,'members:role',jsonb_build_object('user',p_user,'role',p_role));
end $$;

revoke all on function has_perm(uuid,text),member_perms(uuid),set_member_perms(uuid,uuid,text[]),set_member_role(uuid,uuid,text) from public, anon;
grant execute on function has_perm(uuid,text),member_perms(uuid),set_member_perms(uuid,uuid,text[]),set_member_role(uuid,uuid,text) to authenticated;
notify pgrst, 'reload schema';

-- ===== droits d'accès (tables) =====
grant usage on schema public to anon, authenticated;
grant select,insert,update,delete on all tables in schema public to authenticated;
revoke all on all tables in schema public from anon;
revoke all on creators, platform_admins, access_requests from authenticated;

grant execute on function list_plans() to anon;
