-- =====================================================================
-- PERCOM — Admin CRUD — création, édition et annulation des fiches
-- Base attendue : PERCOM (kuussvvtjjajvasfksnj). 6 octobre 2026.
--
-- Règles :
--   - création/édition atomique pour un agent ou chef actif ;
--   - édition interdite après validation, annulation ou régularisation ;
--   - annulation logique et auditée, jamais de DELETE métier ;
--   - régularisations conservées et contrepassées explicitement ;
--   - une fiche annulée ne peut plus être validée ou régularisée.
-- =====================================================================

do $preflight$
begin
  if to_regtype('public.agents') is null
     or to_regtype('public.fiches_journalieres') is null
     or to_regtype('public.regularisations') is null
     or to_regprocedure('public._agent_courant()') is null
     or to_regprocedure('public._est_admin_actif()') is null
     or to_regprocedure('public._audit_admin(text,text,uuid,jsonb,jsonb,text)') is null then
    raise exception using
      errcode = 'P0001',
      message = 'BASE_INCORRECTE: migration réservée au projet Supabase PERCOM kuussvvtjjajvasfksnj.';
  end if;
end;
$preflight$;

alter table public.fiches_journalieres
  add column if not exists admin_modifie_at timestamptz,
  add column if not exists admin_modifie_par uuid references public.agents(id),
  add column if not exists admin_motif text,
  add column if not exists annulee_at timestamptz,
  add column if not exists annulee_par uuid references public.agents(id),
  add column if not exists motif_annulation text;

alter table public.fiches_journalieres
  drop constraint if exists fiches_journalieres_statut_validation_check;

alter table public.fiches_journalieres
  add constraint fiches_journalieres_statut_validation_check
  check (
    statut_validation = any (
      array['en_attente'::text, 'validee'::text, 'rejetee'::text,
            'a_corriger'::text, 'annulee'::text]
    )
  ) not valid;

alter table public.fiches_journalieres
  validate constraint fiches_journalieres_statut_validation_check;

create table if not exists public.regularisations_contrepassations (
  id uuid primary key default gen_random_uuid(),
  regularisation_id uuid not null unique
    references public.regularisations(id) on delete restrict,
  fiche_id uuid not null
    references public.fiches_journalieres(id) on delete restrict,
  montant numeric not null check (montant > 0),
  motif text not null check (length(btrim(motif)) >= 5),
  contrepassation_par uuid not null references public.agents(id),
  created_at timestamptz not null default now()
);

alter table public.regularisations_contrepassations enable row level security;
revoke all on table public.regularisations_contrepassations from public, anon;
grant select on table public.regularisations_contrepassations to authenticated, service_role;
grant insert, update, delete on table public.regularisations_contrepassations to service_role;

drop policy if exists regularisations_contrepassations_admin_select
  on public.regularisations_contrepassations;
create policy regularisations_contrepassations_admin_select
  on public.regularisations_contrepassations
  for select to authenticated
  using (public._est_admin_actif());

-- Jeton transactionnel interne : prouve au trigger qu'une annulation provient
-- bien de la RPC owner, sans se fier à un paramètre ou GUC falsifiable.
create table if not exists public._mutation_fiches_jetons (
  txid bigint not null,
  fiche_id uuid not null,
  operation text not null check (operation in ('annuler')),
  acteur_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (txid, fiche_id, operation)
);

alter table public._mutation_fiches_jetons enable row level security;
revoke all on table public._mutation_fiches_jetons from public, anon, authenticated;
grant select, insert, update, delete on table public._mutation_fiches_jetons to service_role;

-- Seule la RPC d'annulation peut poser l'état « annulee ». Il est ensuite
-- définitif : une restauration exige une nouvelle procédure métier versionnée.
create or replace function public._fiches_annulation_guard()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if tg_op = 'INSERT' and new.statut_validation = 'annulee' then
    raise exception 'Une fiche ne peut pas être créée directement comme annulée.';
  end if;
  if tg_op = 'UPDATE' then
    if old.statut_validation = 'annulee'
       and new.statut_validation is distinct from 'annulee' then
      raise exception 'Une fiche annulée ne peut pas être réactivée.';
    end if;
    if old.statut_validation is distinct from 'annulee'
       and new.statut_validation = 'annulee'
       and not exists (
         select 1 from public._mutation_fiches_jetons j
          where j.txid = txid_current()
            and j.fiche_id = new.id
            and j.operation = 'annuler'
       ) then
      raise exception 'Utilisez la procédure administrative d''annulation.';
    end if;
  end if;
  return new;
end;
$function$;

-- Toutes les écritures navigateur passent par une RPC contrôlée. Le DELETE
-- physique d'une fiche est interdit, y compris par cascade, afin de préserver
-- ses preuves et références financières.
create or replace function public._fiches_rpc_only_guard()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if tg_op = 'DELETE' then
    raise exception 'Suppression physique interdite : annulez la fiche.';
  end if;
  if current_user in ('anon', 'authenticated') then
    raise exception 'Écriture directe interdite : utilisez la procédure métier.';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_fiches_rpc_only on public.fiches_journalieres;
