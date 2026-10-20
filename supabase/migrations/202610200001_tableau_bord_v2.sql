-- PERCOM — Tableau de bord objectifs v2 : granularité (jour/mois/année) + exclusion comptes bloqués
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend de 202610140001. Lecture seule.
--
-- Remplace objectifs_tableau_bord_zone (signature changée) :
--   p_periodicite ∈ { 'journalier','mensuel','annuel' } + p_date_reference ;
--   objectif échelonné : jour = mensuel/20, mois = mensuel, année = mensuel×12 ;
--   réalisé agrégé sur la fenêtre (le jour / le mois / l'année) ;
--   p_inclure_bloques : false retire les comptes non actifs des calculs.

do $$
begin
  if not exists (select 1 from information_schema.tables where table_schema='public' and table_name='objectifs_zones') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM (objectifs_zones absente, migration 202610140001 requise).';
  end if;
end $$;

drop function if exists public.objectifs_tableau_bord_zone(text, int, int, uuid, uuid, uuid, text[]);

create or replace function public.objectifs_tableau_bord_zone(
  p_champ         text,
  p_periodicite   text,
  p_date_reference date,
  p_agence_id     uuid default null,
  p_equipe_id     uuid default null,
  p_agent_id      uuid default null,
  p_inclure_bloques boolean default true,
  p_statuts       text[] default array['validee']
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
  v_result jsonb;
begin
  if p_champ not in ('cible_montant_smart','cible_commissions','cible_adhesions',
                     'cible_reactivations_nb','cible_comptes_dat','cible_depot_pe','cible_assurances_nb') then
    return jsonb_build_object('ok', false, 'code', 'champ_invalide', 'erreur', 'Indicateur non pris en charge.');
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
           sum( greatest((f.montant_smart - f.montant_caisse) - coalesce(f.montant_regularise,0), 0)
              + greatest((f.montant_caisse - f.montant_smart) - coalesce(f.montant_regularise,0), 0) )::numeric as autres_ecarts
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
  select jsonb_build_object(
    'ok', true, 'champ', p_champ, 'periodicite', p_periodicite,
    'date_reference', p_date_reference, 'debut', v_debut, 'fin', v_fin,
    'inclure_bloques', p_inclure_bloques,
    'lignes', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'agent_id', agent_id, 'prenom', prenom, 'nom', nom,
        'agence_id', agence_id, 'agence_nom', agence_nom, 'zones', zones,
        'objectif', objectif, 'realise', realise,
        'taux', case when objectif > 0 then round(realise / objectif * 100, 1) else null end,
        'ecart', objectif - realise,
        'autres_ecarts', autres_ecarts, 'nb_regularisations', nb_regularisations
      ) order by nom, prenom), '[]'::jsonb) from rows
    ),
    'total', (
      select jsonb_build_object(
        'objectif', coalesce(sum(objectif),0), 'realise', coalesce(sum(realise),0),
        'ecart', coalesce(sum(objectif),0) - coalesce(sum(realise),0),
        'taux', case when coalesce(sum(objectif),0) > 0
                     then round(coalesce(sum(realise),0) / sum(objectif) * 100, 1) else null end
      ) from rows
    )
  ) into v_result;
  return v_result;
end $$;

revoke execute on function public.objectifs_tableau_bord_zone(text, text, date, uuid, uuid, uuid, boolean, text[]) from public, anon;
grant execute on function public.objectifs_tableau_bord_zone(text, text, date, uuid, uuid, uuid, boolean, text[]) to authenticated;
