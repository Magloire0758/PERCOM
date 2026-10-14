-- ============================================================================
-- PERCOM — Admin : créations et éditions auditées des structures
-- Base cible : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Remplace les INSERT/UPDATE directs du navigateur pour agences, équipes et
-- zones. Les changements d'agence d'une équipe/zone et les suppressions sont
-- volontairement hors de ce lot : ils exigent l'inventaire des dépendances.
-- ============================================================================

-- Empreinte de sécurité : aucune fonction n'est créée si la base n'est pas le
-- schéma PERCOM attendu ou si le socle Admin n'y est pas installé.
do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.agences') is null
     or to_regtype('public.equipes') is null
     or to_regtype('public.zones') is null then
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
       where table_schema = 'public' and table_name = 'agences'
         and column_name = 'actif'
     )
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null then
    raise exception using
      message = 'PREREQUIS_ABSENTS: empreinte PERCOM/Admin non reconnue.',
      hint = 'Verifier la base et le Lot 11 avant de poursuivre.';
  end if;
end;
$preflight$;

create or replace function public.admin_creer_agence(
  p_nom text,
  p_ville text default null,
  p_region text default null,
  p_adresse text default null,
  p_telephone text default null,
  p_email text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_id uuid;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if nullif(btrim(coalesce(p_nom, '')), '') is null then
    return jsonb_build_object('ok', false, 'erreur', 'Le nom de l''agence est requis.');
  end if;

  insert into public.agences(nom, ville, region, adresse, telephone, email, actif)
  values (
    btrim(p_nom), nullif(btrim(p_ville), ''), nullif(btrim(p_region), ''),
    nullif(btrim(p_adresse), ''), nullif(btrim(p_telephone), ''),
    nullif(lower(btrim(p_email)), ''), true
  ) returning id into v_id;

  perform public._audit_admin(
    'creer_agence', 'agence', v_id, null,
    jsonb_build_object(
      'nom', btrim(p_nom), 'ville', nullif(btrim(p_ville), ''),
      'region', nullif(btrim(p_region), ''), 'actif', true
    ), null
  );
  return jsonb_build_object('ok', true, 'id', v_id, 'agence_id', v_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Une agence porte deja ces informations.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_editer_agence(
  p_agence_id uuid,
  p_nom text,
  p_ville text default null,
  p_region text default null,
  p_adresse text default null,
  p_telephone text default null,
  p_email text default null,
  p_motif text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_avant public.agences;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if nullif(btrim(coalesce(p_nom, '')), '') is null then
    return jsonb_build_object('ok', false, 'erreur', 'Le nom de l''agence est requis.');
  end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    return jsonb_build_object('ok', false, 'erreur', 'Le motif doit contenir au moins 5 caracteres.');
  end if;

  select * into v_avant from public.agences where id = p_agence_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Agence introuvable.');
  end if;

  update public.agences
  set nom = btrim(p_nom),
      ville = nullif(btrim(p_ville), ''),
      region = nullif(btrim(p_region), ''),
      adresse = nullif(btrim(p_adresse), ''),
      telephone = nullif(btrim(p_telephone), ''),
      email = nullif(lower(btrim(p_email)), '')
  where id = p_agence_id;

  perform public._audit_admin(
    'editer_agence', 'agence', p_agence_id,
    jsonb_build_object(
      'nom', v_avant.nom, 'ville', v_avant.ville, 'region', v_avant.region,
      'adresse', v_avant.adresse, 'telephone', v_avant.telephone,
      'email', v_avant.email
    ),
    jsonb_build_object(
      'nom', btrim(p_nom), 'ville', nullif(btrim(p_ville), ''),
      'region', nullif(btrim(p_region), ''),
      'adresse', nullif(btrim(p_adresse), ''),
      'telephone', nullif(btrim(p_telephone), ''),
      'email', nullif(lower(btrim(p_email)), '')
    ), btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'id', p_agence_id, 'agence_id', p_agence_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Une agence porte deja ces informations.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_creer_equipe(
  p_nom text,
  p_agence_id uuid,
  p_description text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_id uuid;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if nullif(btrim(coalesce(p_nom, '')), '') is null or p_agence_id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Nom et agence sont requis.');
  end if;
  perform 1 from public.agences where id = p_agence_id for key share;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Agence introuvable.');
  end if;

  insert into public.equipes(nom, agence_id, description, chef_id, actif)
  values (btrim(p_nom), p_agence_id, nullif(btrim(p_description), ''), null, true)
  returning id into v_id;

  perform public._audit_admin(
    'creer_equipe', 'equipe', v_id, null,
    jsonb_build_object(
      'nom', btrim(p_nom), 'agence_id', p_agence_id,
      'description', nullif(btrim(p_description), ''), 'actif', true
    ), null
  );
  return jsonb_build_object('ok', true, 'id', v_id, 'equipe_id', v_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Une equipe porte deja ces informations.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_editer_equipe(
  p_equipe_id uuid,
  p_nom text,
  p_description text default null,
  p_motif text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_avant public.equipes;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if nullif(btrim(coalesce(p_nom, '')), '') is null then
    return jsonb_build_object('ok', false, 'erreur', 'Le nom de l''equipe est requis.');
  end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    return jsonb_build_object('ok', false, 'erreur', 'Le motif doit contenir au moins 5 caracteres.');
  end if;

  select * into v_avant from public.equipes where id = p_equipe_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Equipe introuvable.');
  end if;
  update public.equipes
  set nom = btrim(p_nom), description = nullif(btrim(p_description), '')
  where id = p_equipe_id;

  perform public._audit_admin(
    'editer_equipe', 'equipe', p_equipe_id,
    jsonb_build_object('nom', v_avant.nom, 'description', v_avant.description),
    jsonb_build_object(
      'nom', btrim(p_nom), 'description', nullif(btrim(p_description), '')
    ), btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'id', p_equipe_id, 'equipe_id', p_equipe_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Une equipe porte deja ces informations.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_creer_zone(
  p_numero integer,
  p_agence_id uuid,
  p_nom text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_id uuid;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if p_numero is null or p_numero <= 0 or p_agence_id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Numero positif et agence sont requis.');
  end if;
  perform 1 from public.agences where id = p_agence_id for key share;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Agence introuvable.');
  end if;

  insert into public.zones(numero, agence_id, nom)
  values (p_numero, p_agence_id, nullif(btrim(p_nom), ''))
  returning id into v_id;

  perform public._audit_admin(
    'creer_zone', 'zone', v_id, null,
    jsonb_build_object(
      'numero', p_numero, 'nom', nullif(btrim(p_nom), ''),
      'agence_id', p_agence_id
    ), null
  );
  return jsonb_build_object('ok', true, 'id', v_id, 'zone_id', v_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Ce numero de zone existe deja dans ce perimetre.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_editer_zone(
  p_zone_id uuid,
  p_numero integer,
  p_nom text default null,
  p_motif text default null
)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_avant public.zones;
begin
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Acces reserve a un administrateur actif.');
  end if;
  if p_numero is null or p_numero <= 0 then
    return jsonb_build_object('ok', false, 'erreur', 'Le numero doit etre positif.');
  end if;
  if length(btrim(coalesce(p_motif, ''))) < 5 then
    return jsonb_build_object('ok', false, 'erreur', 'Le motif doit contenir au moins 5 caracteres.');
  end if;

  select * into v_avant from public.zones where id = p_zone_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Zone introuvable.');
  end if;
  update public.zones
  set numero = p_numero, nom = nullif(btrim(p_nom), '')
  where id = p_zone_id;

  perform public._audit_admin(
    'editer_zone', 'zone', p_zone_id,
    jsonb_build_object('numero', v_avant.numero, 'nom', v_avant.nom),
    jsonb_build_object('numero', p_numero, 'nom', nullif(btrim(p_nom), '')),
    btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'id', p_zone_id, 'zone_id', p_zone_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'erreur', 'Ce numero de zone existe deja dans ce perimetre.');
  when others then
    return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public.admin_creer_agence(text,text,text,text,text,text) from public, anon;
revoke execute on function public.admin_editer_agence(uuid,text,text,text,text,text,text,text) from public, anon;
revoke execute on function public.admin_creer_equipe(text,uuid,text) from public, anon;
revoke execute on function public.admin_editer_equipe(uuid,text,text,text) from public, anon;
revoke execute on function public.admin_creer_zone(integer,uuid,text) from public, anon;
revoke execute on function public.admin_editer_zone(uuid,integer,text,text) from public, anon;

grant execute on function public.admin_creer_agence(text,text,text,text,text,text) to authenticated;
grant execute on function public.admin_editer_agence(uuid,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.admin_creer_equipe(text,uuid,text) to authenticated;
grant execute on function public.admin_editer_equipe(uuid,text,text,text) to authenticated;
grant execute on function public.admin_creer_zone(integer,uuid,text) to authenticated;
grant execute on function public.admin_editer_zone(uuid,integer,text,text) to authenticated;