create trigger trg_fiches_rpc_only
before insert or update or delete on public.fiches_journalieres
for each row execute function public._fiches_rpc_only_guard();

drop trigger if exists trg_fiches_annulation_guard on public.fiches_journalieres;
create trigger trg_fiches_annulation_guard
before insert or update of statut_validation on public.fiches_journalieres
for each row execute function public._fiches_annulation_guard();

-- Empêche une nouvelle régularisation sur une fiche annulée, y compris si une
-- ancienne RPC est appelée directement.
create or replace function public._regularisations_fiche_active_guard()
returns trigger
language plpgsql
set search_path to 'public'
as $function$
begin
  if exists (
    select 1 from public.fiches_journalieres f
     where f.id = new.fiche_id and f.statut_validation = 'annulee'
  ) then
    raise exception 'Une fiche annulée ne peut plus être régularisée.';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_regularisations_fiche_active on public.regularisations;
create trigger trg_regularisations_fiche_active
before insert or update of fiche_id on public.regularisations
for each row execute function public._regularisations_fiche_active_guard();

-- Le statut annulee est autorisé pour la consultation explicite des fiches.
-- Les rapports officiels conservent leur défaut ['validee'] et ne l'incluent
-- donc jamais sans demande explicite.
create or replace function public._statuts_valides(p_statuts text[])
returns boolean
language sql
immutable
set search_path to 'public'
as $function$
  select p_statuts is not null
     and cardinality(p_statuts) > 0
     and not exists (
       select 1 from unnest(p_statuts) s
        where s is null
           or s not in ('en_attente', 'a_corriger', 'validee', 'rejetee', 'annulee')
     );
