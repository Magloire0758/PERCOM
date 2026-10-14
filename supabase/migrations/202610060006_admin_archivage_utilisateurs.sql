-- =====================================================================
-- PERCOM — Admin CRUD — archivage sûr des utilisateurs
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Le profil public.agents est conservé pour les fiches, rapports et audits.
-- La route serveur effectue ensuite un soft delete Supabase Auth. Un DELETE
-- Auth classique est interdit par conception : agents.user_id est en cascade.
-- =====================================================================

do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.equipes') is null
     or to_regtype('public.agent_zones') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null
     or to_regprocedure('public.admin_toggle_agent_statut(uuid,boolean)') is null
     or to_regprocedure('public.admin_annuaire_utilisateurs(text,uuid,uuid,text,text,integer,integer)') is null then
    raise exception using
      errcode = 'P0001',
      message = 'BASE_INCORRECTE: migration réservée au projet Supabase PERCOM kuussvvtjjajvasfksnj.';
  end if;

  if not exists (
    select 1
      from pg_constraint c
     where c.conrelid = 'public.agents'::regclass
       and c.contype = 'f'
       and pg_get_constraintdef(c.oid) ilike '%FOREIGN KEY (user_id)%REFERENCES auth.users(id)%ON DELETE CASCADE%'
  ) then
    raise exception using
      errcode = 'P0001',
      message = 'PREREQUIS_ABSENT: relation agents.user_id vers auth.users non reconnue.';
  end if;
end;
$preflight$;

alter table public.agents
  add column if not exists archive_at timestamptz,
  add column if not exists archive_par uuid references public.agents(id) on delete set null,
  add column if not exists archive_motif text,
  add column if not exists auth_archivage_etat text not null default 'aucun',
  add column if not exists auth_archivage_erreur text;

alter table public.agents
  drop constraint if exists agents_auth_archivage_etat_check;
alter table public.agents
  add constraint agents_auth_archivage_etat_check
  check (auth_archivage_etat in ('aucun', 'en_cours', 'termine', 'erreur')) not valid;
alter table public.agents validate constraint agents_auth_archivage_etat_check;

comment on column public.agents.archive_at is
  'Date d’archivage métier. Le profil est conservé ; Auth est soft-deleted par la route serveur.';
comment on column public.agents.auth_archivage_etat is
  'Coordination de l’archivage avec Supabase Auth : aucun, en_cours, termine ou erreur.';

create index if not exists idx_agents_archive_at on public.agents(archive_at);

-- Jeton interne : les colonnes d’archivage ne sont jamais modifiables par un
-- UPDATE PostgREST direct, même pour un administrateur authentifié.
create table if not exists public._mutation_agents_archive_jetons (
  txid bigint not null,
  agent_id uuid not null,
  operation text not null check (operation in ('preparer', 'finaliser')),
  created_at timestamptz not null default now(),
  primary key (txid, agent_id, operation)
);
alter table public._mutation_agents_archive_jetons enable row level security;
revoke all on table public._mutation_agents_archive_jetons from public, anon, authenticated;

create or replace function public._agents_archive_guard()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
declare
  v_operation text;
begin
  if new.archive_at is not distinct from old.archive_at
     and new.archive_par is not distinct from old.archive_par
     and new.archive_motif is not distinct from old.archive_motif
     and new.auth_archivage_etat is not distinct from old.auth_archivage_etat
     and new.auth_archivage_erreur is not distinct from old.auth_archivage_erreur then
    return new;
  end if;

  select j.operation into v_operation
    from public._mutation_agents_archive_jetons j
   where j.txid = txid_current()
     and j.agent_id = old.id
   order by case j.operation when 'preparer' then 1 else 2 end
   limit 1;

  if v_operation is null then
    raise exception 'Les informations d’archivage sont réservées aux opérations administratives sécurisées.';
  end if;

  delete from public._mutation_agents_archive_jetons
   where txid = txid_current()
     and agent_id = old.id
     and operation = v_operation;
  return new;
end;
$function$;

drop trigger if exists trg_agents_archive_guard on public.agents;
create trigger trg_agents_archive_guard
before update of archive_at, archive_par, archive_motif,
                 auth_archivage_etat, auth_archivage_erreur
on public.agents
for each row execute function public._agents_archive_guard();

