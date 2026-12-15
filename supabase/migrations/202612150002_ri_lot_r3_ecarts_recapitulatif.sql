-- =====================================================================
-- PERCOM — Retours RI, LOT R3 : gestion des manquants / surplus, rapport récapitulatif
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS B, C4 et R2.
--
-- AJOUTS UNIQUEMENT (aucune fonction existante modifiée) :
--   * ecarts_gestion(type, état, dates, agence, équipe, collaborateur, tri, ordre, page, taille)
--       Une page par type d'écart (manquant OU surplus) : fiches VALIDÉES portant cet écart,
--       ouvertes / soldées / toutes, triées côté serveur, avec compteurs, ancienneté des
--       restants et collaborateurs les plus exposés. Périmètre identique à ecarts_ouverts
--       (admin/DG : réseau ; responsable : son agence ; chef : son équipe).
--   * rapport_recapitulatif(période, groupement, agence, équipe, collaborateur, statuts)
--       Toutes les données de rapport en colonnes, une ligne par collaborateur ou par agence.
--       Collaborateurs actifs du périmètre + tout collaborateur ayant des fiches sur la période.
--       Mêmes définitions que les agrégats (stock sous prêt = dernière valeur par zone).
--       Accès : admin/DG (tout), responsable (son agence), chef (son équipe).
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public._fiche_manquant_restant(public.fiches_journalieres)') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._statuts_valides(text[])') is null
     or to_regprocedure('public.ecarts_ouverts(text,date,date,uuid,uuid,uuid,boolean,integer,integer)') is null
     or to_regclass('public.regularisations') is null
     or pg_get_functiondef('public.reseau_agregats'::regproc) !~ 'total_clients_sous_pret_cumul' then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS B, C4 et R2.';
  end if;
end;
$preflight$;

