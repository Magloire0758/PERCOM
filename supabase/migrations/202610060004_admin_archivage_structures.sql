-- =====================================================================
-- PERCOM — Admin CRUD — archivage sûr des structures
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Les clés étrangères observées rendent les DELETE physiques dangereux :
-- cascade depuis une agence et perte du rattachement historique des fiches
-- lors de la suppression d'une équipe. Ce lot fournit un cycle actif/inactif
-- audité et interdit les nouveaux rattachements vers une structure inactive.
-- =====================================================================

do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.agences') is null
     or to_regtype('public.equipes') is null
     or to_regtype('public.zones') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null then
    raise exception using
      errcode = 'P0001',
      message = 'BASE_INCORRECTE: migration réservée au projet Supabase PERCOM kuussvvtjjajvasfksnj.';
  end if;
end;
$preflight$;

alter table public.zones
  add column if not exists actif boolean not null default true;

comment on column public.zones.actif is
  'Archive logique : une zone inactive reste disponible pour les historiques mais ne peut plus recevoir de rattachement.';

create index if not exists idx_zones_actif on public.zones(actif);
create index if not exists idx_equipes_actif on public.equipes(actif);

-- Garde transversale : une structure inactive reste lisible dans les
-- historiques, mais ne peut recevoir aucun nouveau rattachement.
create or replace function public._structures_actives_guard()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
declare
  v_ok boolean;
begin
  if tg_table_name = 'agents' then
    if new.agence_id is not null
       and (tg_op = 'INSERT' or new.agence_id is distinct from old.agence_id) then
      select a.actif is true into v_ok
        from public.agences a where a.id = new.agence_id;
      if coalesce(v_ok, false) is not true then
        raise exception 'L''agence sélectionnée est inactive ou introuvable.';
      end if;
    end if;

    if new.equipe_id is not null
       and (tg_op = 'INSERT' or new.equipe_id is distinct from old.equipe_id) then
      select e.actif is true
             and a.actif is true
             and e.agence_id is not distinct from new.agence_id
        into v_ok
        from public.equipes e
        left join public.agences a on a.id = e.agence_id
       where e.id = new.equipe_id;
      if coalesce(v_ok, false) is not true then
        raise exception 'L''équipe sélectionnée est inactive, introuvable ou hors de l''agence.';
      end if;
    end if;

  elsif tg_table_name in ('equipes', 'zones') then
    if new.agence_id is not null
       and (tg_op = 'INSERT' or new.agence_id is distinct from old.agence_id) then
      select a.actif is true into v_ok
        from public.agences a where a.id = new.agence_id;
      if coalesce(v_ok, false) is not true then
        raise exception 'L''agence sélectionnée est inactive ou introuvable.';
      end if;
    end if;

  elsif tg_table_name = 'agent_zones' then
    select z.actif is true and z.agence_id is not distinct from a.agence_id
      into v_ok
      from public.zones z
      join public.agents a on a.id = new.agent_id
     where z.id = new.zone_id;
    if coalesce(v_ok, false) is not true then
      raise exception 'La zone est inactive, introuvable ou hors de l''agence du collaborateur.';
    end if;

  elsif tg_table_name = 'equipe_zones' then
    select z.actif is true and z.agence_id is not distinct from e.agence_id
      into v_ok
      from public.zones z
      join public.equipes e on e.id = new.equipe_id
     where z.id = new.zone_id;
    if coalesce(v_ok, false) is not true then
      raise exception 'La zone est inactive, introuvable ou hors de l''agence de l''équipe.';
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_agents_structures_actives on public.agents;
create trigger trg_agents_structures_actives
before insert or update of agence_id, equipe_id on public.agents
for each row execute function public._structures_actives_guard();

drop trigger if exists trg_equipes_agence_active on public.equipes;
create trigger trg_equipes_agence_active
before insert or update of agence_id on public.equipes
for each row execute function public._structures_actives_guard();

drop trigger if exists trg_zones_agence_active on public.zones;
create trigger trg_zones_agence_active
before insert or update of agence_id on public.zones
for each row execute function public._structures_actives_guard();

drop trigger if exists trg_agent_zones_structure_active on public.agent_zones;
create trigger trg_agent_zones_structure_active
before insert or update on public.agent_zones
for each row execute function public._structures_actives_guard();

