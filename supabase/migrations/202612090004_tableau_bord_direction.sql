-- =====================================================================
-- PERCOM — Tableau de bord direction (RA, DG, Admin) : données complémentaires de la vue d'ensemble
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend du LOT O1.
--
-- NOUVELLE fonction en lecture seule : aucune fonction ni table existante n'est modifiée.
-- tableau_bord_direction(p_date_debut, p_date_fin, p_agence_id, p_statuts) renvoie, sur le périmètre
-- (réseau ou une agence ; le responsable est limité à son agence) :
--   collecte   : SMART de la période et de la même période le mois précédent ;
--   objectifs  : MOIS CIVIL de la fin de période : objectif SMART mensuel des zones en vigueur vs réalisé
--                du 1er du mois à la date de référence, total et par zone, avec la part du mois écoulée ;
--   evolution  : 6 mois jusqu'au mois de fin : réalisé SMART et objectif des zones ;
--   file       : fiches en attente, à corriger, en attente depuis plus de 3 jours ;
--   alertes    : fiches en attente > 3 jours ; régularité de saisie < 70 % (par agence au niveau réseau,
--                par collaborateur au niveau agence) ; zones sans fiche depuis 5 jours ouvrés ;
--                zones sous 50 % de leur objectif du mois à partir de la mi-mois (ou mois terminé).
-- Réalisé des objectifs = fiches de la zone (zone figée) + fiches sans zone des collaborateurs du périmètre,
-- comme le tableau de bord des objectifs. Jours ouvrés = lundi à vendredi (comme agent_regularite).
-- Manquants et surplus volontairement absents de cette première version.
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public._objectifs_zones_periode(uuid[],text,text,date,date)') is null
     or to_regprocedure('public._statuts_valides(text[])') is null
     or to_regclass('public.agent_zones') is null
     or to_regclass('public.objectifs_zones_journal') is null then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après le LOT O1.';
  end if;
end;
$preflight$;

