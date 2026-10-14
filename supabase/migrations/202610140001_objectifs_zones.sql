-- PERCOM — Objectifs pilotés par la zone : socle (L1, table dédiée)
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT.
-- Contrat : docs/sig/PERCOM-OBJECTIFS-ZONES-MODELE-2026-10-14.md
--
-- Modèle : objectif saisi PAR ZONE, en valeur MENSUELLE, avec période de validité
-- [date_debut, date_fin]. Journalier = mensuel / 20. Annuel = mensuel * 12.
-- Agent = somme de ses zones (agent_zones). Agence = somme de ses zones. Réseau = toutes.
-- La table `objectifs` de production (agent/equipe/agence/global, exact-période, Lots 14/15/16)
-- n'est PAS modifiée : le niveau zone vit dans sa propre table, avec son trigger/RLS/unicité.

-- 0) Garde de base : refuser l'exécution hors du projet PERCOM.
do $$
begin
  if not exists (select 1 from information_schema.tables where table_schema='public' and table_name='objectifs')
     or not exists (select 1 from information_schema.tables where table_schema='public' and table_name='agents')
     or not exists (select 1 from information_schema.tables where table_schema='public' and table_name='zones') then
    raise exception 'BASE_INCORRECTE : ce script doit être exécuté sur le projet Supabase PERCOM (tables objectifs/agents/zones absentes).';
  end if;
end $$;

-- 1) Table dédiée.
create table if not exists public.objectifs_zones (
  id            uuid primary key default gen_random_uuid(),
  zone_id       uuid not null references public.zones(id),
  date_debut    date not null,
  date_fin      date not null,
  -- 15 cibles MENSUELLES (mêmes types que public.objectifs)
  cible_montant_smart          numeric,
  cible_montant_caisse         numeric,
  cible_commissions            numeric,
  cible_comptes_dat            integer,
  cible_adhesions              integer,
  cible_lyde_cash              integer,
  cible_depot_dat              numeric,
  cible_depot_dav              numeric,
  cible_depot_pe               numeric,
  cible_reactivations_nb       integer,
  cible_reactivations_montant  numeric,
  cible_augmentations_nb       integer,
  cible_augmentations_montant  numeric,
  cible_assurances_nb          integer,
  cible_assurances_montant     numeric,
  statut        text not null default 'actif',   -- actif | suspendu | supprime
  origine       text not null default 'manuel',
  titre         text,
  description   text,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint objectifs_zones_dates_chk check (date_debut <= date_fin),
  constraint objectifs_zones_statut_chk check (statut in ('actif','suspendu','supprime'))
);

-- Doublon exact (même zone, même fenêtre) interdit hors 'supprime'.
create unique index if not exists uniq_objectifs_zones_fenetre
  on public.objectifs_zones (zone_id, date_debut, date_fin)
  where statut <> 'supprime';
create index if not exists idx_objectifs_zones_zone on public.objectifs_zones (zone_id);

-- 2) Trigger d'invariants (données). Le rôle est contrôlé dans la RPC d'écriture.
create or replace function public._objectifs_zones_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if NEW.zone_id is null then
    raise exception 'Objectif zone : zone_id requis.';
  end if;
  perform 1 from public.zones where id = NEW.zone_id;
  if not found then
    raise exception 'Objectif zone : zone introuvable.';
  end if;
  if NEW.date_debut is null or NEW.date_fin is null or NEW.date_debut > NEW.date_fin then
    raise exception 'Objectif zone : période de validité invalide.';
  end if;
  NEW.updated_at := now();
  return NEW;
end $$;

drop trigger if exists trg_objectifs_zones_guard on public.objectifs_zones;
create trigger trg_objectifs_zones_guard
  before insert or update on public.objectifs_zones
  for each row execute function public._objectifs_zones_guard();

-- 3) RLS : lecture bornée (écran de définition). Écritures via RPC SECURITY DEFINER seulement.
alter table public.objectifs_zones enable row level security;

