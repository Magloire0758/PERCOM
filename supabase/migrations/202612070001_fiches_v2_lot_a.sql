-- =====================================================================
-- PERCOM — Fiche v2, LOT A : zone figée, écarts saisis, clients sous prêt, unicité par zone
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT.
--
-- MODE RÉTRO-COMPATIBLE : le frontend actuellement déployé continue de fonctionner.
--   * Signatures de enregistrer_fiche_complete / admin_enregistrer_fiche_complete INCHANGÉES ;
--     les nouveaux champs sont lus dans p_fiche UNIQUEMENT s'ils sont présents.
--   * Ancien frontend (sans les nouveaux champs) :
--       - zone          : zone unique de l'agent si une seule, sinon NULL (une fiche/jour comme avant) ;
--       - manquant/surplus : DÉRIVÉS de SMART − caisse puis STOCKÉS (= calcul historique) ;
--       - clients sous prêt : NULL.
--   * Fiches existantes : manquant/surplus rétro-remplis avec le calcul historique ; zone_id laissé NULL.
--   => Tant que le nouveau frontend n'est pas déployé, montants stockés = calcul historique :
--      les rapports/écarts actuels (qui recalculent SMART − caisse) restent exacts.
--   * Unicité : (agent, jour) devient
--       - une fiche/jour pour les fiches SANS zone (ancien comportement),
--       - une fiche/jour/zone pour les fiches AVEC zone (multizone),
--       - jamais une fiche sans zone ET une fiche avec zone le même jour (contrôle en RPC).
--
-- La bascule des rapports/écarts vers les montants saisis fera l'objet du LOT B.
-- =====================================================================

-- 0) Préflight : bonne base + aucune autre fonction ne dépend de ON CONFLICT sur les fiches.
do $preflight$
declare v_autres text;
begin
  if to_regclass('public.fiches_journalieres') is null
     or to_regclass('public.agent_zones') is null
     or to_regprocedure('public.enregistrer_fiche_complete(jsonb,jsonb,jsonb,jsonb,uuid)') is null
     or to_regprocedure('public.admin_enregistrer_fiche_complete(uuid,jsonb,jsonb,jsonb,jsonb,uuid,text)') is null then
    raise exception 'BASE_INCORRECTE : migration réservée au projet Supabase PERCOM kuussvvtjjajvasfksnj.';
  end if;

  select string_agg(p.proname, ', ' order by p.proname) into v_autres
    from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and p.prokind = 'f'
     and p.proname not in ('enregistrer_fiche_complete', 'admin_enregistrer_fiche_complete')
     and pg_get_functiondef(p.oid) ~* 'insert\s+into\s+(public\.)?fiches_journalieres[^;]*on\s+conflict';
  if v_autres is not null then
    raise exception 'ARRET : ces fonctions insèrent des fiches avec ON CONFLICT et casseraient : %', v_autres;
  end if;
end;
$preflight$;

-- 1) Nouvelles colonnes (nullable : invisibles pour l'ancien frontend).
alter table public.fiches_journalieres
  add column if not exists montant_surplus numeric,
  add column if not exists montant_manquant numeric,
  add column if not exists nb_clients_sous_pret integer;

comment on column public.fiches_journalieres.zone_id is
  'Zone figée au moment de la saisie (statistiques par zone). NULL pour les fiches antérieures à la fiche v2.';
comment on column public.fiches_journalieres.montant_surplus is
  'Surplus de caisse SAISI (fiche v2). Rétro-rempli pour l''historique avec max(caisse − SMART, 0).';
comment on column public.fiches_journalieres.montant_manquant is
  'Manquant caisse SAISI (fiche v2). Rétro-rempli pour l''historique avec max(SMART − caisse, 0).';
comment on column public.fiches_journalieres.nb_clients_sous_pret is
  'Nombre de clients sous prêt (fiche v2). NULL si non renseigné.';

alter table public.fiches_journalieres drop constraint if exists fiches_v2_valeurs_positives;
alter table public.fiches_journalieres add constraint fiches_v2_valeurs_positives
  check (coalesce(montant_surplus, 0) >= 0
     and coalesce(montant_manquant, 0) >= 0
     and coalesce(nb_clients_sous_pret, 0) >= 0) not valid;

-- 2) Rétro-remplissage de l'historique (identique à lib/ecarts.ts : smart ?? mobilisé, caisse ?? rapporté).
update public.fiches_journalieres f set
  montant_manquant = coalesce(f.montant_manquant,
    greatest(coalesce(f.montant_smart, f.montant_mobilise, 0) - coalesce(f.montant_caisse, f.montant_rapporte, 0), 0)),
  montant_surplus = coalesce(f.montant_surplus,
    greatest(coalesce(f.montant_caisse, f.montant_rapporte, 0) - coalesce(f.montant_smart, f.montant_mobilise, 0), 0))
