-- =====================================================================
-- PERCOM — Admin CRUD — fermeture RLS des sessions inactives/archivées
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
-- Prérequis : migration Admin 006.
--
-- Un soft delete Auth révoque les renouvellements, mais un JWT déjà émis peut
-- rester cryptographiquement valide jusqu'à son expiration. Les anciennes
-- policies permissives « auth.uid() is not null » ne suffisent donc pas.
-- Cette migration ajoute une policy RESTRICTIVE à toutes les tables publiques
-- déjà sous RLS : elle s'additionne aux droits métier existants sans en créer.
-- =====================================================================

do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regprocedure('public._agent_courant()') is null
     or not exists (
       select 1 from information_schema.columns
        where table_schema='public' and table_name='agents' and column_name='archive_at'
     ) then
    raise exception using
      errcode = 'P0001',
      message = 'PREREQUIS_ABSENTS: appliquer la migration Admin 006 sur PERCOM.';
  end if;
end;
$preflight$;

create or replace function public._session_percom_active()
returns boolean
language sql
stable
security definer
set search_path to 'public'
set row_security to 'off'
as $function$
  select exists (
    select 1
      from public.agents a
     where a.user_id = auth.uid()
       and a.actif is true
       and coalesce(a.statut, '') = 'actif'
       and a.archive_at is null
  );
$function$;

revoke execute on function public._session_percom_active() from public, anon;
grant execute on function public._session_percom_active() to authenticated, service_role;

do $policies$
declare
  v_table record;
begin
  for v_table in
    select n.nspname as schema_name, c.relname as table_name
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public'
       and c.relkind in ('r', 'p')
       and c.relrowsecurity is true
     order by c.relname
  loop
    execute format(
      'drop policy if exists %I on %I.%I',
      'session_percom_active', v_table.schema_name, v_table.table_name
    );
    execute format(
      'create policy %I on %I.%I as restrictive for all to authenticated using (public._session_percom_active()) with check (public._session_percom_active())',
      'session_percom_active', v_table.schema_name, v_table.table_name
    );
  end loop;
end;
$policies$;

-- Vérification après exécution : chaque table publique RLS doit avoir une ligne.
-- select c.relname as table_name, p.polname, p.polpermissive,
--        pg_get_expr(p.polqual, p.polrelid) as using_expression
-- from pg_policy p
-- join pg_class c on c.oid=p.polrelid
-- join pg_namespace n on n.oid=c.relnamespace
-- where n.nspname='public' and c.relrowsecurity is true
--   and p.polname='session_percom_active'
-- order by c.relname;
--
-- Recette obligatoire : compte actif autorisé selon ses droits ; compte
-- suspendu puis compte archivé refusés, y compris avec leur ancien JWT.
-- =====================================================================
