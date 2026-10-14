-- =====================================================================
-- PERCOM — Admin CRUD — invariants de statut
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Corrige deux incohérences confirmées par le diagnostic Admin :
--   1. agents.statut accepte « bloque », tandis que la RPC de suspension
--      écrivait « suspendu » ;
--   2. les Lots 16 et les index d'unicité utilisent « supprime » pour clore
--      un objectif automatique, mais la contrainte de table le refusait.
--
-- Cette migration ne modifie aucune ligne métier existante.
-- =====================================================================

-- Garde anti-erreur de projet : aucune écriture avant validation de
-- l'empreinte PERCOM et des dépendances réellement utilisées ci-dessous.
do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.objectifs') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null then
    raise exception using
      errcode = 'P0001',
      message = 'BASE_INCORRECTE: migration réservée au projet Supabase PERCOM kuussvvtjjajvasfksnj.';
  end if;

  if not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'agents'
       and column_name = 'statut'
  ) or not exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'objectifs'
       and column_name = 'origine'
  ) then
    raise exception using
      errcode = 'P0001',
      message = 'BASE_INCORRECTE: empreinte PERCOM/Lot 16 absente.';
  end if;
end;
$preflight$;

-- « supprime » est une clôture logique : les lignes restent historisées et
-- sont libérées des index uniques partiels des objectifs actifs/réservés.
alter table public.objectifs
  drop constraint if exists objectifs_statut_objectif_check;

alter table public.objectifs
  add constraint objectifs_statut_objectif_check
  check (
    statut_objectif = any (
      array['actif'::text, 'expire'::text, 'suspendu'::text, 'supprime'::text]
    )
  ) not valid;

alter table public.objectifs
  validate constraint objectifs_statut_objectif_check;

-- Réémission ciblée du Lot 11.5. La seule correction métier est la valeur
-- persistée à la suspension : « bloque », conforme à agents_statut_check.
create or replace function public.admin_toggle_agent_statut(
  p_agent_id uuid,
  p_actif boolean
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi           public.agents;
  v_cible         public.agents;
  v_statut        text;
  v_autres_admin  integer;
  v_moi_id        uuid;
  v_moi_ok        boolean;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object(
      'ok', false,
      'erreur', 'Accès réservé à un administrateur actif.'
    );
  end if;
  v_moi_id := v_moi.id;

  if p_agent_id is null then
    raise exception 'Utilisateur requis.';
  end if;
  if p_actif is null then
    raise exception 'Le statut actif ou suspendu est requis.';
  end if;
  if p_agent_id = v_moi_id then
    raise exception 'Vous ne pouvez pas modifier votre propre statut.';
  end if;

  -- Sérialise tous les changements de statut et protège le dernier admin.
  perform pg_advisory_xact_lock(hashtext('percom_admin_statut'));

  -- L'appelant peut avoir été suspendu pendant l'attente du verrou.
  select (a.role = 'admin'
          and a.actif is true
          and coalesce(a.statut, '') = 'actif')
    into v_moi_ok
    from public.agents a
   where a.id = v_moi_id;

  if coalesce(v_moi_ok, false) is not true then
    return jsonb_build_object(
      'ok', false,
      'erreur', 'Accès réservé à un administrateur actif.'
    );
  end if;

  select *
    into v_cible
    from public.agents
   where id = p_agent_id
   for update;

  if not found then
    raise exception 'Utilisateur introuvable.';
  end if;

  if p_actif is not true
     and v_cible.role = 'admin'
     and v_cible.actif is true
     and coalesce(v_cible.statut, '') = 'actif' then
    select count(*)
      into v_autres_admin
      from public.agents a
     where a.role = 'admin'
       and a.actif is true
       and coalesce(a.statut, '') = 'actif'
       and a.id <> p_agent_id;

    if v_autres_admin = 0 then
      raise exception 'Impossible de suspendre le dernier administrateur actif.';
    end if;
  end if;

  v_statut := case when p_actif is true then 'actif' else 'bloque' end;

  update public.agents
     set actif = p_actif,
         statut = v_statut
   where id = p_agent_id;

  perform public._audit_admin(
    'toggle_agent_statut',
    'agent',
    p_agent_id,
    jsonb_build_object('actif', v_cible.actif, 'statut', v_cible.statut),
    jsonb_build_object('actif', p_actif, 'statut', v_statut),
    null
  );

  return jsonb_build_object(
    'ok', true,
    'agent_id', p_agent_id,
    'actif', p_actif,
    'statut', v_statut
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public.admin_toggle_agent_statut(uuid, boolean)
  from public, anon;
grant execute on function public.admin_toggle_agent_statut(uuid, boolean)
  to authenticated, service_role;

-- Vérification après exécution :
-- select conname, pg_get_constraintdef(oid)
-- from pg_constraint
-- where conrelid = 'public.objectifs'::regclass
--   and conname = 'objectifs_statut_objectif_check';
--
-- select p.proname, p.prosecdef, p.proowner::regrole, p.proacl
-- from pg_proc p
-- join pg_namespace n on n.oid = p.pronamespace
-- where n.nspname = 'public'
--   and p.oid = 'public.admin_toggle_agent_statut(uuid,boolean)'::regprocedure;

-- =====================================================================
-- Fin Admin CRUD — invariants de statut.
-- =====================================================================
