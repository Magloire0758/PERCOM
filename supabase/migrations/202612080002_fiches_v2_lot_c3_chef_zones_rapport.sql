-- =====================================================================
-- PERCOM — Fiche v2, LOT C3 : zones de l'agence pour les chefs + compteurs au rapport de fiche
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS A, B et C2.
--
-- MODE RÉTRO-COMPATIBLE : aucune signature ne change.
--   * _fiche_zone_resolue : un CHEF peut saisir sur toute zone ACTIVE de son agence (en plus de
--     ses zones affectées). Les agents restent limités à leurs zones affectées.
--     Unicité INCHANGÉE : une fiche par collaborateur, par jour et par zone
--     (une fiche sans zone occupe toute la journée).
--   * zones_pour_fiche : pour un chef, renvoie ses zones affectées + les zones actives de son
--     agence (clé 'affectee' pour les distinguer).
--   * rapport_fiche_journaliere : ajoute montants.manquant / montants.surplus et
--     activite.clients_sous_pret / activite.clients_sous_pret_parcourus. Clés existantes inchangées.
-- =====================================================================

-- 0) Préflight
do $preflight$
begin
  if to_regprocedure('public._fiche_zone_resolue(uuid,uuid)') is null
     or to_regprocedure('public.zones_pour_fiche(uuid)') is null
     or to_regprocedure('public.rapport_fiche_journaliere(uuid)') is null
     or to_regprocedure('public._fiche_manquant(public.fiches_journalieres)') is null
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'fiches_journalieres'
                       and column_name = 'nb_clients_sous_pret_parcourus')
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'zones' and column_name = 'agence_id')
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'agents' and column_name = 'agence_id') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS A, B et C2.';
  end if;
end;
$preflight$;

-- 1) Zone retenue pour une fiche.
--    Zone demandée : affectée au collaborateur, OU (chef) zone active de son agence.
--    Sans zone demandée : zone affectée unique, sinon NULL (comportement du LOT A).
create or replace function public._fiche_zone_resolue(p_agent_id uuid, p_zone_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare v_n int; v_zone uuid;
begin
  if p_zone_id is not null then
    if exists (select 1 from public.agent_zones az
                where az.agent_id = p_agent_id and az.zone_id = p_zone_id) then
      return p_zone_id;
    end if;
    if exists (select 1
                 from public.agents a
                 join public.zones z on z.agence_id = a.agence_id
                where a.id = p_agent_id and a.role = 'chef'
                  and z.id = p_zone_id and z.actif is true) then
      return p_zone_id;
    end if;
    raise exception 'Cette zone n''est ni affectée à ce collaborateur ni rattachée à son agence.';
  end if;
  select count(*), min(az.zone_id::text)::uuid into v_n, v_zone
    from public.agent_zones az where az.agent_id = p_agent_id;
  if v_n = 1 then return v_zone; end if;
  return null;
end;
$function$;

revoke execute on function public._fiche_zone_resolue(uuid, uuid) from public, anon, authenticated;

-- 2) Zones proposées dans le formulaire de fiche.
create or replace function public.zones_pour_fiche(p_agent_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_cible public.agents;
begin
  select * into v_moi from public.agents where user_id = auth.uid() limit 1;
  if v_moi.id is null or v_moi.actif is not true or coalesce(v_moi.statut, '') <> 'actif' then
    return jsonb_build_object('ok', false, 'erreur', 'Compte inactif ou introuvable.');
  end if;

  if p_agent_id is null or p_agent_id = v_moi.id then
    v_cible := v_moi;
  elsif v_moi.role = 'admin' then
    select * into v_cible from public.agents where id = p_agent_id;
    if v_cible.id is null then return jsonb_build_object('ok', false, 'erreur', 'Collaborateur introuvable.'); end if;
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès refusé.');
  end if;

  return jsonb_build_object('ok', true, 'zones', coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', z.id, 'numero', z.numero, 'nom', z.nom,
             'agence', ag.nom, 'actif', z.actif,
             'affectee', exists (select 1 from public.agent_zones az
                                  where az.agent_id = v_cible.id and az.zone_id = z.id))
           order by z.numero nulls last, z.nom)
      from public.zones z
      left join public.agences ag on ag.id = z.agence_id
     where exists (select 1 from public.agent_zones az
                    where az.agent_id = v_cible.id and az.zone_id = z.id)
        or (v_cible.role = 'chef' and z.agence_id = v_cible.agence_id and z.actif is true)
  ), '[]'::jsonb));
end;
$function$;

revoke execute on function public.zones_pour_fiche(uuid) from public, anon;
grant execute on function public.zones_pour_fiche(uuid) to authenticated;