where f.montant_manquant is null or f.montant_surplus is null;

alter table public.fiches_journalieres validate constraint fiches_v2_valeurs_positives;

-- 3) Unicité : retirer la contrainte/l'index unique exact (agent_id, date), puis index partiels.
do $unicite$
declare r record;
begin
  for r in
    select con.conname
      from pg_constraint con
     where con.conrelid = 'public.fiches_journalieres'::regclass
       and con.contype = 'u'
       and (select array_agg(a.attname::text order by a.attname::text)
              from unnest(con.conkey) k(attnum)
              join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.attnum)
           = array['agent_id', 'date']
  loop
    execute format('alter table public.fiches_journalieres drop constraint %I', r.conname);
  end loop;

  for r in
    select c.relname
      from pg_index i
      join pg_class c on c.oid = i.indexrelid
     where i.indrelid = 'public.fiches_journalieres'::regclass
       and i.indisunique and not i.indisprimary and i.indpred is null
       and not exists (select 1 from pg_constraint x where x.conindid = i.indexrelid)
       and (select array_agg(a.attname::text order by a.attname::text)
              from unnest(i.indkey::int2[]) k(attnum)
              join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum)
           = array['agent_id', 'date']
  loop
    execute format('drop index public.%I', r.relname);
  end loop;
end;
$unicite$;

create unique index if not exists uniq_fiches_agent_date_sans_zone
  on public.fiches_journalieres (agent_id, date) where zone_id is null;
create unique index if not exists uniq_fiches_agent_date_zone
  on public.fiches_journalieres (agent_id, date, zone_id) where zone_id is not null;
create index if not exists idx_fiches_zone_date on public.fiches_journalieres (zone_id, date);

-- 4) Fonctions internes (non exposées).

