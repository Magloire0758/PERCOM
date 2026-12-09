-- =====================================================================
-- PERCOM — Objectifs, LOT O1 : historique des objectifs par zone et contributions des collaborateurs
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend de 202610140001 et du LOT C4.
--
-- Concept inchangé : cibles MENSUELLES par zone ; agence = somme de ses zones ;
-- journalier = mensuel ÷ 20 ; annuel = mensuel × 12.
--
-- MODE RÉTRO-COMPATIBLE : aucune signature existante ne change, aucune clé supprimée ou renommée.
--   1. objectifs_zones_journal (nouvelle table) : trace de chaque création, modification et suppression
--      d'un objectif de zone (avant/après, auteur, motif : saisie, correction, nouvelle version, clôture).
--   2. objectifs_zone_nouvelle_version (nouvelle RPC) : un nouvel objectif à partir d'une date d'effet ;
--      l'objectif en vigueur est clôturé la veille et reste dans l'historique.
--      La correction d'une erreur de saisie reste objectifs_zone_definir (p_id) et est tracée.
--      objectifs_zones_nouvelle_version_masse : la même chose pour plusieurs zones, tout ou rien.
--   3. _objectifs_zones_periode (interne) : objectif EN VIGUEUR sur une période, mois par mois,
--      au prorata des jours si l'objectif change en cours de mois. Corrige le double comptage
--      (ex. annuel = 100 de janvier à juin puis 150 : 6×100 + 6×150 = 1 500, et non (100+150)×12).
--   4. _objectifs_zones_somme : même prorata (objectifs_agent/agence/reseau_depuis_zones, objectifs_agent_tableau).
--   5. objectifs_tableau_bord_zone : objectif en vigueur sur la période ;
--        vue zone          + intervenants [{agent_id, prenom, nom, realise, nb_fiches, part}]
--        vue collaborateur + contributions [{zone_id, zone_nom, zone_numero, realise, nb_fiches,
--                                            realise_zone, objectif_zone, part, taux_zone}]
--      Corps repris à l'identique du LOT C4 ; seuls les ajouts ci-dessus diffèrent.
-- =====================================================================

do $preflight$
begin
  if to_regclass('public.objectifs_zones') is null
     or to_regclass('public.agent_zones') is null
     or to_regprocedure('public._objectifs_zones_somme(uuid[],integer,integer)') is null
     or to_regprocedure('public._objectifs_zones_valider_cibles(jsonb)') is null
     or to_regprocedure('public.objectifs_zone_definir(uuid,date,date,jsonb,text,text,uuid)') is null
     or to_regprocedure('public.objectifs_tableau_bord_zone(text,text,date,uuid,uuid,uuid,boolean,text[],text)') is null
     or to_regprocedure('public.zones_pour_fiche(uuid)') is null
     or not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'fiches_journalieres'
                       and column_name = 'nb_clients_sous_pret_parcourus') then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après le LOT C4.';
  end if;
end;
$preflight$;

-- 1) Journal des objectifs de zone ---------------------------------------
create table if not exists public.objectifs_zones_journal (
  id          bigint generated always as identity primary key,
  objectif_id uuid not null,
  zone_id     uuid not null,
  action      text not null,
  motif       text,
  avant       jsonb,
  apres       jsonb,
  auteur      uuid,
  created_at  timestamptz not null default now(),
  constraint objectifs_zones_journal_action_chk check (action in ('creation','modification','suppression'))
);
create index if not exists idx_objectifs_zones_journal_zone
  on public.objectifs_zones_journal (zone_id, created_at desc);
create index if not exists idx_objectifs_zones_journal_objectif
  on public.objectifs_zones_journal (objectif_id);

alter table public.objectifs_zones_journal enable row level security;
drop policy if exists objectifs_zones_journal_select on public.objectifs_zones_journal;
create policy objectifs_zones_journal_select on public.objectifs_zones_journal
  for select to authenticated
  using (
    exists (
      select 1 from public.agents a
      where a.user_id = auth.uid() and a.actif is true and a.statut = 'actif'
        and (
          a.role in ('admin','dg')
          or (a.role = 'responsable'
              and exists (select 1 from public.zones z
                           where z.id = objectifs_zones_journal.zone_id and z.agence_id = a.agence_id))
        )
    )
  );
-- Aucune policy d'écriture : le journal n'est alimenté que par le trigger ci-dessous.
grant select on public.objectifs_zones_journal to authenticated;