drop trigger if exists trg_equipe_zones_structure_active on public.equipe_zones;
create trigger trg_equipe_zones_structure_active
before insert or update on public.equipe_zones
for each row execute function public._structures_actives_guard();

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
  if p_equipe_id is null or p_actif is null then
    raise exception 'Équipe et état requis.';
  end if;
  if p_motif is null or length(btrim(p_motif)) < 5 then
    raise exception 'Un motif d''au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_structures'));
  select (a.role = 'admin' and a.actif is true and coalesce(a.statut, '') = 'actif')
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_equipe from public.equipes where id = p_equipe_id for update;
  if not found then raise exception 'Équipe introuvable.'; end if;

  if p_actif is true then
    if not exists (
      select 1 from public.agences a
       where a.id = v_equipe.agence_id and a.actif is true
    ) then
      raise exception 'Réactivez d''abord l''agence de cette équipe.';
    end if;
  else
    select count(*) into v_dependances
      from public.agents a where a.equipe_id = p_equipe_id;
    if v_dependances > 0 then
      raise exception 'Cette équipe contient encore % collaborateur(s). Muter ou détacher ces comptes avant archivage.', v_dependances;
    end if;

    select count(*) into v_dependances
      from public.objectifs o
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

create or replace function public.admin_toggle_zone(
  p_zone_id uuid,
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
  v_zone public.zones;
  v_admin_ok boolean;
  v_agents integer;
  v_equipes integer;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_zone_id is null or p_actif is null then
    raise exception 'Zone et état requis.';
  end if;
  if p_motif is null or length(btrim(p_motif)) < 5 then
    raise exception 'Un motif d''au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_structures'));
  select (a.role = 'admin' and a.actif is true and coalesce(a.statut, '') = 'actif')
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_zone from public.zones where id = p_zone_id for update;
  if not found then raise exception 'Zone introuvable.'; end if;

  if p_actif is true then
    if not exists (
      select 1 from public.agences a
       where a.id = v_zone.agence_id and a.actif is true
    ) then
      raise exception 'Réactivez d''abord l''agence de cette zone.';
    end if;
  else
    select count(*) into v_agents from public.agent_zones where zone_id = p_zone_id;
    select count(*) into v_equipes from public.equipe_zones where zone_id = p_zone_id;
    if v_agents + v_equipes > 0 then
      raise exception 'Cette zone possède encore % rattachement(s) collaborateur/équipe. Retirez-les avant archivage.', v_agents + v_equipes;
    end if;
  end if;

  if v_zone.actif is not distinct from p_actif then
    return jsonb_build_object('ok', true, 'zone_id', p_zone_id, 'actif', p_actif, 'inchange', true);
  end if;

  update public.zones set actif = p_actif where id = p_zone_id;
  perform public._audit_admin(
    'toggle_zone', 'zone', p_zone_id,
    jsonb_build_object('actif', v_zone.actif),
    jsonb_build_object('actif', p_actif), btrim(p_motif)
  );
  return jsonb_build_object('ok', true, 'zone_id', p_zone_id, 'actif', p_actif);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- L'annuaire existant est réémis à signature identique pour exposer l'état.
create or replace function public.admin_annuaire_zones(
  p_agence_id uuid default null,
  p_page integer default 1,
  p_taille integer default 20
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_offset integer;
  v_total integer;
  v_lignes jsonb;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  p_page := greatest(coalesce(p_page, 1), 1);
  p_taille := least(greatest(coalesce(p_taille, 20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  select count(*) into v_total
    from public.zones z
   where p_agence_id is null
      or (p_agence_id = v_sans and z.agence_id is null)
      or (p_agence_id <> v_sans and z.agence_id = p_agence_id);

  select coalesce(
    jsonb_agg(x order by x.agence_nom asc nulls last, x.numero asc, x.id asc),
    '[]'::jsonb
  ) into v_lignes
  from (
    select z.id, z.numero, z.nom, z.agence_id, z.actif,
           ag.nom as agence_nom,
           (select count(*) from public.agent_zones az where az.zone_id = z.id) as nb_agents,
           (select count(*) from public.equipe_zones ez where ez.zone_id = z.id) as nb_equipes
      from public.zones z
      left join public.agences ag on ag.id = z.agence_id
     where p_agence_id is null
        or (p_agence_id = v_sans and z.agence_id is null)
        or (p_agence_id <> v_sans and z.agence_id = p_agence_id)
     order by ag.nom asc nulls last, z.numero asc, z.id asc
     limit p_taille offset v_offset
  ) x;

  return jsonb_build_object(
    'ok', true, 'total_filtre', v_total, 'page', p_page, 'taille', p_taille,
    'filtres', jsonb_build_object('agence_id', p_agence_id),
    'zones', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public._structures_actives_guard() from public, anon, authenticated;
revoke execute on function public.admin_toggle_equipe(uuid, boolean, text) from public, anon;
revoke execute on function public.admin_toggle_zone(uuid, boolean, text) from public, anon;
grant execute on function public.admin_toggle_equipe(uuid, boolean, text) to authenticated, service_role;
grant execute on function public.admin_toggle_zone(uuid, boolean, text) to authenticated, service_role;

-- L'ancien DELETE dur reste disponible au propriétaire/service_role pour une
-- maintenance exceptionnelle, mais plus directement depuis une session web.
revoke execute on function public.admin_supprimer_equipe(uuid) from public, anon, authenticated;

-- =====================================================================
-- Fin Admin CRUD — archivage sûr des structures.
-- =====================================================================
