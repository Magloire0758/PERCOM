-- =====================================================================
-- PERCOM — Retours RI, LOT R1 : historique des affectations aux zones, indicateurs actif/inactif,
-- commissions dans le tableau de bord direction.
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Dépend des LOTS O1 et tableau de bord.
--
-- MODE RÉTRO-COMPATIBLE : aucune signature existante ne change, aucune clé supprimée ou renommée.
--   1. agent_zones_historique (nouvelle table) : périodes d'affectation collaborateur ↔ zone.
--      Alimentée par un trigger sur agent_zones (toute création ou suppression d'affectation,
--      quel que soit l'écran). Une réaffectation le jour même rouvre la période (pas de doublon
--      quand la liste des zones d'un collaborateur est remplacée en bloc).
--      Reprise de l'existant : affectations actuelles ouvertes depuis la 1re fiche du collaborateur
--      dans la zone (sinon aujourd'hui) ; anciennes affectations reconstituées d'après les fiches
--      (de la 1re à la dernière fiche). Ces lignes sont marquées « reconstitue ».
--   2. historique_affectations_zones (nouvelle RPC, lecture) : admin/DG tout le réseau,
--      responsable et chef : leur agence.
--   3. objectifs_tableau_bord_zone : + actif (collaborateur), zone_actif, agence_actif ;
--      intervenants + actif ; contributions + zone_actif.
--   4. tableau_bord_direction : + commission_actuel / commission_precedent ; evolution + commission ;
--      collecté = montant SMART, ou montant mobilisé pour les fiches anciennes (comme les rapports).
-- =====================================================================

do $preflight$
begin
  if to_regclass('public.agent_zones') is null
     or to_regclass('public.objectifs_zones_journal') is null
     or to_regprocedure('public.tableau_bord_direction(date,date,uuid,text[])') is null
     or to_regprocedure('public.objectifs_tableau_bord_zone(text,text,date,uuid,uuid,uuid,boolean,text[],text)') is null then
    raise exception 'BASE_INCORRECTE : exécuter sur PERCOM kuussvvtjjajvasfksnj après le LOT O1 et le tableau de bord direction.';
  end if;
end;
$preflight$;

-- 1) Historique des affectations ------------------------------------------
create table if not exists public.agent_zones_historique (
  id          bigint generated always as identity primary key,
  agent_id    uuid not null,
  zone_id     uuid not null,
  date_debut  date not null,
  date_fin    date,
  origine     text not null default 'suivi',
  cree_par    uuid,
  cloture_par uuid,
  created_at  timestamptz not null default now(),
  constraint agent_zones_historique_dates_chk check (date_fin is null or date_fin >= date_debut),
  constraint agent_zones_historique_origine_chk check (origine in ('suivi', 'reconstitue'))
);
-- Une seule période ouverte par couple collaborateur / zone.
create unique index if not exists uniq_agent_zones_historique_ouverte
  on public.agent_zones_historique (agent_id, zone_id) where date_fin is null;
create index if not exists idx_agent_zones_historique_zone on public.agent_zones_historique (zone_id, date_debut desc);
create index if not exists idx_agent_zones_historique_agent on public.agent_zones_historique (agent_id, date_debut desc);

alter table public.agent_zones_historique enable row level security;
drop policy if exists agent_zones_historique_select on public.agent_zones_historique;
create policy agent_zones_historique_select on public.agent_zones_historique
  for select to authenticated
  using (
    exists (
      select 1 from public.agents a
      where a.user_id = auth.uid() and a.actif is true and a.statut = 'actif'
        and (
          a.role::text in ('admin','dg')
          or (a.role::text in ('responsable','chef')
              and exists (select 1 from public.zones z
                           where z.id = agent_zones_historique.zone_id and z.agence_id = a.agence_id))
        )
    )
  );
-- Aucune policy d'écriture : la table n'est alimentée que par le trigger.
grant select on public.agent_zones_historique to authenticated;

create or replace function public._agent_zones_historiser()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_auteur uuid;
begin
  select id into v_auteur from agents where user_id = auth.uid();

  if tg_op in ('DELETE', 'UPDATE') then
    if tg_op = 'DELETE' or (NEW.agent_id, NEW.zone_id) is distinct from (OLD.agent_id, OLD.zone_id) then
      update agent_zones_historique set date_fin = greatest(current_date, date_debut), cloture_par = v_auteur
       where agent_id = OLD.agent_id and zone_id = OLD.zone_id and date_fin is null;
    end if;
  end if;

  if tg_op = 'INSERT' or (tg_op = 'UPDATE' and (NEW.agent_id, NEW.zone_id) is distinct from (OLD.agent_id, OLD.zone_id)) then
    if not exists (select 1 from agent_zones_historique
                    where agent_id = NEW.agent_id and zone_id = NEW.zone_id and date_fin is null) then
      -- Retirée puis réaffectée le même jour (remplacement en bloc) : on rouvre la période.
      update agent_zones_historique set date_fin = null, cloture_par = null
       where id = (select id from agent_zones_historique
                    where agent_id = NEW.agent_id and zone_id = NEW.zone_id and date_fin = current_date
                    order by date_debut desc limit 1);
      if not found then
        insert into agent_zones_historique (agent_id, zone_id, date_debut, origine, cree_par)
        values (NEW.agent_id, NEW.zone_id, current_date, 'suivi', v_auteur);
      end if;
    end if;
  end if;
  return null;
end $$;

revoke execute on function public._agent_zones_historiser() from public, anon, authenticated;

drop trigger if exists trg_agent_zones_historique on public.agent_zones;
create trigger trg_agent_zones_historique
  after insert or update or delete on public.agent_zones
  for each row execute function public._agent_zones_historiser();

-- Reprise de l'existant (idempotente).
-- a) Affectations actuelles : ouvertes depuis la 1re fiche du collaborateur dans la zone, sinon aujourd'hui.
insert into public.agent_zones_historique (agent_id, zone_id, date_debut, origine)
select az.agent_id, az.zone_id,
       least(current_date, coalesce((select min(f."date") from public.fiches_journalieres f
                                      where f.agent_id = az.agent_id and f.zone_id = az.zone_id), current_date)),
       'reconstitue'
  from public.agent_zones az
 where not exists (select 1 from public.agent_zones_historique h
                    where h.agent_id = az.agent_id and h.zone_id = az.zone_id);
