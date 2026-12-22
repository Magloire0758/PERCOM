-- =====================================================================
-- PERCOM — Retours RI, LOT R4 étape 1 : cohérence fiche ↔ zone ↔ agence
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend de 202612220001.
--
-- Objectif du LOT R4 : rapports par zone, par agence et par collaborateur justes même après
-- une mutation. Une zone appartient toujours à une agence : l'agence d'une fiche est donc
-- CELLE DE SA ZONE.
--
-- 1) _agence_agent_a_date(agent, date) (interne) : agence du collaborateur à une date, d'après
--    agent_affectations_historique ; à défaut, son agence actuelle.
-- 2) _fiches_zone_agence_guard (remplacée — fonction trigger créée le 2026-12-22) :
--      * nouvelle fiche : zone obligatoire ; agence de la fiche = agence de la zone ;
--        REFUS si cette agence n'est pas celle du collaborateur à la date de la fiche
--        (cas typique : collaborateur muté qui a gardé une zone de son ancienne agence) ;
--      * changement de zone d'une fiche existante (éditeur admin) : même contrôle, l'agence
--        suit la nouvelle zone ;
--      * fiche sans zone (antérieure à la zone obligatoire) : agence inchangée ;
--      * rattachement manuel (outil admin) : inchangé, l'administrateur choisit agence et zone ;
--      * équipe : figée à la saisie (équipe du collaborateur) si la procédure ne l'a pas fournie.
--        Les anciennes fiches sans équipe restent sans équipe (décision du 2026-12-23).
-- 3) Correction idempotente : toute fiche avec zone prend l'agence de sa zone.
-- 4) controle_coherence_fiches() (lecture admin/DG) : fiches sans agence, fiches dont l'agence
--    diffère de celle de leur zone (attendu 0), fiches sans équipe, collaborateurs affectés à une
--    zone d'une autre agence que la leur (à corriger : ils ne pourront pas saisir sur cette zone).
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public._fiches_zone_agence_guard()') is null
     or to_regclass('public.agent_affectations_historique') is null
     or to_regprocedure('public._agent_courant()') is null
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'fiches_journalieres' and column_name = 'agence_id') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après la migration 202612220001.';
  end if;
end;
$preflight$;

-- 1) Agence d'un collaborateur à une date ---------------------------------------
create or replace function public._agence_agent_a_date(p_agent_id uuid, p_date date)
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select h.agence_id from public.agent_affectations_historique h
      where h.agent_id = p_agent_id and p_date between h.date_debut and coalesce(h.date_fin, 'infinity'::date)
      order by h.date_debut desc limit 1),
    (select a.agence_id from public.agents a where a.id = p_agent_id));
$$;
revoke execute on function public._agence_agent_a_date(uuid, date) from public, anon, authenticated;

-- 2) Contrôle à l'enregistrement --------------------------------------------------
create or replace function public._fiches_zone_agence_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_zone_agence uuid;
  v_agent_agence uuid;
  v_zone_libelle text;
begin
  -- Rattachement / annulation : l'administrateur choisit explicitement agence et zone.
  if coalesce(current_setting('percom.rattachement_zone', true), '') = '1' then
    return NEW;
  end if;

  if tg_op = 'UPDATE' and OLD.zone_id is not null and NEW.zone_id is null then
    raise exception 'La zone d''une fiche ne peut pas être retirée.';
  end if;

  if tg_op = 'INSERT' then
    if NEW.zone_id is null then
      raise exception 'Fiche refusée : la zone est obligatoire. Choisissez la zone de la fiche ; si aucune zone ne vous est affectée, demandez à l''administration de vous en affecter une.';
    end if;
    NEW.equipe_id := coalesce(NEW.equipe_id, (select a.equipe_id from public.agents a where a.id = NEW.agent_id));
  end if;

  if tg_op = 'INSERT' or NEW.zone_id is distinct from OLD.zone_id then
    -- Nouvelle fiche ou changement de zone : l'agence est celle de la zone, qui doit être
    -- l'agence du collaborateur à la date de la fiche.
    select z.agence_id, z.nom || ' #' || z.numero into v_zone_agence, v_zone_libelle
      from public.zones z where z.id = NEW.zone_id;
    if v_zone_agence is null then
      raise exception 'Fiche refusée : la zone choisie n''est rattachée à aucune agence.';
    end if;
    v_agent_agence := public._agence_agent_a_date(NEW.agent_id, NEW."date");
    if v_agent_agence is null then
      raise exception 'Fiche refusée : le collaborateur n''est rattaché à aucune agence. Contactez l''administration.';
    end if;
    if v_zone_agence <> v_agent_agence then
      raise exception 'Fiche refusée : la zone % appartient à l''agence %, alors que le collaborateur est rattaché à l''agence %. Faites corriger ses zones (page Affectation zones).',
        v_zone_libelle,
        (select nom from public.agences where id = v_zone_agence),
        (select nom from public.agences where id = v_agent_agence);
    end if;
    NEW.agence_id := v_zone_agence;
    return NEW;
  end if;

  -- Fiche existante sans changement de zone : l'agence figée ne bouge pas.
  NEW.agence_id := coalesce(OLD.agence_id,
                            (select z.agence_id from public.zones z where z.id = NEW.zone_id),
                            public._agence_agent_a_date(NEW.agent_id, NEW."date"));
  return NEW;