create or replace function public._objectifs_zones_journaliser()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_auteur uuid; v_motif text;
begin
  select id into v_auteur from agents where user_id = auth.uid();
  v_motif := nullif(current_setting('percom.objectif_motif', true), '');
  if tg_op = 'INSERT' then
    insert into objectifs_zones_journal (objectif_id, zone_id, action, motif, avant, apres, auteur)
    values (NEW.id, NEW.zone_id, 'creation', coalesce(v_motif, 'saisie'), null, to_jsonb(NEW), v_auteur);
  elsif NEW.statut = 'supprime' and OLD.statut is distinct from 'supprime' then
    insert into objectifs_zones_journal (objectif_id, zone_id, action, motif, avant, apres, auteur)
    values (NEW.id, NEW.zone_id, 'suppression', v_motif, to_jsonb(OLD), to_jsonb(NEW), v_auteur);
  elsif (to_jsonb(NEW) - 'updated_at') is distinct from (to_jsonb(OLD) - 'updated_at') then
    insert into objectifs_zones_journal (objectif_id, zone_id, action, motif, avant, apres, auteur)
    values (NEW.id, NEW.zone_id, 'modification', coalesce(v_motif, 'correction'), to_jsonb(OLD), to_jsonb(NEW), v_auteur);
  end if;
  return null;
end $$;

revoke execute on function public._objectifs_zones_journaliser() from public, anon, authenticated;

drop trigger if exists trg_objectifs_zones_journal on public.objectifs_zones;
create trigger trg_objectifs_zones_journal
  after insert or update on public.objectifs_zones
  for each row execute function public._objectifs_zones_journaliser();

-- 2) Objectif en vigueur sur une période (interne) -------------------------
--    Mois par mois : cible mensuelle × (jours couverts dans le mois ÷ jours du mois).
--    Journalier : cible mensuelle en vigueur ce jour-là ÷ 20.
create or replace function public._objectifs_zones_periode(
  p_zone_ids    uuid[],
  p_champ       text,
  p_periodicite text,
  p_debut       date,
  p_fin         date
) returns table (zone_id uuid, objectif numeric)
language sql
stable
security definer
set search_path = public
as $$
  select oz.zone_id,
         sum(
           coalesce((to_jsonb(oz) ->> p_champ)::numeric, 0)
           * case when p_periodicite = 'journalier' then 1 / 20.0
                  else (least(oz.date_fin, m.fin, p_fin) - greatest(oz.date_debut, m.debut, p_debut) + 1)::numeric
                       / (m.fin - m.debut + 1)
             end
         ) as objectif
    from public.objectifs_zones oz
    cross join lateral (
      select g::date as debut, (g + interval '1 month - 1 day')::date as fin
        from generate_series(date_trunc('month', p_debut::timestamp), p_fin::timestamp, interval '1 month') g
    ) m
   where oz.zone_id = any(p_zone_ids)
     and oz.statut = 'actif'
     and p_champ like 'cible\_%'
     and oz.date_debut <= least(m.fin, p_fin)
     and oz.date_fin   >= greatest(m.debut, p_debut)
   group by oz.zone_id
$$;

revoke execute on function public._objectifs_zones_periode(uuid[], text, text, date, date) from public, anon, authenticated;