-- b) Anciennes affectations : couples collaborateur / zone vus dans les fiches mais plus affectés.
insert into public.agent_zones_historique (agent_id, zone_id, date_debut, date_fin, origine)
select f.agent_id, f.zone_id, min(f."date"), max(f."date"), 'reconstitue'
  from public.fiches_journalieres f
 where f.zone_id is not null
   and not exists (select 1 from public.agent_zones az where az.agent_id = f.agent_id and az.zone_id = f.zone_id)
   and not exists (select 1 from public.agent_zones_historique h where h.agent_id = f.agent_id and h.zone_id = f.zone_id)
 group by f.agent_id, f.zone_id;

-- 2) Lecture de l'historique des affectations ------------------------------
create or replace function public.historique_affectations_zones(
  p_agence_id uuid default null,
  p_zone_id   uuid default null,
  p_agent_id  uuid default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_actif boolean; v_statut text; v_agence uuid; v_lignes jsonb;
begin
  select role::text, agence_id, actif, statut::text into v_role, v_cag, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null or coalesce(v_actif, false) is not true or coalesce(v_statut, '') <> 'actif' then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if v_role in ('admin', 'dg') then
    v_agence := p_agence_id;
  elsif v_role in ('responsable', 'chef') then
    if v_cag is null then return jsonb_build_object('ok', false, 'erreur', 'Compte sans agence.'); end if;
    v_agence := v_cag;
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  select coalesce(jsonb_agg(x order by (x->>'en_cours')::boolean desc, x->>'date_debut' desc, x->>'collaborateur'), '[]'::jsonb)
    into v_lignes
    from (
      select jsonb_build_object(
          'id', h.id, 'agent_id', h.agent_id, 'collaborateur', a.prenom || ' ' || a.nom, 'role', a.role,
          'agent_actif', (a.actif is true and a.statut = 'actif'),
          'zone_id', h.zone_id, 'zone_nom', z.nom, 'zone_numero', z.numero, 'zone_actif', coalesce(z.actif, true),
          'agence_id', z.agence_id, 'agence_nom', ag.nom, 'agence_actif', ag.actif,
          'date_debut', h.date_debut, 'date_fin', h.date_fin, 'en_cours', h.date_fin is null,
          'origine', h.origine,
          'nb_fiches', (select count(*) from fiches_journalieres f
                         where f.agent_id = h.agent_id and f.zone_id = h.zone_id
                           and f."date" between h.date_debut and coalesce(h.date_fin, current_date))) as x
        from agent_zones_historique h
        join agents a on a.id = h.agent_id
        join zones z on z.id = h.zone_id
        left join agences ag on ag.id = z.agence_id
       where (v_agence is null or z.agence_id = v_agence)
         and (p_zone_id is null or h.zone_id = p_zone_id)
         and (p_agent_id is null or h.agent_id = p_agent_id)
       order by h.date_fin is null desc, h.date_debut desc
       limit 1000
    ) s;

  return jsonb_build_object('ok', true, 'lignes', v_lignes);
end $$;

revoke execute on function public.historique_affectations_zones(uuid, uuid, uuid) from public, anon;
grant execute on function public.historique_affectations_zones(uuid, uuid, uuid) to authenticated;

-- 3) Tableau de bord des objectifs : indicateurs actif/inactif --------------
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
      select a.id, a.prenom, a.nom, a.agence_id, a.equipe_id,
             (a.actif is true and a.statut = 'actif') as actif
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
      select sa.id as agent_id, sa.prenom, sa.nom, sa.agence_id, sa.actif,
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
                  'zone_id', c.zone_id, 'zone_nom', z.nom, 'zone_numero', z.numero, 'zone_actif', coalesce(z.actif, true),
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
          'agent_id', agent_id, 'prenom', prenom, 'nom', nom, 'actif', actif,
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
      select z.id, z.nom, z.numero, z.agence_id, z.actif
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
                  'agent_id', c.agent_id, 'prenom', a.prenom, 'nom', a.nom, 'actif', (a.actif is true and a.statut = 'actif'),
                  'realise', c.realise, 'nb_fiches', c.nb_fiches,
                  'part', case when c.total_zone > 0 then round(c.realise / c.total_zone * 100, 1) else null end
                ) order by c.realise desc, a.nom, a.prenom), '[]'::jsonb)
                from contrib_part c join agents a on a.id = c.agent_id
               where c.zone_id = z.id) as intervenants,
             coalesce(z.actif, true) as zone_actif,
             (select ag.actif from agences ag where ag.id = z.agence_id) as agence_actif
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
                  'agent_id', c.agent_id, 'prenom', a.prenom, 'nom', a.nom, 'actif', (a.actif is true and a.statut = 'actif'),
                  'realise', c.realise, 'nb_fiches', c.nb_fiches,
                  'part', case when c.total_zone > 0 then round(c.realise / c.total_zone * 100, 1) else null end
                ) order by c.realise desc, a.nom, a.prenom), '[]'::jsonb)
                from contrib_part c join agents a on a.id = c.agent_id
               where c.zone_id is null),
             null::boolean, null::boolean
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
          'intervenants', intervenants, 'zone_actif', zone_actif, 'agence_actif', agence_actif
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