end $$;
revoke execute on function public._fiches_zone_agence_guard() from public, anon, authenticated;

-- 3) Correction idempotente : l'agence d'une fiche avec zone est celle de sa zone ------
-- (attendu : 0 ligne, la reprise du 2026-12-22 l'a déjà fait ; contrôle des agences désactivé
--  pour cette correction technique, qui ne change pas de zone.)
do $correction$
begin
  perform set_config('percom.rattachement_zone', '1', true);
  update public.fiches_journalieres f
     set agence_id = z.agence_id
    from public.zones z
   where z.id = f.zone_id and f.agence_id is distinct from z.agence_id;
  perform set_config('percom.rattachement_zone', '', true);
end;
$correction$;

-- 4) Contrôle de cohérence (admin / DG) ------------------------------------------------
create or replace function public.controle_coherence_fiches()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role::text not in ('admin', 'dg') then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à l''administration et à la direction.');
  end if;

  return jsonb_build_object(
    'ok', true,
    'fiches_sans_agence', (select count(*) from public.fiches_journalieres where agence_id is null),
    'fiches_agence_incoherente', (select count(*) from public.fiches_journalieres f join public.zones z on z.id = f.zone_id
                                   where f.agence_id is distinct from z.agence_id),
    'fiches_sans_equipe', (select count(*) from public.fiches_journalieres where equipe_id is null
                             and coalesce(statut_validation, '') <> 'annulee'),
    'zones_hors_agence', coalesce((
      select jsonb_agg(jsonb_build_object(
               'agent_id', a.id, 'prenom', a.prenom, 'nom', a.nom, 'actif', a.actif,
               'agence_id', a.agence_id, 'agence_nom', aa.nom,
               'zone_id', z.id, 'zone', z.nom || ' #' || z.numero, 'zone_agence_id', z.agence_id, 'zone_agence_nom', za.nom)
             order by a.nom, a.prenom, z.numero)
        from public.agent_zones az
        join public.agents a on a.id = az.agent_id
        join public.zones z on z.id = az.zone_id
        left join public.agences aa on aa.id = a.agence_id
        left join public.agences za on za.id = z.agence_id
       where z.agence_id is distinct from a.agence_id), '[]'::jsonb)
  );
end $$;
revoke execute on function public.controle_coherence_fiches() from public, anon;
grant execute on function public.controle_coherence_fiches() to authenticated;

-- Vérification (lecture seule) : select public.controle_coherence_fiches();  -- en tant qu'admin connecté
-- ou, dans l'éditeur SQL :
-- select count(*) filter (where f.agence_id is distinct from z.agence_id) as incoherentes
--   from public.fiches_journalieres f join public.zones z on z.id = f.zone_id;          -- attendu : 0
-- select a.prenom, a.nom, aa.nom as agence, z.nom || ' #' || z.numero as zone, za.nom as agence_de_la_zone
--   from public.agent_zones az join public.agents a on a.id = az.agent_id join public.zones z on z.id = az.zone_id
--   left join public.agences aa on aa.id = a.agence_id left join public.agences za on za.id = z.agence_id
--  where z.agence_id is distinct from a.agence_id;                                       -- à corriger s'il y en a
