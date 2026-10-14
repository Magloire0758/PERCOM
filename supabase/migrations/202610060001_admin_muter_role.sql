-- ============================================================================
-- PERCOM — Admin : mutation atomique du rôle et des rattachements
-- Base cible : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Garanties :
--   - admin actif, réévalué après le verrou partagé avec les suspensions ;
--   - auto-mutation interdite et dernier administrateur actif protégé ;
--   - agence dérivée de l'équipe pour les agents/chefs ;
--   - un chef appartient à une seule équipe ; plusieurs chefs par équipe ;
--   - référent de l'ancienne équipe recalculé si nécessaire ;
--   - zones incompatibles retirées ;
--   - objectifs futurs issus d'un modèle clos/générés lors d'un changement
--     d'éligibilité ou d'agence ; objectifs personnalisés conservés ;
--   - une seule écriture d'audit pour la mutation métier.
-- Empreinte de sécurité : une exécution sur une autre base doit s'arrêter
-- AVANT tout CREATE/REPLACE. On vérifie les types composites des tables, des
-- colonnes caractéristiques du schéma PERCOM et les helpers des Lots 11/16.
do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.agences') is null
     or to_regtype('public.equipes') is null
     or to_regtype('public.agent_zones') is null
     or to_regtype('public.zones') is null
     or to_regtype('public.objectifs') is null
     or to_regtype('public.objectifs_modeles') is null
     or to_regtype('public._mutation_objectifs_jetons') is null
     or to_regtype('public.objectifs_attribution_attente') is null then
    raise exception using
      message = 'BASE_INCORRECTE: objets PERCOM requis absents.',
      hint = 'Executer uniquement sur le projet PERCOM kuussvvtjjajvasfksnj.';
  end if;

  if not exists (
       select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'agents'
         and column_name = 'user_id'
     )
     or not exists (
       select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'objectifs'
         and column_name = 'origine'
     )
     or not exists (
       select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'objectifs'
         and column_name = 'modele_id'
     ) then
    raise exception using
      message = 'BASE_INCORRECTE: empreinte PERCOM/Lot 16 non reconnue.',
      hint = 'Verifier le projet Supabase avant de poursuivre.';
  end if;

  if to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null
     or to_regprocedure('public._generation_ouvrir()') is null
     or to_regprocedure('public._generation_fermer(uuid)') is null
     or to_regprocedure(
       'public._generer_objectifs_modele(public.objectifs_modeles,uuid,date,date)'
     ) is null then
    raise exception using
      message = 'PREREQUIS_ABSENTS: helpers Admin/Lot 16 non reconnus.',
      hint = 'Appliquer les Lots 11 et 16 sur PERCOM avant cette migration.';
  end if;
end;
$preflight$;

