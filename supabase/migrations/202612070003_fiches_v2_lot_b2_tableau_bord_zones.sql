-- =====================================================================
-- PERCOM — Fiche v2, LOT B2 : tableau de bord objectifs v3
--   * Vue « par zone » : réalisé = fiches selon leur zone FIGÉE (fiche.zone_id),
--     objectif = objectif de la zone ; ligne « Sans zone » pour les fiches sans zone (historique).
--   * « Autres écarts » = restants manquant + surplus sur les montants SAISIS (LOT B).
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT.
-- Prérequis : objectifs-zones (202610140001), tableau de bord v2 (202610200001), fiche v2 LOT B (202612070002).
--
-- RÉTRO-COMPATIBLE : nouveau paramètre p_groupement (défaut 'collaborateur'). Les appels actuels
-- (frontend + export, sans p_groupement) obtiennent exactement la même vue qu'avant ; les
-- « autres écarts » restent identiques sur l'historique (montants saisis = ancien calcul).
-- =====================================================================

do $preflight$
begin
  if to_regclass('public.objectifs_zones') is null
     or to_regprocedure('public._fiche_manquant_restant(public.fiches_journalieres)') is null
     or to_regprocedure('public.objectifs_tableau_bord_zone(text,text,date,uuid,uuid,uuid,boolean,text[])') is null then
    raise exception 'PREREQUIS : appliquer 202610140001, 202610200001 et le LOT B 202612070002 sur PERCOM kuussvvtjjajvasfksnj.';
  end if;
end;
$preflight$;

-- Signature étendue (ajout de p_groupement) : on remplace la v2.
drop function if exists public.objectifs_tableau_bord_zone(text, text, date, uuid, uuid, uuid, boolean, text[]);