-- Zone retenue : celle demandée (doit être affectée à l'agent), sinon la zone unique de l'agent, sinon NULL.
create or replace function public._fiche_zone_resolue(p_agent_id uuid, p_zone_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare v_n int; v_zone uuid;
begin
  if p_zone_id is not null then
    if not exists (select 1 from public.agent_zones az
                    where az.agent_id = p_agent_id and az.zone_id = p_zone_id) then
      raise exception 'Cette zone n''est pas affectée à ce collaborateur.';
    end if;
    return p_zone_id;
  end if;
  select count(*), min(az.zone_id::text)::uuid into v_n, v_zone
    from public.agent_zones az where az.agent_id = p_agent_id;
  if v_n = 1 then return v_zone; end if;
  return null;
end;
$function$;

-- Doublon : une fiche sans zone bloque tout le jour ; une fiche avec zone Z bloque Z et le « sans zone ».
create or replace function public._fiche_doublon(p_agent_id uuid, p_date date, p_zone_id uuid, p_exclure uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select exists (
    select 1 from public.fiches_journalieres f
     where f.agent_id = p_agent_id
       and f.date = p_date
       and (p_exclure is null or f.id <> p_exclure)
       and (p_zone_id is null or f.zone_id is null or f.zone_id = p_zone_id)
  );
$function$;

-- Montant d'écart : la valeur saisie si la clé est présente dans p_fiche, sinon la valeur dérivée.
create or replace function public._fiche_montant_saisi(p_fiche jsonb, p_cle text, p_defaut numeric)
returns numeric
language plpgsql
immutable
set search_path to 'public'
as $function$
declare v numeric;
begin
  if p_fiche ? p_cle and nullif(btrim(p_fiche->>p_cle), '') is not null then
    begin
      v := (p_fiche->>p_cle)::numeric;
    exception when others then
      raise exception 'Valeur numérique invalide pour %.', p_cle;
    end;
    if v < 0 or v = 'NaN'::numeric then
      raise exception 'Le champ % doit être positif ou nul.', p_cle;
    end if;
    return v;
  end if;
  return p_defaut;
end;
$function$;

-- Zone demandée dans p_fiche (NULL si absente ; erreur claire si mal formée).
create or replace function public._fiche_zone_demandee(p_fiche jsonb)
returns uuid
language plpgsql
immutable
set search_path to 'public'
as $function$
declare v text := nullif(btrim(coalesce(p_fiche->>'zone_id', '')), '');
begin
  if v is null then return null; end if;
  if v !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'Zone invalide.';
  end if;
  return v::uuid;
end;
$function$;

revoke execute on function public._fiche_zone_resolue(uuid, uuid) from public, anon, authenticated;
revoke execute on function public._fiche_doublon(uuid, date, uuid, uuid) from public, anon, authenticated;
revoke execute on function public._fiche_montant_saisi(jsonb, text, numeric) from public, anon, authenticated;
revoke execute on function public._fiche_zone_demandee(jsonb) from public, anon, authenticated;

-- 5) Saisie agent/chef — même signature, mêmes règles qu'avant + zone + écarts saisis + clients sous prêt.
create or replace function public.enregistrer_fiche_complete(
  p_fiche jsonb,
  p_reactivations jsonb default '[]'::jsonb,
  p_augmentations jsonb default '[]'::jsonb,
  p_assurances jsonb default '[]'::jsonb,
  p_fiche_id uuid default null::uuid
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi uuid; v_role text; v_statut text; v_actif boolean; v_equipe uuid;
  v_agent_id uuid; v_date date; v_fiche_id uuid; v_smart numeric; v_caisse numeric;
  v_zone uuid; v_manquant numeric; v_surplus numeric; v_sous_pret integer;
  v_actuelle public.fiches_journalieres;
begin
  -- Appelant : rôle, statut, actif, équipe (l'équipe vient du PROFIL, pas du payload)
  select id, role, statut, actif, equipe_id
    into v_moi, v_role, v_statut, v_actif, v_equipe
  from public.agents where user_id = auth.uid() limit 1;
  if v_moi is null then return jsonb_build_object('ok', false, 'erreur', 'Agent introuvable.'); end if;
  if v_actif is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'erreur', 'Compte inactif ou suspendu.');
  end if;
  if v_role not in ('agent','chef') then
    return jsonb_build_object('ok', false, 'erreur', 'Seuls les agents et chefs saisissent une fiche.');
  end if;

  v_date   := (p_fiche->>'date')::date;
  v_smart  := coalesce((p_fiche->>'montant_smart')::numeric, 0);
  v_caisse := coalesce((p_fiche->>'montant_caisse')::numeric, 0);
  if v_date is null then return jsonb_build_object('ok', false, 'erreur', 'Date manquante.'); end if;
  if v_date > current_date then return jsonb_build_object('ok', false, 'erreur', 'Date future interdite.'); end if;
  -- Fenêtre 10 jours (agent/chef)
  if v_date < current_date - 10 then
    return jsonb_build_object('ok', false, 'erreur', 'Saisie impossible au-delà de 10 jours.');
  end if;

  -- Écarts : saisis si fournis (fiche v2), sinon dérivés de SMART − caisse (ancien frontend).
  v_manquant := public._fiche_montant_saisi(p_fiche, 'montant_manquant', greatest(v_smart - v_caisse, 0));
  v_surplus  := public._fiche_montant_saisi(p_fiche, 'montant_surplus',  greatest(v_caisse - v_smart, 0));
  v_sous_pret := case when p_fiche ? 'nb_clients_sous_pret'
                       then public._fiche_montant_saisi(p_fiche, 'nb_clients_sous_pret', null)::integer end;

  if p_fiche_id is null then
    v_agent_id := v_moi;
    v_zone := public._fiche_zone_resolue(v_agent_id, public._fiche_zone_demandee(p_fiche));

    perform pg_advisory_xact_lock(hashtextextended('percom_fiche:' || v_agent_id::text || ':' || v_date::text, 0));
    if public._fiche_doublon(v_agent_id, v_date, v_zone, null) then
      return jsonb_build_object('ok', false, 'erreur',
        case when v_zone is null then 'Une fiche existe déjà pour cette date.'
             else 'Une fiche existe déjà pour cette date et cette zone.' end);
    end if;

    insert into public.fiches_journalieres (
      agent_id, equipe_id, zone_id, date, heure_soumission,
      comptes_ouverts_dat, comptes_ouverts,
      montant_smart, montant_caisse, montant_mobilise, montant_rapporte,
      montant_manquant, montant_surplus, nb_clients_sous_pret,
      commission_jour, nb_clients_parcourus, nb_adhesions, nb_abonnements_lyde_cash,
      montant_depot_pe, montant_depot_dat, montant_depot_dav,
      observations, statut_validation, valide_chef, commentaire_chef, valide_par, manquant_regle
    ) values (
      v_agent_id, v_equipe, v_zone, v_date, now(),
      coalesce((p_fiche->>'comptes_ouverts_dat')::int,0), coalesce((p_fiche->>'comptes_ouverts_dat')::int,0),
      v_smart, v_caisse, v_smart, v_caisse,
      v_manquant, v_surplus, v_sous_pret,
      coalesce((p_fiche->>'commission_jour')::numeric,0),
      coalesce((p_fiche->>'nb_clients_parcourus')::int,0),
      coalesce((p_fiche->>'nb_adhesions')::int,0),
      coalesce((p_fiche->>'nb_abonnements_lyde_cash')::int,0),
      coalesce((p_fiche->>'montant_depot_pe')::numeric,0),
      coalesce((p_fiche->>'montant_depot_dat')::numeric,0),
      coalesce((p_fiche->>'montant_depot_dav')::numeric,0),
      nullif(p_fiche->>'observations',''), 'en_attente', false, null, null, false
    )
    returning id into v_fiche_id;

  else
    -- Édition : verrou concurrent (FOR UPDATE), propriété, statut
    select * into v_actuelle
    from public.fiches_journalieres where id = p_fiche_id for update;
    if v_actuelle.id is null then return jsonb_build_object('ok', false, 'erreur', 'Fiche introuvable.'); end if;
    v_fiche_id := v_actuelle.id; v_agent_id := v_actuelle.agent_id;
    if v_agent_id <> v_moi then return jsonb_build_object('ok', false, 'erreur', 'Cette fiche ne vous appartient pas.'); end if;
    if coalesce(v_actuelle.statut_validation,'en_attente') = 'validee' then
      return jsonb_build_object('ok', false, 'erreur', 'Fiche déjà validée, modification impossible.');
    end if;
    -- Interdit d'éditer une fiche déjà (partiellement) régularisée
    if coalesce(v_actuelle.montant_regularise, 0) > 0 then
      return jsonb_build_object('ok', false, 'erreur', 'Fiche déjà régularisée : modification des montants impossible.');
    end if;

    -- Zone : modifiable si le nouveau frontend l'envoie, sinon conservée.
    v_zone := case when p_fiche ? 'zone_id'
                   then public._fiche_zone_resolue(v_agent_id, public._fiche_zone_demandee(p_fiche))
                   else v_actuelle.zone_id end;
    if not (p_fiche ? 'nb_clients_sous_pret') then v_sous_pret := v_actuelle.nb_clients_sous_pret; end if;

    perform pg_advisory_xact_lock(hashtextextended('percom_fiche:' || v_agent_id::text || ':' || v_date::text, 0));
    if public._fiche_doublon(v_agent_id, v_date, v_zone, v_fiche_id) then
      return jsonb_build_object('ok', false, 'erreur',
        case when v_zone is null then 'Une fiche existe déjà pour cette date.'
             else 'Une fiche existe déjà pour cette date et cette zone.' end);
    end if;

    update public.fiches_journalieres set
      date = v_date, heure_soumission = now(), zone_id = v_zone,
      comptes_ouverts_dat = coalesce((p_fiche->>'comptes_ouverts_dat')::int,0),
      comptes_ouverts     = coalesce((p_fiche->>'comptes_ouverts_dat')::int,0),
      montant_smart = v_smart, montant_caisse = v_caisse,
      montant_mobilise = v_smart, montant_rapporte = v_caisse,
      montant_manquant = v_manquant, montant_surplus = v_surplus, nb_clients_sous_pret = v_sous_pret,
      commission_jour = coalesce((p_fiche->>'commission_jour')::numeric,0),
      nb_clients_parcourus = coalesce((p_fiche->>'nb_clients_parcourus')::int,0),
      nb_adhesions = coalesce((p_fiche->>'nb_adhesions')::int,0),
      nb_abonnements_lyde_cash = coalesce((p_fiche->>'nb_abonnements_lyde_cash')::int,0),
      montant_depot_pe = coalesce((p_fiche->>'montant_depot_pe')::numeric,0),
      montant_depot_dat = coalesce((p_fiche->>'montant_depot_dat')::numeric,0),
      montant_depot_dav = coalesce((p_fiche->>'montant_depot_dav')::numeric,0),
      observations = nullif(p_fiche->>'observations',''),
      statut_validation = 'en_attente', valide_chef = false, commentaire_chef = null, valide_par = null
    where id = p_fiche_id;

    delete from public.reactivations      where fiche_id = p_fiche_id;
    delete from public.augmentations_mise where fiche_id = p_fiche_id;
    delete from public.assurances_details where fiche_id = p_fiche_id;
  end if;

  insert into public.reactivations (fiche_id, agent_id, n_client, nom_prenom, produit, mise, nouvelle_mise, montant_cotise, reactif, commentaire)
  select v_fiche_id, v_agent_id, nullif(e->>'n_client',''), e->>'nom_prenom', coalesce(e->>'produit','TONTINE'),
    coalesce((e->>'mise')::numeric,0), coalesce((e->>'nouvelle_mise')::numeric,0),
    coalesce((e->>'montant_cotise')::numeric,0), coalesce((e->>'reactif')::boolean,true), nullif(e->>'commentaire','')
  from jsonb_array_elements(coalesce(p_reactivations,'[]'::jsonb)) e
  where coalesce(trim(e->>'nom_prenom'),'') <> '';

  insert into public.augmentations_mise (fiche_id, agent_id, nom_client, ancienne_mise, nouvelle_mise, motif)
  select v_fiche_id, v_agent_id, e->>'nom_client', coalesce((e->>'ancienne_mise')::numeric,0),
    coalesce((e->>'nouvelle_mise')::numeric,0), coalesce(e->>'motif','EPARGNE')
  from jsonb_array_elements(coalesce(p_augmentations,'[]'::jsonb)) e
  where coalesce(trim(e->>'nom_client'),'') <> '';

  insert into public.assurances_details (fiche_id, agent_id, type_assurance, nb, montant)
  select v_fiche_id, v_agent_id, e->>'type_assurance', coalesce((e->>'nb')::int,0), coalesce((e->>'montant')::numeric,0)
  from jsonb_array_elements(coalesce(p_assurances,'[]'::jsonb)) e
  where coalesce((e->>'nb')::int,0) > 0;

  return jsonb_build_object('ok', true, 'fiche_id', v_fiche_id, 'zone_id', v_zone);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- 6) Saisie/édition administrative — même signature. Une fiche VALIDÉE peut être ré-ouverte
--    (elle repasse en attente) ; une fiche annulée ou régularisée reste protégée.
create or replace function public.admin_enregistrer_fiche_complete(
  p_agent_id uuid,
  p_fiche jsonb,
  p_reactivations jsonb default null,
  p_augmentations jsonb default null,
  p_assurances jsonb default null,
  p_fiche_id uuid default null,
  p_motif text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_agent public.agents;
  v_fiche public.fiches_journalieres;
  v_date date;
  v_id uuid;
  v_smart numeric;
  v_caisse numeric;
  v_compte_dat integer;
  v_admin_ok boolean;
  v_avant jsonb;
  v_zone uuid;
  v_manquant numeric;
  v_surplus numeric;
  v_sous_pret integer;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_agent_id is null or p_fiche is null then
    raise exception 'Collaborateur et fiche requis.';
  end if;
  if p_motif is null or length(btrim(p_motif)) < 5 then
    raise exception 'Un motif d''au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_fiches'));
  select (a.role = 'admin' and a.actif is true and coalesce(a.statut, '') = 'actif')
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_agent from public.agents where id = p_agent_id for update;
  if not found or coalesce(v_agent.role, '') not in ('agent', 'chef') then
    raise exception 'Le collaborateur doit être un agent ou un chef.';
  end if;
  if v_agent.actif is not true or coalesce(v_agent.statut, '') <> 'actif' then
    raise exception 'Impossible de saisir une fiche pour un collaborateur inactif.';
  end if;

  begin
    v_date := (p_fiche->>'date')::date;
    v_smart := coalesce((p_fiche->>'montant_smart')::numeric, 0);
    v_caisse := coalesce((p_fiche->>'montant_caisse')::numeric, 0);
    v_compte_dat := coalesce((p_fiche->>'comptes_ouverts_dat')::integer, 0);
  exception when others then
    raise exception 'Date ou valeur numérique invalide.';
  end;

  if v_date is null then raise exception 'Date manquante.'; end if;
  if v_date > current_date then raise exception 'Date future interdite.'; end if;
  if v_smart < 0 or v_caisse < 0 or v_compte_dat < 0 then
    raise exception 'Les montants et compteurs doivent être positifs ou nuls.';
  end if;

  v_manquant := public._fiche_montant_saisi(p_fiche, 'montant_manquant', greatest(v_smart - v_caisse, 0));
  v_surplus  := public._fiche_montant_saisi(p_fiche, 'montant_surplus',  greatest(v_caisse - v_smart, 0));
  v_sous_pret := case when p_fiche ? 'nb_clients_sous_pret'
                       then public._fiche_montant_saisi(p_fiche, 'nb_clients_sous_pret', null)::integer end;

  if p_fiche_id is null then
    v_zone := public._fiche_zone_resolue(p_agent_id, public._fiche_zone_demandee(p_fiche));
    perform pg_advisory_xact_lock(hashtextextended('percom_fiche:' || p_agent_id::text || ':' || v_date::text, 0));
    if public._fiche_doublon(p_agent_id, v_date, v_zone, null) then
      raise exception '%', case when v_zone is null then 'Une fiche existe déjà pour ce collaborateur et cette date.'
                                else 'Une fiche existe déjà pour ce collaborateur, cette date et cette zone.' end;
    end if;

    insert into public.fiches_journalieres (
      agent_id, equipe_id, zone_id, date, heure_soumission,
      comptes_ouverts_dat, comptes_ouverts,
      montant_smart, montant_caisse, montant_mobilise, montant_rapporte,
      montant_manquant, montant_surplus, nb_clients_sous_pret,
      commission_jour, nb_clients_parcourus, nb_adhesions,
      nb_abonnements_lyde_cash, montant_depot_pe, montant_depot_dat,
      montant_depot_dav, observations, statut_validation, valide_chef,
      commentaire_chef, valide_par, manquant_regle,
      admin_modifie_at, admin_modifie_par, admin_motif
    ) values (
      p_agent_id, v_agent.equipe_id, v_zone, v_date, now(),
      v_compte_dat, v_compte_dat, v_smart, v_caisse, v_smart, v_caisse,
      v_manquant, v_surplus, v_sous_pret,
      coalesce((p_fiche->>'commission_jour')::numeric, 0),
      coalesce((p_fiche->>'nb_clients_parcourus')::integer, 0),
      coalesce((p_fiche->>'nb_adhesions')::integer, 0),
      coalesce((p_fiche->>'nb_abonnements_lyde_cash')::integer, 0),
      coalesce((p_fiche->>'montant_depot_pe')::numeric, 0),
      coalesce((p_fiche->>'montant_depot_dat')::numeric, 0),
      coalesce((p_fiche->>'montant_depot_dav')::numeric, 0),
      nullif(btrim(p_fiche->>'observations'), ''), 'en_attente', false,
      null, null, false, now(), v_moi.id, btrim(p_motif)
    )
    returning id into v_id;
  else
    select * into v_fiche
      from public.fiches_journalieres where id = p_fiche_id for update;
    if not found then raise exception 'Fiche introuvable.'; end if;
    if v_fiche.agent_id is distinct from p_agent_id then
      raise exception 'Le propriétaire d''une fiche existante ne peut pas être changé.';
    end if;
    if coalesce(v_fiche.statut_validation, 'en_attente') = 'annulee' then
      raise exception 'Une fiche annulée ne peut pas être modifiée. Utilisez la procédure d''annulation si nécessaire.';
    end if;
    if coalesce(v_fiche.montant_regularise, 0) > 0
       or exists (select 1 from public.regularisations r where r.fiche_id = p_fiche_id) then
      raise exception 'Cette fiche possède une régularisation et ne peut plus être modifiée.';
    end if;

    v_zone := case when p_fiche ? 'zone_id'
                   then public._fiche_zone_resolue(p_agent_id, public._fiche_zone_demandee(p_fiche))
                   else v_fiche.zone_id end;
    if not (p_fiche ? 'nb_clients_sous_pret') then v_sous_pret := v_fiche.nb_clients_sous_pret; end if;

    perform pg_advisory_xact_lock(hashtextextended('percom_fiche:' || p_agent_id::text || ':' || v_date::text, 0));
    if public._fiche_doublon(p_agent_id, v_date, v_zone, p_fiche_id) then
      raise exception '%', case when v_zone is null then 'Une fiche existe déjà pour ce collaborateur et cette date.'
                                else 'Une fiche existe déjà pour ce collaborateur, cette date et cette zone.' end;
    end if;

    v_id := p_fiche_id;
    v_avant := jsonb_build_object(
      'date', v_fiche.date,
      'statut', v_fiche.statut_validation,
      'zone_id', v_fiche.zone_id,
      'montant_smart', coalesce(v_fiche.montant_smart, v_fiche.montant_mobilise, 0),
      'montant_caisse', coalesce(v_fiche.montant_caisse, v_fiche.montant_rapporte, 0),
      'montant_manquant', v_fiche.montant_manquant,
      'montant_surplus', v_fiche.montant_surplus
    );

    update public.fiches_journalieres set
      equipe_id = v_agent.equipe_id,
      zone_id = v_zone,
      date = v_date,
      heure_soumission = now(),
      comptes_ouverts_dat = v_compte_dat,
      comptes_ouverts = v_compte_dat,
      montant_smart = v_smart,
      montant_caisse = v_caisse,
      montant_mobilise = v_smart,
      montant_rapporte = v_caisse,
      montant_manquant = v_manquant,
      montant_surplus = v_surplus,
      nb_clients_sous_pret = v_sous_pret,
      commission_jour = coalesce((p_fiche->>'commission_jour')::numeric, 0),
      nb_clients_parcourus = coalesce((p_fiche->>'nb_clients_parcourus')::integer, 0),
      nb_adhesions = coalesce((p_fiche->>'nb_adhesions')::integer, 0),
      nb_abonnements_lyde_cash = coalesce((p_fiche->>'nb_abonnements_lyde_cash')::integer, 0),
      montant_depot_pe = coalesce((p_fiche->>'montant_depot_pe')::numeric, 0),
      montant_depot_dat = coalesce((p_fiche->>'montant_depot_dat')::numeric, 0),
      montant_depot_dav = coalesce((p_fiche->>'montant_depot_dav')::numeric, 0),
      observations = nullif(btrim(p_fiche->>'observations'), ''),
      statut_validation = 'en_attente',
      valide_chef = false,
      commentaire_chef = null,
      valide_par = null,
      admin_modifie_at = now(),
      admin_modifie_par = v_moi.id,
      admin_motif = btrim(p_motif)
    where id = p_fiche_id;
  end if;

  if p_reactivations is not null then
    if jsonb_typeof(p_reactivations) <> 'array' then raise exception 'Réactivations invalides.'; end if;
    delete from public.reactivations where fiche_id = v_id;
    insert into public.reactivations (
      fiche_id, agent_id, n_client, nom_prenom, produit, mise,
      nouvelle_mise, montant_cotise, reactif, commentaire
    )
    select v_id, p_agent_id, nullif(e->>'n_client', ''), e->>'nom_prenom',
           coalesce(e->>'produit', 'TONTINE'), coalesce((e->>'mise')::numeric, 0),
           coalesce((e->>'nouvelle_mise')::numeric, 0),
           coalesce((e->>'montant_cotise')::numeric, 0),
           coalesce((e->>'reactif')::boolean, true), nullif(e->>'commentaire', '')
      from jsonb_array_elements(p_reactivations) e
     where coalesce(btrim(e->>'nom_prenom'), '') <> '';
  end if;

  if p_augmentations is not null then
    if jsonb_typeof(p_augmentations) <> 'array' then raise exception 'Augmentations invalides.'; end if;
    delete from public.augmentations_mise where fiche_id = v_id;
    insert into public.augmentations_mise (
      fiche_id, agent_id, nom_client, ancienne_mise, nouvelle_mise, motif
    )
    select v_id, p_agent_id, e->>'nom_client',
           coalesce((e->>'ancienne_mise')::numeric, 0),
           coalesce((e->>'nouvelle_mise')::numeric, 0),
           coalesce(e->>'motif', 'EPARGNE')
      from jsonb_array_elements(p_augmentations) e
     where coalesce(btrim(e->>'nom_client'), '') <> '';
  end if;

  if p_assurances is not null then
    if jsonb_typeof(p_assurances) <> 'array' then raise exception 'Assurances invalides.'; end if;
    delete from public.assurances_details where fiche_id = v_id;
    insert into public.assurances_details (
      fiche_id, agent_id, type_assurance, nb, montant
    )
    select v_id, p_agent_id, e->>'type_assurance',
           coalesce((e->>'nb')::integer, 0), coalesce((e->>'montant')::numeric, 0)
      from jsonb_array_elements(p_assurances) e
     where coalesce((e->>'nb')::integer, 0) > 0;
  end if;

  perform public._audit_admin(
    case when p_fiche_id is null then 'creer_fiche' else 'editer_fiche' end,
    'fiche', v_id, v_avant,
    jsonb_build_object(
      'agent_id', p_agent_id, 'date', v_date, 'statut', 'en_attente', 'zone_id', v_zone,
      'montant_smart', v_smart, 'montant_caisse', v_caisse,
      'montant_manquant', v_manquant, 'montant_surplus', v_surplus
    ), btrim(p_motif)
  );

  insert into public.notifications(agent_id, type, titre, message)
  values (
    p_agent_id, 'message',
    case when p_fiche_id is null then 'Fiche créée par l''administration' else 'Fiche modifiée par l''administration' end,
    format('Votre fiche du %s a été %s. Motif : %s',
      to_char(v_date, 'DD/MM/YYYY'),
      case when p_fiche_id is null then 'créée' else 'modifiée et remise en attente' end,
      btrim(p_motif))
  );

  return jsonb_build_object('ok', true, 'fiche_id', v_id, 'statut', 'en_attente', 'zone_id', v_zone);
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- Vérifications après exécution (lecture seule) :
-- select count(*) filter (where montant_manquant is null or montant_surplus is null) as restant_a_remplir from public.fiches_journalieres;  -- attendu : 0
-- select indexname, indexdef from pg_indexes where tablename = 'fiches_journalieres' and indexname like 'uniq_fiches%';