drop policy if exists objectifs_zones_select on public.objectifs_zones;
create policy objectifs_zones_select on public.objectifs_zones
  for select to authenticated
  using (
    exists (
      select 1 from public.agents a
      where a.user_id = auth.uid() and a.actif is true and a.statut = 'actif'
        and (
          a.role in ('admin','dg')
          or (a.role = 'responsable'
              and exists (select 1 from public.zones z where z.id = objectifs_zones.zone_id and z.agence_id = a.agence_id))
        )
    )
  );
-- Aucune policy insert/update/delete : les écritures passent par les RPC ci-dessous.

grant select on public.objectifs_zones to authenticated;

-- 4) Validation commune des cibles (interne).
--    Refuse non numérique, négatif, NaN, et non-entier pour les compteurs.
create or replace function public._objectifs_zones_valider_cibles(p_cibles jsonb)
returns text
language plpgsql
immutable
as $$
declare
  v_keys text[] := array[
    'cible_montant_smart','cible_montant_caisse','cible_commissions','cible_comptes_dat','cible_adhesions',
    'cible_lyde_cash','cible_depot_dat','cible_depot_dav','cible_depot_pe',
    'cible_reactivations_nb','cible_reactivations_montant','cible_augmentations_nb','cible_augmentations_montant',
    'cible_assurances_nb','cible_assurances_montant'];
  v_entiers text[] := array['cible_comptes_dat','cible_adhesions','cible_lyde_cash',
    'cible_reactivations_nb','cible_augmentations_nb','cible_assurances_nb'];
  k text; v numeric;
begin
  if p_cibles is not null and jsonb_typeof(p_cibles) <> 'object' then
    return 'cibles_invalides';
  end if;
  foreach k in array v_keys loop
    begin
      v := coalesce((p_cibles->>k)::numeric, 0);
    exception when others then
      return 'cibles_invalides';
    end;
    if v is null or v = 'NaN'::numeric or v < 0 then
      return 'cibles_invalides';
    end if;
    if k = any(v_entiers) and v <> trunc(v) then
      return 'cibles_invalides';
    end if;
  end loop;
  return null;
end $$;

revoke execute on function public._objectifs_zones_valider_cibles(jsonb) from public, anon, authenticated;