create or replace function public.tableau_bord_direction(
  p_date_debut date,
  p_date_fin   date,
  p_agence_id  uuid   default null,
  p_statuts    text[] default array['validee']
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_actif boolean; v_statut text;
  v_agence uuid;
  v_ref date;                 -- dernier jour écoulé de la période (≤ aujourd'hui)
  v_prec_debut date; v_prec_fin date;
  v_zones uuid[];
  v_mdebut date; v_mfin date; -- mois civil de la date de référence
  v_ecoule numeric;           -- part du mois écoulée (0..1)
  v_collecte jsonb; v_objectifs jsonb; v_evolution jsonb; v_file jsonb;
  v_fiches_anciennes jsonb; v_regularite jsonb; v_sans_fiche jsonb; v_retard jsonb;
  v_jours_ouvres int;
begin
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut
     or p_date_fin - p_date_debut > 366 then
    return jsonb_build_object('ok', false, 'erreur', 'Période invalide (366 jours au plus).');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  select role::text, agence_id, actif, statut::text into v_role, v_cag, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null or coalesce(v_actif, false) is not true or coalesce(v_statut, '') <> 'actif' then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if v_role in ('admin', 'dg') then
    v_agence := p_agence_id;
  elsif v_role = 'responsable' then
    if v_cag is null then return jsonb_build_object('ok', false, 'erreur', 'Responsable sans agence.'); end if;
    v_agence := v_cag;
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à la direction et aux responsables d''agence.');
  end if;

  v_ref := least(p_date_fin, current_date);
  v_prec_debut := (p_date_debut - interval '1 month')::date;
  v_prec_fin   := (p_date_fin   - interval '1 month')::date;
  v_mdebut := date_trunc('month', v_ref::timestamp)::date;
  v_mfin   := (v_mdebut + interval '1 month - 1 day')::date;
  v_ecoule := (v_ref - v_mdebut + 1)::numeric / (v_mfin - v_mdebut + 1);
  select array(select z.id from zones z where v_agence is null or z.agence_id = v_agence) into v_zones;

  -- 1) Collecte SMART : période et même période du mois précédent (agence du collaborateur).
  select jsonb_build_object(
      'actuel', coalesce(sum(f.montant_smart) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'precedent', coalesce(sum(f.montant_smart) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'debut_precedent', v_prec_debut, 'fin_precedent', v_prec_fin)
    into v_collecte
    from fiches_journalieres f join agents a on a.id = f.agent_id
   where f.statut_validation = any(p_statuts)
     and a.role::text in ('agent', 'chef')
     and (v_agence is null or a.agence_id = v_agence)
     and f."date" between least(v_prec_debut, p_date_debut) and p_date_fin;

  -- 2) Objectifs SMART des zones du mois de référence, réalisé du 1er du mois à la date de référence.
  with obj as (
    select p.zone_id, p.objectif
      from public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', v_mdebut, v_mfin) p
  ),
  rea as (
    select f.zone_id, coalesce(sum(f.montant_smart), 0) as realise
      from fiches_journalieres f join agents a on a.id = f.agent_id
     where f.statut_validation = any(p_statuts)
       and f."date" between v_mdebut and v_ref
       and a.role::text in ('agent', 'chef')
       and ((f.zone_id is not null and f.zone_id = any(v_zones))
            or (f.zone_id is null and (v_agence is null or a.agence_id = v_agence)))
     group by f.zone_id
  ),
  lignes as (
    select z.id as zone_id, z.nom as zone_nom, z.numero as zone_numero, ag.nom as agence_nom,
           coalesce(o.objectif, 0) as objectif, coalesce(r.realise, 0) as realise
      from zones z
      left join agences ag on ag.id = z.agence_id
      left join obj o on o.zone_id = z.id
      left join rea r on r.zone_id = z.id
     where z.id = any(v_zones)
       and (z.actif is not false or r.realise is not null)
       and (o.objectif is not null or r.realise is not null)
  )
  select jsonb_build_object(
      'mois', to_char(v_mdebut, 'YYYY-MM'), 'debut', v_mdebut, 'fin', v_mfin, 'reference', v_ref,
      'part_ecoulee', round(v_ecoule * 100),
      'objectif', coalesce((select sum(objectif) from lignes), 0),
      'realise', coalesce((select sum(realise) from lignes), 0) + coalesce((select realise from rea where zone_id is null), 0),
      'realise_sans_zone', coalesce((select realise from rea where zone_id is null), 0),
      'nb_zones_avec_objectif', (select count(*) from lignes where objectif > 0),
      'zones', coalesce((select jsonb_agg(jsonb_build_object(
          'zone_id', zone_id, 'zone_nom', zone_nom, 'zone_numero', zone_numero, 'agence_nom', agence_nom,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) end)
        order by case when objectif > 0 then realise / objectif end asc nulls last, agence_nom, zone_numero) from lignes), '[]'::jsonb))
    into v_objectifs;
  v_objectifs := v_objectifs || jsonb_build_object('taux',
    case when (v_objectifs->>'objectif')::numeric > 0
         then round((v_objectifs->>'realise')::numeric / (v_objectifs->>'objectif')::numeric * 100, 1) end);

  -- 3) Évolution sur 6 mois (mois complets) jusqu'au mois de fin.
  with mois as (
    select g::date as debut, (g + interval '1 month - 1 day')::date as fin
      from generate_series(date_trunc('month', p_date_fin::timestamp) - interval '5 months',
                           date_trunc('month', p_date_fin::timestamp), interval '1 month') g
  ),
  obj as (
    select m.debut, coalesce(sum(p.objectif), 0) as objectif
      from mois m
      left join lateral public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', m.debut, m.fin) p on true
     group by m.debut
  ),
  rea as (
    select date_trunc('month', f."date")::date as debut, coalesce(sum(f.montant_smart), 0) as realise
      from fiches_journalieres f join agents a on a.id = f.agent_id
     where f.statut_validation = any(p_statuts)
       and f."date" between (select min(debut) from mois) and (select max(fin) from mois)
       and a.role::text in ('agent', 'chef')
       and ((f.zone_id is not null and f.zone_id = any(v_zones))
            or (f.zone_id is null and (v_agence is null or a.agence_id = v_agence)))
     group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'mois', to_char(m.debut, 'YYYY-MM'),
      'realise', coalesce(r.realise, 0),
      'objectif', coalesce(o.objectif, 0)
    ) order by m.debut), '[]'::jsonb)
    into v_evolution
    from mois m
    left join rea r on r.debut = m.debut
    left join obj o on o.debut = m.debut;

  -- 4) File de traitement (tous jours confondus).
  select jsonb_build_object(
      'en_attente', count(*) filter (where coalesce(f.statut_validation, 'en_attente') = 'en_attente'),
      'a_corriger', count(*) filter (where f.statut_validation = 'a_corriger'),
      'en_attente_anciennes', count(*) filter (where coalesce(f.statut_validation, 'en_attente') = 'en_attente'
                                                 and f."date" < current_date - 3))
    into v_file
    from fiches_journalieres f join agents a on a.id = f.agent_id
   where a.role::text in ('agent', 'chef')
     and (v_agence is null or a.agence_id = v_agence)
     and coalesce(f.statut_validation, 'en_attente') in ('en_attente', 'a_corriger');

  -- 5a) Alerte : fiches en attente de validation depuis plus de 3 jours (les 10 plus anciennes).
  select coalesce(jsonb_agg(x order by x->>'date', x->>'collaborateur'), '[]'::jsonb) into v_fiches_anciennes
    from (
      select jsonb_build_object(
          'fiche_id', f.id, 'date', f."date", 'jours', current_date - f."date",
          'collaborateur', a.prenom || ' ' || a.nom, 'agence_nom', ag.nom,
          'zone', (select 'Zone ' || z.numero || ' · ' || z.nom from zones z where z.id = f.zone_id)) as x
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
        left join agences ag on ag.id = a.agence_id
       where coalesce(f.statut_validation, 'en_attente') = 'en_attente'
         and f."date" < current_date - 3
         and a.role::text in ('agent', 'chef')
         and (v_agence is null or a.agence_id = v_agence)
       order by f."date", a.nom
       limit 10
    ) s;

  -- 5b) Alerte : régularité de saisie < 70 % sur la période écoulée (jours ouvrés).
  select count(*) into v_jours_ouvres
    from generate_series(p_date_debut, v_ref, interval '1 day') d
   where extract(isodow from d) < 6;
  if v_jours_ouvres > 0 then
    with membres as (
      select a.id, a.prenom, a.nom, a.agence_id
        from agents a
       where a.role::text in ('agent', 'chef') and a.actif is true and a.statut = 'actif'
         and (v_agence is null or a.agence_id = v_agence)
    ),
    jours as (
      select f.agent_id, count(distinct f."date") as n
        from fiches_journalieres f
       where f.agent_id in (select id from membres)
         and f."date" between p_date_debut and v_ref
         and extract(isodow from f."date") < 6
       group by f.agent_id
    ),
    par as (
      select case when v_agence is null then m.agence_id else m.id end as cle,
             case when v_agence is null then coalesce(ag.nom, 'Sans agence') else m.prenom || ' ' || m.nom end as nom,
             count(*) as nb_membres,
             round(coalesce(sum(j.n), 0)::numeric / (count(*) * v_jours_ouvres) * 100) as taux
        from membres m
        left join jours j on j.agent_id = m.id
        left join agences ag on ag.id = m.agence_id
       group by 1, 2
    )
    select coalesce(jsonb_agg(jsonb_build_object('id', cle, 'nom', nom, 'nb_membres', nb_membres, 'taux', taux)
             order by taux, nom), '[]'::jsonb)
      into v_regularite
      from par where taux < 70;
  else
    v_regularite := '[]'::jsonb;
  end if;

  -- 5c) Alerte : zones (actives, avec au moins un collaborateur affecté) sans fiche depuis 5 jours ouvrés.
  with zs as (
    select z.id, z.nom, z.numero, ag.nom as agence_nom,
           (select max(f."date") from fiches_journalieres f where f.zone_id = z.id and f."date" <= v_ref) as derniere
      from zones z left join agences ag on ag.id = z.agence_id
     where z.id = any(v_zones) and z.actif is not false
       and exists (select 1 from agent_zones az join agents a on a.id = az.agent_id
                    where az.zone_id = z.id and a.actif is true and a.statut = 'actif')
  ),
  calc as (
    select zs.*,
           case when derniere is null then null
                else (select count(*) from generate_series(derniere + 1, v_ref, interval '1 day') d
                       where extract(isodow from d) < 6) end as jours_ouvres
      from zs
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'zone_id', id, 'zone_nom', nom, 'zone_numero', numero, 'agence_nom', agence_nom,
      'derniere_fiche', derniere, 'jours_ouvres', jours_ouvres)
    order by derniere nulls first, agence_nom, numero), '[]'::jsonb)
    into v_sans_fiche
    from calc where jours_ouvres is null or jours_ouvres >= 5;

  -- 5d) Alerte : zones sous 50 % de leur objectif du mois, à partir de la mi-mois.
  if v_ecoule >= 0.5 then
    select coalesce(jsonb_agg(z.v order by (z.v->>'taux')::numeric), '[]'::jsonb) into v_retard
      from jsonb_array_elements(v_objectifs->'zones') as z(v)
     where (z.v->>'objectif')::numeric > 0 and (z.v->>'taux')::numeric < 50;
  else
    v_retard := '[]'::jsonb;
  end if;

  return jsonb_build_object(
    'ok', true,
    'perimetre', jsonb_build_object('agence_id', v_agence, 'role', v_role),
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin, 'reference', v_ref,
                                  'jours_ouvres', v_jours_ouvres),
    'statuts', to_jsonb(p_statuts),
    'collecte', v_collecte,
    'objectifs', v_objectifs,
    'evolution', v_evolution,
    'file', v_file,
    'alertes', jsonb_build_object(
      'fiches_anciennes', jsonb_build_object('nb', (v_file->>'en_attente_anciennes')::int, 'lignes', v_fiches_anciennes),
      'regularite', v_regularite,
      'zones_sans_fiche', v_sans_fiche,
      'zones_en_retard', v_retard)
  );
end $$;

revoke execute on function public.tableau_bord_direction(date, date, uuid, text[]) from public, anon;
grant execute on function public.tableau_bord_direction(date, date, uuid, text[]) to authenticated;