-- 4) Tableau de bord direction : commissions --------------------------------
create or replace function public.tableau_bord_direction(
  p_date_debut date,
  p_date_fin   date,
  p_agence_id  uuid   default null,
  p_statuts    text[] default array['validee']
) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text; v_cag uuid; v_actif boolean; v_statut text;
  v_agence uuid;
  v_ref date;                 -- dernier jour écoulé de la période (≤ aujourd'hui)
  v_prec_debut date; v_prec_fin date;
  v_zones uuid[];
  v_mdebut date; v_mfin date; -- mois civil de la date de référence
  v_ecoule numeric;           -- part du mois écoulée (0..1)
  v_collecte jsonb; v_objectifs jsonb; v_evolution jsonb; v_file jsonb;
  v_fiches_anciennes jsonb; v_regularite jsonb; v_sans_fiche jsonb; v_retard jsonb;
  v_jours_ouvres int;
begin
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut
     or p_date_fin - p_date_debut > 366 then
    return jsonb_build_object('ok', false, 'erreur', 'Période invalide (366 jours au plus).');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  select role::text, agence_id, actif, statut::text into v_role, v_cag, v_actif, v_statut
    from agents where user_id = auth.uid();
  if v_role is null or coalesce(v_actif, false) is not true or coalesce(v_statut, '') <> 'actif' then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if v_role in ('admin', 'dg') then
    v_agence := p_agence_id;
  elsif v_role = 'responsable' then
    if v_cag is null then return jsonb_build_object('ok', false, 'erreur', 'Responsable sans agence.'); end if;
    v_agence := v_cag;
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès réservé à la direction et aux responsables d''agence.');
  end if;

  v_ref := least(p_date_fin, current_date);
  v_prec_debut := (p_date_debut - interval '1 month')::date;
  v_prec_fin   := (p_date_fin   - interval '1 month')::date;
  v_mdebut := date_trunc('month', v_ref::timestamp)::date;
  v_mfin   := (v_mdebut + interval '1 month - 1 day')::date;
  v_ecoule := (v_ref - v_mdebut + 1)::numeric / (v_mfin - v_mdebut + 1);
  select array(select z.id from zones z where v_agence is null or z.agence_id = v_agence) into v_zones;

  -- 1) Collecté : période et même période du mois précédent (agence du collaborateur).
  select jsonb_build_object(
      'actuel', coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'precedent', coalesce(sum(coalesce(f.montant_smart, f.montant_mobilise, 0)) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'commission_actuel', coalesce(sum(f.commission_jour) filter (where f."date" between p_date_debut and p_date_fin), 0),
      'commission_precedent', coalesce(sum(f.commission_jour) filter (where f."date" between v_prec_debut and v_prec_fin), 0),
      'debut_precedent', v_prec_debut, 'fin_precedent', v_prec_fin)
    into v_collecte
    from fiches_journalieres f join agents a on a.id = f.agent_id
   where f.statut_validation = any(p_statuts)
     and a.role::text in ('agent', 'chef')
     and (v_agence is null or a.agence_id = v_agence)
     and f."date" between least(v_prec_debut, p_date_debut) and p_date_fin;

  -- 2) Objectifs SMART des zones du mois de référence, réalisé du 1er du mois à la date de référence.
  with obj as (
    select p.zone_id, p.objectif
      from public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', v_mdebut, v_mfin) p
  ),
  rea as (
    select f.zone_id, coalesce(sum(f.montant_smart), 0) as realise
      from fiches_journalieres f join agents a on a.id = f.agent_id
     where f.statut_validation = any(p_statuts)
       and f."date" between v_mdebut and v_ref
       and a.role::text in ('agent', 'chef')
       and ((f.zone_id is not null and f.zone_id = any(v_zones))
            or (f.zone_id is null and (v_agence is null or a.agence_id = v_agence)))
     group by f.zone_id
  ),
  lignes as (
    select z.id as zone_id, z.nom as zone_nom, z.numero as zone_numero, ag.nom as agence_nom,
           coalesce(o.objectif, 0) as objectif, coalesce(r.realise, 0) as realise
      from zones z
      left join agences ag on ag.id = z.agence_id
      left join obj o on o.zone_id = z.id
      left join rea r on r.zone_id = z.id
     where z.id = any(v_zones)
       and (z.actif is not false or r.realise is not null)
       and (o.objectif is not null or r.realise is not null)
  )
  select jsonb_build_object(
      'mois', to_char(v_mdebut, 'YYYY-MM'), 'debut', v_mdebut, 'fin', v_mfin, 'reference', v_ref,
      'part_ecoulee', round(v_ecoule * 100),
      'objectif', coalesce((select sum(objectif) from lignes), 0),
      'realise', coalesce((select sum(realise) from lignes), 0) + coalesce((select realise from rea where zone_id is null), 0),
      'realise_sans_zone', coalesce((select realise from rea where zone_id is null), 0),
      'nb_zones_avec_objectif', (select count(*) from lignes where objectif > 0),
      'zones', coalesce((select jsonb_agg(jsonb_build_object(
          'zone_id', zone_id, 'zone_nom', zone_nom, 'zone_numero', zone_numero, 'agence_nom', agence_nom,
          'objectif', objectif, 'realise', realise,
          'taux', case when objectif > 0 then round(realise / objectif * 100, 1) end)
        order by case when objectif > 0 then realise / objectif end asc nulls last, agence_nom, zone_numero) from lignes), '[]'::jsonb))
    into v_objectifs;
  v_objectifs := v_objectifs || jsonb_build_object('taux',
    case when (v_objectifs->>'objectif')::numeric > 0
         then round((v_objectifs->>'realise')::numeric / (v_objectifs->>'objectif')::numeric * 100, 1) end);

  -- 3) Évolution sur 6 mois (mois complets) jusqu'au mois de fin.
  with mois as (
    select g::date as debut, (g + interval '1 month - 1 day')::date as fin
      from generate_series(date_trunc('month', p_date_fin::timestamp) - interval '5 months',
                           date_trunc('month', p_date_fin::timestamp), interval '1 month') g
  ),
  obj as (
    select m.debut, coalesce(sum(p.objectif), 0) as objectif
      from mois m
      left join lateral public._objectifs_zones_periode(v_zones, 'cible_montant_smart', 'mensuel', m.debut, m.fin) p on true
     group by m.debut
  ),
  rea as (
    select date_trunc('month', f."date")::date as debut, coalesce(sum(f.montant_smart), 0) as realise,
           coalesce(sum(f.commission_jour), 0) as commission
      from fiches_journalieres f join agents a on a.id = f.agent_id
     where f.statut_validation = any(p_statuts)
       and f."date" between (select min(debut) from mois) and (select max(fin) from mois)
       and a.role::text in ('agent', 'chef')
       and ((f.zone_id is not null and f.zone_id = any(v_zones))
            or (f.zone_id is null and (v_agence is null or a.agence_id = v_agence)))
     group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'mois', to_char(m.debut, 'YYYY-MM'),
      'realise', coalesce(r.realise, 0),
      'commission', coalesce(r.commission, 0),
      'objectif', coalesce(o.objectif, 0)
    ) order by m.debut), '[]'::jsonb)
    into v_evolution
    from mois m
    left join rea r on r.debut = m.debut
    left join obj o on o.debut = m.debut;

  -- 4) File de traitement (tous jours confondus).
  select jsonb_build_object(
      'en_attente', count(*) filter (where coalesce(f.statut_validation, 'en_attente') = 'en_attente'),
      'a_corriger', count(*) filter (where f.statut_validation = 'a_corriger'),
      'en_attente_anciennes', count(*) filter (where coalesce(f.statut_validation, 'en_attente') = 'en_attente'
                                                 and f."date" < current_date - 3))
    into v_file
    from fiches_journalieres f join agents a on a.id = f.agent_id
   where a.role::text in ('agent', 'chef')
     and (v_agence is null or a.agence_id = v_agence)
     and coalesce(f.statut_validation, 'en_attente') in ('en_attente', 'a_corriger');

  -- 5a) Alerte : fiches en attente de validation depuis plus de 3 jours (les 10 plus anciennes).
  select coalesce(jsonb_agg(x order by x->>'date', x->>'collaborateur'), '[]'::jsonb) into v_fiches_anciennes
    from (
      select jsonb_build_object(
          'fiche_id', f.id, 'date', f."date", 'jours', current_date - f."date",
          'collaborateur', a.prenom || ' ' || a.nom, 'agence_nom', ag.nom,
          'zone', (select 'Zone ' || z.numero || ' · ' || z.nom from zones z where z.id = f.zone_id)) as x
        from fiches_journalieres f
        join agents a on a.id = f.agent_id
        left join agences ag on ag.id = a.agence_id
       where coalesce(f.statut_validation, 'en_attente') = 'en_attente'
         and f."date" < current_date - 3
         and a.role::text in ('agent', 'chef')
         and (v_agence is null or a.agence_id = v_agence)
       order by f."date", a.nom
       limit 10
    ) s;

  -- 5b) Alerte : régularité de saisie < 70 % sur la période écoulée (jours ouvrés).
  select count(*) into v_jours_ouvres
    from generate_series(p_date_debut, v_ref, interval '1 day') d
   where extract(isodow from d) < 6;
  if v_jours_ouvres > 0 then
    with membres as (
      select a.id, a.prenom, a.nom, a.agence_id
        from agents a
       where a.role::text in ('agent', 'chef') and a.actif is true and a.statut = 'actif'
         and (v_agence is null or a.agence_id = v_agence)
    ),
    jours as (
      select f.agent_id, count(distinct f."date") as n
        from fiches_journalieres f
       where f.agent_id in (select id from membres)
         and f."date" between p_date_debut and v_ref
         and extract(isodow from f."date") < 6
       group by f.agent_id
    ),
    par as (
      select case when v_agence is null then m.agence_id else m.id end as cle,
             case when v_agence is null then coalesce(ag.nom, 'Sans agence') else m.prenom || ' ' || m.nom end as nom,
             count(*) as nb_membres,
             round(coalesce(sum(j.n), 0)::numeric / (count(*) * v_jours_ouvres) * 100) as taux
        from membres m
        left join jours j on j.agent_id = m.id
        left join agences ag on ag.id = m.agence_id
       group by 1, 2
    )
    select coalesce(jsonb_agg(jsonb_build_object('id', cle, 'nom', nom, 'nb_membres', nb_membres, 'taux', taux)
             order by taux, nom), '[]'::jsonb)
      into v_regularite
      from par where taux < 70;
  else
    v_regularite := '[]'::jsonb;
  end if;

  -- 5c) Alerte : zones (actives, avec au moins un collaborateur affecté) sans fiche depuis 5 jours ouvrés.
  with zs as (
    select z.id, z.nom, z.numero, ag.nom as agence_nom,
           (select max(f."date") from fiches_journalieres f where f.zone_id = z.id and f."date" <= v_ref) as derniere
      from zones z left join agences ag on ag.id = z.agence_id
     where z.id = any(v_zones) and z.actif is not false
       and exists (select 1 from agent_zones az join agents a on a.id = az.agent_id
                    where az.zone_id = z.id and a.actif is true and a.statut = 'actif')
  ),
  calc as (
    select zs.*,
           case when derniere is null then null
                else (select count(*) from generate_series(derniere + 1, v_ref, interval '1 day') d
                       where extract(isodow from d) < 6) end as jours_ouvres
      from zs
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'zone_id', id, 'zone_nom', nom, 'zone_numero', numero, 'agence_nom', agence_nom,
      'derniere_fiche', derniere, 'jours_ouvres', jours_ouvres)
    order by derniere nulls first, agence_nom, numero), '[]'::jsonb)
    into v_sans_fiche
    from calc where jours_ouvres is null or jours_ouvres >= 5;

  -- 5d) Alerte : zones sous 50 % de leur objectif du mois, à partir de la mi-mois.
  if v_ecoule >= 0.5 then
    select coalesce(jsonb_agg(z.v order by (z.v->>'taux')::numeric), '[]'::jsonb) into v_retard
      from jsonb_array_elements(v_objectifs->'zones') as z(v)
     where (z.v->>'objectif')::numeric > 0 and (z.v->>'taux')::numeric < 50;
  else
    v_retard := '[]'::jsonb;
  end if;

  return jsonb_build_object(
    'ok', true,
    'perimetre', jsonb_build_object('agence_id', v_agence, 'role', v_role),
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin, 'reference', v_ref,
                                  'jours_ouvres', v_jours_ouvres),
    'statuts', to_jsonb(p_statuts),
    'collecte', v_collecte,
    'objectifs', v_objectifs,
    'evolution', v_evolution,
    'file', v_file,
    'alertes', jsonb_build_object(
      'fiches_anciennes', jsonb_build_object('nb', (v_file->>'en_attente_anciennes')::int, 'lignes', v_fiches_anciennes),
      'regularite', v_regularite,
      'zones_sans_fiche', v_sans_fiche,
      'zones_en_retard', v_retard)
  );
end $$;

-- Les droits d'exécution existants sont conservés par CREATE OR REPLACE.
