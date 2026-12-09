-- =====================================================================
-- PERCOM — Fiche v2, LOT C4 : rapports multi-fiches, clients sous prêt, zones, objectifs chef
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS A, B, B2, C2, C3.
--
-- MODE RÉTRO-COMPATIBLE : aucune signature ne change, aucune clé existante supprimée ou renommée.
--   * rapport_intervalle : lignes + fiche_id, zone, clients_sous_pret, clients_sous_pret_parcourus ;
--     jours_renseignes = journées DISTINCTES (plusieurs fiches possibles le même jour).
--   * agent/equipe/agence/reseau_agregats (donc synthèses des rapports équipe/agence/réseau) :
--     + total_sous_pret_parcourus (somme)
--     + total_clients_sous_pret (STOCK : dernière valeur par collaborateur et par zone, puis somme).
--   * ecarts_ouverts : + zone.
--   * equipe_file_traitement / agence_file_traitement : + zone ; ecart = manquant − surplus SAISIS.
--   * objectifs_tableau_bord_zone : en vue ZONE, un chef voit toutes les zones de son agence
--     (vue collaborateur inchangée : son équipe).
--   Corps des fonctions repris à l'identique des LOTS B / B2 ; seuls les ajouts ci-dessus diffèrent.
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public.rapport_intervalle(uuid,date,date,text[])') is null
     or to_regprocedure('public.agent_agregats(uuid,date,date,text[])') is null
     or to_regprocedure('public.objectifs_tableau_bord_zone(text,text,date,uuid,uuid,uuid,boolean,text[],text)') is null
     or to_regprocedure('public.zones_pour_fiche(uuid)') is null
     or not exists (select 1 from pg_proc where proname = 'equipe_file_traitement' and pronamespace = 'public'::regnamespace)
     or not exists (select 1 from pg_proc where proname = 'agence_file_traitement' and pronamespace = 'public'::regnamespace)
     or not exists (select 1 from pg_proc where proname = 'ecarts_ouverts' and pronamespace = 'public'::regnamespace)
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'fiches_journalieres'
                       and column_name = 'nb_clients_sous_pret_parcourus') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS A, B, B2, C2 et C3.';
  end if;
end;
$preflight$;

