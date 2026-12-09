-- =====================================================================
-- PERCOM — Fiche v2, LOT C4b : file de traitement RÉSEAU (zone + écart saisi)
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS A, B, C4.
--
-- MODE RÉTRO-COMPATIBLE : signature, périmètre, filtres, compteurs, pagination et droits inchangés.
-- Corps repris de pg_get_functiondef (base en production) ; seuls changent :
--   * ecart = manquant − surplus SAISIS (fiche v2), comme les files équipe/agence (Lot C4) ;
--   * + zone de la fiche (« Zone N — nom »).
-- agent_regularite : inchangée (compte déjà les journées distinctes).
-- =====================================================================

do $preflight$
begin
  if to_regprocedure('public.reseau_file_traitement(text[],uuid,uuid,uuid,date,date,integer,integer,boolean)') is null
     or to_regprocedure('public.zones_pour_fiche(uuid)') is null
     or not exists (select 1 from pg_proc where proname = '_fiche_manquant' and pronamespace = 'public'::regnamespace)
     or not exists (select 1 from pg_proc where proname = '_fiche_surplus' and pronamespace = 'public'::regnamespace) then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS A, B et C4.';
  end if;
end;
$preflight$;

CREATE OR REPLACE FUNCTION public.reseau_file_traitement(p_statuts text[] DEFAULT ARRAY['en_attente'::text, 'a_corriger'::text], p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT NULL::date, p_date_fin date DEFAULT NULL::date, p_page integer DEFAULT 1, p_taille integer DEFAULT 20, p_agence_active boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_offset int;
  v_total int; v_cnt_attente int; v_cnt_corriger int; v_cnt_validees int; v_lignes jsonb;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.'); end if;
  if public._peut_lire_reseau() is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.'); end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.'); end if;
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle invalide.'); end if;
  p_page := greatest(coalesce(p_page,1),1);
  p_taille := least(greatest(coalesce(p_taille,20),1),100);
  v_offset := (p_page-1)*p_taille;

  -- Compteurs (convention sentinelle + p_agence_active via jointure agences)
  select
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='en_attente'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='a_corriger'),
    count(*) filter (where coalesce(fj.statut_validation,'en_attente')='validee')
  into v_cnt_attente, v_cnt_corriger, v_cnt_validees
  from public.fiches_journalieres fj
  join public.agents a on a.id=fj.agent_id
  left join public.agences ag on ag.id=a.agence_id
  where a.role in ('agent','chef')
    and (p_agence_id is null
         or (p_agence_id = v_sans and a.agence_id is null)
         or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
    and (p_equipe_id is null
         or (p_equipe_id = v_sans and a.equipe_id is null)
         or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
    and (p_membre_id is null or a.id = p_membre_id)
    and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
    and (p_date_debut is null or fj.date>=p_date_debut)
    and (p_date_fin is null or fj.date<=p_date_fin);

  -- Total filtré (statuts inclus)
  select count(*) into v_total
  from public.fiches_journalieres fj
  join public.agents a on a.id=fj.agent_id
  left join public.agences ag on ag.id=a.agence_id
  where a.role in ('agent','chef')
    and (p_agence_id is null
         or (p_agence_id = v_sans and a.agence_id is null)
         or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
    and (p_equipe_id is null
         or (p_equipe_id = v_sans and a.equipe_id is null)
         or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
    and (p_membre_id is null or a.id = p_membre_id)
    and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
    and (p_date_debut is null or fj.date>=p_date_debut)
    and (p_date_fin is null or fj.date<=p_date_fin)
    and coalesce(fj.statut_validation,'en_attente')=any(p_statuts);

  -- Lignes paginées (tri desc conservé)
  select coalesce(jsonb_agg(x order by x.date desc, x.heure_soumission desc nulls last, x.fiche_id desc),'[]'::jsonb)
  into v_lignes
  from (
    select fj.id as fiche_id, fj.agent_id, a.nom, a.prenom, a.equipe_id,
           a.agence_id, coalesce(ag.nom,'Sans agence') as agence_nom,
           (a.actif is true and coalesce(a.statut,'')='actif') as membre_actif,
           fj.date, fj.heure_soumission, (current_date-fj.date) as anciennete_jours,
           coalesce(fj.statut_validation,'en_attente') as statut,
           coalesce(fj.montant_smart,fj.montant_mobilise,0) as smart,
           coalesce(fj.montant_caisse,fj.montant_rapporte,0) as caisse,
           -- Fiche v2 : écart net sur les montants SAISIS (manquant − surplus) + zone de la fiche.
           (public._fiche_manquant(fj) - public._fiche_surplus(fj)) as ecart,
           (select case when z.numero is not null then 'Zone ' || z.numero || coalesce(' — ' || z.nom, '') end
              from public.zones z where z.id = fj.zone_id) as zone,
           -- État métier (pas un droit) : la fiche est encore ouverte (non validée).
           (coalesce(fj.statut_validation,'en_attente')<>'validee') as fiche_ouverte
    from public.fiches_journalieres fj
    join public.agents a on a.id=fj.agent_id
    left join public.agences ag on ag.id=a.agence_id
    where a.role in ('agent','chef')
      and (p_agence_id is null
           or (p_agence_id = v_sans and a.agence_id is null)
           or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
      and (p_equipe_id is null
           or (p_equipe_id = v_sans and a.equipe_id is null)
           or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
      and (p_membre_id is null or a.id = p_membre_id)
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
      and (p_date_debut is null or fj.date>=p_date_debut)
      and (p_date_fin is null or fj.date<=p_date_fin)
      and coalesce(fj.statut_validation,'en_attente')=any(p_statuts)
    order by fj.date desc, fj.heure_soumission desc nulls last, fj.id desc
    limit p_taille offset v_offset
  ) x;

  return jsonb_build_object(
    'ok', true, 'perimetre', 'reseau', 'page', p_page, 'taille', p_taille,
    'total_filtre', v_total,
    'filtres', jsonb_build_object(
      'statuts', to_jsonb(p_statuts), 'agence_id', p_agence_id, 'equipe_id', p_equipe_id,
      'membre_id', p_membre_id, 'agence_active', p_agence_active,
      'date_debut', p_date_debut, 'date_fin', p_date_fin),
    'compteurs', jsonb_build_object('en_attente',v_cnt_attente,'a_corriger',v_cnt_corriger,'validees',v_cnt_validees),
    'fiches', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Vérification après exécution (lecture seule ; attendu : true) :
-- select pg_get_functiondef('public.reseau_file_traitement'::regproc) ~ '_fiche_surplus' as file_reseau;