-- 1) Gestion des manquants / surplus ------------------------------------------
create or replace function public.ecarts_gestion(
  p_type       text,
  p_etat       text default 'ouverts',
  p_date_debut date default null,
  p_date_fin   date default null,
  p_agence_id  uuid default null,
  p_equipe_id  uuid default null,
  p_membre_id  uuid default null,
  p_tri        text default 'restant',
  p_ordre      text default 'desc',
  p_page       int  default 1,
  p_taille     int  default 20
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_perimetre text;
  v_offset int;
  v_nul constant uuid := '00000000-0000-0000-0000-000000000000';
  v_res jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if p_type is null or p_type not in ('manquant', 'surplus') then
    return jsonb_build_object('ok', false, 'erreur', 'Type invalide.');
  end if;
  if p_etat is null or p_etat not in ('ouverts', 'soldes', 'tous') then
    return jsonb_build_object('ok', false, 'erreur', 'État invalide.');
  end if;
  if p_tri is null or p_tri not in ('restant', 'montant', 'regularise', 'date', 'collaborateur', 'agence')
     or p_ordre is null or p_ordre not in ('asc', 'desc') then
    return jsonb_build_object('ok', false, 'erreur', 'Tri invalide.');
  end if;
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;

  if v_moi.role in ('admin', 'dg') then
    v_perimetre := 'reseau';
  elsif v_moi.role = 'responsable' then
    if v_moi.agence_id is null then return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : responsable sans agence.'); end if;
    v_perimetre := 'agence';
  elsif v_moi.role = 'chef' then
    if v_moi.equipe_id is null then return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : chef sans équipe.'); end if;
    v_perimetre := 'equipe';
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  p_page   := greatest(coalesce(p_page, 1), 1);
  p_taille := least(greatest(coalesce(p_taille, 20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  with base as (
    select fj.id as fiche_id, fj.agent_id, a.nom, a.prenom,
           a.agence_id, coalesce(ag.nom, 'Sans agence') as agence_nom, a.equipe_id, eq.nom as equipe_nom,
           fj."date", fj.heure_soumission,
           (select 'Zone ' || z.numero || coalesce(' — ' || z.nom, '') from public.zones z where z.id = fj.zone_id) as zone,
           (current_date - fj."date") as anciennete,
           coalesce(fj.montant_smart, fj.montant_mobilise, 0) as smart,
           coalesce(fj.montant_caisse, fj.montant_rapporte, 0) as caisse,
           case when p_type = 'manquant' then public._fiche_manquant(fj) else public._fiche_surplus(fj) end as montant,
           case when p_type = 'manquant' then public._fiche_manquant_restant(fj) else public._fiche_surplus_restant(fj) end as restant,
           -- Colonnes brutes : permettent d'ouvrir la régularisation sans relire la fiche.
           jsonb_build_object(
             'montant_smart', fj.montant_smart, 'montant_mobilise', fj.montant_mobilise,
             'montant_caisse', fj.montant_caisse, 'montant_rapporte', fj.montant_rapporte,
             'montant_regularise', fj.montant_regularise, 'montant_manquant', fj.montant_manquant,
             'montant_surplus', fj.montant_surplus, 'montant_regularise_manquant', fj.montant_regularise_manquant,
             'montant_regularise_surplus', fj.montant_regularise_surplus) as brut
      from public.fiches_journalieres fj
      join public.agents a on a.id = fj.agent_id
      left join public.agences ag on ag.id = a.agence_id
      left join public.equipes eq on eq.id = a.equipe_id
     where a.role in ('agent', 'chef')
       and coalesce(fj.statut_validation, 'en_attente') = 'validee'
       and (v_perimetre = 'reseau'
            or (v_perimetre = 'agence' and a.agence_id = v_moi.agence_id)
            or (v_perimetre = 'equipe' and a.equipe_id = v_moi.equipe_id))
       and (p_agence_id is null or (p_agence_id = v_nul and a.agence_id is null) or (p_agence_id <> v_nul and a.agence_id = p_agence_id))
       and (p_equipe_id is null or (p_equipe_id = v_nul and a.equipe_id is null) or (p_equipe_id <> v_nul and a.equipe_id = p_equipe_id))
       and (p_membre_id is null or a.id = p_membre_id)
       and (p_date_debut is null or fj."date" >= p_date_debut)
       and (p_date_fin is null or fj."date" <= p_date_fin)
  ),
  typ as (select b.*, greatest(b.montant - b.restant, 0) as regularise from base b where b.montant > 0),
  sel as (
    select t.*,
           row_number() over (order by
             case when p_ordre = 'asc' then case p_tri when 'restant' then t.restant when 'montant' then t.montant when 'regularise' then t.regularise end end asc nulls last,
             case when p_ordre = 'desc' then case p_tri when 'restant' then t.restant when 'montant' then t.montant when 'regularise' then t.regularise end end desc nulls last,
             case when p_ordre = 'asc' and p_tri = 'date' then t."date" end asc,
             case when p_ordre = 'desc' and p_tri = 'date' then t."date" end desc,
             case when p_ordre = 'asc' and p_tri = 'collaborateur' then t.nom || ' ' || t.prenom end asc,
             case when p_ordre = 'desc' and p_tri = 'collaborateur' then t.nom || ' ' || t.prenom end desc,
             case when p_ordre = 'asc' and p_tri = 'agence' then t.agence_nom end asc,
             case when p_ordre = 'desc' and p_tri = 'agence' then t.agence_nom end desc,
             t."date" desc, t.heure_soumission desc nulls last, t.fiche_id desc) as rn
      from typ t
     where p_etat = 'tous' or (p_etat = 'ouverts' and t.restant > 0) or (p_etat = 'soldes' and t.restant = 0)
  )
  select jsonb_build_object(
      'ok', true,
      'perimetre', v_perimetre, 'type', p_type, 'etat', p_etat, 'tri', p_tri, 'ordre', p_ordre,
      'page', p_page, 'taille', p_taille,
      'total_filtre', (select count(*) from sel),
      'compteurs', (select jsonb_build_object(
          'nb_ouverts', count(*) filter (where restant > 0),
          'total_restant', coalesce(sum(restant), 0),
          'nb_soldes', count(*) filter (where restant = 0),
          'nb_total', count(*),
          'total_saisi', coalesce(sum(montant), 0),
          'total_regularise', coalesce(sum(regularise), 0),
          'anciennete', jsonb_build_object(
            'j0_7',     jsonb_build_object('nb', count(*) filter (where restant > 0 and anciennete <= 7),
                                           'montant', coalesce(sum(restant) filter (where restant > 0 and anciennete <= 7), 0)),
            'j8_30',    jsonb_build_object('nb', count(*) filter (where restant > 0 and anciennete between 8 and 30),
                                           'montant', coalesce(sum(restant) filter (where restant > 0 and anciennete between 8 and 30), 0)),
            'j31_plus', jsonb_build_object('nb', count(*) filter (where restant > 0 and anciennete > 30),
                                           'montant', coalesce(sum(restant) filter (where restant > 0 and anciennete > 30), 0))))
        from typ),
      'par_collaborateur', (select coalesce(jsonb_agg(c order by (c->>'restant')::numeric desc), '[]'::jsonb) from (
          select jsonb_build_object('agent_id', agent_id, 'prenom', prenom, 'nom', nom, 'agence_nom', agence_nom,
                                    'nb', count(*), 'restant', sum(restant), 'plus_ancien', max(anciennete)) as c
            from typ where restant > 0
           group by agent_id, prenom, nom, agence_nom
           order by sum(restant) desc
           limit 10) s),
      'lignes', (select coalesce(jsonb_agg(jsonb_build_object(
          'fiche_id', s.fiche_id, 'agent_id', s.agent_id, 'nom', s.nom, 'prenom', s.prenom,
          'agence_id', s.agence_id, 'agence_nom', s.agence_nom, 'equipe_nom', s.equipe_nom,
          'date', s."date", 'zone', s.zone, 'anciennete_jours', s.anciennete,
          'smart', s.smart, 'caisse', s.caisse,
          'montant', s.montant, 'regularise', s.regularise, 'restant', s.restant,
          'derniere_regularisation', (select max(r.created_at) from public.regularisations r
                                       where r.fiche_id = s.fiche_id and r.type_ecart = p_type),
          'fiche', s.brut) order by s.rn), '[]'::jsonb)
        from sel s where s.rn > v_offset and s.rn <= v_offset + p_taille))
    into v_res;
  return v_res;
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end $$;

revoke execute on function public.ecarts_gestion(text, text, date, date, uuid, uuid, uuid, text, text, int, int) from public, anon;
grant execute on function public.ecarts_gestion(text, text, date, date, uuid, uuid, uuid, text, text, int, int) to authenticated;

-- 2) Rapport récapitulatif -----------------------------------------------------
create or replace function public.rapport_recapitulatif(
  p_date_debut date,
  p_date_fin   date,
  p_groupement text   default 'collaborateur',
  p_agence_id  uuid   default null,
  p_equipe_id  uuid   default null,
  p_membre_id  uuid   default null,
  p_statuts    text[] default array['validee']
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_agence uuid; v_equipe uuid;
  v_lignes jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut or p_date_fin - p_date_debut > 366 then
    return jsonb_build_object('ok', false, 'erreur', 'Période invalide (366 jours au plus).');
  end if;
  if p_groupement is null or p_groupement not in ('collaborateur', 'agence') then
    return jsonb_build_object('ok', false, 'erreur', 'Regroupement invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  v_agence := p_agence_id; v_equipe := p_equipe_id;
  if v_moi.role in ('admin', 'dg') then
    null;
  elsif v_moi.role = 'responsable' then
    if v_moi.agence_id is null then return jsonb_build_object('ok', false, 'erreur', 'Responsable sans agence.'); end if;
    v_agence := v_moi.agence_id;
  elsif v_moi.role = 'chef' then
    if v_moi.equipe_id is null then return jsonb_build_object('ok', false, 'erreur', 'Chef sans équipe.'); end if;
    v_agence := v_moi.agence_id; v_equipe := v_moi.equipe_id;
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  with membres as (
    select a.id, a.nom, a.prenom, a.role::text as role, a.agence_id, a.equipe_id,
           (a.actif is true and a.statut = 'actif') as actif
      from public.agents a
     where a.role::text in ('agent', 'chef')
       and (v_agence is null or a.agence_id = v_agence)
       and (v_equipe is null or a.equipe_id = v_equipe)
       and (p_membre_id is null or a.id = p_membre_id)
  ),
  f as (
    select fj.*,
           public._fiche_manquant(fj) as e_m, public._fiche_surplus(fj) as e_s,
           public._fiche_manquant_restant(fj) as e_mr, public._fiche_surplus_restant(fj) as e_sr
      from public.fiches_journalieres fj
      join membres m on m.id = fj.agent_id
     where fj."date" between p_date_debut and p_date_fin
       and coalesce(fj.statut_validation, 'en_attente') = any(p_statuts)
  ),
  fa as (
    select agent_id, count(distinct "date") as jours_renseignes, max("date") as derniere_fiche,
           coalesce(count(*), 0) as nb_fiches,
           coalesce(sum(coalesce(montant_smart, montant_mobilise, 0)), 0) as smart,
           coalesce(sum(coalesce(montant_caisse, montant_rapporte, 0)), 0) as caisse,
           coalesce(sum(coalesce(commission_jour, 0)), 0) as commission,
           coalesce(sum(e_m), 0) as manquant,
           coalesce(sum(e_s), 0) as surplus,
           coalesce(sum(coalesce(montant_regularise, 0)), 0) as regularise,
           coalesce(sum(e_mr), 0) as manquant_restant,
           coalesce(sum(e_sr), 0) as surplus_restant,
           coalesce(sum(coalesce(comptes_ouverts_dat, comptes_ouverts, 0)), 0) as comptes_ouverts,
           coalesce(sum(coalesce(comptes_actives, 0)), 0) as comptes_actives,
           coalesce(sum(coalesce(nb_clients_parcourus, 0)), 0) as clients_parcourus,
           coalesce(sum(coalesce(nb_clients_sous_pret_parcourus, 0)), 0) as sous_pret_parcourus,
           coalesce(sum(nb_clients_sous_pret_parcourus) filter (where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null), 0) as sous_pret_parcourus_cumul,
           coalesce(sum(nb_clients_sous_pret) filter (where nb_clients_sous_pret is not null and nb_clients_sous_pret_parcourus is not null), 0) as clients_sous_pret_cumul,
           coalesce(sum(coalesce(nb_adhesions, 0)), 0) as adhesions,
           coalesce(sum(coalesce(nb_abonnements_lyde_cash, 0)), 0) as lyde_cash,
           coalesce(sum(coalesce(montant_depot_pe, 0)), 0) as depot_pe,
           coalesce(sum(coalesce(montant_depot_dat, 0)), 0) as depot_dat,
           coalesce(sum(coalesce(montant_depot_dav, 0)), 0) as depot_dav
      from f group by agent_id
  ),
  -- Stock sous prêt : dernière valeur saisie par collaborateur et par zone, puis somme.
  st as (
    select s.agent_id, sum(s.v) as v from (
      select distinct on (agent_id, zone_id) agent_id, nb_clients_sous_pret as v
        from f where nb_clients_sous_pret is not null
       order by agent_id, zone_id, "date" desc, heure_soumission desc nulls last, id desc) s
     group by s.agent_id
  ),
  re as (
    select f.agent_id, count(*) as dossiers, count(*) filter (where r.reactif is true) as effectives,
           coalesce(sum(r.montant_cotise) filter (where r.reactif is true), 0) as montant
      from public.reactivations r join f on f.id = r.fiche_id group by f.agent_id
  ),
  au as (
    select f.agent_id, count(*) as nb,
           coalesce(sum(greatest(coalesce(a.nouvelle_mise, 0) - coalesce(a.ancienne_mise, 0), 0)), 0) as hausse
      from public.augmentations_mise a join f on f.id = a.fiche_id group by f.agent_id
  ),
  asr as (
    select f.agent_id, coalesce(sum(s.nb), 0) as nb, coalesce(sum(s.montant), 0) as montant
      from public.assurances_details s join f on f.id = s.fiche_id group by f.agent_id
  ),
  pa as (
    select m.id as agent_id, m.nom, m.prenom, m.role, m.actif,
           m.agence_id, ag.nom as agence_nom, ag.actif as agence_actif, m.equipe_id, eq.nom as equipe_nom,
           coalesce(fa.jours_renseignes, 0) as jours_renseignes, fa.derniere_fiche,
           coalesce(fa.nb_fiches, 0) as nb_fiches,
           coalesce(fa.smart, 0) as smart,
           coalesce(fa.caisse, 0) as caisse,
           coalesce(fa.commission, 0) as commission,
           coalesce(fa.manquant, 0) as manquant,
           coalesce(fa.surplus, 0) as surplus,
           coalesce(fa.regularise, 0) as regularise,
           coalesce(fa.manquant_restant, 0) as manquant_restant,
           coalesce(fa.surplus_restant, 0) as surplus_restant,
           coalesce(fa.comptes_ouverts, 0) as comptes_ouverts,
           coalesce(fa.comptes_actives, 0) as comptes_actives,
           coalesce(fa.clients_parcourus, 0) as clients_parcourus,
           coalesce(fa.sous_pret_parcourus, 0) as sous_pret_parcourus,
           coalesce(fa.sous_pret_parcourus_cumul, 0) as sous_pret_parcourus_cumul,
           coalesce(fa.clients_sous_pret_cumul, 0) as clients_sous_pret_cumul,
           coalesce(fa.adhesions, 0) as adhesions,
           coalesce(fa.lyde_cash, 0) as lyde_cash,
           coalesce(fa.depot_pe, 0) as depot_pe,
           coalesce(fa.depot_dat, 0) as depot_dat,
           coalesce(fa.depot_dav, 0) as depot_dav,
           coalesce(st.v, 0) as clients_sous_pret,
           coalesce(re.dossiers, 0) as reactivations_dossiers,
           coalesce(re.effectives, 0) as reactivations_effectives,
           coalesce(re.montant, 0) as reactivations_montant,
           coalesce(au.nb, 0) as augmentations_nb,
           coalesce(au.hausse, 0) as augmentations_hausse,
           coalesce(asr.nb, 0) as assurances_nb,
           coalesce(asr.montant, 0) as assurances_montant
      from membres m
      left join fa on fa.agent_id = m.id
      left join st on st.agent_id = m.id
      left join re on re.agent_id = m.id
      left join au on au.agent_id = m.id
      left join asr on asr.agent_id = m.id
      left join public.agences ag on ag.id = m.agence_id
      left join public.equipes eq on eq.id = m.equipe_id
     where m.actif or fa.agent_id is not null
  )
  select case when p_groupement = 'collaborateur' then
      (select coalesce(jsonb_agg(to_jsonb(pa) order by pa.smart desc, pa.nom, pa.prenom), '[]'::jsonb) from pa)
    else
      (select coalesce(jsonb_agg(to_jsonb(x) order by x.smart desc, x.agence_nom), '[]'::jsonb) from (
        select pa.agence_id, coalesce(max(pa.agence_nom), 'Sans agence') as agence_nom, bool_or(pa.agence_actif) as agence_actif,
               count(*) filter (where pa.actif) as nb_collaborateurs_actifs,
               count(*) filter (where pa.nb_fiches > 0) as nb_collaborateurs_avec_fiche,
               (select count(distinct f2."date") from f f2 join membres m2 on m2.id = f2.agent_id
                 where m2.agence_id is not distinct from pa.agence_id) as jours_renseignes,
               max(pa.derniere_fiche) as derniere_fiche,
               sum(pa.nb_fiches) as nb_fiches,
           sum(pa.smart) as smart,
           sum(pa.caisse) as caisse,
           sum(pa.commission) as commission,
           sum(pa.manquant) as manquant,
           sum(pa.surplus) as surplus,
           sum(pa.regularise) as regularise,
           sum(pa.manquant_restant) as manquant_restant,
           sum(pa.surplus_restant) as surplus_restant,
           sum(pa.comptes_ouverts) as comptes_ouverts,
           sum(pa.comptes_actives) as comptes_actives,
           sum(pa.clients_parcourus) as clients_parcourus,
           sum(pa.sous_pret_parcourus) as sous_pret_parcourus,
           sum(pa.sous_pret_parcourus_cumul) as sous_pret_parcourus_cumul,
           sum(pa.clients_sous_pret_cumul) as clients_sous_pret_cumul,
           sum(pa.adhesions) as adhesions,
           sum(pa.lyde_cash) as lyde_cash,
           sum(pa.depot_pe) as depot_pe,
           sum(pa.depot_dat) as depot_dat,
           sum(pa.depot_dav) as depot_dav,
           sum(pa.clients_sous_pret) as clients_sous_pret,
           sum(pa.reactivations_dossiers) as reactivations_dossiers,
           sum(pa.reactivations_effectives) as reactivations_effectives,
           sum(pa.reactivations_montant) as reactivations_montant,
           sum(pa.augmentations_nb) as augmentations_nb,
           sum(pa.augmentations_hausse) as augmentations_hausse,
           sum(pa.assurances_nb) as assurances_nb,
           sum(pa.assurances_montant) as assurances_montant
          from pa group by pa.agence_id) x)
    end
    into v_lignes;

  return jsonb_build_object(
    'ok', true,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'groupement', p_groupement,
    'statuts', to_jsonb(p_statuts),
    'perimetre', jsonb_build_object('role', v_moi.role, 'agence_id', v_agence, 'equipe_id', v_equipe, 'membre_id', p_membre_id),
    'lignes', v_lignes);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end $$;

revoke execute on function public.rapport_recapitulatif(date, date, text, uuid, uuid, uuid, text[]) from public, anon;
grant execute on function public.rapport_recapitulatif(date, date, text, uuid, uuid, uuid, text[]) to authenticated;

-- Vérifications (à lancer après exécution) :
-- select to_regprocedure('public.ecarts_gestion(text,text,date,date,uuid,uuid,uuid,text,text,integer,integer)') is not null as gestion,
--        to_regprocedure('public.rapport_recapitulatif(date,date,text,uuid,uuid,uuid,text[])') is not null as recap;
-- attendu : 2 × true