-- 3) Rapport de fiche — identique au LOT B + manquant/surplus saisis + clients sous prêt.
CREATE OR REPLACE FUNCTION public.rapport_fiche_journaliere(p_fiche_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_fiche record; v_ecart numeric; v_valideur jsonb; v_agent_id uuid;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;

  select f.agent_id into v_agent_id from public.fiches_journalieres f where f.id = p_fiche_id;
  if v_agent_id is null then return jsonb_build_object('ok', false, 'erreur', 'Fiche introuvable.'); end if;
  -- Périmètre = équipe/agence ACTUELLE de l'agent propriétaire (cohérent avec les autres RPC)
  if not public._peut_lire_agent(v_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  select f.*,
         public._fiche_manquant(f)          as e_manquant,
         public._fiche_surplus(f)           as e_surplus,
         public._fiche_manquant_restant(f)  as e_manquant_restant,
         public._fiche_surplus_restant(f)   as e_surplus_restant,
         a.nom as agent_nom, a.prenom as agent_prenom,
         a.agence_id as agent_agence_id, a.equipe_id as agent_equipe_id,
         ag.nom as agence_nom, eq.nom as equipe_nom, z.nom as zone_nom, z.numero as zone_numero
  into v_fiche
  from public.fiches_journalieres f
  join public.agents a on a.id = f.agent_id
  left join public.agences ag on ag.id = a.agence_id
  left join public.equipes eq on eq.id = f.equipe_id     -- équipe HISTORIQUE de la fiche (affichage)
  left join public.zones z on z.id = f.zone_id
  where f.id = p_fiche_id;

  -- Écart net = manquant saisi − surplus saisi (= SMART − caisse pour l'historique).
  v_ecart := v_fiche.e_manquant - v_fiche.e_surplus;

  if v_fiche.valide_par is not null then
    select jsonb_build_object('nom', nom, 'prenom', prenom) into v_valideur
    from public.agents where id = v_fiche.valide_par;
  end if;

  return jsonb_build_object(
    'ok', true,
    'entete', jsonb_build_object(
      'agent', v_fiche.agent_prenom || ' ' || v_fiche.agent_nom,
      'agence', v_fiche.agence_nom, 'equipe', v_fiche.equipe_nom,
      'zone', case when v_fiche.zone_numero is not null
                   then 'Zone ' || v_fiche.zone_numero || coalesce(' — ' || v_fiche.zone_nom,'') end,
      'date', v_fiche.date, 'heure_soumission', v_fiche.heure_soumission,
      'statut', coalesce(v_fiche.statut_validation,'en_attente'),
      'valideur', v_valideur, 'commentaire_chef', v_fiche.commentaire_chef
    ),
    'montants', jsonb_build_object(
      'smart', coalesce(v_fiche.montant_smart, v_fiche.montant_mobilise, 0),
      'caisse', coalesce(v_fiche.montant_caisse, v_fiche.montant_rapporte, 0),
      -- Fiche v2 : écarts SAISIS, détaillés par type.
      'manquant', v_fiche.e_manquant,
      'surplus', v_fiche.e_surplus,
      'ecart_initial', v_ecart,
      'type_ecart', case when v_fiche.e_manquant > 0 and v_fiche.e_surplus > 0 then 'mixte'
                         when v_fiche.e_manquant > 0 then 'manquant'
                         when v_fiche.e_surplus > 0 then 'surplus' else 'ok' end,
      'regularise', coalesce(v_fiche.montant_regularise,0),
      -- restant = restant MANQUANT ; surplus_restant = restant SURPLUS (jamais mélangés)
      'restant', v_fiche.e_manquant_restant,
      'surplus_restant', v_fiche.e_surplus_restant,
      'commission', coalesce(v_fiche.commission_jour,0)
    ),
    'activite', jsonb_build_object(
      'comptes_dat', coalesce(v_fiche.comptes_ouverts_dat, v_fiche.comptes_ouverts, 0),
      'comptes_actives', coalesce(v_fiche.comptes_actives,0),
      'clients_parcourus', coalesce(v_fiche.nb_clients_parcourus,0),
      -- Fiche v2 : NULL si non renseigné (fiches antérieures).
      'clients_sous_pret', v_fiche.nb_clients_sous_pret,
      'clients_sous_pret_parcourus', v_fiche.nb_clients_sous_pret_parcourus,
      'adhesions', coalesce(v_fiche.nb_adhesions,0),
      'lyde_cash', coalesce(v_fiche.nb_abonnements_lyde_cash,0),
      'depot_pe', coalesce(v_fiche.montant_depot_pe,0),
      'depot_dat', coalesce(v_fiche.montant_depot_dat,0),
      'depot_dav', coalesce(v_fiche.montant_depot_dav,0)
    ),
    'reactivations', (select coalesce(jsonb_agg(to_jsonb(r) order by r.nom_prenom),'[]'::jsonb)
                      from public.reactivations r where r.fiche_id = p_fiche_id),
    'augmentations', (select coalesce(jsonb_agg(to_jsonb(a) order by a.nom_client),'[]'::jsonb)
                      from public.augmentations_mise a where a.fiche_id = p_fiche_id),
    'assurances', (select coalesce(jsonb_agg(to_jsonb(s)),'[]'::jsonb)
                   from public.assurances_details s where s.fiche_id = p_fiche_id),
    'observations', v_fiche.observations
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Vérifications après exécution (lecture seule) :
-- Zones proposables par chef (affectées + agence) :
-- select a.prenom, a.nom, count(distinct z.id) as zones_proposables
--   from public.agents a join public.zones z
--     on z.agence_id = a.agence_id and z.actif is true
--  where a.role = 'chef' and a.actif group by 1, 2 order by 2;
-- Rapport de fiche à jour (attendu : true) :
-- select pg_get_functiondef('public.rapport_fiche_journaliere(uuid)'::regprocedure) ~ 'clients_sous_pret_parcourus' as rapport_a_jour;
