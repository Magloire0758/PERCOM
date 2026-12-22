-- =====================================================================
-- PERCOM — Retours RI : zone et agence obligatoires sur chaque fiche, agence figée,
-- historique des mutations (agence / équipe) et rattachement manuel des fiches « Sans zone ».
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS Fiche v2 (A, C2) et R1.
--
-- 1) fiches_journalieres.agence_id (nouvelle colonne) : agence FIGÉE sur la fiche.
--      Saisie : prise automatiquement sur l'agence du collaborateur propriétaire de la fiche.
--      Reprise : agence de la zone de la fiche si elle en a une, sinon agence actuelle du collaborateur.
--    Les rapports continuent pour l'instant d'utiliser l'agence actuelle du collaborateur ;
--    leur bascule sur l'agence de la fiche fera l'objet d'un lot séparé.
-- 2) Contrôle à l'ENREGISTREMENT d'une nouvelle fiche (trigger, toutes procédures confondues) :
--      zone obligatoire, agence obligatoire. Une fiche existante sans zone reste modifiable
--      (validation, correction, régularisation) ; la zone d'une fiche ne peut plus être retirée.
--    Conséquence : un collaborateur sans zone ne peut plus saisir de fiche tant qu'on ne lui
--    a pas affecté sa zone (page Affectation zones).
-- 3) agent_affectations_historique (nouvelle table) : périodes collaborateur ↔ agence ↔ équipe,
--    alimentée par un trigger sur agents (toute mutation, quel que soit l'écran).
--    Reprise : une période ouverte par collaborateur depuis sa 1re fiche (sinon aujourd'hui).
-- 4) Rattachement MANUEL des fiches sans zone (admin) : un collaborateur, une période, une zone
--    (l'agence est celle de la zone). Aperçu avant confirmation, trace par opération (lot),
--    période ajoutée à l'historique des zones (origine « rattachement »), annulation possible.
--      fiches_sans_zone_etat()                           lecture admin/DG
--      fiches_sans_zone_apercu(agent, début, fin, zone)  lecture admin/DG
--      rattacher_fiches_zone(agent, début, fin, zone, commentaire)   admin
--      annuler_rattachement_zone(lot)                    admin
-- Aucune fonction existante n'est modifiée.
-- =====================================================================

do $preflight$
begin
  if to_regclass('public.agent_zones_historique') is null
     or to_regclass('public.agent_zones') is null
     or to_regclass('public.zones') is null
     or to_regprocedure('public._agent_courant()') is null
     or not exists (select 1 from pg_proc where proname = 'admin_enregistrer_fiche_complete' and pronamespace = 'public'::regnamespace)
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'fiches_journalieres' and column_name = 'zone_id') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après les LOTS Fiche v2 (A, C2) et R1.';
  end if;
end;
$preflight$;

-- 1) Agence figée sur la fiche --------------------------------------------
alter table public.fiches_journalieres add column if not exists agence_id uuid references public.agences(id);
comment on column public.fiches_journalieres.agence_id is
  'Agence figée sur la fiche : agence du collaborateur à la saisie (reprise : agence de la zone, sinon agence actuelle du collaborateur).';
create index if not exists idx_fiches_agence_date on public.fiches_journalieres (agence_id, "date");

update public.fiches_journalieres f
   set agence_id = coalesce((select z.agence_id from public.zones z where z.id = f.zone_id),
                            (select a.agence_id from public.agents a where a.id = f.agent_id))
 where f.agence_id is null;

-- 2) Contrôle zone / agence ---------------------------------------------------
create or replace function public._fiches_zone_agence_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  -- Rattachement / annulation contrôlés par les procédures ci-dessous.
  if coalesce(current_setting('percom.rattachement_zone', true), '') = '1' then
    return NEW;
  end if;

  if tg_op = 'INSERT' then
    NEW.agence_id := (select a.agence_id from public.agents a where a.id = NEW.agent_id);
    if NEW.agence_id is null then
      raise exception 'Fiche refusée : le collaborateur n''est rattaché à aucune agence. Contactez l''administration.';
    end if;
    if NEW.zone_id is null then
      raise exception 'Fiche refusée : la zone est obligatoire. Choisissez la zone de la fiche ; si aucune zone ne vous est affectée, demandez à l''administration de vous en affecter une.';
    end if;
    return NEW;
  end if;

  -- UPDATE : l'agence figée ne change pas ; la zone ne peut pas être retirée.
  if OLD.zone_id is not null and NEW.zone_id is null then
    raise exception 'La zone d''une fiche ne peut pas être retirée.';
  end if;
  NEW.agence_id := coalesce(OLD.agence_id, (select a.agence_id from public.agents a where a.id = NEW.agent_id));
  return NEW;
