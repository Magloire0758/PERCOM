-- =====================================================================
-- PERCOM — Retours RI, LOT R2 : tableau de bord, indicateurs clés et couverture sous prêt
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend du LOT C4 et du LOT R1.
--
-- MODE RÉTRO-COMPATIBLE : aucune signature ne change, aucune clé existante supprimée ou renommée.
--   * agent/equipe/agence/reseau_agregats (donc synthèses des rapports) :
--       + total_sous_pret_parcourus_cumul / total_clients_sous_pret_cumul
--         = sommes sur les fiches où le stock ET les parcourus sont saisis.
--         Couverture = parcourus_cumul / stock_cumul (toujours <= 100 %, car parcourus <= stock par fiche).
--         Les clés existantes (total_sous_pret_parcourus, total_clients_sous_pret = stock) sont inchangées.
--   * tableau_bord_direction :
--       + collecte.comptes_actuel / comptes_precedent (nb comptes ouverts) ;
--       + objectifs.indicateurs.{smart,commission,comptes} (objectif, réalisé, taux du mois) ;
--       + par zone : objectif/realise/taux _commission et _comptes ;
--       + evolution_annee : janvier → décembre de l'année de fin de période, 3 indicateurs + objectifs ;
--       + classement : collaborateurs de la période (fiches, collecté, commissions, comptes).
--     Corps repris à l'identique des LOTS C4 / R1 ; seuls les ajouts ci-dessus diffèrent.
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public.agent_agregats(uuid,date,date,text[])') is null
     or to_regprocedure('public.tableau_bord_direction(date,date,uuid,text[])') is null
     or to_regprocedure('public._objectifs_zones_periode(uuid[],text,text,date,date)') is null
     or to_regclass('public.agent_zones_historique') is null
     or pg_get_functiondef('public.tableau_bord_direction(date,date,uuid,text[])'::regprocedure) !~ 'commission_actuel'
     or pg_get_functiondef('public.reseau_agregats'::regproc) !~ 'total_clients_sous_pret' then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS C4 et R1.';
  end if;
end;
$preflight$;