create or replace function public.objectifs_tableau_bord_zone(
  p_champ           text,
  p_periodicite     text,
  p_date_reference  date,
  p_agence_id       uuid default null,
  p_equipe_id       uuid default null,
  p_agent_id        uuid default null,
  p_inclure_bloques boolean default true,
  p_statuts         text[] default array['validee'],
  p_groupement      text default 'collaborateur'
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_ceq uuid; v_cid uuid; v_actif boolean; v_statut text;
  v_fagence uuid; v_fequipe uuid; v_fagent uuid;
  v_debut date; v_fin date; v_factor numeric; v_annee int; v_mois int;
  v_lignes jsonb; v_total jsonb;
begin
  if p_champ not in ('cible_montant_smart','cible_commissions','cible_adhesions',
                     'cible_reactivations_nb','cible_comptes_dat','cible_depot_pe','cible_assurances_nb') then
    return jsonb_build_object('ok', false, 'code', 'champ_invalide', 'erreur', 'Indicateur non pris en charge.');
  end if;
  if coalesce(p_groupement, 'collaborateur') not in ('collaborateur', 'zone') then
    return jsonb_build_object('ok', false, 'code', 'groupement_invalide', 'erreur', 'Groupement invalide (collaborateur ou zone).');
  end if;
  if p_date_reference is null then
    return jsonb_build_object('ok', false, 'code', 'periode_invalide', 'erreur', 'Date de référence requise.');
  end if;
  v_annee := extract(year from p_date_reference)::int;
  v_mois  := extract(month from p_date_reference)::int;
  if p_periodicite = 'journalier' then
    v_debut := p_date_reference; v_fin := p_date_reference; v_factor := 1 / 20.0;
  elsif p_periodicite = 'annuel' then
    v_debut := make_date(v_annee, 1, 1); v_fin := make_date(v_annee, 12, 31); v_factor := 12;
  elsif p_periodicite = 'mensuel' then
    v_debut := make_date(v_annee, v_mois, 1); v_fin := (make_date(v_annee, v_mois, 1) + interval '1 month - 1 day')::date; v_factor := 1;
  else
    return jsonb_build_object('ok', false, 'code', 'periodicite_invalide', 'erreur', 'Périodicité invalide (journalier, mensuel ou annuel).');
  end if;

  select role::text, agence_id, equipe_id, id, actif, statut::text
    into v_role, v_cag, v_ceq, v_cid, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Session non identifiée.'); end if;
  if coalesce(v_actif,false) is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Compte non actif.');
  end if;

  v_fagence := p_agence_id; v_fequipe := p_equipe_id; v_fagent := p_agent_id;
  if v_role in ('admin','dg') then null;
  elsif v_role = 'responsable' then
    if v_cag is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Responsable sans agence.'); end if;
    v_fagence := v_cag;
  elsif v_role = 'chef' then
    if v_ceq is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Chef sans équipe.'); end if;
    v_fequipe := v_ceq; v_fagence := v_cag;
  elsif v_role = 'agent' then
    v_fagent := v_cid;
  else
    return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Rôle non autorisé.');
  end if;

  if coalesce(p_groupement, 'collaborateur') = 'collaborateur' then
    -- =================================================================
    -- VUE PAR COLLABORATEUR (identique à la v2, autres écarts sur montants saisis)
    -- =================================================================
    with scope_agents as (
      select a.id, a.prenom, a.nom, a.agence_id, a.equipe_id
        from agents a
       where a.role::text in ('agent','chef')
         and (v_fagent  is null or a.id = v_fagent)
         and (v_fequipe is null or a.equipe_id = v_fequipe)
         and (v_fagence is null or a.agence_id = v_fagence)
         and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))
    ),
    obj as (
      select az.agent_id,
             (sum(case p_champ
                   when 'cible_montant_smart'     then oz.cible_montant_smart
                   when 'cible_commissions'       then oz.cible_commissions
                   when 'cible_adhesions'         then oz.cible_adhesions
                   when 'cible_reactivations_nb'  then oz.cible_reactivations_nb
                   when 'cible_comptes_dat'       then oz.cible_comptes_dat
                   when 'cible_depot_pe'          then oz.cible_depot_pe
                   when 'cible_assurances_nb'     then oz.cible_assurances_nb
                 end)::numeric * v_factor) as objectif
        from agent_zones az
        join objectifs_zones oz
          on oz.zone_id = az.zone_id
         and oz.statut = 'actif'
         and oz.date_debut <= v_fin and oz.date_fin >= v_debut
       where az.agent_id in (select id from scope_agents)
       group by az.agent_id
    ),
    fic as (
      select f.agent_id,
             sum(case p_champ
                   when 'cible_montant_smart' then f.montant_smart
                   when 'cible_commissions'   then f.commission_jour
                   when 'cible_adhesions'     then f.nb_adhesions
                   when 'cible_comptes_dat'   then f.comptes_ouverts_dat
                   when 'cible_depot_pe'      then f.montant_depot_pe
                   else 0 end)::numeric as val,
             sum(public._fiche_manquant_restant(f) + public._fiche_surplus_restant(f))::numeric as autres_ecarts
        from fiches_journalieres f
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin
         and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    reac as (
      select f.agent_id, count(*)::numeric as n
        from reactivations r join fiches_journalieres f on f.id = r.fiche_id
       where r.reactif is true and f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    ass as (
      select f.agent_id, coalesce(sum(a.nb),0)::numeric as n
        from assurances_details a join fiches_journalieres f on f.id = a.fiche_id
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    reg as (
      select f.agent_id, count(*)::int as n
        from regularisations rg join fiches_journalieres f on f.id = rg.fiche_id
       where f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    rows as (
      select sa.id as agent_id, sa.prenom, sa.nom, sa.agence_id,
             (select nom from agences where id = sa.agence_id) as agence_nom,
             (select coalesce(array_agg(z.nom || ' #' || z.numero order by z.numero), array[]::text[])
                from agent_zones az join zones z on z.id = az.zone_id where az.agent_id = sa.id) as zones,
             coalesce(obj.objectif, 0) as objectif,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce(reac.n, 0)
                when 'cible_assurances_nb'    then coalesce(ass.n, 0)
                else coalesce(fic.val, 0) end) as realise,
             coalesce(fic.autres_ecarts, 0) as autres_ecarts,
             coalesce(reg.n, 0) as nb_regularisations
        from scope_agents sa
        left join obj  on obj.agent_id  = sa.id
        left join fic  on fic.agent_id  = sa.id
        left join reac on reac.agent_id = sa.id
        left join ass  on ass.agent_id  = sa.id
        left join reg  on reg.agent_id  = sa.id
    )
    select
      (select coalesce(jsonb_agg(jsonb_build_object(
          'agent_id', agent_id, 'prenom', prenom, 'nom', nom,
          'agence_id', agence_id, 'agence_nom', agence_nom, 'zones', zones,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) else null end,
          'ecart', objectif - realise,
          'autres_ecarts', autres_ecarts, 'nb_regularisations', nb_regularisations
        ) order by nom, prenom), '[]'::jsonb) from rows),
      (select jsonb_build_object(
          'objectif', coalesce(sum(objectif),0), 'realise', coalesce(sum(realise),0),
          'ecart', coalesce(sum(objectif),0) - coalesce(sum(realise),0),
          'taux', case when coalesce(sum(objectif),0) > 0
                       then round(coalesce(sum(realise),0) / sum(objectif) * 100, 1) else null end
        ) from rows)
    into v_lignes, v_total;

  else
    -- =================================================================
    -- VUE PAR ZONE : réalisé selon la zone FIGÉE sur chaque fiche.
    -- Zones du périmètre = zones de l'agence (rôle/filtre) ; si un filtre équipe/collaborateur
    -- est actif (ou pour chef/agent), seulement les zones de ces collaborateurs
    -- (affectation actuelle OU fiche de la période dans la zone).
    -- =================================================================
    with zones_scope as (
      select z.id, z.nom, z.numero, z.agence_id
        from zones z
       where (v_fagence is null or z.agence_id = v_fagence)
         -- zones archivées masquées, sauf si elles portent des fiches sur la période
         and (z.actif is not false
              or exists (select 1 from fiches_journalieres fx
                          where fx.zone_id = z.id and fx."date" between v_debut and v_fin))
         and (
              (v_fequipe is null and v_fagent is null and v_role in ('admin','dg','responsable'))
           or exists (select 1 from agent_zones az join agents a on a.id = az.agent_id
                       where az.zone_id = z.id
                         and (v_fagent  is null or a.id = v_fagent)
                         and (v_fequipe is null or a.equipe_id = v_fequipe))
           or exists (select 1 from fiches_journalieres fx join agents a on a.id = fx.agent_id
                       where fx.zone_id = z.id and fx."date" between v_debut and v_fin
                         and (v_fagent  is null or a.id = v_fagent)
                         and (v_fequipe is null or a.equipe_id = v_fequipe))
         )
    ),
    fz as (
      select f.id, f.zone_id, f.agent_id,
             (case p_champ
                when 'cible_montant_smart' then f.montant_smart
                when 'cible_commissions'   then f.commission_jour
                when 'cible_adhesions'     then f.nb_adhesions
                when 'cible_comptes_dat'   then f.comptes_ouverts_dat
                when 'cible_depot_pe'      then f.montant_depot_pe
                else 0 end)::numeric as val,
             (public._fiche_manquant_restant(f) + public._fiche_surplus_restant(f))::numeric as autres
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin
         and a.role::text in ('agent','chef')
         and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))
         and (v_fagent  is null or f.agent_id = v_fagent)
         and (v_fequipe is null or a.equipe_id = v_fequipe)
         and (    (f.zone_id is not null and f.zone_id in (select id from zones_scope))
               or (f.zone_id is null and (v_fagence is null or a.agence_id = v_fagence)) )
    ),
    rz as (
      select fz.zone_id, coalesce(sum(fz.val),0) as val, count(*)::int as nb_fiches, coalesce(sum(fz.autres),0) as autres
        from fz group by fz.zone_id
    ),
    reac as (
      select fz.zone_id, count(*)::numeric as n
        from reactivations r join fz on fz.id = r.fiche_id
       where r.reactif is true group by fz.zone_id
    ),
    ass as (
      select fz.zone_id, coalesce(sum(a.nb),0)::numeric as n
        from assurances_details a join fz on fz.id = a.fiche_id group by fz.zone_id
    ),
    reg as (
      select fz.zone_id, count(*)::int as n
        from regularisations rg join fz on fz.id = rg.fiche_id group by fz.zone_id
    ),
    obj as (
      select oz.zone_id,
             (sum(case p_champ
                   when 'cible_montant_smart'     then oz.cible_montant_smart
                   when 'cible_commissions'       then oz.cible_commissions
                   when 'cible_adhesions'         then oz.cible_adhesions
                   when 'cible_reactivations_nb'  then oz.cible_reactivations_nb
                   when 'cible_comptes_dat'       then oz.cible_comptes_dat
                   when 'cible_depot_pe'          then oz.cible_depot_pe
                   when 'cible_assurances_nb'     then oz.cible_assurances_nb
                 end)::numeric * v_factor) as objectif
        from objectifs_zones oz
       where oz.statut = 'actif'
         and oz.date_debut <= v_fin and oz.date_fin >= v_debut
         and oz.zone_id in (select id from zones_scope)
       group by oz.zone_id
    ),
    lignes_zone as (
      select z.id as zone_id, z.nom as zone_nom, z.numero as zone_numero, z.agence_id,
             (select nom from agences where id = z.agence_id) as agence_nom,
             (select coalesce(array_agg(a.prenom || ' ' || a.nom order by a.nom, a.prenom), array[]::text[])
                from agent_zones az join agents a on a.id = az.agent_id
               where az.zone_id = z.id and a.role::text in ('agent','chef')
                 and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))) as collaborateurs,
             coalesce(obj.objectif, 0) as objectif,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce(reac.n, 0)
                when 'cible_assurances_nb'    then coalesce(ass.n, 0)
                else coalesce(rz.val, 0) end) as realise,
             coalesce(rz.autres, 0) as autres_ecarts,
             coalesce(reg.n, 0) as nb_regularisations,
             coalesce(rz.nb_fiches, 0) as nb_fiches
        from zones_scope z
        left join obj  on obj.zone_id  = z.id
        left join rz   on rz.zone_id   = z.id
        left join reac on reac.zone_id = z.id
        left join ass  on ass.zone_id  = z.id
        left join reg  on reg.zone_id  = z.id
      union all
      -- Fiches sans zone (antérieures à la fiche v2, ou agent sans zone) : ligne « Sans zone ».
      select null::uuid, 'Sans zone', null::int, null::uuid, null::text,
             (select coalesce(array_agg(distinct a.prenom || ' ' || a.nom), array[]::text[])
                from fz join agents a on a.id = fz.agent_id where fz.zone_id is null),
             0::numeric,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce((select n from reac where zone_id is null), 0)
                when 'cible_assurances_nb'    then coalesce((select n from ass  where zone_id is null), 0)
                else coalesce((select val from rz where zone_id is null), 0) end),
             coalesce((select autres from rz where zone_id is null), 0),
             coalesce((select n from reg where zone_id is null), 0),
             coalesce((select nb_fiches from rz where zone_id is null), 0)
       where exists (select 1 from rz where zone_id is null)
    )
    select
      (select coalesce(jsonb_agg(jsonb_build_object(
          'zone_id', zone_id, 'zone_nom', zone_nom, 'zone_numero', zone_numero,
          'agence_id', agence_id, 'agence_nom', agence_nom, 'collaborateurs', collaborateurs,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) else null end,
          'ecart', objectif - realise,
          'autres_ecarts', autres_ecarts, 'nb_regularisations', nb_regularisations, 'nb_fiches', nb_fiches
        ) order by agence_nom nulls last, zone_numero nulls last), '[]'::jsonb) from lignes_zone),
      (select jsonb_build_object(
          'objectif', coalesce(sum(objectif),0), 'realise', coalesce(sum(realise),0),
          'ecart', coalesce(sum(objectif),0) - coalesce(sum(realise),0),
          'taux', case when coalesce(sum(objectif),0) > 0
                       then round(coalesce(sum(realise),0) / sum(objectif) * 100, 1) else null end
        ) from lignes_zone)
    into v_lignes, v_total;
  end if;

  return jsonb_build_object(
    'ok', true, 'champ', p_champ, 'periodicite', p_periodicite,
    'groupement', coalesce(p_groupement, 'collaborateur'),
    'date_reference', p_date_reference, 'debut', v_debut, 'fin', v_fin,
    'inclure_bloques', p_inclure_bloques,
    'lignes', v_lignes, 'total', v_total
  );
end $$;

revoke execute on function public.objectifs_tableau_bord_zone(text, text, date, uuid, uuid, uuid, boolean, text[], text) from public, anon;
grant execute on function public.objectifs_tableau_bord_zone(text, text, date, uuid, uuid, uuid, boolean, text[], text) to authenticated;