end $$;
revoke execute on function public._fiches_zone_agence_guard() from public, anon, authenticated;

drop trigger if exists trg_fiches_zone_agence on public.fiches_journalieres;
create trigger trg_fiches_zone_agence
before insert or update of agent_id, zone_id, agence_id on public.fiches_journalieres
for each row execute function public._fiches_zone_agence_guard();

-- 3) Historique des mutations agence / équipe ------------------------------
create table if not exists public.agent_affectations_historique (
  id          bigint generated always as identity primary key,
  agent_id    uuid not null references public.agents(id),
  agence_id   uuid,
  equipe_id   uuid,
  date_debut  date not null,
  date_fin    date,
  origine     text not null default 'suivi',
  cree_par    uuid,
  cloture_par uuid,
  created_at  timestamptz not null default now(),
  constraint agent_affectations_historique_dates_chk check (date_fin is null or date_fin >= date_debut),
  constraint agent_affectations_historique_origine_chk check (origine in ('suivi', 'reconstitue'))
);
create unique index if not exists uniq_agent_affectations_historique_ouverte
  on public.agent_affectations_historique (agent_id) where date_fin is null;
create index if not exists idx_agent_affectations_historique_agence
  on public.agent_affectations_historique (agence_id, date_debut desc);

alter table public.agent_affectations_historique enable row level security;
drop policy if exists agent_affectations_historique_select on public.agent_affectations_historique;
create policy agent_affectations_historique_select on public.agent_affectations_historique
  for select to authenticated
  using (
    exists (
      select 1 from public.agents a
       where a.user_id = auth.uid() and a.actif is true and a.statut = 'actif'
         and (a.role::text in ('admin', 'dg')
              or (a.role::text in ('responsable', 'chef') and a.agence_id = agent_affectations_historique.agence_id))
    )
  );
-- Aucune policy d'écriture : la table n'est alimentée que par le trigger.
grant select on public.agent_affectations_historique to authenticated;

create or replace function public._agent_affectations_historiser()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_auteur uuid;
  v_ouverte public.agent_affectations_historique;
begin
  if tg_op = 'UPDATE' and (NEW.agence_id, NEW.equipe_id) is not distinct from (OLD.agence_id, OLD.equipe_id) then
    return null;
  end if;
  select id into v_auteur from agents where user_id = auth.uid();
  select * into v_ouverte from agent_affectations_historique where agent_id = NEW.id and date_fin is null;

  if v_ouverte.id is not null and v_ouverte.date_debut = current_date then
    -- Mutation le jour même de l'ouverture : on corrige la période plutôt que d'en créer une d'un jour.
    update agent_affectations_historique set agence_id = NEW.agence_id, equipe_id = NEW.equipe_id
     where id = v_ouverte.id;
  else
    if v_ouverte.id is not null then
      update agent_affectations_historique set date_fin = current_date - 1, cloture_par = v_auteur
       where id = v_ouverte.id;
    end if;
    insert into agent_affectations_historique (agent_id, agence_id, equipe_id, date_debut, origine, cree_par)
    values (NEW.id, NEW.agence_id, NEW.equipe_id, current_date, 'suivi', v_auteur);
  end if;
  return null;
end $$;
revoke execute on function public._agent_affectations_historiser() from public, anon, authenticated;

drop trigger if exists trg_agent_affectations_historique on public.agents;
create trigger trg_agent_affectations_historique
after insert or update of agence_id, equipe_id on public.agents
for each row execute function public._agent_affectations_historiser();

-- Reprise (idempotente) : affectation actuelle, ouverte depuis la 1re fiche du collaborateur.
insert into public.agent_affectations_historique (agent_id, agence_id, equipe_id, date_debut, origine)
select a.id, a.agence_id, a.equipe_id,
       least(current_date, coalesce((select min(f."date") from public.fiches_journalieres f where f.agent_id = a.id), current_date)),
       'reconstitue'
  from public.agents a
 where not exists (select 1 from public.agent_affectations_historique h where h.agent_id = a.id);