-- 5) RPC d'écriture : créer/mettre à jour un objectif de zone.
create or replace function public.objectifs_zone_definir(
  p_zone_id    uuid,
  p_date_debut date,
  p_date_fin   date,
  p_cibles     jsonb,
  p_titre      text default null,
  p_description text default null,
  p_id         uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text; v_ag uuid; v_self uuid; v_actif boolean; v_statut text;
  v_zag uuid; v_err text; v_overlap boolean; v_id uuid;
begin
  select role::text, agence_id, id, actif, statut::text
    into v_role, v_ag, v_self, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Session non identifiée.');
  end if;
  if coalesce(v_actif,false) is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Compte non actif.');
  end if;

  select agence_id into v_zag from zones where id = p_zone_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'zone_introuvable', 'erreur', 'Zone introuvable.');
  end if;

  if not (v_role in ('admin','dg')
          or (v_role = 'responsable' and v_ag is not distinct from v_zag and v_ag is not null)) then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Droit insuffisant sur cette zone.');
  end if;

  if p_date_debut is null or p_date_fin is null or p_date_debut > p_date_fin then
    return jsonb_build_object('ok', false, 'code', 'dates_invalides', 'erreur', 'Période de validité invalide.');
  end if;

  v_err := public._objectifs_zones_valider_cibles(p_cibles);
  if v_err is not null then
    return jsonb_build_object('ok', false, 'code', v_err, 'erreur', 'Cibles chiffrées invalides.');
  end if;

  -- Sérialise les écritures concurrentes sur la même zone, puis vérifie le chevauchement.
  perform pg_advisory_xact_lock(hashtextextended('objzone:' || p_zone_id::text, 0));
  select exists (
    select 1 from objectifs_zones o
     where o.zone_id = p_zone_id
       and o.statut <> 'supprime'
       and (p_id is null or o.id <> p_id)
       and o.date_debut <= p_date_fin and o.date_fin >= p_date_debut
  ) into v_overlap;
  if v_overlap then
    return jsonb_build_object('ok', false, 'code', 'chevauchement',
      'erreur', 'Un objectif actif existe déjà pour cette zone sur une période qui se chevauche.');
  end if;

  if p_id is null then
    insert into objectifs_zones (
      zone_id, date_debut, date_fin, titre, description, origine, created_by,
      cible_montant_smart, cible_montant_caisse, cible_commissions, cible_comptes_dat, cible_adhesions,
      cible_lyde_cash, cible_depot_dat, cible_depot_dav, cible_depot_pe,
      cible_reactivations_nb, cible_reactivations_montant, cible_augmentations_nb, cible_augmentations_montant,
      cible_assurances_nb, cible_assurances_montant
    ) values (
      p_zone_id, p_date_debut, p_date_fin, nullif(btrim(coalesce(p_titre,'')),''),
      nullif(btrim(coalesce(p_description,'')),''), 'manuel', v_self,
      coalesce((p_cibles->>'cible_montant_smart')::numeric,0),
      coalesce((p_cibles->>'cible_montant_caisse')::numeric,0),
      coalesce((p_cibles->>'cible_commissions')::numeric,0),
      coalesce((p_cibles->>'cible_comptes_dat')::numeric,0)::int,
      coalesce((p_cibles->>'cible_adhesions')::numeric,0)::int,
      coalesce((p_cibles->>'cible_lyde_cash')::numeric,0)::int,
      coalesce((p_cibles->>'cible_depot_dat')::numeric,0),
      coalesce((p_cibles->>'cible_depot_dav')::numeric,0),
      coalesce((p_cibles->>'cible_depot_pe')::numeric,0),
      coalesce((p_cibles->>'cible_reactivations_nb')::numeric,0)::int,
      coalesce((p_cibles->>'cible_reactivations_montant')::numeric,0),
      coalesce((p_cibles->>'cible_augmentations_nb')::numeric,0)::int,
      coalesce((p_cibles->>'cible_augmentations_montant')::numeric,0),
      coalesce((p_cibles->>'cible_assurances_nb')::numeric,0)::int,
      coalesce((p_cibles->>'cible_assurances_montant')::numeric,0)
    ) returning id into v_id;
  else
    update objectifs_zones set
      date_debut = p_date_debut, date_fin = p_date_fin,
      titre = nullif(btrim(coalesce(p_titre,'')),''),
      description = nullif(btrim(coalesce(p_description,'')),''),
      cible_montant_smart = coalesce((p_cibles->>'cible_montant_smart')::numeric,0),
      cible_montant_caisse = coalesce((p_cibles->>'cible_montant_caisse')::numeric,0),
      cible_commissions = coalesce((p_cibles->>'cible_commissions')::numeric,0),
      cible_comptes_dat = coalesce((p_cibles->>'cible_comptes_dat')::numeric,0)::int,
      cible_adhesions = coalesce((p_cibles->>'cible_adhesions')::numeric,0)::int,
      cible_lyde_cash = coalesce((p_cibles->>'cible_lyde_cash')::numeric,0)::int,
      cible_depot_dat = coalesce((p_cibles->>'cible_depot_dat')::numeric,0),
      cible_depot_dav = coalesce((p_cibles->>'cible_depot_dav')::numeric,0),
      cible_depot_pe = coalesce((p_cibles->>'cible_depot_pe')::numeric,0),
      cible_reactivations_nb = coalesce((p_cibles->>'cible_reactivations_nb')::numeric,0)::int,
      cible_reactivations_montant = coalesce((p_cibles->>'cible_reactivations_montant')::numeric,0),
      cible_augmentations_nb = coalesce((p_cibles->>'cible_augmentations_nb')::numeric,0)::int,
      cible_augmentations_montant = coalesce((p_cibles->>'cible_augmentations_montant')::numeric,0),
      cible_assurances_nb = coalesce((p_cibles->>'cible_assurances_nb')::numeric,0)::int,
      cible_assurances_montant = coalesce((p_cibles->>'cible_assurances_montant')::numeric,0)
      where id = p_id and zone_id = p_zone_id and statut <> 'supprime';
    if not found then
      return jsonb_build_object('ok', false, 'code', 'introuvable', 'erreur', 'Objectif de zone introuvable.');
    end if;
    v_id := p_id;
  end if;

  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