create or replace function public.admin_preparer_archivage_agent(
  p_agent_id uuid,
  p_motif text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_cible public.agents;
  v_admin_ok boolean;
  v_autres_admin integer := 0;
  v_nouveau_referent uuid;
  v_zones_retirees integer := 0;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_agent_id is null then raise exception 'Utilisateur requis.'; end if;
  if p_agent_id = v_moi.id then raise exception 'Vous ne pouvez pas archiver votre propre compte.'; end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    raise exception 'Un motif d’au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  perform pg_advisory_xact_lock(hashtext('percom_admin_archivage_agent'));

  select (a.role = 'admin' and a.actif is true
          and coalesce(a.statut, '') = 'actif' and a.archive_at is null)
    into v_admin_ok
    from public.agents a
   where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_cible from public.agents where id = p_agent_id for update;
  if not found then raise exception 'Utilisateur introuvable.'; end if;
  if v_cible.user_id is null then raise exception 'Ce profil ne possède pas de compte Auth associé.'; end if;

  if v_cible.archive_at is not null then
    if v_cible.auth_archivage_etat = 'termine' then
      return jsonb_build_object(
        'ok', true, 'agent_id', v_cible.id, 'user_id', v_cible.user_id,
        'deja_archive', true, 'auth_archivage_etat', 'termine'
      );
    end if;
    insert into public._mutation_agents_archive_jetons(txid, agent_id, operation)
    values (txid_current(), v_cible.id, 'preparer');
    update public.agents
       set auth_archivage_etat = 'en_cours', auth_archivage_erreur = null
     where id = v_cible.id;
    return jsonb_build_object(
      'ok', true, 'agent_id', v_cible.id, 'user_id', v_cible.user_id,
      'reprise', true, 'auth_archivage_etat', 'en_cours'
    );
  end if;

  if v_cible.role = 'admin'
     and v_cible.actif is true and coalesce(v_cible.statut, '') = 'actif' then
    select count(*) into v_autres_admin
      from public.agents a
     where a.role = 'admin' and a.actif is true
       and coalesce(a.statut, '') = 'actif'
       and a.archive_at is null and a.id <> v_cible.id;
    if v_autres_admin = 0 then
      raise exception 'Impossible d’archiver le dernier administrateur actif.';
    end if;
  end if;

  -- Un chef archivé ne reste jamais référent. Les autres chefs de l’équipe
  -- conservent leur rôle et l’un d’eux devient référent si possible.
  if v_cible.equipe_id is not null then
    perform 1 from public.equipes where id = v_cible.equipe_id for update;
    if exists (
      select 1 from public.equipes e
       where e.id = v_cible.equipe_id and e.chef_id = v_cible.id
    ) then
      select a.id into v_nouveau_referent
        from public.agents a
       where a.equipe_id = v_cible.equipe_id and a.role = 'chef'
         and a.id <> v_cible.id and a.actif is true
         and coalesce(a.statut, '') = 'actif' and a.archive_at is null
       order by a.created_at asc nulls last, a.id asc
       limit 1;
      update public.equipes set chef_id = v_nouveau_referent
       where id = v_cible.equipe_id;
    end if;
  end if;

  delete from public.agent_zones where agent_id = v_cible.id;
  get diagnostics v_zones_retirees = row_count;

  insert into public._mutation_agents_archive_jetons(txid, agent_id, operation)
  values (txid_current(), v_cible.id, 'preparer');
  update public.agents
     set actif = false,
         statut = 'bloque',
         archive_at = now(),
         archive_par = v_moi.id,
         archive_motif = btrim(p_motif),
         auth_archivage_etat = 'en_cours',
         auth_archivage_erreur = null
   where id = v_cible.id;

  perform public._audit_admin(
    'archiver_agent', 'agent', v_cible.id,
    jsonb_build_object(
      'actif', v_cible.actif, 'statut', v_cible.statut,
      'role', v_cible.role, 'agence_id', v_cible.agence_id,
      'equipe_id', v_cible.equipe_id
    ),
    jsonb_build_object(
      'actif', false, 'statut', 'bloque',
      'auth_archivage_etat', 'en_cours',
      'zones_retirees', v_zones_retirees,
      'chef_referent', v_nouveau_referent
    ),
    btrim(p_motif)
  );

  return jsonb_build_object(
    'ok', true, 'agent_id', v_cible.id, 'user_id', v_cible.user_id,
    'auth_archivage_etat', 'en_cours'
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Appelée exclusivement par la route serveur avec la clé service_role.
create or replace function public.admin_finaliser_archivage_agent(
  p_agent_id uuid,
  p_succes boolean,
  p_erreur text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_cible public.agents;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    return jsonb_build_object('ok', false, 'erreur', 'Contexte serveur requis.');
  end if;
  if p_agent_id is null or p_succes is null then raise exception 'Paramètres incomplets.'; end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_archivage_agent'));
  select * into v_cible from public.agents where id = p_agent_id for update;
  if not found or v_cible.archive_at is null then raise exception 'Archivage préparé introuvable.'; end if;

  insert into public._mutation_agents_archive_jetons(txid, agent_id, operation)
  values (txid_current(), v_cible.id, 'finaliser');
  update public.agents
     set auth_archivage_etat = case when p_succes then 'termine' else 'erreur' end,
         auth_archivage_erreur = case
           when p_succes then null
           else left(coalesce(nullif(btrim(p_erreur), ''), 'Échec du soft delete Auth.'), 500)
         end
   where id = v_cible.id;

  return jsonb_build_object(
    'ok', true, 'agent_id', v_cible.id,
    'auth_archivage_etat', case when p_succes then 'termine' else 'erreur' end
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Un profil archivé ne peut jamais être réactivé par la RPC de suspension.
create or replace function public.admin_toggle_agent_statut(
  p_agent_id uuid,
  p_actif boolean
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_cible public.agents;
  v_statut text;
  v_autres_admin integer;
  v_moi_id uuid;
  v_moi_ok boolean;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  v_moi_id := v_moi.id;
  if p_agent_id is null then raise exception 'Utilisateur requis.'; end if;
  if p_actif is null then raise exception 'Le statut actif ou suspendu est requis.'; end if;
  if p_agent_id = v_moi_id then raise exception 'Vous ne pouvez pas modifier votre propre statut.'; end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  select (a.role = 'admin' and a.actif is true
          and coalesce(a.statut, '') = 'actif' and a.archive_at is null)
    into v_moi_ok from public.agents a where a.id = v_moi_id;
  if coalesce(v_moi_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_cible from public.agents where id = p_agent_id for update;
  if not found then raise exception 'Utilisateur introuvable.'; end if;
  if v_cible.archive_at is not null then
    raise exception 'Un compte archivé ne peut pas être réactivé. Créez un nouveau compte si nécessaire.';
  end if;

  if p_actif is not true and v_cible.role = 'admin'
     and v_cible.actif is true and coalesce(v_cible.statut, '') = 'actif' then
    select count(*) into v_autres_admin from public.agents a
     where a.role = 'admin' and a.actif is true
       and coalesce(a.statut, '') = 'actif' and a.archive_at is null
       and a.id <> p_agent_id;
    if v_autres_admin = 0 then
      raise exception 'Impossible de suspendre le dernier administrateur actif.';
    end if;
  end if;

  v_statut := case when p_actif then 'actif' else 'bloque' end;
  update public.agents set actif = p_actif, statut = v_statut where id = p_agent_id;
  perform public._audit_admin(
    'toggle_agent_statut', 'agent', p_agent_id,
    jsonb_build_object('actif', v_cible.actif, 'statut', v_cible.statut),
    jsonb_build_object('actif', p_actif, 'statut', v_statut), null
  );
  return jsonb_build_object('ok', true, 'agent_id', p_agent_id, 'actif', p_actif, 'statut', v_statut);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Annuaire réémis à signature identique avec état d’archivage et filtre dédié.
create or replace function public.admin_annuaire_utilisateurs(
  p_role text default null,
  p_agence_id uuid default null,
  p_equipe_id uuid default null,
  p_etat text default null,
  p_recherche text default null,
  p_page integer default 1,
  p_taille integer default 20
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_offset integer;
  v_total integer;
  v_lignes jsonb;
  v_rech text;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_etat is not null and p_etat not in ('actif', 'suspendu', 'archive') then
    return jsonb_build_object('ok', false, 'erreur', 'État invalide.');
  end if;
  if p_role is not null and p_role not in ('agent', 'chef', 'responsable', 'dg', 'admin') then
    return jsonb_build_object('ok', false, 'erreur', 'Rôle invalide.');
  end if;
  if p_recherche is null or btrim(p_recherche) = '' then
    v_rech := null;
  else
    v_rech := '%' || replace(replace(replace(p_recherche, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;
  p_page := greatest(coalesce(p_page, 1), 1);
  p_taille := least(greatest(coalesce(p_taille, 20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  select count(*) into v_total from public.agents a
   where (p_role is null or a.role = p_role)
     and (p_agence_id is null or (p_agence_id = v_sans and a.agence_id is null)
          or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
     and (p_equipe_id is null or (p_equipe_id = v_sans and a.equipe_id is null)
          or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
     and (p_etat is null
          or (p_etat = 'archive' and a.archive_at is not null)
          or (p_etat = 'actif' and a.archive_at is null and a.actif is true and coalesce(a.statut, '') = 'actif')
          or (p_etat = 'suspendu' and a.archive_at is null and not (a.actif is true and coalesce(a.statut, '') = 'actif')))
     and (v_rech is null or a.nom ilike v_rech escape '\' or a.prenom ilike v_rech escape '\'
          or a.email ilike v_rech escape '\' or a.telephone ilike v_rech escape '\');

  select coalesce(jsonb_agg(x order by x.nom, x.prenom, x.id), '[]'::jsonb)
    into v_lignes
    from (
      select a.id, a.nom, a.prenom, a.email, a.telephone, a.role, a.actif, a.statut,
             case when a.archive_at is not null then 'archive'
                  when a.actif is true and coalesce(a.statut, '') = 'actif' then 'actif'
                  else 'suspendu' end as etat_compte,
             a.agence_id, ag.nom as agence_nom, a.equipe_id, eq.nom as equipe_nom,
             a.created_at, a.archive_at, a.archive_par, a.archive_motif,
             a.auth_archivage_etat, a.auth_archivage_erreur
        from public.agents a
        left join public.agences ag on ag.id = a.agence_id
        left join public.equipes eq on eq.id = a.equipe_id
       where (p_role is null or a.role = p_role)
         and (p_agence_id is null or (p_agence_id = v_sans and a.agence_id is null)
              or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
         and (p_equipe_id is null or (p_equipe_id = v_sans and a.equipe_id is null)
              or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
         and (p_etat is null
              or (p_etat = 'archive' and a.archive_at is not null)
              or (p_etat = 'actif' and a.archive_at is null and a.actif is true and coalesce(a.statut, '') = 'actif')
              or (p_etat = 'suspendu' and a.archive_at is null and not (a.actif is true and coalesce(a.statut, '') = 'actif')))
         and (v_rech is null or a.nom ilike v_rech escape '\' or a.prenom ilike v_rech escape '\'
              or a.email ilike v_rech escape '\' or a.telephone ilike v_rech escape '\')
       order by a.nom, a.prenom, a.id limit p_taille offset v_offset
    ) x;

  return jsonb_build_object(
    'ok', true, 'total_filtre', v_total, 'page', p_page, 'taille', p_taille,
    'filtres', jsonb_build_object('role', p_role, 'agence_id', p_agence_id,
      'equipe_id', p_equipe_id, 'etat', p_etat, 'recherche', p_recherche),
    'utilisateurs', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public._agents_archive_guard() from public, anon, authenticated;
revoke execute on function public.admin_preparer_archivage_agent(uuid, text) from public, anon;
revoke execute on function public.admin_finaliser_archivage_agent(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_preparer_archivage_agent(uuid, text) to authenticated;
grant execute on function public.admin_finaliser_archivage_agent(uuid, boolean, text) to service_role;
grant execute on function public.admin_toggle_agent_statut(uuid, boolean) to authenticated, service_role;
grant execute on function public.admin_annuaire_utilisateurs(text, uuid, uuid, text, text, integer, integer) to authenticated, service_role;

-- Vérification après exécution :
-- select column_name from information_schema.columns
-- where table_schema='public' and table_name='agents'
--   and column_name in ('archive_at','archive_par','archive_motif','auth_archivage_etat','auth_archivage_erreur');
-- select p.proname, p.proacl from pg_proc p join pg_namespace n on n.oid=p.pronamespace
-- where n.nspname='public' and p.proname in ('admin_preparer_archivage_agent','admin_finaliser_archivage_agent');
-- =====================================================================
