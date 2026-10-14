-- ============================================================================
-- PERCOM — Préflight Admin CRUD complet (LECTURE SEULE)
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj)
-- Date : 6 octobre 2026
--
-- But : capturer le contrat réellement déployé avant d'ajouter les RPC
-- atomiques de gestion des fiches, utilisateurs et structures.
--
-- Cette requête ne modifie aucune donnée et ne contient aucune donnée métier.
-- Elle renvoie une seule cellule JSON avec : colonnes, contraintes, index,
-- triggers, policies, droits, dépendances FK et définitions des RPC concernées.
-- ============================================================================

with
tables_cibles(nom) as (
  values
    ('agents'),
    ('fiches_journalieres'),
    ('reactivations'),
    ('augmentations_mise'),
    ('assurances_details'),
    ('regularisations'),
    ('audit_admin'),
    ('agences'),
    ('equipes'),
    ('zones'),
    ('agent_zones'),
    ('equipe_zones'),
    ('objectifs'),
    ('notifications')
),
relations_cibles as (
  select c.oid, n.nspname as schema_name, c.relname as table_name,
         c.relkind, pg_get_userbyid(c.relowner) as owner_name,
         coalesce(to_jsonb(c.relacl), '[]'::jsonb) as acl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  join tables_cibles tc on tc.nom = c.relname
  where n.nspname = 'public'
    and c.relkind in ('r', 'p', 'v', 'm')
),
meta_relations as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'schema', schema_name,
        'table', table_name,
        'kind', relkind,
        'owner', owner_name,
        'acl', acl
      ) order by table_name
    ),
    '[]'::jsonb
  ) as valeur
  from relations_cibles
),
meta_colonnes as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', c.table_name,
        'position', c.ordinal_position,
        'column', c.column_name,
        'data_type', c.data_type,
        'udt_name', c.udt_name,
        'nullable', c.is_nullable,
        'default', c.column_default,
        'identity', c.is_identity,
        'generated', c.is_generated
      ) order by c.table_name, c.ordinal_position
    ),
    '[]'::jsonb
  ) as valeur
  from information_schema.columns c
  join tables_cibles tc on tc.nom = c.table_name
  where c.table_schema = 'public'
),
meta_contraintes as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', rel.relname,
        'name', con.conname,
        'type', con.contype,
        'definition', pg_get_constraintdef(con.oid, true),
        'referenced_table', ref.relname,
        'deferrable', con.condeferrable,
        'deferred', con.condeferred,
        'validated', con.convalidated
      ) order by rel.relname, con.conname
    ),
    '[]'::jsonb
  ) as valeur
  from pg_constraint con
  join pg_class rel on rel.oid = con.conrelid
  join pg_namespace n on n.oid = rel.relnamespace
  left join pg_class ref on ref.oid = con.confrelid
  where n.nspname = 'public'
    and (
      con.conrelid in (select oid from relations_cibles)
      or con.confrelid in (select oid from relations_cibles)
    )
),
meta_index as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', i.tablename,
        'name', i.indexname,
        'definition', i.indexdef
      ) order by i.tablename, i.indexname
    ),
    '[]'::jsonb
  ) as valeur
  from pg_indexes i
  join tables_cibles tc on tc.nom = i.tablename
  where i.schemaname = 'public'
),
meta_triggers as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', c.relname,
        'name', t.tgname,
        'enabled', t.tgenabled,
        'definition', pg_get_triggerdef(t.oid, true),
        'function', t.tgfoid::regprocedure::text
      ) order by c.relname, t.tgname
    ),
    '[]'::jsonb
  ) as valeur
  from pg_trigger t
  join pg_class c on c.oid = t.tgrelid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and t.tgisinternal is false
    and c.oid in (select oid from relations_cibles)
),
meta_policies as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', p.tablename,
        'name', p.policyname,
        'permissive', p.permissive,
        'roles', to_jsonb(p.roles),
        'command', p.cmd,
        'using', p.qual,
        'check', p.with_check
      ) order by p.tablename, p.policyname
    ),
    '[]'::jsonb
  ) as valeur
  from pg_policies p
  join tables_cibles tc on tc.nom = p.tablename
  where p.schemaname = 'public'
),
fonctions_cibles as (
  select p.oid, p.proname,
         pg_get_function_identity_arguments(p.oid) as identity_args,
         pg_get_function_result(p.oid) as result_type,
         pg_get_userbyid(p.proowner) as owner_name,
         p.prosecdef,
         p.provolatile,
         p.prokind,
         coalesce(to_jsonb(p.proacl), '[]'::jsonb) as acl,
         pg_get_functiondef(p.oid) as definition
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.prokind in ('f', 'p')
    and (
      p.proname like 'admin\_%' escape '\'
      or p.proname in (
        '_agent_courant',
        '_agent_courant_id',
        '_est_admin_actif',
        '_audit_admin',
        'est_admin',
        'enregistrer_fiche_complete',
        'traiter_validation_fiche',
        'enregistrer_regularisation',
        'reseau_file_traitement',
        'rapport_fiche_journaliere'
      )
    )
),
meta_fonctions as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'name', proname,
        'arguments', identity_args,
        'result', result_type,
        'owner', owner_name,
        'security_definer', prosecdef,
        'volatility', provolatile,
        'kind', prokind,
        'acl', acl,
        'definition', definition
      ) order by proname, identity_args
    ),
    '[]'::jsonb
  ) as valeur
  from fonctions_cibles
),
meta_rls as (
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'table', c.relname,
        'row_security', c.relrowsecurity,
        'force_row_security', c.relforcerowsecurity
      ) order by c.relname
    ),
    '[]'::jsonb
  ) as valeur
  from pg_class c
  where c.oid in (select oid from relations_cibles)
)
select jsonb_build_object(
  'diagnostic', 'PERCOM_ADMIN_CRUD_PREFLIGHT_V1',
  'generated_at', clock_timestamp(),
  'database', current_database(),
  'current_role', current_user,
  'relations', (select valeur from meta_relations),
  'columns', (select valeur from meta_colonnes),
  'constraints_and_foreign_keys', (select valeur from meta_contraintes),
  'indexes', (select valeur from meta_index),
  'triggers', (select valeur from meta_triggers),
  'rls', (select valeur from meta_rls),
  'policies', (select valeur from meta_policies),
  'functions', (select valeur from meta_fonctions)
) as diagnostic_admin_crud;