-- 4) Rattachement manuel des fiches sans zone -------------------------------
alter table public.agent_zones_historique drop constraint if exists agent_zones_historique_origine_chk;
alter table public.agent_zones_historique add constraint agent_zones_historique_origine_chk
  check (origine in ('suivi', 'reconstitue', 'rattachement'));

create table if not exists public.fiches_rattachements_zone (
  id             uuid primary key default gen_random_uuid(),
  agent_id       uuid not null references public.agents(id),
  zone_id        uuid not null references public.zones(id),
  agence_id      uuid,
  date_debut     date not null,
  date_fin       date not null,
  nb_fiches      int not null default 0,
  commentaire    text,
  historique_id  bigint,
  fait_par       uuid,
  fait_le        timestamptz not null default now(),
  annule_par     uuid,
  annule_le      timestamptz
);
create table if not exists public.fiches_rattachements_zone_lignes (
  rattachement_id   uuid not null references public.fiches_rattachements_zone(id),
  fiche_id          uuid not null references public.fiches_journalieres(id),
  agence_precedente uuid,
  primary key (rattachement_id, fiche_id)
);
alter table public.fiches_rattachements_zone enable row level security;
alter table public.fiches_rattachements_zone_lignes enable row level security;
-- Aucune policy : accès uniquement par les fonctions ci-dessous.
revoke all on public.fiches_rattachements_zone, public.fiches_rattachements_zone_lignes from public, anon, authenticated;