-- 1) Rapport de période d'un collaborateur
CREATE OR REPLACE FUNCTION public.rapport_intervalle(p_agent_id uuid, p_date_debut date, p_date_fin date, p_statuts text[] DEFAULT ARRAY['validee'::text])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_lignes jsonb; v_totaux jsonb; v_agent jsonb; v_react jsonb; v_augm jsonb; v_assur jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if not public._peut_lire_agent(p_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  -- UN SEUL WITH englobant les 4 agrégations (corrige PC-EXP-01)
  with f as (
    select fj.*,
      zz.numero as zone_numero, zz.nom as zone_nom,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    left join public.zones zz on zz.id = fj.zone_id
    where fj.agent_id=p_agent_id and fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  lignes as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'statut', coalesce(f.statut_validation,'en_attente'),
      -- Fiche v2 : plusieurs fiches possibles le même jour (une par zone).
      'fiche_id', f.id,
      'zone', case when f.zone_numero is not null then 'Zone ' || f.zone_numero || coalesce(' — ' || f.zone_nom, '') end,
      'smart', coalesce(f.montant_smart,f.montant_mobilise,0),
      'caisse', coalesce(f.montant_caisse,f.montant_rapporte,0),
      'manquant', f.e_manquant,
      'surplus', f.e_surplus,
      'regularise', coalesce(f.montant_regularise,0),
      'restant', f.e_manquant_restant,
      'surplus_restant', f.e_surplus_restant,
      'commission', coalesce(f.commission_jour,0),
      'clients', coalesce(f.nb_clients_parcourus,0),
      'clients_sous_pret', f.nb_clients_sous_pret,
      'clients_sous_pret_parcourus', coalesce(f.nb_clients_sous_pret_parcourus,0),
      'comptes_dat', coalesce(f.comptes_ouverts_dat,f.comptes_ouverts,0),
      'adhesions', coalesce(f.nb_adhesions,0),
      'lyde_cash', coalesce(f.nb_abonnements_lyde_cash,0),
      'reactivations_effectives', (select count(*) from public.reactivations r where r.fiche_id=f.id and r.reactif is true),
      'reactivations_montant', (select coalesce(sum(montant_cotise),0) from public.reactivations r where r.fiche_id=f.id and r.reactif is true),
      'augmentations_nb', (select count(*) from public.augmentations_mise a where a.fiche_id=f.id),
      'augmentations_hausse', (select coalesce(sum(greatest(coalesce(nouvelle_mise,0)-coalesce(ancienne_mise,0),0)),0) from public.augmentations_mise a where a.fiche_id=f.id),
      'assurances_nb', (select coalesce(sum(nb),0) from public.assurances_details s where s.fiche_id=f.id),
      'assurances_montant', (select coalesce(sum(montant),0) from public.assurances_details s where s.fiche_id=f.id),
      'depot_pe', coalesce(f.montant_depot_pe,0), 'depot_dat', coalesce(f.montant_depot_dat,0), 'depot_dav', coalesce(f.montant_depot_dav,0)
    ) order by f.date desc, f.zone_numero nulls first, f.id), '[]'::jsonb) as v from f
  ),
  d_react as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'n_client', r.n_client, 'nom_prenom', r.nom_prenom, 'produit', r.produit,
      'mise', r.mise, 'nouvelle_mise', r.nouvelle_mise, 'montant_cotise', r.montant_cotise,
      'reactif', r.reactif, 'commentaire', r.commentaire) order by f.date desc, r.nom_prenom),'[]'::jsonb) as v
    from public.reactivations r join f on f.id = r.fiche_id
  ),
  d_augm as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'nom_client', a.nom_client, 'ancienne_mise', a.ancienne_mise,
      'nouvelle_mise', a.nouvelle_mise, 'hausse', greatest(coalesce(a.nouvelle_mise,0)-coalesce(a.ancienne_mise,0),0),
      'motif', a.motif) order by f.date desc, a.nom_client),'[]'::jsonb) as v
    from public.augmentations_mise a join f on f.id = a.fiche_id
  ),
  d_assur as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'type_assurance', s.type_assurance, 'nb', s.nb, 'montant', s.montant)
      order by f.date desc, s.type_assurance),'[]'::jsonb) as v
    from public.assurances_details s join f on f.id = s.fiche_id
  )
  select lignes.v, d_react.v, d_augm.v, d_assur.v
  into v_lignes, v_react, v_augm, v_assur
  from lignes, d_react, d_augm, d_assur;

  -- Totaux via la source unique ; on propage un échec éventuel
  v_totaux := public.agent_agregats(p_agent_id, p_date_debut, p_date_fin, p_statuts);
  if coalesce((v_totaux->>'ok')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', coalesce(v_totaux->>'erreur','Échec du calcul des totaux.'));
  end if;

  select jsonb_build_object('nom', nom, 'prenom', prenom) into v_agent from public.agents where id = p_agent_id;

  return jsonb_build_object(
    'ok', true, 'agent', v_agent,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    -- Journées DISTINCTES (plusieurs fiches possibles le même jour).
    'jours_renseignes', (select count(distinct l->>'date') from jsonb_array_elements(v_lignes) l),
    'lignes', v_lignes,
    'details_reactivations', v_react,
    'details_augmentations', v_augm,
    'details_assurances', v_assur,
    'totaux', v_totaux
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- 2) Totaux : agent_agregats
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

-- 3) Totaux : equipe_agregats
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

-- 4) Totaux : agence_agregats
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

-- 5) Totaux : reseau_agregats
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

