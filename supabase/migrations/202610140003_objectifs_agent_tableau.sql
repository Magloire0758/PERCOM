-- PERCOM — Objectifs par zone : synthèse d'un agent sur les 7 indicateurs (L2b)
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT.
-- Pour la vue Agent : objectif (dérivé des zones) + réalisé (fiches validées) + taux,
-- pour les 7 indicateurs et un mois. Dépend de 202610140001. Lecture seule.

do $$
begin
  if not exists (select 1 from information_schema.tables where table_schema='public' and table_name='objectifs_zones')
     or not exists (select 1 from information_schema.tables where table_schema='public' and table_name='fiches_journalieres') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM (objectifs_zones / fiches_journalieres absentes).';
  end if;
end $$;

create or replace function public.objectifs_agent_tableau(
  p_agent_id uuid,
  p_mois int,
  p_annee int
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_ceq uuid; v_cid uuid;
  v_tag uuid; v_teq uuid;
  v_debut date; v_fin date;
  v_zones uuid[];
  v_obj jsonb;
  r record;
  v_reac numeric; v_ass numeric;
  v_ind jsonb := '[]'::jsonb;
  v_defs text[][] := array[
    array['cible_montant_smart','Collecte'],
    array['cible_commissions','Commission'],
    array['cible_adhesions','Adhésion Tontine'],
    array['cible_reactivations_nb','Réactivation'],
    array['cible_comptes_dat','Ouverture de compte'],
    array['cible_depot_pe','Plan Épargne'],
    array['cible_assurances_nb','Assurances']];
  i int; v_champ text; v_lib text; v_objectif numeric; v_realise numeric;
begin
  if p_mois is null or p_mois < 1 or p_mois > 12 or p_annee is null then
    return jsonb_build_object('ok', false, 'erreur', 'Mois/année invalides.');
  end if;
  v_debut := make_date(p_annee, p_mois, 1);
  v_fin   := (v_debut + interval '1 month - 1 day')::date;

  select role::text, agence_id, equipe_id, id into v_role, v_cag, v_ceq, v_cid
    from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'erreur', 'Session non identifiée.'); end if;
  select agence_id, equipe_id into v_tag, v_teq from agents where id = p_agent_id;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'Collaborateur introuvable.'); end if;
  if not (v_role in ('admin','dg')
          or v_cid = p_agent_id
          or (v_role = 'responsable' and v_cag is not distinct from v_tag and v_cag is not null)
          or (v_role = 'chef' and v_ceq is not distinct from v_teq and v_ceq is not null)) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès refusé.');
  end if;

  select array(select zone_id from agent_zones where agent_id = p_agent_id) into v_zones;
  v_obj := public._objectifs_zones_somme(v_zones, p_mois, p_annee);

  -- Réalisé agrégé (fiches validées du mois).
  select coalesce(sum(f.montant_smart),0)        as smart,
         coalesce(sum(f.commission_jour),0)       as comm,
         coalesce(sum(f.nb_adhesions),0)          as adh,
         coalesce(sum(f.comptes_ouverts_dat),0)   as cdat,
         coalesce(sum(f.montant_depot_pe),0)      as pe
    into r
    from fiches_journalieres f
   where f.agent_id = p_agent_id and f.statut_validation = 'validee'
     and f."date" between v_debut and v_fin;

  select coalesce(count(*),0) into v_reac
    from reactivations rc join fiches_journalieres f on f.id = rc.fiche_id
   where rc.reactif is true and f.agent_id = p_agent_id
     and f.statut_validation = 'validee' and f."date" between v_debut and v_fin;

  select coalesce(sum(a.nb),0) into v_ass
    from assurances_details a join fiches_journalieres f on f.id = a.fiche_id
   where f.agent_id = p_agent_id and f.statut_validation = 'validee'
     and f."date" between v_debut and v_fin;

  for i in 1 .. array_length(v_defs,1) loop
    v_champ := v_defs[i][1]; v_lib := v_defs[i][2];
    v_objectif := coalesce((v_obj->v_champ->>'mensuel')::numeric, 0);
    v_realise := case v_champ
      when 'cible_montant_smart'    then r.smart
      when 'cible_commissions'      then r.comm
      when 'cible_adhesions'        then r.adh
      when 'cible_comptes_dat'      then r.cdat
      when 'cible_depot_pe'         then r.pe
      when 'cible_reactivations_nb' then v_reac
      when 'cible_assurances_nb'    then v_ass
    end;
    v_ind := v_ind || jsonb_build_object(
      'champ', v_champ, 'libelle', v_lib,
      'objectif', v_objectif, 'realise', v_realise,
      'taux', case when v_objectif > 0 then round(v_realise / v_objectif * 100, 1) else null end,
      'ecart', v_objectif - v_realise
    );
  end loop;

  return jsonb_build_object('ok', true, 'mois', p_mois, 'annee', p_annee,
    'nb_zones', coalesce(array_length(v_zones,1),0), 'indicateurs', v_ind);
end $$;

revoke execute on function public.objectifs_agent_tableau(uuid, int, int) from public, anon;
grant execute on function public.objectifs_agent_tableau(uuid, int, int) to authenticated;