$function$;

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

  if p_fiche_id is null then
    insert into public.fiches_journalieres (
      agent_id, equipe_id, date, heure_soumission,
      comptes_ouverts_dat, comptes_ouverts,
      montant_smart, montant_caisse, montant_mobilise, montant_rapporte,
      commission_jour, nb_clients_parcourus, nb_adhesions,
      nb_abonnements_lyde_cash, montant_depot_pe, montant_depot_dat,
      montant_depot_dav, observations, statut_validation, valide_chef,
      commentaire_chef, valide_par, manquant_regle,
      admin_modifie_at, admin_modifie_par, admin_motif
    ) values (
      p_agent_id, v_agent.equipe_id, v_date, now(),
      v_compte_dat, v_compte_dat, v_smart, v_caisse, v_smart, v_caisse,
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
    on conflict (agent_id, date) do nothing
    returning id into v_id;

    if v_id is null then
      raise exception 'Une fiche existe déjà pour ce collaborateur et cette date.';
    end if;
  else
    select * into v_fiche
      from public.fiches_journalieres where id = p_fiche_id for update;
    if not found then raise exception 'Fiche introuvable.'; end if;
    if v_fiche.agent_id is distinct from p_agent_id then
      raise exception 'Le propriétaire d''une fiche existante ne peut pas être changé.';
    end if;
    if coalesce(v_fiche.statut_validation, 'en_attente') in ('validee', 'annulee') then
      raise exception 'Une fiche validée ou annulée ne peut pas être modifiée. Utilisez la procédure d''annulation si nécessaire.';
    end if;
    if coalesce(v_fiche.montant_regularise, 0) > 0
       or exists (select 1 from public.regularisations r where r.fiche_id = p_fiche_id) then
      raise exception 'Cette fiche possède une régularisation et ne peut plus être modifiée.';
    end if;
    if exists (
      select 1 from public.fiches_journalieres f
       where f.agent_id = p_agent_id and f.date = v_date and f.id <> p_fiche_id
    ) then
      raise exception 'Une fiche existe déjà pour ce collaborateur et cette date.';
    end if;

    v_id := p_fiche_id;
    v_avant := jsonb_build_object(
      'date', v_fiche.date,
      'statut', v_fiche.statut_validation,
      'montant_smart', coalesce(v_fiche.montant_smart, v_fiche.montant_mobilise, 0),
      'montant_caisse', coalesce(v_fiche.montant_caisse, v_fiche.montant_rapporte, 0)
    );

    update public.fiches_journalieres set
      equipe_id = v_agent.equipe_id,
      date = v_date,
      heure_soumission = now(),
      comptes_ouverts_dat = v_compte_dat,
      comptes_ouverts = v_compte_dat,
      montant_smart = v_smart,
      montant_caisse = v_caisse,
      montant_mobilise = v_smart,
      montant_rapporte = v_caisse,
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
      'agent_id', p_agent_id, 'date', v_date, 'statut', 'en_attente',
      'montant_smart', v_smart, 'montant_caisse', v_caisse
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

  return jsonb_build_object('ok', true, 'fiche_id', v_id, 'statut', 'en_attente');
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

create or replace function public.admin_annuler_fiche(
  p_fiche_id uuid,
  p_motif text,
  p_contrepasser_regularisations boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_moi public.agents;
  v_fiche public.fiches_journalieres;
  v_admin_ok boolean;
  v_nb_reg integer;
  v_montant_reg numeric;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;
  if p_fiche_id is null then raise exception 'Fiche requise.'; end if;
  if p_motif is null or length(btrim(p_motif)) < 5 then
    raise exception 'Un motif d''au moins 5 caractères est requis.';
  end if;

  perform pg_advisory_xact_lock(hashtext('percom_admin_fiches'));
  select (a.role = 'admin' and a.actif is true and coalesce(a.statut, '') = 'actif')
    into v_admin_ok from public.agents a where a.id = v_moi.id;
  if coalesce(v_admin_ok, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à un administrateur actif.');
  end if;

  select * into v_fiche
    from public.fiches_journalieres where id = p_fiche_id for update;
  if not found then raise exception 'Fiche introuvable.'; end if;
  if v_fiche.statut_validation = 'annulee' then
    return jsonb_build_object('ok', true, 'fiche_id', p_fiche_id, 'statut', 'annulee', 'inchange', true);
  end if;

  select count(*), coalesce(sum(r.montant), 0)
    into v_nb_reg, v_montant_reg
    from public.regularisations r
    left join public.regularisations_contrepassations c
      on c.regularisation_id = r.id
   where r.fiche_id = p_fiche_id and c.id is null;

  if v_nb_reg > 0 and p_contrepasser_regularisations is not true then
    return jsonb_build_object(
      'ok', false,
      'erreur', format('%s régularisation(s), pour %s F, doivent être contrepassées avant annulation.', v_nb_reg, v_montant_reg),
      'requiert_contrepassation', true,
      'nb_regularisations', v_nb_reg,
      'montant_regularise', v_montant_reg
    );
  end if;

  if v_nb_reg > 0 then
    insert into public.regularisations_contrepassations (
      regularisation_id, fiche_id, montant, motif, contrepassée_par
    )
    select r.id, p_fiche_id, r.montant, btrim(p_motif), v_moi.id
      from public.regularisations r
      left join public.regularisations_contrepassations c
        on c.regularisation_id = r.id
     where r.fiche_id = p_fiche_id and c.id is null
    on conflict (regularisation_id) do nothing;
  end if;

  insert into public._mutation_fiches_jetons(txid, fiche_id, operation, acteur_id)
  values (txid_current(), p_fiche_id, 'annuler', v_moi.id)
  on conflict (txid, fiche_id, operation) do nothing;

  update public.fiches_journalieres set
    statut_validation = 'annulee',
    valide_chef = false,
    valide_par = null,
    annulee_at = now(),
    annulee_par = v_moi.id,
    motif_annulation = btrim(p_motif),
    montant_regularise = 0,
    manquant_regle = false,
    manquant_regle_at = null,
    manquant_regle_par = null
  where id = p_fiche_id;

  delete from public._mutation_fiches_jetons
   where txid = txid_current()
     and fiche_id = p_fiche_id
     and operation = 'annuler';

  perform public._audit_admin(
    'annuler_fiche', 'fiche', p_fiche_id,
    jsonb_build_object(
      'statut', v_fiche.statut_validation,
      'montant_regularise', coalesce(v_fiche.montant_regularise, 0)
    ),
    jsonb_build_object(
      'statut', 'annulee',
      'regularisations_contrepassées', v_nb_reg,
      'montant_contrepassé', v_montant_reg
    ), btrim(p_motif)
  );

  insert into public.notifications(agent_id, type, titre, message)
  values (
    v_fiche.agent_id, 'message', 'Fiche annulée par l''administration',
    format('Votre fiche du %s a été annulée. Motif : %s',
      to_char(v_fiche.date, 'DD/MM/YYYY'), btrim(p_motif))
  );

  return jsonb_build_object(
    'ok', true, 'fiche_id', p_fiche_id, 'statut', 'annulee',
    'regularisations_contrepassées', v_nb_reg,
    'montant_contrepassé', v_montant_reg
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public._fiches_annulation_guard() from public, anon, authenticated;
revoke execute on function public._fiches_rpc_only_guard() from public, anon, authenticated;
revoke execute on function public._regularisations_fiche_active_guard() from public, anon, authenticated;
revoke execute on function public._statuts_valides(text[]) from public, anon;
grant execute on function public._statuts_valides(text[]) to authenticated, service_role;

revoke execute on function public.admin_enregistrer_fiche_complete(uuid, jsonb, jsonb, jsonb, jsonb, uuid, text)
  from public, anon;
revoke execute on function public.admin_annuler_fiche(uuid, text, boolean)
  from public, anon;
grant execute on function public.admin_enregistrer_fiche_complete(uuid, jsonb, jsonb, jsonb, jsonb, uuid, text)
  to authenticated, service_role;
grant execute on function public.admin_annuler_fiche(uuid, text, boolean)
  to authenticated, service_role;
c 
-- =====================================================================
-- Fin Admin CRUD — fiches.
-- =====================================================================