-- a) État : fiches sans zone par collaborateur + derniers rattachements.
create or replace function public.fiches_sans_zone_etat()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_res jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role::text not in ('admin', 'dg') then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à l''administration et à la direction.');
  end if;

  with sz as (
    select f.agent_id, count(*) as nb, min(f."date") as premiere, max(f."date") as derniere
      from public.fiches_journalieres f
     where f.zone_id is null and coalesce(f.statut_validation, '') <> 'annulee'
     group by f.agent_id
  ),
  collab as (
    select a.id, a.prenom, a.nom, a.role::text as role, a.actif, a.agence_id, ag.nom as agence_nom,
           coalesce(sz.nb, 0) as nb, sz.premiere, sz.derniere,
           coalesce((select jsonb_agg(jsonb_build_object('id', z.id, 'nom', z.nom, 'numero', z.numero, 'agence_id', z.agence_id) order by z.numero)
                       from public.agent_zones az join public.zones z on z.id = az.zone_id where az.agent_id = a.id), '[]'::jsonb) as zones
      from public.agents a
      left join public.agences ag on ag.id = a.agence_id
      left join sz on sz.agent_id = a.id
     where a.role::text in ('agent', 'chef')
       and (sz.nb > 0 or (a.actif and not exists (select 1 from public.agent_zones az where az.agent_id = a.id)))
  )
  select jsonb_build_object(
    'ok', true,
    'total', coalesce((select sum(nb) from sz), 0),
    'collaborateurs', coalesce((select jsonb_agg(jsonb_build_object(
        'agent_id', c.id, 'prenom', c.prenom, 'nom', c.nom, 'role', c.role, 'actif', c.actif,
        'agence_id', c.agence_id, 'agence_nom', c.agence_nom,
        'fiches_sans_zone', c.nb, 'premiere', c.premiere, 'derniere', c.derniere, 'zones', c.zones)
        order by c.nb desc, c.nom, c.prenom) from collab c), '[]'::jsonb),
    'rattachements', coalesce((select jsonb_agg(x order by x->>'fait_le' desc) from (
        select jsonb_build_object(
          'id', r.id, 'agent', a.prenom || ' ' || a.nom, 'zone', z.nom || ' #' || z.numero, 'agence', ag.nom,
          'date_debut', r.date_debut, 'date_fin', r.date_fin, 'nb_fiches', r.nb_fiches, 'commentaire', r.commentaire,
          'fait_le', r.fait_le, 'fait_par', (select p.prenom || ' ' || p.nom from public.agents p where p.id = r.fait_par),
          'annule_le', r.annule_le) as x
          from public.fiches_rattachements_zone r
          join public.agents a on a.id = r.agent_id
          join public.zones z on z.id = r.zone_id
          left join public.agences ag on ag.id = r.agence_id
         order by r.fait_le desc limit 30) t), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;
revoke execute on function public.fiches_sans_zone_etat() from public, anon;
grant execute on function public.fiches_sans_zone_etat() to authenticated;

-- b) Aperçu (rien n'est modifié).
create or replace function public.fiches_sans_zone_apercu(p_agent_id uuid, p_date_debut date, p_date_fin date, p_zone_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_agent public.agents;
  v_zone public.zones;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role::text not in ('admin', 'dg') then
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à l''administration et à la direction.');
  end if;
  select * into v_agent from public.agents where id = p_agent_id;
  select * into v_zone from public.zones where id = p_zone_id;
  if v_agent.id is null then return jsonb_build_object('ok', false, 'erreur', 'Collaborateur introuvable.'); end if;
  if v_zone.id is null then return jsonb_build_object('ok', false, 'erreur', 'Zone introuvable.'); end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Période invalide.');
  end if;

  return (
    with f as (
      select fj.id, fj."date", fj.statut_validation as statut,
             coalesce(fj.montant_smart, fj.montant_mobilise, 0) as smart,
             exists (select 1 from public.fiches_journalieres f2
                      where f2.agent_id = fj.agent_id and f2."date" = fj."date" and f2.zone_id = p_zone_id) as conflit
        from public.fiches_journalieres fj
       where fj.agent_id = p_agent_id and fj.zone_id is null
         and fj."date" between p_date_debut and p_date_fin
         and coalesce(fj.statut_validation, '') <> 'annulee'
    )
    select jsonb_build_object(
      'ok', true,
      'zone', jsonb_build_object('id', v_zone.id, 'nom', v_zone.nom, 'numero', v_zone.numero, 'actif', v_zone.actif,
                                 'agence_id', v_zone.agence_id, 'agence_nom', (select nom from public.agences where id = v_zone.agence_id)),
      'agence_differente', v_zone.agence_id is distinct from v_agent.agence_id,
      'nb', (select count(*) from f where not conflit),
      'nb_conflits', (select count(*) from f where conflit),
      'premiere', (select min("date") from f where not conflit),
      'derniere', (select max("date") from f where not conflit),
      'total_smart', (select coalesce(sum(smart), 0) from f where not conflit),
      'fiches', coalesce((select jsonb_agg(jsonb_build_object('fiche_id', id, 'date', "date", 'statut', statut, 'smart', smart, 'conflit', conflit) order by "date")
                            from (select * from f order by "date" limit 400) l), '[]'::jsonb))
  );
end $$;
revoke execute on function public.fiches_sans_zone_apercu(uuid, date, date, uuid) from public, anon;
grant execute on function public.fiches_sans_zone_apercu(uuid, date, date, uuid) to authenticated;

-- c) Rattachement (admin).
create or replace function public.rattacher_fiches_zone(p_agent_id uuid, p_date_debut date, p_date_fin date, p_zone_id uuid, p_commentaire text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_zone public.zones;
  v_lot uuid := gen_random_uuid();
  v_nb int; v_min date; v_max date; v_hist bigint;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role::text <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Action réservée à l''administration.');
  end if;
  select * into v_zone from public.zones where id = p_zone_id;
  if v_zone.id is null then return jsonb_build_object('ok', false, 'erreur', 'Zone introuvable.'); end if;
  if not exists (select 1 from public.agents where id = p_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Collaborateur introuvable.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Période invalide.');
  end if;

  perform pg_advisory_xact_lock(hashtextextended('percom_rattachement:' || p_agent_id::text, 0));
  perform set_config('percom.rattachement_zone', '1', true);

  insert into public.fiches_rattachements_zone (id, agent_id, zone_id, agence_id, date_debut, date_fin, commentaire, fait_par)
  values (v_lot, p_agent_id, p_zone_id, v_zone.agence_id, p_date_debut, p_date_fin, nullif(btrim(p_commentaire), ''), v_moi.id);

  with cible as (
    select fj.id, fj.agence_id
      from public.fiches_journalieres fj
     where fj.agent_id = p_agent_id and fj.zone_id is null
       and fj."date" between p_date_debut and p_date_fin
       and coalesce(fj.statut_validation, '') <> 'annulee'
       and not exists (select 1 from public.fiches_journalieres f2
                        where f2.agent_id = fj.agent_id and f2."date" = fj."date" and f2.zone_id = p_zone_id)
     for update
  ),
  lignes as (
    insert into public.fiches_rattachements_zone_lignes (rattachement_id, fiche_id, agence_precedente)
    select v_lot, c.id, c.agence_id from cible c
    returning fiche_id
  )
  update public.fiches_journalieres fj
     set zone_id = p_zone_id, agence_id = v_zone.agence_id
    from lignes l
   where fj.id = l.fiche_id;
  get diagnostics v_nb = row_count;

  if v_nb = 0 then
    perform set_config('percom.rattachement_zone', '', true);
    delete from public.fiches_rattachements_zone where id = v_lot;
    return jsonb_build_object('ok', false, 'erreur', 'Aucune fiche sans zone à rattacher sur cette période.');
  end if;

  select min(fj."date"), max(fj."date") into v_min, v_max
    from public.fiches_journalieres fj join public.fiches_rattachements_zone_lignes l on l.fiche_id = fj.id
   where l.rattachement_id = v_lot;
  -- La période déclarée complète l'historique des affectations aux zones.
  insert into public.agent_zones_historique (agent_id, zone_id, date_debut, date_fin, origine, cree_par)
  values (p_agent_id, p_zone_id, v_min, v_max, 'rattachement', v_moi.id)
  returning id into v_hist;
  update public.fiches_rattachements_zone set nb_fiches = v_nb, historique_id = v_hist where id = v_lot;

  perform set_config('percom.rattachement_zone', '', true);
  return jsonb_build_object('ok', true, 'rattachement_id', v_lot, 'nb_rattachees', v_nb, 'premiere', v_min, 'derniere', v_max);
end $$;
revoke execute on function public.rattacher_fiches_zone(uuid, date, date, uuid, text) from public, anon;
grant execute on function public.rattacher_fiches_zone(uuid, date, date, uuid, text) to authenticated;

-- d) Annulation d'un rattachement (admin) : les fiches redeviennent « Sans zone ».
create or replace function public.annuler_rattachement_zone(p_rattachement_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_moi public.agents;
  v_r public.fiches_rattachements_zone;
  v_nb int;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null or v_moi.role::text <> 'admin' then
    return jsonb_build_object('ok', false, 'erreur', 'Action réservée à l''administration.');
  end if;
  select * into v_r from public.fiches_rattachements_zone where id = p_rattachement_id for update;
  if v_r.id is null then return jsonb_build_object('ok', false, 'erreur', 'Rattachement introuvable.'); end if;
  if v_r.annule_le is not null then return jsonb_build_object('ok', false, 'erreur', 'Ce rattachement est déjà annulé.'); end if;

  perform set_config('percom.rattachement_zone', '1', true);
  update public.fiches_journalieres fj
     set zone_id = null, agence_id = l.agence_precedente
    from public.fiches_rattachements_zone_lignes l
   where l.rattachement_id = v_r.id and fj.id = l.fiche_id and fj.zone_id = v_r.zone_id;
  get diagnostics v_nb = row_count;
  perform set_config('percom.rattachement_zone', '', true);

  if v_r.historique_id is not null then
    delete from public.agent_zones_historique where id = v_r.historique_id and origine = 'rattachement';
  end if;
  update public.fiches_rattachements_zone set annule_par = v_moi.id, annule_le = now() where id = v_r.id;
  return jsonb_build_object('ok', true, 'nb_annulees', v_nb);
end $$;
revoke execute on function public.annuler_rattachement_zone(uuid) from public, anon;
grant execute on function public.annuler_rattachement_zone(uuid) to authenticated;

-- Vérifications (lecture seule, après la migration) :
-- select count(*) filter (where agence_id is null) as fiches_sans_agence,
--        count(*) filter (where zone_id is null and coalesce(statut_validation,'') <> 'annulee') as fiches_sans_zone
--   from public.fiches_journalieres;
-- select count(*) as collaborateurs, count(*) filter (where date_fin is null) as periodes_ouvertes
--   from public.agent_affectations_historique;
-- Attendu : fiches_sans_agence = 0 (sauf collaborateur sans agence), fiches_sans_zone ≈ 4 970 (avant rattachements),
--           une période ouverte par collaborateur.