revoke execute on function public.objectifs_zone_definir(uuid, date, date, jsonb, text, text, uuid) from public, anon;
grant execute on function public.objectifs_zone_definir(uuid, date, date, jsonb, text, text, uuid) to authenticated;

-- 6) RPC de suppression logique.
create or replace function public.objectifs_zone_supprimer(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text; v_ag uuid; v_actif boolean; v_statut text; v_zag uuid;
begin
  select role::text, agence_id, actif, statut::text into v_role, v_ag, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null or coalesce(v_actif,false) is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Compte non autorisé.');
  end if;
  select z.agence_id into v_zag
    from objectifs_zones o join zones z on z.id = o.zone_id where o.id = p_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'introuvable', 'erreur', 'Objectif de zone introuvable.');
  end if;
  if not (v_role in ('admin','dg')
          or (v_role = 'responsable' and v_ag is not distinct from v_zag and v_ag is not null)) then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Droit insuffisant.');
  end if;
  update objectifs_zones set statut = 'supprime' where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.objectifs_zone_supprimer(uuid) from public, anon;
grant execute on function public.objectifs_zone_supprimer(uuid) to authenticated;

-- 7) Dérivation : somme mensuelle des zones couvrant un mois + déclinaison /20 et x12.
create or replace function public._objectifs_zones_somme(
  p_zone_ids uuid[],
  p_mois int,
  p_annee int
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_debut date := make_date(p_annee, p_mois, 1);
  v_fin   date := (make_date(p_annee, p_mois, 1) + interval '1 month - 1 day')::date;
  r record;
  v_obj jsonb := '{}'::jsonb;
  v_keys text[] := array[
    'cible_montant_smart','cible_montant_caisse','cible_commissions','cible_comptes_dat','cible_adhesions',
    'cible_lyde_cash','cible_depot_dat','cible_depot_dav','cible_depot_pe',
    'cible_reactivations_nb','cible_reactivations_montant','cible_augmentations_nb','cible_augmentations_montant',
    'cible_assurances_nb','cible_assurances_montant'];
  k text; m numeric;
begin
  select
    coalesce(sum(o.cible_montant_smart),0)         as cible_montant_smart,
    coalesce(sum(o.cible_montant_caisse),0)        as cible_montant_caisse,
    coalesce(sum(o.cible_commissions),0)           as cible_commissions,
    coalesce(sum(o.cible_comptes_dat),0)           as cible_comptes_dat,
    coalesce(sum(o.cible_adhesions),0)             as cible_adhesions,
    coalesce(sum(o.cible_lyde_cash),0)             as cible_lyde_cash,
    coalesce(sum(o.cible_depot_dat),0)             as cible_depot_dat,
    coalesce(sum(o.cible_depot_dav),0)             as cible_depot_dav,
    coalesce(sum(o.cible_depot_pe),0)              as cible_depot_pe,
    coalesce(sum(o.cible_reactivations_nb),0)      as cible_reactivations_nb,
    coalesce(sum(o.cible_reactivations_montant),0) as cible_reactivations_montant,
    coalesce(sum(o.cible_augmentations_nb),0)      as cible_augmentations_nb,
    coalesce(sum(o.cible_augmentations_montant),0) as cible_augmentations_montant,
    coalesce(sum(o.cible_assurances_nb),0)         as cible_assurances_nb,
    coalesce(sum(o.cible_assurances_montant),0)    as cible_assurances_montant
    into r
    from objectifs_zones o
   where o.zone_id = any(p_zone_ids)
     and o.statut = 'actif'
     and o.date_debut <= v_fin and o.date_fin >= v_debut;

  foreach k in array v_keys loop
    m := coalesce((to_jsonb(r)->>k)::numeric, 0);
    v_obj := v_obj || jsonb_build_object(k, jsonb_build_object(
      'mensuel', m,
      'journalier', round(m / 20.0, 2),
      'annuel', m * 12
    ));
  end loop;
  return v_obj;
end $$;

revoke execute on function public._objectifs_zones_somme(uuid[], int, int) from public, anon, authenticated;

-- 7a) Objectif dérivé d'un agent = somme de ses zones.
create or replace function public.objectifs_agent_depuis_zones(p_agent_id uuid, p_mois int, p_annee int)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare v_role text; v_ag uuid; v_eq uuid; v_self uuid; v_tag uuid; v_teq uuid; v_zones uuid[];
begin
  select role::text, agence_id, equipe_id, id into v_role, v_ag, v_eq, v_self
    from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'erreur', 'Session non identifiée.'); end if;
  select agence_id, equipe_id into v_tag, v_teq from agents where id = p_agent_id;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'Collaborateur introuvable.'); end if;
  if not (v_role in ('admin','dg')
          or v_self = p_agent_id
          or (v_role = 'responsable' and v_ag is not distinct from v_tag and v_ag is not null)
          or (v_role = 'chef' and v_eq is not distinct from v_teq and v_eq is not null)) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès refusé.');
  end if;
  select array(select zone_id from agent_zones where agent_id = p_agent_id) into v_zones;
  return jsonb_build_object('ok', true, 'mois', p_mois, 'annee', p_annee,
    'nb_zones', coalesce(array_length(v_zones,1),0),
    'objectifs', public._objectifs_zones_somme(v_zones, p_mois, p_annee));