create or replace function public.admin_muter_role(
  p_agent_id uuid,
  p_nouveau_role text,
  p_agence_id uuid default null,
  p_equipe_id uuid default null,
  p_motif text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_moi_ok boolean := false;
  v_initial public.agents;
  v_agent public.agents;
  v_equipe_initial public.equipes;
  v_equipe public.equipes;
  v_agence public.agences;
  v_ancien_collecteur boolean;
  v_nouveau_collecteur boolean;
  v_nouvelle_agence uuid;
  v_nouvelle_equipe uuid;
  v_ancien_referent uuid;
  v_nouveau_referent uuid;
  v_autres_admin integer := 0;
  v_nb_zones_retirees integer := 0;
  v_nb_objectifs_clos integer := 0;
  v_nb_objectifs_generes integer := 0;
  v_mutation_jeton uuid;
  v_generation_jeton uuid;
  v_lock_a uuid;
  v_lock_b uuid;
  v_modele public.objectifs_modeles;
  v_jusqua date := (date_trunc('month', current_date)
                    + interval '1 month - 1 day')::date;
begin
  if p_agent_id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Utilisateur requis.');
  end if;
  if coalesce(p_nouveau_role, '') not in ('agent', 'chef', 'responsable', 'dg', 'admin') then
    return jsonb_build_object('ok', false, 'erreur', 'Role invalide.');
  end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    return jsonb_build_object('ok', false, 'erreur', 'Le motif du changement doit contenir au moins 5 caracteres.');
  end if;

  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Acces reserve a un administrateur actif.'
    );
  end if;
  if p_agent_id = v_moi.id then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Vous ne pouvez pas modifier votre propre role.'
    );
  end if;

  -- Même verrou que la suspension : l'appelant est relu après toute attente.
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  perform pg_advisory_xact_lock(hashtext('percom_admin_role'));

  select (a.role = 'admin' and a.actif is true
          and coalesce(a.statut, '') = 'actif')
    into v_moi_ok
  from public.agents a
  where a.id = v_moi.id;
  if coalesce(v_moi_ok, false) is not true then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Acces reserve a un administrateur actif.'
    );
  end if;

  -- Première lecture : uniquement pour déterminer l'ordre des verrous modèle.
  select * into v_initial from public.agents where id = p_agent_id;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Utilisateur introuvable.');
  end if;

  v_nouveau_collecteur := p_nouveau_role in ('agent', 'chef');

  if p_nouveau_role = 'chef' and p_equipe_id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Une equipe est requise pour un chef.');
  elsif p_nouveau_role = 'responsable' and p_agence_id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Une agence est requise pour un responsable.');
  elsif p_nouveau_role in ('dg', 'admin')
        and (p_agence_id is not null or p_equipe_id is not null) then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Ce role ne doit etre rattache ni a une agence ni a une equipe.'
    );
  elsif p_nouveau_role = 'responsable' and p_equipe_id is not null then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Un responsable ne peut pas etre membre d''une equipe.'
    );
  end if;

  if v_nouveau_collecteur and p_equipe_id is not null then
    select * into v_equipe_initial from public.equipes where id = p_equipe_id;
    if not found then
      return jsonb_build_object('ok', false, 'erreur', 'Equipe introuvable.');
    end if;
    if v_equipe_initial.agence_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Equipe sans agence.');
    end if;
    if p_agence_id is not null
       and p_agence_id is distinct from v_equipe_initial.agence_id then
      return jsonb_build_object(
        'ok', false, 'erreur', 'L''equipe ne depend pas de l''agence choisie.'
      );
    end if;
    v_nouvelle_agence := v_equipe_initial.agence_id;
    v_nouvelle_equipe := p_equipe_id;
  elsif v_nouveau_collecteur then
    if p_agence_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Une agence est requise pour un agent.');
    end if;
    v_nouvelle_agence := p_agence_id;
    v_nouvelle_equipe := null;
  elsif p_nouveau_role = 'responsable' then
    v_nouvelle_agence := p_agence_id;
    v_nouvelle_equipe := null;
  else
    v_nouvelle_agence := null;
    v_nouvelle_equipe := null;
  end if;

  if v_nouvelle_agence is not null then
    select * into v_agence from public.agences where id = v_nouvelle_agence;
    if not found then
      return jsonb_build_object('ok', false, 'erreur', 'Agence introuvable.');
    end if;
  end if;

  -- Même ordre que la mutation Lot 16 : verrous agence puis ligne agent.
  v_lock_a := least(
    coalesce(v_initial.agence_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(v_nouvelle_agence, '00000000-0000-0000-0000-000000000000'::uuid)
  );
  v_lock_b := greatest(
    coalesce(v_initial.agence_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(v_nouvelle_agence, '00000000-0000-0000-0000-000000000000'::uuid)
  );
  perform pg_advisory_xact_lock(hashtext('percom_modeles:' || v_lock_a::text));
  if v_lock_b is distinct from v_lock_a then
    perform pg_advisory_xact_lock(hashtext('percom_modeles:' || v_lock_b::text));
  end if;

  select * into v_agent from public.agents where id = p_agent_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Utilisateur introuvable.');
  end if;
  if v_agent.role is distinct from v_initial.role
     or v_agent.agence_id is distinct from v_initial.agence_id
     or v_agent.equipe_id is distinct from v_initial.equipe_id then
    return jsonb_build_object(
      'ok', false, 'erreur', 'Le rattachement a change entre-temps. Reessayez.'
    );
  end if;

  perform 1
  from public.equipes
  where id in (v_agent.equipe_id, v_nouvelle_equipe)
  order by id
  for update;

  if v_nouvelle_equipe is not null then
    select * into v_equipe from public.equipes where id = v_nouvelle_equipe;
    if not found or v_equipe.agence_id is distinct from v_nouvelle_agence then
      return jsonb_build_object(
        'ok', false, 'erreur', 'L''equipe ou son agence a change. Reessayez.'
      );
    end if;
  end if;

  if v_agent.role is not distinct from p_nouveau_role
     and v_agent.agence_id is not distinct from v_nouvelle_agence
     and v_agent.equipe_id is not distinct from v_nouvelle_equipe then
    return jsonb_build_object('ok', false, 'erreur', 'Aucun changement a enregistrer.');
  end if;

  if v_agent.role = 'admin' and p_nouveau_role <> 'admin'
     and v_agent.actif is true and coalesce(v_agent.statut, '') = 'actif' then
    select count(*) into v_autres_admin
    from public.agents a
    where a.role = 'admin'
      and a.actif is true
      and coalesce(a.statut, '') = 'actif'
      and a.id <> p_agent_id;
    if v_autres_admin = 0 then
      return jsonb_build_object(
        'ok', false, 'erreur', 'Impossible de reclasser le dernier administrateur actif.'
      );
    end if;
  end if;

  v_ancien_collecteur := v_agent.role in ('agent', 'chef');

  -- Le trigger Lot 16 n'accepte un changement d'agence d'un collecteur que
  -- si la mutation porte ce jeton interne, impossible à fabriquer côté client.
  if v_nouveau_collecteur
     and v_agent.agence_id is distinct from v_nouvelle_agence then
    v_mutation_jeton := gen_random_uuid();
    insert into public._mutation_objectifs_jetons(
      jeton, agent_id, source_agence_id, destination_agence_id
    ) values (
      v_mutation_jeton, p_agent_id, v_agent.agence_id, v_nouvelle_agence
    );
    perform set_config(
      'percom.mutation_objectifs_jeton', v_mutation_jeton::text, true
    );
  end if;

  update public.agents
  set role = p_nouveau_role,
      agence_id = v_nouvelle_agence,
      equipe_id = v_nouvelle_equipe
  where id = p_agent_id;

  if v_mutation_jeton is not null then
    delete from public._mutation_objectifs_jetons where jeton = v_mutation_jeton;
    perform set_config('percom.mutation_objectifs_jeton', '', true);
  end if;

  -- Si le chef quitte son équipe ou son rôle, choisir un autre chef de cette
  -- équipe. La désignation dans la nouvelle équipe reste une action explicite.
  if v_agent.equipe_id is not null
     and (v_agent.equipe_id is distinct from v_nouvelle_equipe
          or p_nouveau_role <> 'chef') then
    select chef_id into v_ancien_referent
    from public.equipes where id = v_agent.equipe_id;
    if v_ancien_referent is not distinct from p_agent_id then
      select a.id into v_nouveau_referent
      from public.agents a
      where a.equipe_id = v_agent.equipe_id
        and a.role = 'chef'
        and a.id <> p_agent_id
      order by a.created_at, a.id
      limit 1;
      update public.equipes
      set chef_id = v_nouveau_referent
      where id = v_agent.equipe_id;
    else
      v_nouveau_referent := v_ancien_referent;
    end if;
  end if;

  if v_nouveau_collecteur then
    delete from public.agent_zones az
    where az.agent_id = p_agent_id
      and exists (
        select 1 from public.zones z
        where z.id = az.zone_id
          and z.agence_id is distinct from v_nouvelle_agence
      );
  else
    delete from public.agent_zones az where az.agent_id = p_agent_id;
  end if;
  get diagnostics v_nb_zones_retirees = row_count;

  -- Les objectifs personnalisés restent intacts. Seuls les futurs générés par
  -- l'ancien modèle cessent de s'appliquer au changement d'éligibilité.
  if v_ancien_collecteur
     and (not v_nouveau_collecteur
          or v_agent.agence_id is distinct from v_nouvelle_agence) then
    update public.objectifs o
    set statut_objectif = 'supprime'
    where o.agent_id = p_agent_id
      and o.origine = 'modele'
      and coalesce(o.statut_objectif, '') = 'actif'
      and v_agent.agence_id is not null
      and o.modele_id in (
        select m.id from public.objectifs_modeles m
        where m.agence_id = v_agent.agence_id
      )
      and (
        (o.type_periodicite = 'journalier' and o.jour_date > current_date)
        or (o.type_periodicite = 'mensuel'
            and make_date(o.annee, o.mois, 1)
                > date_trunc('month', current_date)::date)
        or (o.type_periodicite = 'annuel'
            and o.annee > extract(year from current_date)::int)
      );
    get diagnostics v_nb_objectifs_clos = row_count;
  end if;

  if v_nouveau_collecteur
     and v_agent.actif is true
     and coalesce(v_agent.statut, '') = 'actif'
     and (not v_ancien_collecteur
          or v_agent.agence_id is distinct from v_nouvelle_agence) then
    v_generation_jeton := public._generation_ouvrir();
    for v_modele in
      select *
      from public.objectifs_modeles
      where agence_id = v_nouvelle_agence and actif is true
      order by type_periodicite, id
    loop
      v_nb_objectifs_generes := v_nb_objectifs_generes
        + public._generer_objectifs_modele(
            v_modele, p_agent_id,
            greatest(v_modele.date_debut, current_date), v_jusqua
          );
    end loop;
    perform public._generation_fermer(v_generation_jeton);
  end if;

  delete from public.objectifs_attribution_attente where agent_id = p_agent_id;

  perform public._audit_admin(
    'muter_role', 'agent', p_agent_id,
    jsonb_build_object(
      'role', v_agent.role,
      'agence_id', v_agent.agence_id,
      'equipe_id', v_agent.equipe_id,
      'chef_referent', v_ancien_referent
    ),
    jsonb_build_object(
      'role', p_nouveau_role,
      'agence_id', v_nouvelle_agence,
      'equipe_id', v_nouvelle_equipe,
      'chef_referent_ancienne_equipe', v_nouveau_referent,
      'zones_retirees', v_nb_zones_retirees,
      'objectifs_futurs_clos', v_nb_objectifs_clos,
      'objectifs_generes', v_nb_objectifs_generes
    ),
    btrim(p_motif)
  );

  return jsonb_build_object(
    'ok', true,
    'agent_id', p_agent_id,
    'role', p_nouveau_role,
    'agence_id', v_nouvelle_agence,
    'equipe_id', v_nouvelle_equipe,
    'zones_retirees', v_nb_zones_retirees,
    'objectifs_futurs_clos', v_nb_objectifs_clos,
    'objectifs_generes', v_nb_objectifs_generes
  );
exception when others then
  perform set_config('percom.mutation_objectifs_jeton', '', true);
  perform set_config('percom.generation_jeton', '', true);
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public.admin_muter_role(
  uuid, text, uuid, uuid, text
) from public, anon;
grant execute on function public.admin_muter_role(
  uuid, text, uuid, uuid, text
) to authenticated;