-- 6) Écarts ouverts : zone
CREATE OR REPLACE FUNCTION public.ecarts_ouverts(p_type text DEFAULT 'manquant'::text, p_date_debut date DEFAULT NULL::date, p_date_fin date DEFAULT NULL::date, p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_agence_active boolean DEFAULT NULL::boolean, p_page integer DEFAULT 1, p_taille integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_moi public.agents;
  v_perimetre text;
  v_offset int;
  v_nul constant uuid := '00000000-0000-0000-0000-000000000000';
  v_total int;             -- nb lignes du type sélectionné (= nb_lignes_selection)
  v_nb_manq int; v_nb_surp int;
  v_tot_manq numeric; v_tot_surp numeric;
  v_lignes jsonb;
begin
  -- Compte appelant.
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;

  -- Type d'écart (rejeter NULL via test explicite).
  if p_type is null or p_type not in ('manquant','surplus','tous') then
    return jsonb_build_object('ok', false, 'erreur', 'Type invalide.');
  end if;

  -- Dates optionnelles : si les deux fournies et incohérentes -> erreur.
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;

  -- Périmètre selon rôle + refus PC-RLS-01 (périmètre NULL).
  if v_moi.role in ('admin','dg') then
    v_perimetre := 'reseau';
  elsif v_moi.role = 'responsable' then
    if v_moi.agence_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : responsable sans agence.');
    end if;
    v_perimetre := 'agence';
  elsif v_moi.role = 'chef' then
    if v_moi.equipe_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : chef sans équipe.');
    end if;
    v_perimetre := 'equipe';
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  -- Pagination bornée.
  p_page   := greatest(coalesce(p_page,1), 1);
  p_taille := least(greatest(coalesce(p_taille,20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  -- CTE de base : fiches VALIDÉES du périmètre (rôle) ET des filtres (sentinelle),
  -- combinés par AND. Restants calculés sur les montants saisis (fiche v2), par type.
  with base as (
    select
      fj.id as fiche_id,
      fj.agent_id,
      a.nom, a.prenom,
      a.agence_id, coalesce(ag.nom,'Sans agence') as agence_nom,
      a.equipe_id,
      fj.date, fj.heure_soumission,
      (select case when z.numero is not null then 'Zone ' || z.numero || coalesce(' — ' || z.nom, '') end from public.zones z where z.id = fj.zone_id) as zone,
      (current_date - fj.date) as anciennete_jours,
      coalesce(fj.statut_validation,'en_attente') as statut,
      coalesce(fj.montant_smart, fj.montant_mobilise, 0) as smart,
      coalesce(fj.montant_caisse, fj.montant_rapporte, 0) as caisse,
      (public._fiche_manquant(fj) - public._fiche_surplus(fj)) as ecart,
      fj.manquant_regle,
      coalesce(fj.montant_regularise, 0) as montant_regularise,
      -- Restants (never negative) :
      public._fiche_manquant_restant(fj) as manquant_restant,
      public._fiche_surplus_restant(fj)  as surplus_restant
    from public.fiches_journalieres fj
    join public.agents a on a.id = fj.agent_id
    left join public.agences ag on ag.id = a.agence_id
    where a.role in ('agent','chef')
      -- CHOIX MÉTIER : écart officiel = fiche validée uniquement.
      and coalesce(fj.statut_validation,'en_attente') = 'validee'
      -- Périmètre du rôle (prime toujours) : ÉGALITÉ STRICTE (PC-RLS-01).
      and (
        v_perimetre = 'reseau'
        or (v_perimetre = 'agence'  and a.agence_id = v_moi.agence_id)
        or (v_perimetre = 'equipe'  and a.equipe_id = v_moi.equipe_id)
      )
      -- Filtre agence active (via agences.actif) :
      and (p_agence_active is null or coalesce(ag.actif, false) = p_agence_active)
      -- Filtres sentinelle (AND, restreignent DANS le périmètre) :
      and (
        p_agence_id is null
        or (p_agence_id = v_nul and a.agence_id is null)
        or (p_agence_id <> v_nul and a.agence_id = p_agence_id)
      )
      and (
        p_equipe_id is null
        or (p_equipe_id = v_nul and a.equipe_id is null)
        or (p_equipe_id <> v_nul and a.equipe_id = p_equipe_id)
      )
      and (
        p_membre_id is null
        or (p_membre_id = v_nul and false)   -- un membre "nul" n'existe pas
        or (p_membre_id <> v_nul and a.id = p_membre_id)
      )
      -- Dates optionnelles :
      and (p_date_debut is null or fj.date >= p_date_debut)
      and (p_date_fin   is null or fj.date <= p_date_fin)
  ),
  -- Sélection selon p_type (pour la liste paginée et nb_lignes_selection).
  ouverts as (
    select * from base
    where (p_type = 'manquant' and manquant_restant > 0)
       or (p_type = 'surplus'  and surplus_restant  > 0)
       or (p_type = 'tous'     and (manquant_restant > 0 or surplus_restant > 0))
  )
  select
    -- total_filtre / nb_lignes_selection : lignes du type sélectionné.
    (select count(*) from ouverts),
    -- Compteurs des DEUX signes sur le PÉRIMÈTRE (base), indépendants de p_type.
    (select count(*) from base where manquant_restant > 0),
    (select count(*) from base where surplus_restant > 0),
    (select coalesce(sum(manquant_restant), 0) from base),
    (select coalesce(sum(surplus_restant), 0) from base),
    -- Liste paginée : tri restant desc puis date desc (tri: 'restant_desc').
    (select coalesce(jsonb_agg(j order by j_rest desc, j_date desc, j_heure desc nulls last, j_fiche desc), '[]'::jsonb)
     from (
       select
         jsonb_build_object(
           'fiche_id', o.fiche_id,
           'agent_id', o.agent_id,
           'nom', o.nom,
           'prenom', o.prenom,
           'agence_id', o.agence_id,
           'agence_nom', o.agence_nom,
           'equipe_id', o.equipe_id,
           'date', o.date,
           'zone', o.zone,
           'heure_soumission', o.heure_soumission,
           'anciennete_jours', o.anciennete_jours,
           'statut', o.statut,
           'smart', o.smart,
           'caisse', o.caisse,
           'ecart', o.ecart,
           'manquant_restant', o.manquant_restant,
           'surplus_restant', o.surplus_restant,
           'montant_regularise', o.montant_regularise,
           'manquant_regle', o.manquant_regle
         ) as j,
         greatest(o.manquant_restant, o.surplus_restant) as j_rest,
         o.date as j_date,
         o.heure_soumission as j_heure,
         o.fiche_id as j_fiche
       from ouverts o
       order by greatest(o.manquant_restant, o.surplus_restant) desc,
                o.date desc, o.heure_soumission desc nulls last, o.fiche_id desc
       limit p_taille offset v_offset
     ) paged)
  into v_total, v_nb_manq, v_nb_surp, v_tot_manq, v_tot_surp, v_lignes;

  return jsonb_build_object(
    'ok', true,
    'perimetre', v_perimetre,
    'type', p_type,
    'tri', 'restant_desc',
    'page', p_page,
    'taille', p_taille,
    'total_filtre', v_total,           -- pagination : nb lignes de la sélection p_type
    'nb_lignes_selection', v_total,    -- alias explicite (= lignes du type sélectionné)
    'compteurs', jsonb_build_object(
      -- Cartes manquant/surplus INDÉPENDANTES du type sélectionné (sur le périmètre).
      'nb_manquants_ouverts', v_nb_manq,
      'nb_surplus_ouverts', v_nb_surp,
      'total_manquant_restant', v_tot_manq,
      'total_surplus_restant', v_tot_surp
    ),
    'filtres', jsonb_build_object(
      'type', p_type,
      'date_debut', p_date_debut,
      'date_fin', p_date_fin,
      'agence_id', p_agence_id,
      'equipe_id', p_equipe_id,
      'membre_id', p_membre_id,
      'agence_active', p_agence_active
    ),
    'ecarts', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- 7) Tableau de bord des objectifs par zone : périmètre chef en vue zone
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
  elsif v_role = 'chef' and coalesce(p_groupement, 'collaborateur') = 'zone' then
    -- Fiche v2 / C4 : en vue ZONE, le chef suit toutes les zones de son agence (tous collaborateurs).
    if v_cag is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Chef sans agence.'); end if;
    v_fagence := v_cag; v_fequipe := null; v_fagent := null;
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
              (v_fequipe is null and v_fagent is null and v_role in ('admin','dg','responsable','chef'))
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

-- 8) File de traitement de l'équipe : zone + écart saisi
create or replace function public.equipe_file_traitement(
  p_equipe_id  uuid default null,
  p_statuts    text[] default array['en_attente','a_corriger'],
  p_membre_id  uuid default null,
  p_date_debut date default null,
  p_date_fin   date default null,
  p_page       int  default 1,
  p_taille     int  default 20
) returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_equipe uuid; v_moi uuid; v_offset int;
  v_total int; v_cnt_attente int; v_cnt_corriger int; v_cnt_validees int;
  v_lignes jsonb;
begin
  v_moi := public._agent_courant_id();
  if v_moi is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_equipe := coalesce(p_equipe_id, public._mon_equipe_de_chef());
  if v_equipe is null then
    return jsonb_build_object('ok', false, 'erreur', 'Aucune équipe déterminée.');
  end if;
  if public._peut_lire_equipe(v_equipe) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle invalide.');
  end if;
  p_page   := greatest(coalesce(p_page,1), 1);
  p_taille := least(greatest(coalesce(p_taille,20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  -- Compteurs globaux du périmètre (rattachement, tous statuts membre) indépendants de p_statuts/pagination
  select
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='en_attente'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='a_corriger'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='validee')
  into v_cnt_attente, v_cnt_corriger, v_cnt_validees
  from public.fiches_journalieres fj
  join public.agents a on a.id = fj.agent_id
  where a.equipe_id = v_equipe and a.role in ('agent','chef')
    and (p_membre_id is null or a.id = p_membre_id)
    and (p_date_debut is null or fj.date >= p_date_debut)
    and (p_date_fin   is null or fj.date <= p_date_fin);

  select count(*)
  into v_total
  from public.fiches_journalieres fj
  join public.agents a on a.id = fj.agent_id
  where a.equipe_id = v_equipe and a.role in ('agent','chef')
    and (p_membre_id is null or a.id = p_membre_id)
    and (p_date_debut is null or fj.date >= p_date_debut)
    and (p_date_fin   is null or fj.date <= p_date_fin)
    and coalesce(fj.statut_validation,'en_attente') = any(p_statuts);

  select coalesce(jsonb_agg(x order by x.date desc, x.heure_soumission desc nulls last, x.fiche_id desc), '[]'::jsonb)
  into v_lignes
  from (
    select fj.id as fiche_id, fj.agent_id, a.nom, a.prenom,
           (a.actif is true and coalesce(a.statut,'')='actif') as membre_actif,
           fj.date, fj.heure_soumission,
           (fj.agent_id = v_moi) as est_moi,
           (current_date - fj.date) as anciennete_jours,
           coalesce(fj.statut_validation,'en_attente') as statut,
           coalesce(fj.montant_smart,fj.montant_mobilise,0) as smart,
           coalesce(fj.montant_caisse,fj.montant_rapporte,0) as caisse,
           -- Fiche v2 : écart net sur les montants SAISIS (manquant − surplus) + zone de la fiche.
           (public._fiche_manquant(fj) - public._fiche_surplus(fj)) as ecart,
           (select case when z.numero is not null then 'Zone ' || z.numero || coalesce(' — ' || z.nom, '') end
              from public.zones z where z.id = fj.zone_id) as zone,
           (coalesce(fj.statut_validation,'en_attente') <> 'validee') as peut_traiter
    from public.fiches_journalieres fj
    join public.agents a on a.id = fj.agent_id
    where a.equipe_id = v_equipe and a.role in ('agent','chef')
      and (p_membre_id is null or a.id = p_membre_id)
      and (p_date_debut is null or fj.date >= p_date_debut)
      and (p_date_fin   is null or fj.date <= p_date_fin)
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
    order by fj.date desc, fj.heure_soumission desc nulls last, fj.id desc
    limit p_taille offset v_offset
  ) x;

  return jsonb_build_object(
    'ok', true, 'equipe_id', v_equipe, 'page', p_page, 'taille', p_taille,
    'total_filtre', v_total,
    'compteurs', jsonb_build_object('en_attente', v_cnt_attente, 'a_corriger', v_cnt_corriger, 'validees', v_cnt_validees),
    'fiches', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- 9) File de traitement de l'agence : zone + écart saisi
create or replace function public.agence_file_traitement(
  p_agence_id  uuid default null,
  p_statuts    text[] default array['en_attente','a_corriger'],
  p_equipe_id  uuid default null,
  p_membre_id  uuid default null,
  p_date_debut date default null,
  p_date_fin   date default null,
  p_page       int default 1,
  p_taille     int default 20
) returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_agence uuid; v_moi public.agents; v_offset int;
  v_total int; v_cnt_attente int; v_cnt_corriger int; v_cnt_validees int; v_lignes jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.'); end if;
  v_agence := coalesce(p_agence_id, case when v_moi.role='responsable' then v_moi.agence_id end);
  if v_agence is null then return jsonb_build_object('ok', false, 'erreur', 'Aucune agence déterminée.'); end if;
  if public._peut_lire_agence(v_agence) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.'); end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.'); end if;
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle invalide.'); end if;
  p_page := greatest(coalesce(p_page,1),1);
  p_taille := least(greatest(coalesce(p_taille,20),1),100);
  v_offset := (p_page-1)*p_taille;

  select
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='en_attente'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='a_corriger'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='validee')
  into v_cnt_attente, v_cnt_corriger, v_cnt_validees
  from public.fiches_journalieres fj join public.agents a on a.id=fj.agent_id
  where a.agence_id=v_agence and a.role in ('agent','chef')
    and (p_equipe_id is null or a.equipe_id=p_equipe_id)
    and (p_membre_id is null or a.id=p_membre_id)
    and (p_date_debut is null or fj.date>=p_date_debut)
    and (p_date_fin is null or fj.date<=p_date_fin);

  select count(*) into v_total
  from public.fiches_journalieres fj join public.agents a on a.id=fj.agent_id
  where a.agence_id=v_agence and a.role in ('agent','chef')
    and (p_equipe_id is null or a.equipe_id=p_equipe_id)
    and (p_membre_id is null or a.id=p_membre_id)
    and (p_date_debut is null or fj.date>=p_date_debut)
    and (p_date_fin is null or fj.date<=p_date_fin)
    and coalesce(fj.statut_validation,'en_attente')=any(p_statuts);

  select coalesce(jsonb_agg(x order by x.date desc, x.heure_soumission desc nulls last, x.fiche_id desc),'[]'::jsonb)
  into v_lignes
  from (
    select fj.id as fiche_id, fj.agent_id, a.nom, a.prenom, a.equipe_id,
           (a.actif is true and coalesce(a.statut,'')='actif') as membre_actif,
           fj.date, fj.heure_soumission, (current_date-fj.date) as anciennete_jours,
           coalesce(fj.statut_validation,'en_attente') as statut,
           coalesce(fj.montant_smart,fj.montant_mobilise,0) as smart,
           coalesce(fj.montant_caisse,fj.montant_rapporte,0) as caisse,
           -- Fiche v2 : écart net sur les montants SAISIS (manquant − surplus) + zone de la fiche.
           (public._fiche_manquant(fj) - public._fiche_surplus(fj)) as ecart,
           (select case when z.numero is not null then 'Zone ' || z.numero || coalesce(' — ' || z.nom, '') end
              from public.zones z where z.id = fj.zone_id) as zone,
           (coalesce(fj.statut_validation,'en_attente')<>'validee') as peut_traiter
    from public.fiches_journalieres fj join public.agents a on a.id=fj.agent_id
    where a.agence_id=v_agence and a.role in ('agent','chef')
      and (p_equipe_id is null or a.equipe_id=p_equipe_id)
      and (p_membre_id is null or a.id=p_membre_id)
      and (p_date_debut is null or fj.date>=p_date_debut)
      and (p_date_fin is null or fj.date<=p_date_fin)
      and coalesce(fj.statut_validation,'en_attente')=any(p_statuts)
    order by fj.date desc, fj.heure_soumission desc nulls last, fj.id desc
    limit p_taille offset v_offset
  ) x;

  return jsonb_build_object(
    'ok', true, 'agence_id', v_agence, 'page', p_page, 'taille', p_taille,
    'total_filtre', v_total,
    'compteurs', jsonb_build_object('en_attente',v_cnt_attente,'a_corriger',v_cnt_corriger,'validees',v_cnt_validees),
    'fiches', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Vérifications après exécution (lecture seule ; attendu : true partout) :
-- select pg_get_functiondef('public.rapport_intervalle(uuid,date,date,text[])'::regprocedure) ~ 'clients_sous_pret_parcourus' as intervalle,
--        pg_get_functiondef('public.reseau_agregats'::regproc) ~ 'total_clients_sous_pret' as reseau,
--        pg_get_functiondef('public.ecarts_ouverts'::regproc) ~ 'o\.zone' as ecarts,
--        pg_get_functiondef('public.objectifs_tableau_bord_zone'::regproc) ~ 'Chef sans agence' as tableau_bord,
--        pg_get_functiondef('public.agence_file_traitement'::regproc) ~ '_fiche_surplus' as file_agence;