end $$;
grant execute on function public.objectifs_agent_depuis_zones(uuid, int, int) to authenticated;

-- 7b) Objectif dérivé d'une agence = somme de ses zones.
create or replace function public.objectifs_agence_depuis_zones(p_agence_id uuid, p_mois int, p_annee int)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare v_role text; v_ag uuid; v_zones uuid[];
begin
  select role::text, agence_id into v_role, v_ag from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'erreur', 'Session non identifiée.'); end if;
  if not (v_role in ('admin','dg')
          or (v_role = 'responsable' and v_ag is not distinct from p_agence_id and v_ag is not null)) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès refusé.');
  end if;
  select array(select id from zones where agence_id = p_agence_id) into v_zones;
  return jsonb_build_object('ok', true, 'mois', p_mois, 'annee', p_annee,
    'nb_zones', coalesce(array_length(v_zones,1),0),
    'objectifs', public._objectifs_zones_somme(v_zones, p_mois, p_annee));
end $$;
grant execute on function public.objectifs_agence_depuis_zones(uuid, int, int) to authenticated;

-- 7c) Objectif dérivé réseau = somme de toutes les zones.
create or replace function public.objectifs_reseau_depuis_zones(p_mois int, p_annee int)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare v_role text; v_zones uuid[];
begin
  select role::text into v_role from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'erreur', 'Session non identifiée.'); end if;
  if v_role not in ('admin','dg') then return jsonb_build_object('ok', false, 'erreur', 'Accès refusé.'); end if;
  select array(select id from zones) into v_zones;
  return jsonb_build_object('ok', true, 'mois', p_mois, 'annee', p_annee,
    'nb_zones', coalesce(array_length(v_zones,1),0),
    'objectifs', public._objectifs_zones_somme(v_zones, p_mois, p_annee));
end $$;
grant execute on function public.objectifs_reseau_depuis_zones(int, int) to authenticated;