-- 1) Agrégats : couverture sous prêt en cumul ---------------------------------
CREATE OR REPLACE FUNCTION public.agent_agregats(p_agent_id uuid, p_date_debut date, p_date_fin date, p_statuts text[] DEFAULT ARRAY['validee'::text])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if not public._peut_lire_agent(p_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    where fj.agent_id = p_agent_id and fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  react as (select r.reactif, r.montant_cotise from public.reactivations r join f on f.id=r.fiche_id),
  augm  as (select a.ancienne_mise, a.nouvelle_mise from public.augmentations_mise a join f on f.id=a.fiche_id),
  assur as (select s.nb, s.montant from public.assurances_details s join f on f.id=s.fiche_id)
  select jsonb_build_object(
    'ok', true,
    'nb_fiches', (select count(*) from f),
    'total_smart',      (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
    'total_sous_pret_parcourus', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f),
    -- R2 : couverture en CUMUL (fiches où stock ET parcourus sont saisis) : parcourus <= stock par fiche.
    'total_sous_pret_parcourus_cumul', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
    'total_clients_sous_pret_cumul', (select coalesce(sum(nb_clients_sous_pret),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
    -- Stock : dernière valeur saisie par collaborateur et par zone sur la période, puis somme.
    'total_clients_sous_pret', (select coalesce(sum(s.v),0) from (
        select distinct on (agent_id, zone_id) nb_clients_sous_pret as v
          from f where nb_clients_sous_pret is not null
         order by agent_id, zone_id, date desc, heure_soumission desc nulls last, id desc) s),
    'total_caisse',     (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
    'total_commission', (select coalesce(sum(commission_jour),0) from f),
    'total_manquant',   (select coalesce(sum(e_manquant),0) from f),
    'total_surplus',    (select coalesce(sum(e_surplus),0) from f),
    'total_regularise', (select coalesce(sum(montant_regularise),0) from f),
    -- Restant MANQUANT borné à 0 PAR FICHE (cohérent avec le détail)
    'total_restant',    (select coalesce(sum(e_manquant_restant),0) from f),
    -- Restant SURPLUS borné à 0 PAR FICHE
    'total_surplus_restant', (select coalesce(sum(e_surplus_restant),0) from f),
    'total_comptes_dat',      (select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
    'total_comptes_actives',  (select coalesce(sum(comptes_actives),0) from f),
    'total_clients_parcourus',(select coalesce(sum(nb_clients_parcourus),0) from f),
    'total_adhesions',  (select coalesce(sum(nb_adhesions),0) from f),
    'total_lyde_cash',  (select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
    'total_depot_pe',   (select coalesce(sum(montant_depot_pe),0) from f),
    'total_depot_dat',  (select coalesce(sum(montant_depot_dat),0) from f),
    'total_depot_dav',  (select coalesce(sum(montant_depot_dav),0) from f),
    'reactivations_dossiers',   (select count(*) from react),
    'reactivations_effectives', (select count(*) from react where reactif is true),
    'reactivations_montant',    (select coalesce(sum(montant_cotise),0) from react where reactif is true),
    'augmentations_nb',     (select count(*) from augm),
    'augmentations_hausse', (select coalesce(sum(greatest(coalesce(nouvelle_mise,0)-coalesce(ancienne_mise,0),0)),0) from augm),
    'assurances_nb',      (select coalesce(sum(nb),0) from assur),
    'assurances_montant', (select coalesce(sum(montant),0) from assur),
    'conformite_sans_ecart_initial', (select count(*) from f where e_manquant = 0 and e_surplus = 0),
    'conformite_ecart_solde',        (select count(*) from f where (e_manquant > 0 or e_surplus > 0)
                                       and e_manquant_restant = 0 and e_surplus_restant = 0),
    'par_statut', (select coalesce(jsonb_object_agg(statut_validation, n),'{}'::jsonb) from (
        select coalesce(statut_validation,'en_attente') as statut_validation, count(*) n
        from public.fiches_journalieres
        where agent_id = p_agent_id and date between p_date_debut and p_date_fin
        group by 1) s)
  ) into r;
  return r;
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.equipe_agregats(p_equipe_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_inclure_chef boolean DEFAULT true, p_membre_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_equipe uuid; v_totaux jsonb; v_par_membre jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_equipe := coalesce(p_equipe_id, public._mon_equipe_de_chef());
  if v_equipe is null then
    return jsonb_build_object('ok', false, 'erreur', 'Aucune équipe déterminée.');
  end if;
  if public._peut_lire_equipe(v_equipe) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    -- Périmètre = RATTACHEMENT à l'équipe, TOUS statuts (contributions conservées)
    select a.id, a.nom, a.prenom, a.role,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    where a.equipe_id = v_equipe
      and a.role in ('agent','chef')
      and (p_inclure_chef or a.role <> 'chef')
      and (p_membre_id is null or a.id = p_membre_id)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  )
  select
    jsonb_build_object(
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      'nb_fiches', (select count(*) from f),
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_sous_pret_parcourus', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f),
      -- R2 : couverture en CUMUL (fiches où stock ET parcourus sont saisis) : parcourus <= stock par fiche.
      'total_sous_pret_parcourus_cumul', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      'total_clients_sous_pret_cumul', (select coalesce(sum(nb_clients_sous_pret),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      -- Stock : dernière valeur saisie par collaborateur et par zone sur la période, puis somme.
      'total_clients_sous_pret', (select coalesce(sum(s.v),0) from (
          select distinct on (agent_id, zone_id) nb_clients_sous_pret as v
            from f where nb_clients_sous_pret is not null
           order by agent_id, zone_id, date desc, heure_soumission desc nulls last, id desc) s),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      -- ---- Nouvelles mesures Lot 7.1 ----
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      -- Réactivations : ALIGNÉ sur l'agent (Lot 5.1) -> seulement les EFFECTIVES (reactif is true)
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id)
    ),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'agent_id', m.id, 'nom', m.nom, 'prenom', m.prenom, 'role', m.role,
        'est_chef', (m.role = 'chef'),
        'actif', m.est_actif,
        'nb_fiches', (select count(*) from f where f.agent_id = m.id),
        'total_smart', (select coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) from f where f.agent_id = m.id),
        'total_manquant_restant', (select coalesce(sum(f.e_manquant_restant),0) from f where f.agent_id = m.id)
      ) order by m.nom, m.prenom), '[]'::jsonb) from membres m)
  into v_totaux, v_par_membre;

  return jsonb_build_object(
    'ok', true, 'equipe_id', v_equipe,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts), 'chef_inclus', p_inclure_chef,
    'totaux', v_totaux, 'par_membre', v_par_membre
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.agence_agregats(p_agence_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_equipe_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_agence uuid; v_moi public.agents; v_totaux jsonb; v_par_equipe jsonb; v_par_membre jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_agence := coalesce(p_agence_id, case when v_moi.role='responsable' then v_moi.agence_id end);
  if v_agence is null then return jsonb_build_object('ok', false, 'erreur', 'Aucune agence déterminée.'); end if;
  if public._peut_lire_agence(v_agence) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    select a.id, a.nom, a.prenom, a.role, a.equipe_id,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    where a.agence_id = v_agence and a.role in ('agent','chef')
      and (p_equipe_id is null or a.equipe_id = p_equipe_id)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant,
      m.equipe_id as membre_equipe
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  )
  select
    jsonb_build_object(
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      'nb_equipes', (select count(distinct equipe_id) from membres where equipe_id is not null),
      'nb_sans_equipe', (select count(*) from membres where equipe_id is null),
      'nb_fiches', (select count(*) from f),
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_sous_pret_parcourus', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f),
      -- R2 : couverture en CUMUL (fiches où stock ET parcourus sont saisis) : parcourus <= stock par fiche.
      'total_sous_pret_parcourus_cumul', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      'total_clients_sous_pret_cumul', (select coalesce(sum(nb_clients_sous_pret),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      -- Stock : dernière valeur saisie par collaborateur et par zone sur la période, puis somme.
      'total_clients_sous_pret', (select coalesce(sum(s.v),0) from (
          select distinct on (agent_id, zone_id) nb_clients_sous_pret as v
            from f where nb_clients_sous_pret is not null
           order by agent_id, zone_id, date desc, heure_soumission desc nulls last, id desc) s),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      -- ---- Nouvelles mesures Lot 7.1 ----
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      -- Réactivations : ALIGNÉ sur l'agent (Lot 5.1) -> seulement les EFFECTIVES (reactif is true)
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id)
    ),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'equipe_id', x.equipe_id, 'equipe_nom', coalesce(eq.nom, 'Sans équipe'),
        'nb_fiches', x.nb, 'total_smart', x.smart, 'total_restant', x.restant
      ) order by coalesce(eq.nom,'zzz')), '[]'::jsonb)
     from (
       select membre_equipe as equipe_id, count(*) as nb,
              coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
              coalesce(sum(e_manquant_restant),0) as restant
       from f group by membre_equipe
     ) x left join public.equipes eq on eq.id = x.equipe_id),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'agent_id', m.id, 'nom', m.nom, 'prenom', m.prenom, 'role', m.role,
        'equipe_id', m.equipe_id, 'est_chef', (m.role='chef'), 'actif', m.est_actif,
        'nb_fiches', (select count(*) from f where f.agent_id=m.id),
        'total_smart', (select coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) from f where f.agent_id=m.id),
        'total_manquant_restant', (select coalesce(sum(f.e_manquant_restant),0) from f where f.agent_id=m.id)
      ) order by m.nom, m.prenom), '[]'::jsonb) from membres m)
  into v_totaux, v_par_equipe, v_par_membre;

  return jsonb_build_object(
    'ok', true, 'agence_id', v_agence,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'totaux', v_totaux, 'par_equipe', v_par_equipe, 'par_membre', v_par_membre
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.reseau_agregats(p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_agence_active boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_moi public.agents;
  v_totaux jsonb; v_par_agence jsonb;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if public._peut_lire_reseau() is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    -- Périmètre = RATTACHEMENT réseau, agents/chefs, agence_id peut être NULL (sans agence),
    -- suspendus conservés (pas de filtre actif sur le membre pour les totaux).
    -- Convention sentinelle sur agence/equipe (+ membre en id normal) + p_agence_active.
    select a.id, a.nom, a.prenom, a.role, a.agence_id, a.equipe_id,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    left join public.agences ag on ag.id = a.agence_id
    where a.role in ('agent','chef')
      and (p_agence_id is null
           or (p_agence_id = v_sans and a.agence_id is null)
           or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
      and (p_equipe_id is null
           or (p_equipe_id = v_sans and a.equipe_id is null)
           or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
      and (p_membre_id is null or a.id = p_membre_id)
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant,
      m.agence_id as membre_agence
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  -- Référentiel des agences AFFICHÉES : respecte p_agence_id (sentinelle) + p_agence_active.
  -- Quand p_agence_id vise « sans agence » (v_sans) ou une agence précise, la liste
  -- référentiel se restreint en conséquence.
  agences_ref as (
    select ag.id as agence_id, ag.nom as agence_nom, coalesce(ag.actif,false) as agence_active
    from public.agences ag
    where (p_agence_id is null
           or (p_agence_id = v_sans and false)               -- « sans agence » => aucune agence du référentiel
           or (p_agence_id <> v_sans and ag.id = p_agence_id))
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
  )
  select
    jsonb_build_object(
      -- 20 mesures reprises À L'IDENTIQUE du Lot 9 (écarts : montants saisis, fiche v2) :
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_sous_pret_parcourus', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f),
      -- R2 : couverture en CUMUL (fiches où stock ET parcourus sont saisis) : parcourus <= stock par fiche.
      'total_sous_pret_parcourus_cumul', (select coalesce(sum(nb_clients_sous_pret_parcourus),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      'total_clients_sous_pret_cumul', (select coalesce(sum(nb_clients_sous_pret),0) from f where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null),
      -- Stock : dernière valeur saisie par collaborateur et par zone sur la période, puis somme.
      'total_clients_sous_pret', (select coalesce(sum(s.v),0) from (
          select distinct on (agent_id, zone_id) nb_clients_sous_pret as v
            from f where nb_clients_sous_pret is not null
           order by agent_id, zone_id, date desc, heure_soumission desc nulls last, id desc) s),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id),
      -- Compteurs de périmètre réseau (corrigés) :
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      -- nb_agences renommé/décomposé :
      'nb_agences_referentiel', (select count(*) from public.agences),           -- référentiel complet
      'nb_agences_avec_collecteurs', (select count(distinct agence_id) from membres where agence_id is not null), -- agences présentes chez les membres
      'nb_agences_avec_activite', (select count(distinct membre_agence) from f where membre_agence is not null),  -- agences ayant au moins une fiche
      'nb_sans_agence', (select count(*) from membres where agence_id is null),
      'nb_fiches', (select count(*) from f)
    ),
    -- par_agence : TOUTES les agences du référentiel (même à zéro) via LEFT JOIN
    -- depuis agences_ref vers les agrégats de f, + groupe « Sans agence ».
    (
      select coalesce(jsonb_agg(row order by tri), '[]'::jsonb)
      from (
        -- Agences du référentiel (à zéro incluses)
        select
          jsonb_build_object(
            'agence_id', ar.agence_id,
            'agence_nom', ar.agence_nom,
            'agence_active', ar.agence_active,
            'nb_fiches', coalesce(fa.nb,0),
            'total_smart', coalesce(fa.smart,0),
            'total_caisse', coalesce(fa.caisse,0),
            'total_restant', coalesce(fa.restant,0),
            'total_surplus_restant', coalesce(fa.surplus_restant,0)
          ) as row,
          ar.agence_nom as tri
        from agences_ref ar
        left join (
          select membre_agence as agence_id, count(*) as nb,
                 coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
                 coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) as caisse,
                 coalesce(sum(e_manquant_restant),0) as restant,
                 coalesce(sum(e_surplus_restant),0) as surplus_restant
          from f where membre_agence is not null
          group by membre_agence
        ) fa on fa.agence_id = ar.agence_id

        union all

        -- Groupe « Sans agence » (agence_id NULL) : présent seulement s'il y a
        -- des membres/fiches sans agence, et seulement si le filtre p_agence_id
        -- ne cible pas une agence précise (null ou v_sans autorisent le groupe).
        select
          jsonb_build_object(
            'agence_id', null,
            'agence_nom', 'Sans agence',
            'agence_active', false,
            'nb_fiches', s.nb,
            'total_smart', s.smart,
            'total_caisse', s.caisse,
            'total_restant', s.restant,
            'total_surplus_restant', s.surplus_restant
          ) as row,
          'zzz' as tri
        from (
          select count(*) as nb,
                 coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
                 coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) as caisse,
                 coalesce(sum(e_manquant_restant),0) as restant,
                 coalesce(sum(e_surplus_restant),0) as surplus_restant
          from f where membre_agence is null
        ) s
        where s.nb > 0
          and (p_agence_id is null or p_agence_id = v_sans)   -- une agence précise exclut « Sans agence »
          -- p_agence_active : les membres sans agence ont ag.actif NULL -> coalesce=false,
          -- ils ne sortent que si p_agence_active is null ou false.
          and (p_agence_active is null or p_agence_active = false)
      ) q
    )
  into v_totaux, v_par_agence;

  return jsonb_build_object(
    'ok', true, 'perimetre', 'reseau',
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'filtres', jsonb_build_object(
      'agence_id', p_agence_id, 'equipe_id', p_equipe_id, 'membre_id', p_membre_id,
      'agence_active', p_agence_active),
    'totaux', v_totaux, 'par_agence', v_par_agence
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- 2) Tableau de bord direction ------------------------------------------------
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
  v_evolution_annee jsonb; v_classement jsonb;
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

  -- 1) Collecté : période et même période du mois précédent (agence du collaborateur).
  select jsonb_build_object(
      'actuel', coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'precedent', coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'commission_actuel', coalesce(sum(f.commission_jour) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'commission_precedent', coalesce(sum(f.commission_jour) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'comptes_actuel', coalesce(sum(coalesce(f.comptes_ouverts_dat, f.comptes_ouverts, 0)) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'comptes_precedent', coalesce(sum(coalesce(f.comptes_ouverts_dat, f.comptes_ouverts, 0)) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'debut_precedent', v_prec_debut, 'fin_precedent', v_prec_fin)
    into v_collecte
    from fiches_journalieres f join agents a on a.id = f.agent_id
   where f.statut_validation = any(p_statuts)
     and a.role::text in ('agent', 'chef')
     and (v_agence is null or a.agence_id = v_agence)
     and f."date" between least(v_prec_debut, p_date_debut) and p_date_fin;

  -- 2) Objectifs des zones du mois de référence, réalisé du 1er du mois à la date de référence.
  --    R2 : trois indicateurs clés. Clés historiques (objectif/realise/taux) = collecté.
  with obj_s as (
    select p.zone_id, p.objectif from public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', v_mdebut, v_mfin) p
  ),
  obj_c as (
    select p.zone_id, p.objectif from public._objectifs_zones_periode(v_zones, 'cible_commissions', 'mensuel', v_mdebut, v_mfin) p
  ),
  obj_n as (
    select p.zone_id, p.objectif from public._objectifs_zones_periode(v_zones, 'cible_comptes_dat', 'mensuel', v_mdebut, v_mfin) p
  ),
  rea as (
    select f.zone_id, coalesce(sum(f.montant_smart), 0) as realise,
           coalesce(sum(f.commission_jour), 0) as commission,
           coalesce(sum(coalesce(f.comptes_ouverts_dat, f.comptes_ouverts, 0)), 0) as comptes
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
           coalesce(os.objectif, 0) as objectif, coalesce(r.realise, 0) as realise,
           coalesce(oc.objectif, 0) as objectif_commission, coalesce(r.commission, 0) as realise_commission,
           coalesce(onb.objectif, 0) as objectif_comptes, coalesce(r.comptes, 0) as realise_comptes
      from zones z
      left join agences ag on ag.id = z.agence_id
      left join obj_s os on os.zone_id = z.id
      left join obj_c oc on oc.zone_id = z.id
      left join obj_n onb on onb.zone_id = z.id
      left join rea r on r.zone_id = z.id
     where z.id = any(v_zones)
       and (z.actif is not false or r.realise is not null)
       and (os.objectif is not null or oc.objectif is not null or onb.objectif is not null or r.realise is not null)
  ),
  sz as (select * from rea where zone_id is null)
  select jsonb_build_object(
      'mois', to_char(v_mdebut, 'YYYY-MM'), 'debut', v_mdebut, 'fin', v_mfin, 'reference', v_ref,
      'part_ecoulee', round(v_ecoule * 100),
      'objectif', coalesce((select sum(objectif) from lignes), 0),
      'realise', coalesce((select sum(realise) from lignes), 0) + coalesce((select realise from sz), 0),
      'realise_sans_zone', coalesce((select realise from sz), 0),
      'nb_zones_avec_objectif', (select count(*) from lignes where objectif > 0),
      'indicateurs', jsonb_build_object(
        'smart', jsonb_build_object(
          'objectif', coalesce((select sum(objectif) from lignes), 0),
          'realise', coalesce((select sum(realise) from lignes), 0) + coalesce((select realise from sz), 0),
          'realise_sans_zone', coalesce((select realise from sz), 0),
          'nb_zones_avec_objectif', (select count(*) from lignes where objectif > 0)),
        'commission', jsonb_build_object(
          'objectif', coalesce((select sum(objectif_commission) from lignes), 0),
          'realise', coalesce((select sum(realise_commission) from lignes), 0) + coalesce((select commission from sz), 0),
          'realise_sans_zone', coalesce((select commission from sz), 0),
          'nb_zones_avec_objectif', (select count(*) from lignes where objectif_commission > 0)),
        'comptes', jsonb_build_object(
          'objectif', coalesce((select sum(objectif_comptes) from lignes), 0),
          'realise', coalesce((select sum(realise_comptes) from lignes), 0) + coalesce((select comptes from sz), 0),
          'realise_sans_zone', coalesce((select comptes from sz), 0),
          'nb_zones_avec_objectif', (select count(*) from lignes where objectif_comptes > 0))),
      'zones', coalesce((select jsonb_agg(jsonb_build_object(
          'zone_id', zone_id, 'zone_nom', zone_nom, 'zone_numero', zone_numero, 'agence_nom', agence_nom,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) end,
          'objectif_commission', objectif_commission, 'realise_commission', realise_commission,
          'taux_commission', case when objectif_commission > 0 then round(realise_commission / objectif_commission * 100, 1) end,
          'objectif_comptes', objectif_comptes, 'realise_comptes', realise_comptes,
          'taux_comptes', case when objectif_comptes > 0 then round(realise_comptes / objectif_comptes * 100, 1) end)
        order by case when objectif > 0 then realise / objectif end asc nulls last, agence_nom, zone_numero) from lignes), '[]'::jsonb))
    into v_objectifs;
  v_objectifs := v_objectifs || jsonb_build_object('taux',
    case when (v_objectifs->>'objectif')::numeric > 0
         then round((v_objectifs->>'realise')::numeric / (v_objectifs->>'objectif')::numeric * 100, 1) end);
  -- Taux par indicateur.
  v_objectifs := jsonb_set(v_objectifs, '{indicateurs}', (
    select jsonb_object_agg(k, v || jsonb_build_object('taux',
             case when (v->>'objectif')::numeric > 0
                  then round((v->>'realise')::numeric / (v->>'objectif')::numeric * 100, 1) end))
      from jsonb_each(v_objectifs->'indicateurs') as e(k, v)));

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
    select date_trunc('month', f."date")::date as debut, coalesce(sum(f.montant_smart), 0) as realise,
           coalesce(sum(f.commission_jour), 0) as commission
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
      'commission', coalesce(r.commission, 0),
      'objectif', coalesce(o.objectif, 0)
    ) order by m.debut), '[]'::jsonb)
    into v_evolution
    from mois m
    left join rea r on r.debut = m.debut
    left join obj o on o.debut = m.debut;

  -- 3b) R2 : évolution de janvier à décembre de l'année de fin de période, 3 indicateurs clés.
  with mois as (
    select g::date as debut, (g + interval '1 month - 1 day')::date as fin
      from generate_series(date_trunc('year', p_date_fin::timestamp),
                           date_trunc('year', p_date_fin::timestamp) + interval '11 months', interval '1 month') g
  ),
  obj as (
    select m.debut,
           coalesce((select sum(p.objectif) from public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', m.debut, m.fin) p), 0) as o_smart,
           coalesce((select sum(p.objectif) from public._objectifs_zones_periode(v_zones, 'cible_commissions', 'mensuel', m.debut, m.fin) p), 0) as o_commission,
           coalesce((select sum(p.objectif) from public._objectifs_zones_periode(v_zones, 'cible_comptes_dat', 'mensuel', m.debut, m.fin) p), 0) as o_comptes
      from mois m
  ),
  rea as (
    select date_trunc('month', f."date")::date as debut,
           coalesce(sum(f.montant_smart), 0) as smart,
           coalesce(sum(f.commission_jour), 0) as commission,
           coalesce(sum(coalesce(f.comptes_ouverts_dat, f.comptes_ouverts, 0)), 0) as comptes
      from fiches_journalieres f join agents a on a.id = f.agent_id
     where f.statut_validation = any(p_statuts)
       and f."date" between (select min(debut) from mois) and least((select max(fin) from mois), current_date)
       and a.role::text in ('agent', 'chef')
       and ((f.zone_id is not null and f.zone_id = any(v_zones))
            or (f.zone_id is null and (v_agence is null or a.agence_id = v_agence)))
     group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'mois', to_char(m.debut, 'YYYY-MM'),
      'futur', m.debut > current_date,
      'smart', coalesce(r.smart, 0), 'commission', coalesce(r.commission, 0), 'comptes', coalesce(r.comptes, 0),
      'objectif_smart', o.o_smart, 'objectif_commission', o.o_commission, 'objectif_comptes', o.o_comptes
    ) order by m.debut), '[]'::jsonb)
    into v_evolution_annee
    from mois m
    left join rea r on r.debut = m.debut
    left join obj o on o.debut = m.debut;

  -- 3c) R2 : classement des collaborateurs sur la période (fiches, collecté, commissions, comptes).
  select coalesce(jsonb_agg(x order by (x->>'smart')::numeric desc, x->>'nom'), '[]'::jsonb) into v_classement
    from (
      select jsonb_build_object(
          'agent_id', a.id, 'nom', a.nom, 'prenom', a.prenom, 'role', a.role::text,
          'agence_id', a.agence_id, 'agence_nom', ag.nom, 'equipe_id', a.equipe_id, 'equipe_nom', eq.nom,
          'nb_fiches', count(*),
          'smart', coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)), 0),
          'commission', coalesce(sum(f.commission_jour), 0),
          'comptes', coalesce(sum(coalesce(f.comptes_ouverts_dat, f.comptes_ouverts, 0)), 0)) as x
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
        left join agences ag on ag.id = a.agence_id
        left join equipes eq on eq.id = a.equipe_id
       where f.statut_validation = any(p_statuts)
         and f."date" between p_date_debut and p_date_fin
         and a.role::text in ('agent', 'chef')
         and (v_agence is null or a.agence_id = v_agence)
       group by a.id, a.nom, a.prenom, a.role, a.agence_id, ag.nom, a.equipe_id, eq.nom
       order by coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)), 0) desc
       limit 1000
    ) s;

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
    'evolution_annee', v_evolution_annee,
    'classement', v_classement,
    'file', v_file,
    'alertes', jsonb_build_object(
      'fiches_anciennes', jsonb_build_object('nb', (v_file->>'en_attente_anciennes')::int, 'lignes', v_fiches_anciennes),
      'regularite', v_regularite,
      'zones_sans_fiche', v_sans_fiche,
      'zones_en_retard', v_retard)
  );
end $$;

-- Les droits d'exécution existants sont conservés par CREATE OR REPLACE.

-- Vérifications (à lancer après exécution) :
-- select pg_get_functiondef('public.reseau_agregats'::regproc) ~ 'total_clients_sous_pret_cumul' as reseau,
--        pg_get_functiondef('public.agent_agregats'::regproc) ~ 'total_clients_sous_pret_cumul' as agent,
--        pg_get_functiondef('public.equipe_agregats'::regproc) ~ 'total_clients_sous_pret_cumul' as equipe,
--        pg_get_functiondef('public.agence_agregats'::regproc) ~ 'total_clients_sous_pret_cumul' as agence,
--        pg_get_functiondef('public.tableau_bord_direction(date,date,uuid,text[])'::regprocedure) ~ 'evolution_annee' as direction;
-- attendu : 5 × true