-- 3) Somme mensuelle des zones : même prorata ------------------------------
create or replace function public._objectifs_zones_somme(
  p_zone_ids uuid[],
  p_mois int,
  p_annee int
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_debut date := make_date(p_annee, p_mois, 1);
  v_fin   date := (make_date(p_annee, p_mois, 1) + interval '1 month - 1 day')::date;
  r record;
  v_obj jsonb := '{}'::jsonb;
  v_keys text[] := array[
    'cible_montant_smart','cible_montant_caisse','cible_commissions','cible_comptes_dat','cible_adhesions',
    'cible_lyde_cash','cible_depot_dat','cible_depot_dav','cible_depot_pe',
    'cible_reactivations_nb','cible_reactivations_montant','cible_augmentations_nb','cible_augmentations_montant',
    'cible_assurances_nb','cible_assurances_montant'];
  k text; m numeric;
begin
  select
    coalesce(sum(o.cible_montant_smart * kp.part),0)         as cible_montant_smart,
    coalesce(sum(o.cible_montant_caisse * kp.part),0)        as cible_montant_caisse,
    coalesce(sum(o.cible_commissions * kp.part),0)           as cible_commissions,
    coalesce(sum(o.cible_comptes_dat * kp.part),0)           as cible_comptes_dat,
    coalesce(sum(o.cible_adhesions * kp.part),0)             as cible_adhesions,
    coalesce(sum(o.cible_lyde_cash * kp.part),0)             as cible_lyde_cash,
    coalesce(sum(o.cible_depot_dat * kp.part),0)             as cible_depot_dat,
    coalesce(sum(o.cible_depot_dav * kp.part),0)             as cible_depot_dav,
    coalesce(sum(o.cible_depot_pe * kp.part),0)              as cible_depot_pe,
    coalesce(sum(o.cible_reactivations_nb * kp.part),0)      as cible_reactivations_nb,
    coalesce(sum(o.cible_reactivations_montant * kp.part),0) as cible_reactivations_montant,
    coalesce(sum(o.cible_augmentations_nb * kp.part),0)      as cible_augmentations_nb,
    coalesce(sum(o.cible_augmentations_montant * kp.part),0) as cible_augmentations_montant,
    coalesce(sum(o.cible_assurances_nb * kp.part),0)         as cible_assurances_nb,
    coalesce(sum(o.cible_assurances_montant * kp.part),0)    as cible_assurances_montant
    into r
    from objectifs_zones o
    -- O1 : part du mois couverte par la fenêtre (1 si la fenêtre couvre tout le mois).
    cross join lateral (
      select (least(o.date_fin, v_fin) - greatest(o.date_debut, v_debut) + 1)::numeric
             / (v_fin - v_debut + 1) as part
    ) kp
   where o.zone_id = any(p_zone_ids)
     and o.statut = 'actif'
     and o.date_debut <= v_fin and o.date_fin >= v_debut;

  foreach k in array v_keys loop
    m := round(coalesce((to_jsonb(r)->>k)::numeric, 0), 2);
    v_obj := v_obj || jsonb_build_object(k, jsonb_build_object(
      'mensuel', m,
      'journalier', round(m / 20.0, 2),
      'annuel', m * 12
    ));
  end loop;
  return v_obj;
end $$;

revoke execute on function public._objectifs_zones_somme(uuid[], int, int) from public, anon, authenticated;

-- 4) Nouvel objectif à partir d'une date d'effet ---------------------------
create or replace function public.objectifs_zone_nouvelle_version(
  p_zone_id     uuid,
  p_date_effet  date,
  p_cibles      jsonb,
  p_titre       text default null,
  p_description text default null,
  p_date_fin    date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text; v_ag uuid; v_self uuid; v_actif boolean; v_statut text;
  v_zag uuid; v_err text; v_cur objectifs_zones%rowtype; v_has_cur boolean := false;
  v_fin date; v_id uuid;
begin
  select role::text, agence_id, id, actif, statut::text
    into v_role, v_ag, v_self, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Session non identifiée.');
  end if;
  if coalesce(v_actif,false) is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Compte non actif.');
  end if;

  select agence_id into v_zag from zones where id = p_zone_id;
  if not found then
    return jsonb_build_object('ok', false, 'code', 'zone_introuvable', 'erreur', 'Zone introuvable.');
  end if;
  if not (v_role in ('admin','dg')
          or (v_role = 'responsable' and v_ag is not distinct from v_zag and v_ag is not null)) then
    return jsonb_build_object('ok', false, 'code', 'role_non_autorise', 'erreur', 'Droit insuffisant sur cette zone.');
  end if;

  if p_date_effet is null or (p_date_fin is not null and p_date_fin < p_date_effet) then
    return jsonb_build_object('ok', false, 'code', 'dates_invalides', 'erreur', 'Date d''effet ou date de fin invalide.');
  end if;
  v_err := public._objectifs_zones_valider_cibles(p_cibles);
  if v_err is not null then
    return jsonb_build_object('ok', false, 'code', v_err, 'erreur', 'Cibles chiffrées invalides.');
  end if;

  perform pg_advisory_xact_lock(hashtextextended('objzone:' || p_zone_id::text, 0));

  -- Objectif en vigueur à la date d'effet (au plus un : les périodes ne se chevauchent pas).
  select * into v_cur from objectifs_zones
   where zone_id = p_zone_id and statut <> 'supprime'
     and date_debut <= p_date_effet and date_fin >= p_date_effet
   limit 1;
  v_has_cur := found;

  if v_has_cur and v_cur.date_debut = p_date_effet then
    return jsonb_build_object('ok', false, 'code', 'meme_date',
      'erreur', 'Un objectif commence déjà à cette date : utilisez « Corriger » pour le modifier.');
  end if;

  -- Fin de la nouvelle période : fournie, sinon celle de l'objectif remplacé,
  -- sinon la veille de l'objectif suivant, sinon le 31 décembre de l'année d'effet.
  v_fin := coalesce(
    p_date_fin,
    case when v_has_cur then v_cur.date_fin end,
    (select min(o.date_debut) - 1 from objectifs_zones o
      where o.zone_id = p_zone_id and o.statut <> 'supprime' and o.date_debut > p_date_effet),
    make_date(extract(year from p_date_effet)::int, 12, 31));

  -- Contrôle de chevauchement AVANT toute écriture (hors objectif remplacé).
  if exists (
    select 1 from objectifs_zones o
     where o.zone_id = p_zone_id and o.statut <> 'supprime'
       and (not v_has_cur or o.id <> v_cur.id)
       and o.date_debut <= v_fin and o.date_fin >= p_date_effet
  ) then
    return jsonb_build_object('ok', false, 'code', 'chevauchement',
      'erreur', 'Un autre objectif existe déjà pour cette zone sur la période demandée.');
  end if;

  if v_has_cur then
    perform set_config('percom.objectif_motif', 'cloture_version', true);
    update objectifs_zones set date_fin = p_date_effet - 1 where id = v_cur.id;
  end if;

  perform set_config('percom.objectif_motif', 'nouvelle_version', true);
  insert into objectifs_zones (
    zone_id, date_debut, date_fin, titre, description, origine, created_by,
    cible_montant_smart, cible_montant_caisse, cible_commissions, cible_comptes_dat, cible_adhesions,
    cible_lyde_cash, cible_depot_dat, cible_depot_dav, cible_depot_pe,
    cible_reactivations_nb, cible_reactivations_montant, cible_augmentations_nb, cible_augmentations_montant,
    cible_assurances_nb, cible_assurances_montant
  ) values (
    p_zone_id, p_date_effet, v_fin, nullif(btrim(coalesce(p_titre,'')),''),
    nullif(btrim(coalesce(p_description,'')),''), 'version', v_self,
    coalesce((p_cibles->>'cible_montant_smart')::numeric,0),
    coalesce((p_cibles->>'cible_montant_caisse')::numeric,0),
    coalesce((p_cibles->>'cible_commissions')::numeric,0),
    coalesce((p_cibles->>'cible_comptes_dat')::numeric,0)::int,
    coalesce((p_cibles->>'cible_adhesions')::numeric,0)::int,
    coalesce((p_cibles->>'cible_lyde_cash')::numeric,0)::int,
    coalesce((p_cibles->>'cible_depot_dat')::numeric,0),
    coalesce((p_cibles->>'cible_depot_dav')::numeric,0),
    coalesce((p_cibles->>'cible_depot_pe')::numeric,0),
    coalesce((p_cibles->>'cible_reactivations_nb')::numeric,0)::int,
    coalesce((p_cibles->>'cible_reactivations_montant')::numeric,0),
    coalesce((p_cibles->>'cible_augmentations_nb')::numeric,0)::int,
    coalesce((p_cibles->>'cible_augmentations_montant')::numeric,0),
    coalesce((p_cibles->>'cible_assurances_nb')::numeric,0)::int,
    coalesce((p_cibles->>'cible_assurances_montant')::numeric,0)
  ) returning id into v_id;
  perform set_config('percom.objectif_motif', '', true);

  return jsonb_build_object('ok', true, 'id', v_id,
    'ancien_id', case when v_has_cur then v_cur.id end,
    'date_debut', p_date_effet, 'date_fin', v_fin);
end $$;

revoke execute on function public.objectifs_zone_nouvelle_version(uuid, date, jsonb, text, text, date) from public, anon;
grant execute on function public.objectifs_zone_nouvelle_version(uuid, date, jsonb, text, text, date) to authenticated;

-- 4b) Nouvel objectif pour PLUSIEURS zones à la même date d'effet (tout ou rien) -----
--      p_lignes = [{"zone_id": "...", "cibles": {...}}, ...] (200 zones au plus, sans doublon).
--      Chaque zone passe par objectifs_zone_nouvelle_version (mêmes droits, mêmes contrôles) ;
--      au premier refus, plus rien n'est enregistré et la zone en cause est signalée.
create or replace function public.objectifs_zones_nouvelle_version_masse(
  p_date_effet  date,
  p_lignes      jsonb,
  p_titre       text default null,
  p_description text default null,
  p_date_fin    date default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ligne jsonb; v_zone uuid; v_res jsonb; v_nb int := 0; v_ids jsonb := '[]'::jsonb;
  v_label text;
begin
  if p_lignes is null or jsonb_typeof(p_lignes) <> 'array' or jsonb_array_length(p_lignes) = 0 then
    return jsonb_build_object('ok', false, 'code', 'lignes_invalides', 'erreur', 'Aucune zone sélectionnée.');
  end if;
  if jsonb_array_length(p_lignes) > 200 then
    return jsonb_build_object('ok', false, 'code', 'lignes_invalides', 'erreur', '200 zones au plus par opération.');
  end if;
  if (select count(*) from jsonb_array_elements(p_lignes) e) <>
     (select count(distinct e->>'zone_id') from jsonb_array_elements(p_lignes) e) then
    return jsonb_build_object('ok', false, 'code', 'lignes_invalides', 'erreur', 'Une zone apparaît plusieurs fois.');
  end if;

  begin
    for v_ligne in select e from jsonb_array_elements(p_lignes) e loop
      begin
        v_zone := (v_ligne->>'zone_id')::uuid;
      exception when others then
        raise exception using errcode = 'P0001', message = 'Zone invalide dans la sélection.';
      end;
      v_res := public.objectifs_zone_nouvelle_version(v_zone, p_date_effet, v_ligne->'cibles', p_titre, p_description, p_date_fin);
      if coalesce((v_res->>'ok')::boolean, false) is not true then
        select coalesce('Zone ' || numero || ' · ' || nom, 'Zone') into v_label from zones where id = v_zone;
        raise exception using errcode = 'P0001',
          message = coalesce(v_label, 'Zone') || ' : ' || coalesce(v_res->>'erreur', 'refusée.');
      end if;
      v_nb := v_nb + 1;
      v_ids := v_ids || jsonb_build_array(v_res->'id');
    end loop;
  exception when sqlstate 'P0001' then
    -- Le bloc est annulé : aucune zone n'a été modifiée.
    return jsonb_build_object('ok', false, 'code', 'refus_zone', 'erreur', SQLERRM || ' Aucune zone n''a été modifiée.');
  end;

  return jsonb_build_object('ok', true, 'nb', v_nb, 'ids', v_ids, 'date_debut', p_date_effet);
end $$;

revoke execute on function public.objectifs_zones_nouvelle_version_masse(date, jsonb, text, text, date) from public, anon;
grant execute on function public.objectifs_zones_nouvelle_version_masse(date, jsonb, text, text, date) to authenticated;

-- 5) Tableau de bord des objectifs par zone : objectif en vigueur, intervenants, contributions
create or replace function public.objectifs_tableau_bord_zone(
  p_champ           text,
  p_periodicite     text,
  p_date_reference  date,
  p_agence_id       uuid default null,
  p_equipe_id       uuid default null,
  p_agent_id        uuid default null,
  p_inclure_bloques boolean default true,
  p_statuts         text[] default array['validee'],
  p_groupement      text default 'collaborateur'
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_ceq uuid; v_cid uuid; v_actif boolean; v_statut text;
  v_fagence uuid; v_fequipe uuid; v_fagent uuid;
  v_debut date; v_fin date; v_factor numeric; v_annee int; v_mois int;
  v_lignes jsonb; v_total jsonb;
begin
  if p_champ not in ('cible_montant_smart','cible_commissions','cible_adhesions',
                     'cible_reactivations_nb','cible_comptes_dat','cible_depot_pe','cible_assurances_nb') then
    return jsonb_build_object('ok', false, 'code', 'champ_invalide', 'erreur', 'Indicateur non pris en charge.');
  end if;
  if coalesce(p_groupement, 'collaborateur') not in ('collaborateur', 'zone') then
    return jsonb_build_object('ok', false, 'code', 'groupement_invalide', 'erreur', 'Groupement invalide (collaborateur ou zone).');
  end if;
  if p_date_reference is null then
    return jsonb_build_object('ok', false, 'code', 'periode_invalide', 'erreur', 'Date de référence requise.');
  end if;
  v_annee := extract(year from p_date_reference)::int;
  v_mois  := extract(month from p_date_reference)::int;
  if p_periodicite = 'journalier' then
    v_debut := p_date_reference; v_fin := p_date_reference; v_factor := 1 / 20.0;
  elsif p_periodicite = 'annuel' then
    v_debut := make_date(v_annee, 1, 1); v_fin := make_date(v_annee, 12, 31); v_factor := 12;
  elsif p_periodicite = 'mensuel' then
    v_debut := make_date(v_annee, v_mois, 1); v_fin := (make_date(v_annee, v_mois, 1) + interval '1 month - 1 day')::date; v_factor := 1;
  else
    return jsonb_build_object('ok', false, 'code', 'periodicite_invalide', 'erreur', 'Périodicité invalide (journalier, mensuel ou annuel).');
  end if;

  select role::text, agence_id, equipe_id, id, actif, statut::text
    into v_role, v_cag, v_ceq, v_cid, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Session non identifiée.'); end if;
  if coalesce(v_actif,false) is not true or coalesce(v_statut,'') <> 'actif' then
    return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Compte non actif.');
  end if;

  v_fagence := p_agence_id; v_fequipe := p_equipe_id; v_fagent := p_agent_id;
  if v_role in ('admin','dg') then null;
  elsif v_role = 'responsable' then
    if v_cag is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Responsable sans agence.'); end if;
    v_fagence := v_cag;
  elsif v_role = 'chef' and coalesce(p_groupement, 'collaborateur') = 'zone' then
    -- Fiche v2 / C4 : en vue ZONE, le chef suit toutes les zones de son agence (tous collaborateurs).
    if v_cag is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Chef sans agence.'); end if;
    v_fagence := v_cag; v_fequipe := null; v_fagent := null;
  elsif v_role = 'chef' then
    if v_ceq is null then return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Chef sans équipe.'); end if;
    v_fequipe := v_ceq; v_fagence := v_cag;
  elsif v_role = 'agent' then
    v_fagent := v_cid;
  else
    return jsonb_build_object('ok', false, 'code','role_non_autorise','erreur','Rôle non autorisé.');
  end if;

  if coalesce(p_groupement, 'collaborateur') = 'collaborateur' then
    -- =================================================================
    -- VUE PAR COLLABORATEUR (identique à la v2, autres écarts sur montants saisis)
    -- =================================================================
    with scope_agents as (
      select a.id, a.prenom, a.nom, a.agence_id, a.equipe_id
        from agents a
       where a.role::text in ('agent','chef')
         and (v_fagent  is null or a.id = v_fagent)
         and (v_fequipe is null or a.equipe_id = v_fequipe)
         and (v_fagence is null or a.agence_id = v_fagence)
         and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))
    ),
    obj as (
      -- O1 : objectif en vigueur sur la période (mois par mois, prorata si changement en cours de mois).
      -- Conservé pour compatibilité ; l'interface n'affiche plus d'objectif individuel.
      select az.agent_id, sum(p.objectif) as objectif
        from agent_zones az
        join public._objectifs_zones_periode(
               array(select zone_id from agent_zones where agent_id in (select id from scope_agents)),
               p_champ, p_periodicite, v_debut, v_fin) p on p.zone_id = az.zone_id
       where az.agent_id in (select id from scope_agents)
       group by az.agent_id
    ),
    fic as (
      select f.agent_id,
             sum(case p_champ
                   when 'cible_montant_smart' then f.montant_smart
                   when 'cible_commissions'   then f.commission_jour
                   when 'cible_adhesions'     then f.nb_adhesions
                   when 'cible_comptes_dat'   then f.comptes_ouverts_dat
                   when 'cible_depot_pe'      then f.montant_depot_pe
                   else 0 end)::numeric as val,
             sum(public._fiche_manquant_restant(f) + public._fiche_surplus_restant(f))::numeric as autres_ecarts
        from fiches_journalieres f
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin
         and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    reac as (
      select f.agent_id, count(*)::numeric as n
        from reactivations r join fiches_journalieres f on f.id = r.fiche_id
       where r.reactif is true and f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    ass as (
      select f.agent_id, coalesce(sum(a.nb),0)::numeric as n
        from assurances_details a join fiches_journalieres f on f.id = a.fiche_id
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    reg as (
      select f.agent_id, count(*)::int as n
        from regularisations rg join fiches_journalieres f on f.id = rg.fiche_id
       where f."date" between v_debut and v_fin and f.agent_id in (select id from scope_agents)
       group by f.agent_id
    ),
    -- O1 : contribution de chaque collaborateur aux zones où il a saisi des fiches sur la période.
    -- Le réalisé de la zone compte TOUS les collaborateurs de la zone (pas seulement le périmètre).
    cfz as (
      select f.id, f.zone_id, f.agent_id,
             (case p_champ
                when 'cible_montant_smart'    then f.montant_smart
                when 'cible_commissions'      then f.commission_jour
                when 'cible_adhesions'        then f.nb_adhesions
                when 'cible_comptes_dat'      then f.comptes_ouverts_dat
                when 'cible_depot_pe'         then f.montant_depot_pe
                when 'cible_reactivations_nb' then (select count(*) from reactivations r2
                                                     where r2.fiche_id = f.id and r2.reactif is true)
                when 'cible_assurances_nb'    then (select coalesce(sum(x2.nb),0) from assurances_details x2
                                                     where x2.fiche_id = f.id)
                else 0 end)::numeric as val
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin
         and a.role::text in ('agent','chef')
         and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))
         and f.zone_id in (select fx.zone_id from fiches_journalieres fx
                            where fx.agent_id in (select id from scope_agents)
                              and fx.statut_validation = any(p_statuts)
                              and fx."date" between v_debut and v_fin
                              and fx.zone_id is not null)
    ),
    czt as (
      select cfz.zone_id, coalesce(sum(cfz.val),0) as total from cfz group by cfz.zone_id
    ),
    cobj as (
      select p.zone_id, p.objectif
        from public._objectifs_zones_periode(array(select zone_id from czt), p_champ, p_periodicite, v_debut, v_fin) p
    ),
    contrib as (
      select cfz.agent_id, cfz.zone_id, coalesce(sum(cfz.val),0) as realise, count(*)::int as nb_fiches
        from cfz
       where cfz.agent_id in (select id from scope_agents)
       group by cfz.agent_id, cfz.zone_id
    ),
    rows as (
      select sa.id as agent_id, sa.prenom, sa.nom, sa.agence_id,
             (select nom from agences where id = sa.agence_id) as agence_nom,
             (select coalesce(array_agg(z.nom || ' #' || z.numero order by z.numero), array[]::text[])
                from agent_zones az join zones z on z.id = az.zone_id where az.agent_id = sa.id) as zones,
             coalesce(obj.objectif, 0) as objectif,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce(reac.n, 0)
                when 'cible_assurances_nb'    then coalesce(ass.n, 0)
                else coalesce(fic.val, 0) end) as realise,
             coalesce(fic.autres_ecarts, 0) as autres_ecarts,
             coalesce(reg.n, 0) as nb_regularisations,
             (select coalesce(jsonb_agg(jsonb_build_object(
                  'zone_id', c.zone_id, 'zone_nom', z.nom, 'zone_numero', z.numero,
                  'realise', c.realise, 'nb_fiches', c.nb_fiches,
                  'realise_zone', coalesce(t.total, 0), 'objectif_zone', coalesce(o.objectif, 0),
                  'part', case when coalesce(t.total, 0) > 0 then round(c.realise / t.total * 100, 1) else null end,
                  'taux_zone', case when coalesce(o.objectif, 0) > 0
                                    then round(coalesce(t.total, 0) / o.objectif * 100, 1) else null end
                ) order by z.numero), '[]'::jsonb)
                from contrib c
                join zones z on z.id = c.zone_id
                left join czt  t on t.zone_id = c.zone_id
                left join cobj o on o.zone_id = c.zone_id
               where c.agent_id = sa.id) as contributions
        from scope_agents sa
        left join obj  on obj.agent_id  = sa.id
        left join fic  on fic.agent_id  = sa.id
        left join reac on reac.agent_id = sa.id
        left join ass  on ass.agent_id  = sa.id
        left join reg  on reg.agent_id  = sa.id
    )
    select
      (select coalesce(jsonb_agg(jsonb_build_object(
          'agent_id', agent_id, 'prenom', prenom, 'nom', nom,
          'agence_id', agence_id, 'agence_nom', agence_nom, 'zones', zones,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) else null end,
          'ecart', objectif - realise,
          'autres_ecarts', autres_ecarts, 'nb_regularisations', nb_regularisations,
          'contributions', contributions
        ) order by nom, prenom), '[]'::jsonb) from rows),
      (select jsonb_build_object(
          'objectif', coalesce(sum(objectif),0), 'realise', coalesce(sum(realise),0),
          'ecart', coalesce(sum(objectif),0) - coalesce(sum(realise),0),
          'taux', case when coalesce(sum(objectif),0) > 0
                       then round(coalesce(sum(realise),0) / sum(objectif) * 100, 1) else null end
        ) from rows)
    into v_lignes, v_total;

  else
    -- =================================================================
    -- VUE PAR ZONE : réalisé selon la zone FIGÉE sur chaque fiche.
    -- Zones du périmètre = zones de l'agence (rôle/filtre) ; si un filtre équipe/collaborateur
    -- est actif (ou pour chef/agent), seulement les zones de ces collaborateurs
    -- (affectation actuelle OU fiche de la période dans la zone).
    -- =================================================================
    with zones_scope as (
      select z.id, z.nom, z.numero, z.agence_id
        from zones z
       where (v_fagence is null or z.agence_id = v_fagence)
         -- zones archivées masquées, sauf si elles portent des fiches sur la période
         and (z.actif is not false
              or exists (select 1 from fiches_journalieres fx
                          where fx.zone_id = z.id and fx."date" between v_debut and v_fin))
         and (
              (v_fequipe is null and v_fagent is null and v_role in ('admin','dg','responsable','chef'))
           or exists (select 1 from agent_zones az join agents a on a.id = az.agent_id
                       where az.zone_id = z.id
                         and (v_fagent  is null or a.id = v_fagent)
                         and (v_fequipe is null or a.equipe_id = v_fequipe))
           or exists (select 1 from fiches_journalieres fx join agents a on a.id = fx.agent_id
                       where fx.zone_id = z.id and fx."date" between v_debut and v_fin
                         and (v_fagent  is null or a.id = v_fagent)
                         and (v_fequipe is null or a.equipe_id = v_fequipe))
         )
    ),
    fz as (
      select f.id, f.zone_id, f.agent_id,
             (case p_champ
                when 'cible_montant_smart' then f.montant_smart
                when 'cible_commissions'   then f.commission_jour
                when 'cible_adhesions'     then f.nb_adhesions
                when 'cible_comptes_dat'   then f.comptes_ouverts_dat
                when 'cible_depot_pe'      then f.montant_depot_pe
                else 0 end)::numeric as val,
             (public._fiche_manquant_restant(f) + public._fiche_surplus_restant(f))::numeric as autres
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
       where f.statut_validation = any(p_statuts)
         and f."date" between v_debut and v_fin
         and a.role::text in ('agent','chef')
         and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))
         and (v_fagent  is null or f.agent_id = v_fagent)
         and (v_fequipe is null or a.equipe_id = v_fequipe)
         and (    (f.zone_id is not null and f.zone_id in (select id from zones_scope))
               or (f.zone_id is null and (v_fagence is null or a.agence_id = v_fagence)) )
    ),
    rz as (
      select fz.zone_id, coalesce(sum(fz.val),0) as val, count(*)::int as nb_fiches, coalesce(sum(fz.autres),0) as autres
        from fz group by fz.zone_id
    ),
    reac as (
      select fz.zone_id, count(*)::numeric as n
        from reactivations r join fz on fz.id = r.fiche_id
       where r.reactif is true group by fz.zone_id
    ),
    ass as (
      select fz.zone_id, coalesce(sum(a.nb),0)::numeric as n
        from assurances_details a join fz on fz.id = a.fiche_id group by fz.zone_id
    ),
    reg as (
      select fz.zone_id, count(*)::int as n
        from regularisations rg join fz on fz.id = rg.fiche_id group by fz.zone_id
    ),
    obj as (
      -- O1 : objectif EN VIGUEUR sur la période (mois par mois, prorata si changement en cours de mois).
      select p.zone_id, p.objectif
        from public._objectifs_zones_periode(array(select id from zones_scope), p_champ, p_periodicite, v_debut, v_fin) p
    ),
    -- O1 : collaborateurs intervenus dans chaque zone (d'après la zone figée des fiches) et leur réalisé.
    contrib as (
      select fz.zone_id, fz.agent_id, count(*)::int as nb_fiches,
             coalesce(sum(case p_champ
                   when 'cible_reactivations_nb' then (select count(*) from reactivations r2
                                                        where r2.fiche_id = fz.id and r2.reactif is true)
                   when 'cible_assurances_nb'    then (select coalesce(sum(x2.nb),0) from assurances_details x2
                                                        where x2.fiche_id = fz.id)
                   else fz.val end), 0)::numeric as realise
        from fz group by fz.zone_id, fz.agent_id
    ),
    contrib_part as (
      select c.*, sum(c.realise) over (partition by c.zone_id) as total_zone from contrib c
    ),
    lignes_zone as (
      select z.id as zone_id, z.nom as zone_nom, z.numero as zone_numero, z.agence_id,
             (select nom from agences where id = z.agence_id) as agence_nom,
             (select coalesce(array_agg(a.prenom || ' ' || a.nom order by a.nom, a.prenom), array[]::text[])
                from agent_zones az join agents a on a.id = az.agent_id
               where az.zone_id = z.id and a.role::text in ('agent','chef')
                 and (p_inclure_bloques or (a.actif is true and a.statut = 'actif'))) as collaborateurs,
             coalesce(obj.objectif, 0) as objectif,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce(reac.n, 0)
                when 'cible_assurances_nb'    then coalesce(ass.n, 0)
                else coalesce(rz.val, 0) end) as realise,
             coalesce(rz.autres, 0) as autres_ecarts,
             coalesce(reg.n, 0) as nb_regularisations,
             coalesce(rz.nb_fiches, 0) as nb_fiches,
             (select coalesce(jsonb_agg(jsonb_build_object(
                  'agent_id', c.agent_id, 'prenom', a.prenom, 'nom', a.nom,
                  'realise', c.realise, 'nb_fiches', c.nb_fiches,
                  'part', case when c.total_zone > 0 then round(c.realise / c.total_zone * 100, 1) else null end
                ) order by c.realise desc, a.nom, a.prenom), '[]'::jsonb)
                from contrib_part c join agents a on a.id = c.agent_id
               where c.zone_id = z.id) as intervenants
        from zones_scope z
        left join obj  on obj.zone_id  = z.id
        left join rz   on rz.zone_id   = z.id
        left join reac on reac.zone_id = z.id
        left join ass  on ass.zone_id  = z.id
        left join reg  on reg.zone_id  = z.id
      union all
      -- Fiches sans zone (antérieures à la fiche v2, ou agent sans zone) : ligne « Sans zone ».
      select null::uuid, 'Sans zone', null::int, null::uuid, null::text,
             (select coalesce(array_agg(distinct a.prenom || ' ' || a.nom), array[]::text[])
                from fz join agents a on a.id = fz.agent_id where fz.zone_id is null),
             0::numeric,
             (case p_champ
                when 'cible_reactivations_nb' then coalesce((select n from reac where zone_id is null), 0)
                when 'cible_assurances_nb'    then coalesce((select n from ass  where zone_id is null), 0)
                else coalesce((select val from rz where zone_id is null), 0) end),
             coalesce((select autres from rz where zone_id is null), 0),
             coalesce((select n from reg where zone_id is null), 0),
             coalesce((select nb_fiches from rz where zone_id is null), 0),
             (select coalesce(jsonb_agg(jsonb_build_object(
                  'agent_id', c.agent_id, 'prenom', a.prenom, 'nom', a.nom,
                  'realise', c.realise, 'nb_fiches', c.nb_fiches,
                  'part', case when c.total_zone > 0 then round(c.realise / c.total_zone * 100, 1) else null end
                ) order by c.realise desc, a.nom, a.prenom), '[]'::jsonb)
                from contrib_part c join agents a on a.id = c.agent_id
               where c.zone_id is null)
       where exists (select 1 from rz where zone_id is null)
    )
    select
      (select coalesce(jsonb_agg(jsonb_build_object(
          'zone_id', zone_id, 'zone_nom', zone_nom, 'zone_numero', zone_numero,
          'agence_id', agence_id, 'agence_nom', agence_nom, 'collaborateurs', collaborateurs,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) else null end,
          'ecart', objectif - realise,
          'autres_ecarts', autres_ecarts, 'nb_regularisations', nb_regularisations, 'nb_fiches', nb_fiches,
          'intervenants', intervenants
        ) order by agence_nom nulls last, zone_numero nulls last), '[]'::jsonb) from lignes_zone),
      (select jsonb_build_object(
          'objectif', coalesce(sum(objectif),0), 'realise', coalesce(sum(realise),0),
          'ecart', coalesce(sum(objectif),0) - coalesce(sum(realise),0),
          'taux', case when coalesce(sum(objectif),0) > 0
                       then round(coalesce(sum(realise),0) / sum(objectif) * 100, 1) else null end
        ) from lignes_zone)
    into v_lignes, v_total;
  end if;

  return jsonb_build_object(
    'ok', true, 'champ', p_champ, 'periodicite', p_periodicite,
    'groupement', coalesce(p_groupement, 'collaborateur'),
    'date_reference', p_date_reference, 'debut', v_debut, 'fin', v_fin,
    'inclure_bloques', p_inclure_bloques,
    'lignes', v_lignes, 'total', v_total
  );
end $$;

-- Les droits d'exécution existants de objectifs_tableau_bord_zone et _objectifs_zones_somme sont conservés
-- par CREATE OR REPLACE.
