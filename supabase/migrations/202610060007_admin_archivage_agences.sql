-- =====================================================================
-- PERCOM — Admin CRUD — archivage sûr des agences
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
-- Prérequis : migrations Admin 001 à 006.
-- =====================================================================

do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.agences') is null
     or to_regtype('public.equipes') is null
     or to_regtype('public.zones') is null
     or to_regtype('public.objectifs') is null
     or to_regtype('public.objectifs_modeles') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null
     or not exists (
       select 1 from information_schema.columns
        where table_schema='public' and table_name='agents' and column_name='archive_at'
     ) then
    raise exception using
      errcode = 'P0001',
      message = 'PREREQUIS_ABSENTS: appliquer les migrations Admin 001 à 006 sur PERCOM.';
  end if;
end;
$preflight$;

create or replace function public.admin_toggle_agence(
  p_agence_id uuid,
  p_actif boolean,
  p_motif text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_agence public.agences;
  v_admin_ok boolean;
  v_comptes integer := 0;
  v_equipes integer := 0;
  v_zones integer := 0;
  v_objectifs integer := 0;
  v_modeles integer := 0;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_agence_id is null or p_actif is null then raise exception 'Agence et état requis.'; end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    raise exception 'Un motif d’au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_structures'));
  select (a.role = 'admin' and a.actif is true
          and coalesce(a.statut, '') = 'actif' and a.archive_at is null)
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_agence from public.agences where id = p_agence_id for update;
  if not found then raise exception 'Agence introuvable.'; end if;

  if p_actif is not true then
    select count(*) into v_comptes from public.agents a
     where a.agence_id = p_agence_id and a.archive_at is null;
    select count(*) into v_equipes from public.equipes e
     where e.agence_id = p_agence_id and e.actif is true;
    select count(*) into v_zones from public.zones z
     where z.agence_id = p_agence_id and z.actif is true;
    select count(*) into v_objectifs from public.objectifs o
     where o.agence_id = p_agence_id
       and coalesce(o.statut_objectif, '') not in ('expire', 'supprime');
    select count(*) into v_modeles from public.objectifs_modeles m
     where m.agence_id = p_agence_id and m.actif is true;

    if v_comptes + v_equipes + v_zones + v_objectifs + v_modeles > 0 then
      return jsonb_build_object(
        'ok', false,
        'erreur', format(
          'Archivage impossible : %s compte(s), %s équipe(s), %s zone(s), %s objectif(s) ouvert(s) et %s modèle(s) actif(s) restent à traiter.',
          v_comptes, v_equipes, v_zones, v_objectifs, v_modeles
        ),
        'dependances', jsonb_build_object(
          'comptes', v_comptes, 'equipes', v_equipes, 'zones', v_zones,
          'objectifs_ouverts', v_objectifs, 'modeles_actifs', v_modeles
        )
      );
    end if;
  end if;

  if v_agence.actif is not distinct from p_actif then
    return jsonb_build_object('ok', true, 'agence_id', p_agence_id, 'actif', p_actif, 'inchange', true);
  end if;

  update public.agences set actif = p_actif where id = p_agence_id;
  perform public._audit_admin(
    'toggle_agence', 'agence', p_agence_id,
    jsonb_build_object('actif', v_agence.actif),
    jsonb_build_object('actif', p_actif), btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'agence_id', p_agence_id, 'actif', p_actif);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Une équipe n'est plus bloquée par les seuls profils déjà archivés. Ceux-ci
-- restent liés pour l'historique, mais n'ont plus d'accès ni de rôle actif.
create or replace function public.admin_toggle_equipe(
  p_equipe_id uuid,
  p_actif boolean,
  p_motif text
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_equipe public.equipes;
  v_admin_ok boolean;
  v_dependances integer;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_equipe_id is null or p_actif is null then raise exception 'Équipe et état requis.'; end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    raise exception 'Un motif d’au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_structures'));
  select (a.role = 'admin' and a.actif is true
          and coalesce(a.statut, '') = 'actif' and a.archive_at is null)
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_equipe from public.equipes where id = p_equipe_id for update;
  if not found then raise exception 'Équipe introuvable.'; end if;

  if p_actif is true then
    if not exists (select 1 from public.agences a where a.id = v_equipe.agence_id and a.actif is true) then
      raise exception 'Réactivez d’abord l’agence de cette équipe.';
    end if;
  else
    select count(*) into v_dependances from public.agents a
     where a.equipe_id = p_equipe_id and a.archive_at is null;
    if v_dependances > 0 then
      raise exception 'Cette équipe contient encore % collaborateur(s) non archivé(s). Mutez ou détachez ces comptes avant archivage.', v_dependances;
    end if;
    select count(*) into v_dependances from public.objectifs o
     where o.equipe_id = p_equipe_id
       and coalesce(o.statut_objectif, '') not in ('expire', 'supprime');
    if v_dependances > 0 then
      raise exception 'Cette équipe possède encore % objectif(s) ouvert(s). Clôturez-les avant archivage.', v_dependances;
    end if;
  end if;

  if v_equipe.actif is not distinct from p_actif then
    return jsonb_build_object('ok', true, 'equipe_id', p_equipe_id, 'actif', p_actif, 'inchange', true);
  end if;
  update public.equipes set actif = p_actif where id = p_equipe_id;
  perform public._audit_admin(
    'toggle_equipe', 'equipe', p_equipe_id,
    jsonb_build_object('actif', v_equipe.actif),
    jsonb_build_object('actif', p_actif), btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'equipe_id', p_equipe_id, 'actif', p_actif);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Ferme l'ancienne signature non motivée aux sessions web.
revoke execute on function public.admin_toggle_agence(uuid, boolean) from public, anon, authenticated;
revoke execute on function public.admin_toggle_agence(uuid, boolean, text) from public, anon;
revoke execute on function public.admin_toggle_equipe(uuid, boolean, text) from public, anon;
grant execute on function public.admin_toggle_agence(uuid, boolean, text) to authenticated, service_role;
grant execute on function public.admin_toggle_equipe(uuid, boolean, text) to authenticated, service_role;

-- =====================================================================
-- Fin Admin CRUD — archivage sûr des agences.
-- =====================================================================
